`timescale 1ns / 1ps
`default_nettype none

// -----------------------------------------------------------------------------
// cpu21-riscv-4.circ -> synthesizable Verilog
//
// This file keeps the instruction encodings used by the Logisim design.  The
// processor is a five-stage IF/ID/EX/MEM/WB pipeline with:
//   * EX-stage forwarding and load-use interlock;
//   * EX-stage control-flow resolution and pipeline redirect;
//   * an eight-entry fully-associative branch target buffer;
//   * three sampled interrupt sources with priority and nested URET return;
//   * the original ecall convention: a7==34 writes the LED value, otherwise
//     the pipeline waits for go_i.
//
// Memory interface convention:
//   instr_addr_o and data_addr_o are byte addresses.  data_wstrb_o is a byte
//   write mask, so an external word RAM can use data_addr_o[11:2] as its word
//   index and merge bytes according to data_wstrb_o.
// -----------------------------------------------------------------------------

module cpu21_riscv_alu (
    input  wire [ 3:0] op,
    input  wire [31:0] a,
    input  wire [31:0] b,
    output reg  [31:0] result,
    output reg  [31:0] result2
);
  localparam ALU_SLL = 4'd0;
  localparam ALU_SRA = 4'd1;
  localparam ALU_SRL = 4'd2;
  localparam ALU_MUL = 4'd3;
  localparam ALU_DIVU = 4'd4;
  localparam ALU_ADD = 4'd5;
  localparam ALU_SUB = 4'd6;
  localparam ALU_AND = 4'd7;
  localparam ALU_OR = 4'd8;
  localparam ALU_XOR = 4'd9;
  localparam ALU_NOR = 4'd10;
  localparam ALU_SLT = 4'd11;
  localparam ALU_SLTU = 4'd12;
  reg [63:0] mult_result;

  always @* begin
    mult_result = a * b;
    result2 = 32'b0;
    case (op)
      ALU_SLL:  result = a << b[4:0];
      ALU_SRA:  result = $signed(a) >>> b[4:0];
      ALU_SRL:  result = a >> b[4:0];
      ALU_MUL: begin
        result  = mult_result[31:0];
        result2 = mult_result[63:32];
      end
      ALU_DIVU: begin
        result  = (b == 32'b0) ? 32'hffff_ffff : a / b;
        result2 = (b == 32'b0) ? a : a % b;
      end
      ALU_ADD:  result = a + b;
      ALU_SUB:  result = a - b;
      ALU_AND:  result = a & b;
      ALU_OR:   result = a | b;
      ALU_XOR:  result = a ^ b;
      ALU_NOR:  result = ~(a | b);
      ALU_SLT:  result = ($signed(a) < $signed(b)) ? 32'd1 : 32'd0;
      ALU_SLTU: result = (a < b) ? 32'd1 : 32'd0;
      default:  result = 32'b0;
    endcase
  end
endmodule


// Eight-entry fully-associative branch target buffer.
// tag = PC[11:2], matching the ten-bit tag splitter in the Logisim BPB.
// count is a two-bit saturating predictor: 00/01 not-taken, 10/11 taken.
module cpu21_bpb_8 (
    input  wire        clk,
    input  wire        reset,
    input  wire [31:0] predict_pc,
    input  wire        predict_enable,
    output reg         predict_hit,
    output reg         predict_taken,
    output reg  [31:0] predict_target,
    input  wire        update_enable,
    input  wire        update_controlflow,
    input  wire [31:0] update_pc,
    input  wire [31:0] update_target,
    input  wire        update_taken
);
  reg            valid          [0:7];
  reg     [ 9:0] tag            [0:7];
  reg     [31:0] target         [0:7];
  reg     [ 1:0] count          [0:7];
  reg     [ 2:0] age            [0:7];

  reg            update_found;
  reg     [ 2:0] update_index;
  reg            replace_found;
  reg     [ 2:0] replace_index;
  reg     [ 2:0] max_age;
  integer        p;
  integer        u;
  integer        k;
  integer        selected_index;

  always @* begin
    predict_hit    = 1'b0;
    predict_taken  = 1'b0;
    predict_target = 32'b0;
    for (p = 0; p < 8; p = p + 1) begin
      if (predict_enable && !predict_hit && valid[p] && (tag[p] == predict_pc[11:2])) begin
        predict_hit    = 1'b1;
        predict_target = target[p];
        predict_taken  = count[p][1];
      end
    end
  end

  // Find a matching entry, otherwise use the first invalid entry, otherwise
  // the oldest entry.  The age update below implements an LRU-like policy.
  always @* begin
    update_found  = 1'b0;
    update_index  = 3'd0;
    replace_found = 1'b0;
    replace_index = 3'd0;
    max_age       = 3'd0;

    for (u = 0; u < 8; u = u + 1) begin
      if (!update_found && valid[u] && (tag[u] == update_pc[11:2])) begin
        update_found = 1'b1;
        update_index = u;
      end
    end
    for (u = 0; u < 8; u = u + 1) begin
      if (!replace_found && !valid[u]) begin
        replace_found = 1'b1;
        replace_index = u;
      end else if (!replace_found && (age[u] >= max_age)) begin
        replace_index = u;
        max_age       = age[u];
      end
    end
  end

  always @(posedge clk or posedge reset) begin
    if (reset) begin
      for (k = 0; k < 8; k = k + 1) begin
        valid[k]  <= 1'b0;
        tag[k]    <= 10'b0;
        target[k] <= 32'b0;
        count[k]  <= 2'b01;
        age[k]    <= 3'b0;
      end
    end else if (update_enable && update_controlflow) begin
      selected_index = update_found ? update_index : replace_index;

      valid[selected_index]  <= 1'b1;
      tag[selected_index]    <= update_pc[11:2];
      target[selected_index] <= update_target;
      age[selected_index]    <= 3'b0;

      if (!update_found) begin
        // Weak initial state avoids an immediate false prediction.
        count[selected_index] <= update_taken ? 2'b10 : 2'b01;
      end else if (update_taken) begin
        if (count[selected_index] != 2'b11) count[selected_index] <= count[selected_index] + 2'b01;
      end else begin
        if (count[selected_index] != 2'b00) count[selected_index] <= count[selected_index] - 2'b01;
      end

      for (k = 0; k < 8; k = k + 1) begin
        if (valid[k] && (k != selected_index) && (age[k] != 3'b111)) age[k] <= age[k] + 3'b001;
      end
    end
  end
endmodule


module cpu21_riscv_redirect_int_bpb #(
    parameter RESET_PC    = 32'h0000_0000,
    parameter IRQ1_VECTOR = 32'h0000_30ac,
    parameter IRQ2_VECTOR = 32'h0000_31e4,
    parameter IRQ3_VECTOR = 32'h0000_3310,
    parameter IRQ_STACK_DEPTH = 4,
    // ustatus reset value.  Bit 0 is MIE.  The course interrupt test program
    // only sets MIE inside its interrupt handlers, so the mainline would never
    // acknowledge the first interrupt unless MIE is enabled right after reset.
    parameter [31:0] USTATUS_INIT = 32'h0000_0001
) (
    input wire        clk,
    input wire        reset,
    input wire [31:0] instr_i,
    input wire [31:0] data_rdata_i,
    input wire [ 2:0] irq_i,
    input wire        go_i,

    output wire [31:0] instr_addr_o,
    output wire [31:0] data_addr_o,
    output wire [31:0] data_wdata_o,
    output wire [ 3:0] data_wstrb_o,
    output wire        data_we_o,

    output wire [31:0] led_data_o,
    output wire        led_valid_o,
    output wire [31:0] if_pc_o,
    output wire [31:0] id_pc_o,
    output wire [31:0] ex_pc_o,
    output wire [31:0] mem_pc_o,
    output wire [31:0] wb_pc_o,
    output wire [31:0] if_ir_o,
    output wire [31:0] id_ir_o,
    output wire [31:0] ex_ir_o,
    output wire [31:0] mem_ir_o,
    output wire [31:0] wb_ir_o,
    output wire [31:0] rdin_o,
    output wire [31:0] mdin_o,
    output wire        reg_write_o,
    output wire        mem_write_o,
    output wire        halted_o,

    output wire [ 2:0] irq_pending_o,
    output wire [ 1:0] irq_current_level_o,
    output wire [31:0] uepc_o,
    output wire [31:0] ustatus_o,
    output wire        bpb_predict_hit_o,
    output wire        bpb_predict_taken_o,
    output wire        bpb_mispredict_o,

    output wire [15:0] cycle_count_o,
    output wire [15:0] stall_count_o,
    output wire [15:0] bubble_count_o,
    output wire [15:0] conditional_taken_count_o,
    output wire [15:0] unconditional_branch_count_o,
    output wire [15:0] prediction_success_count_o,
    output wire [15:0] prediction_failure_count_o
);
  // Custom CPU21 opcodes from the supplied truth table.
  localparam OP_LOAD = 5'h00;
  localparam OP_R = 5'h0c;
  localparam OP_I = 5'h04;
  localparam OP_STORE = 5'h08;
  localparam OP_JALR = 5'h19;
  localparam OP_BRANCH = 5'h18;
  localparam OP_JAL = 5'h1b;
  localparam OP_SYS = 5'h1c;

  localparam ALU_SLL = 4'd0;
  localparam ALU_SRA = 4'd1;
  localparam ALU_SRL = 4'd2;
  localparam ALU_MUL = 4'd3;
  localparam ALU_DIVU = 4'd4;
  localparam ALU_ADD = 4'd5;
  localparam ALU_SUB = 4'd6;
  localparam ALU_AND = 4'd7;
  localparam ALU_OR = 4'd8;
  localparam ALU_XOR = 4'd9;
  localparam ALU_SLT = 4'd11;
  localparam ALU_SLTU = 4'd12;

  reg  [31:0] pc_q;

  reg         ifid_valid_q;
  reg  [31:0] ifid_pc_q;
  reg  [31:0] ifid_ir_q;
  reg         ifid_pred_taken_q;
  reg  [31:0] ifid_pred_target_q;

  reg         idex_valid_q;
  reg  [31:0] idex_pc_q;
  reg  [31:0] idex_ir_q;
  reg  [31:0] idex_rs1_value_q;
  reg  [31:0] idex_rs2_value_q;
  reg  [ 4:0] idex_rs1_idx_q;
  reg  [ 4:0] idex_rs2_idx_q;
  reg  [ 4:0] idex_rd_q;
  reg  [31:0] idex_imm_q;
  reg  [ 3:0] idex_aluop_q;
  reg         idex_alu_src_q;
  reg         idex_reg_write_q;
  reg         idex_mem_to_reg_q;
  reg         idex_mem_write_q;
  reg         idex_mem_byte_q;
  reg  [ 2:0] idex_wb_sel_q;
  reg  [11:0] idex_csr_addr_q;
  reg         idex_branch_q;
  reg         idex_beq_q;
  reg         idex_bne_q;
  reg         idex_bltu_q;
  reg         idex_jal_q;
  reg         idex_jalr_q;
  reg         idex_ecall_q;
  reg         idex_uret_q;
  reg         idex_csr_set_q;
  reg         idex_csr_clear_q;
  reg         idex_csr_write_q;
  reg         idex_pred_taken_q;
  reg  [31:0] idex_pred_target_q;

  reg         exmem_valid_q;
  reg  [31:0] exmem_pc_q;
  reg  [31:0] exmem_ir_q;
  reg  [31:0] exmem_alu_result_q;
  reg  [31:0] exmem_alu_result2_q;
  reg  [31:0] exmem_csr_old_q;
  reg  [31:0] exmem_write_data_q;
  reg  [ 4:0] exmem_rd_q;
  reg         exmem_reg_write_q;
  reg         exmem_mem_to_reg_q;
  reg         exmem_mem_write_q;
  reg  [ 3:0] exmem_wstrb_q;
  reg  [ 2:0] exmem_wb_sel_q;

  reg         memwb_valid_q;
  reg  [31:0] memwb_pc_q;
  reg  [31:0] memwb_ir_q;
  reg  [31:0] memwb_alu_result_q;
  reg  [31:0] memwb_alu_result2_q;
  reg  [31:0] memwb_csr_old_q;
  reg  [31:0] memwb_mem_data_q;
  reg  [ 4:0] memwb_rd_q;
  reg         memwb_reg_write_q;
  reg         memwb_mem_to_reg_q;
  reg  [ 2:0] memwb_wb_sel_q;

  reg  [31:0] regfile                       [               0:31];
  reg  [31:0] led_data_q;
  reg         led_valid_q;
  reg         halted_q;

  // Interrupt state.  ustatus[0] is the circuit's MIE bit.  A small stack
  // keeps EPC/status/priority so nested interrupts can return correctly.
  reg  [31:0] ustatus_q;
  reg  [31:0] uepc_q;
  reg  [ 1:0] irq_current_q;
  reg  [ 2:0] irq_pending_q;
  reg  [ 2:0] irq_sync1_q;
  reg  [ 2:0] irq_sync2_q;
  reg  [ 2:0] irq_prev_q;
  reg  [31:0] epc_stack                     [0:IRQ_STACK_DEPTH-1];
  reg  [31:0] status_stack                  [0:IRQ_STACK_DEPTH-1];
  reg  [ 1:0] priority_stack                [0:IRQ_STACK_DEPTH-1];
  reg  [ 2:0] irq_depth_q;

  reg  [15:0] cycle_count_q;
  reg  [15:0] stall_count_q;
  reg  [15:0] bubble_count_q;
  reg  [15:0] conditional_taken_count_q;
  reg  [15:0] unconditional_branch_count_q;
  reg  [15:0] prediction_success_count_q;
  reg  [15:0] prediction_failure_count_q;

  // -------------------------------------------------------------------------
  // Decode in ID.
  // -------------------------------------------------------------------------
  // The Logisim controller receives the standard RISC-V opcode field
  // IR[6:2] (the table stores this five-bit field in hexadecimal).
  wire [ 4:0] d_opcode = ifid_ir_q[6:2];
  wire [ 2:0] d_funct3 = ifid_ir_q[14:12];
  wire [ 6:0] d_funct7 = ifid_ir_q[31:25];

  reg         d_reg_write;
  reg         d_mem_to_reg;
  reg         d_mem_write;
  reg         d_mem_byte;
  reg         d_alu_src;
  reg  [ 2:0] d_wb_sel;
  reg  [ 3:0] d_aluop;
  reg         d_branch;
  reg         d_beq;
  reg         d_bne;
  reg         d_bltu;
  reg         d_jal;
  reg         d_jalr;
  reg         d_ecall;
  reg         d_uret;
  reg         d_csr_set;
  reg         d_csr_clear;
  reg         d_csr_write;
  reg         d_uses_rs1;
  reg         d_uses_rs2;
  reg  [ 4:0] d_src1_idx;
  reg  [ 4:0] d_src2_idx;
  reg  [ 4:0] d_rd;
  reg  [31:0] d_imm;
  wire [11:0] d_csr_addr = ifid_ir_q[31:20];

  always @* begin
    d_reg_write  = 1'b0;
    d_mem_to_reg = 1'b0;
    d_mem_write  = 1'b0;
    d_mem_byte   = 1'b0;
    d_alu_src    = 1'b0;
    d_wb_sel     = 3'd0;
    d_aluop      = ALU_ADD;
    d_branch     = 1'b0;
    d_beq        = 1'b0;
    d_bne        = 1'b0;
    d_bltu       = 1'b0;
    d_jal        = 1'b0;
    d_jalr       = 1'b0;
    d_ecall      = 1'b0;
    d_uret       = 1'b0;
    d_csr_set    = 1'b0;
    d_csr_clear  = 1'b0;
    d_csr_write  = 1'b0;
    d_uses_rs1   = 1'b0;
    d_uses_rs2   = 1'b0;
    d_src1_idx   = ifid_ir_q[19:15];
    d_src2_idx   = ifid_ir_q[24:20];
    d_rd         = ifid_ir_q[11:7];
    d_imm        = {{20{ifid_ir_q[31]}}, ifid_ir_q[31:20]};

    case (d_opcode)
      OP_R: begin
        d_uses_rs1  = 1'b1;
        d_uses_rs2  = 1'b1;
        d_reg_write = 1'b1;
        // The circuit's extra REMU control is the standard R-type
        // funct7=1/funct3=111 form; ALU result2 is the remainder.
        if ((d_funct7 == 7'b0000001) && (d_funct3 == 3'b111)) begin
          d_aluop  = ALU_DIVU;
          d_wb_sel = 3'd3;
        end else if ((d_funct7 == 7'b0000001) && (d_funct3 == 3'b000)) begin
          d_aluop = ALU_MUL;
        end else begin
          case (d_funct3)
            3'b000:  d_aluop = (d_funct7[5] ? ALU_SUB : ALU_ADD);
            3'b001:  d_aluop = ALU_SLL;
            3'b010:  d_aluop = ALU_SLT;
            3'b011:  d_aluop = ALU_SLTU;
            3'b100:  d_aluop = ALU_XOR;
            3'b101:  d_aluop = (d_funct7[5] ? ALU_SRA : ALU_SRL);
            3'b110:  d_aluop = ALU_OR;
            3'b111:  d_aluop = ALU_AND;
            default: d_reg_write = 1'b0;
          endcase
        end
      end

      OP_I: begin
        d_uses_rs1  = 1'b1;
        d_alu_src   = 1'b1;
        d_reg_write = 1'b1;
        case (d_funct3)
          3'b000:  d_aluop = ALU_ADD;  // addi
          3'b001:  d_aluop = ALU_SLL;  // slli
          3'b010:  d_aluop = ALU_SLT;  // slti
          3'b100:  d_aluop = ALU_XOR;  // xori
          3'b101:  d_aluop = (d_funct7[5] ? ALU_SRA : ALU_SRL);
          3'b110:  d_aluop = ALU_OR;  // ori
          3'b111:  d_aluop = ALU_AND;  // andi
          default: d_reg_write = 1'b0;
        endcase
      end

      OP_LOAD: begin
        if (d_funct3 == 3'b010) begin
          d_uses_rs1 = 1'b1;
          d_alu_src  = 1'b1;
          d_aluop    = ALU_ADD;
          d_mem_to_reg=1'b1;
          d_reg_write= 1'b1;
          d_wb_sel   = 3'd1;
        end
      end

      OP_STORE: begin
        if ((d_funct3 == 3'b010) || (d_funct3 == 3'b000)) begin
          d_uses_rs1  = 1'b1;
          d_uses_rs2  = 1'b1;
          d_alu_src   = 1'b1;
          d_aluop     = ALU_ADD;
          d_mem_write = 1'b1;
          d_mem_byte  = (d_funct3 == 3'b000);  // sb
          d_imm       = {{20{ifid_ir_q[31]}}, ifid_ir_q[31:25], ifid_ir_q[11:7]};
        end
      end

      OP_BRANCH: begin
        if ((d_funct3 == 3'b000) || (d_funct3 == 3'b001) || (d_funct3 == 3'b110)) begin
          d_uses_rs1 = 1'b1;
          d_uses_rs2 = 1'b1;
          d_branch = 1'b1;
          d_beq = (d_funct3 == 3'b000);
          d_bne = (d_funct3 == 3'b001);
          d_bltu = (d_funct3 == 3'b110);
          d_aluop = d_bltu ? ALU_SLTU : ALU_SUB;
          d_imm = {
            {19{ifid_ir_q[31]}},
            ifid_ir_q[31],
            ifid_ir_q[7],
            ifid_ir_q[30:25],
            ifid_ir_q[11:8],
            1'b0
          };
        end
      end

      OP_JAL: begin
        d_jal = 1'b1;
        d_reg_write = 1'b1;
        d_wb_sel = 3'd2;
        d_imm = {
          {11{ifid_ir_q[31]}},
          ifid_ir_q[31],
          ifid_ir_q[19:12],
          ifid_ir_q[20],
          ifid_ir_q[30:21],
          1'b0
        };
      end

      OP_JALR: begin
        if (d_funct3 == 3'b000) begin
          d_jalr      = 1'b1;
          d_uses_rs1  = 1'b1;
          d_alu_src   = 1'b1;
          d_aluop     = ALU_ADD;
          d_reg_write = 1'b1;
          d_wb_sel    = 3'd2;
        end
      end

      OP_SYS: begin
        // The circuit uses IR[21] to distinguish URET from ecall.
        if (d_funct3 == 3'b000) begin
          if (ifid_ir_q[21]) begin
            d_uret = 1'b1;
          end else begin
            d_ecall    = 1'b1;
            // ecall reads a7 and a0, as documented in the sheet.
            d_uses_rs1 = 1'b1;
            d_uses_rs2 = 1'b1;
            d_src1_idx = 5'd17;
            d_src2_idx = 5'd10;
          end
        end else if (d_funct3 == 3'b001) begin
          d_csr_write = 1'b1;  // CSRRW
          d_uses_rs1  = 1'b1;
          d_alu_src   = 1'b1;
          d_imm       = {27'b0, ifid_ir_q[19:15]};
          d_reg_write = (d_rd != 5'd0);
          d_wb_sel    = 3'd4;
        end else if (d_funct3 == 3'b110) begin
          d_csr_set   = 1'b1;  // CSRRSI
          d_imm       = {27'b0, ifid_ir_q[19:15]};
          d_reg_write = (d_rd != 5'd0);
          d_wb_sel    = 3'd4;
        end else if (d_funct3 == 3'b111) begin
          d_csr_clear = 1'b1;  // CSRRCI
          d_imm       = {27'b0, ifid_ir_q[19:15]};
          d_reg_write = (d_rd != 5'd0);
          d_wb_sel    = 3'd4;
        end
      end

      default: begin
      end
    endcase
  end

  // Register-file read with a write-first bypass for the same cycle's WB.
  wire [31:0] wb_value;
  assign wb_value = (memwb_wb_sel_q == 3'd1) ? memwb_mem_data_q :
                      (memwb_wb_sel_q == 3'd2) ? (memwb_pc_q + 32'd4) :
                      (memwb_wb_sel_q == 3'd3) ? memwb_alu_result2_q :
                      (memwb_wb_sel_q == 3'd4) ? memwb_csr_old_q :
                                                  memwb_alu_result_q;
  wire [31:0] d_rs1_value = (d_src1_idx == 5'd0) ? 32'b0 :
                               ((memwb_valid_q && memwb_reg_write_q &&
                                 (memwb_rd_q == d_src1_idx)) ? wb_value :
                                                                 regfile[d_src1_idx]);
  wire [31:0] d_rs2_value = (d_src2_idx == 5'd0) ? 32'b0 :
                               ((memwb_valid_q && memwb_reg_write_q &&
                                 (memwb_rd_q == d_src2_idx)) ? wb_value :
                                                                 regfile[d_src2_idx]);

  // -------------------------------------------------------------------------
  // IF branch prediction.  JAL/JALR are resolved in EX, while conditional
  // branches may redirect the fetch PC immediately from a BPB target.
  // -------------------------------------------------------------------------
  wire [4:0] f_opcode = instr_i[6:2];
  wire [2:0] f_funct3 = instr_i[14:12];
  wire f_is_branch = (f_opcode == OP_BRANCH) &&
                       ((f_funct3 == 3'b000) || (f_funct3 == 3'b001) ||
                        (f_funct3 == 3'b110));
  wire [31:0] bpb_predict_target;
  wire bpb_predict_hit;
  wire bpb_predict_taken;
  wire ex_branch_taken;
  wire [31:0] ex_target;
  wire bpb_update_enable = idex_valid_q && idex_branch_q;
  wire bpb_update_taken = ex_branch_taken;
  wire [31:0] bpb_update_target = ex_target;

  cpu21_bpb_8 u_bpb (
      .clk               (clk),
      .reset             (reset),
      .predict_pc        (pc_q),
      .predict_enable    (f_is_branch),
      .predict_hit       (bpb_predict_hit),
      .predict_taken     (bpb_predict_taken),
      .predict_target    (bpb_predict_target),
      .update_enable     (bpb_update_enable),
      .update_controlflow(1'b1),
      .update_pc         (idex_pc_q),
      .update_target     (bpb_update_target),
      .update_taken      (bpb_update_taken)
  );

  wire [31:0] fetch_next_pc =
        (f_is_branch && bpb_predict_hit && bpb_predict_taken) ?
            bpb_predict_target : (pc_q + 32'd4);

  // -------------------------------------------------------------------------
  // EX forwarding, ALU, and control-flow resolution.
  // -------------------------------------------------------------------------
  reg [31:0] ex_src1;
  reg [31:0] ex_src2;
  wire       ex_mem_forward_valid = exmem_valid_q && exmem_reg_write_q &&
                                      !exmem_mem_to_reg_q && (exmem_rd_q != 0);
  wire wb_forward_valid = memwb_valid_q && memwb_reg_write_q && (memwb_rd_q != 0);
  wire [31:0] exmem_forward_value =
        (exmem_wb_sel_q == 3'd2) ? (exmem_pc_q + 32'd4) :
        (exmem_wb_sel_q == 3'd3) ? exmem_alu_result2_q :
        (exmem_wb_sel_q == 3'd4) ? exmem_csr_old_q :
                                   exmem_alu_result_q;

  always @* begin
    ex_src1 = idex_rs1_value_q;
    ex_src2 = idex_rs2_value_q;
    if (ex_mem_forward_valid && (exmem_rd_q == idex_rs1_idx_q)) ex_src1 = exmem_forward_value;
    else if (wb_forward_valid && (memwb_rd_q == idex_rs1_idx_q)) ex_src1 = wb_value;

    if (ex_mem_forward_valid && (exmem_rd_q == idex_rs2_idx_q)) ex_src2 = exmem_forward_value;
    else if (wb_forward_valid && (memwb_rd_q == idex_rs2_idx_q)) ex_src2 = wb_value;
  end

  wire [31:0] ex_alu_b = idex_alu_src_q ? idex_imm_q : ex_src2;
  wire [31:0] ex_alu_result;
  wire [31:0] ex_alu_result2;
  wire [31:0] ex_csr_old_value =
        (idex_csr_addr_q == 12'h004) ? ustatus_q :
        (idex_csr_addr_q == 12'h041) ? uepc_q : 32'b0;
  cpu21_riscv_alu u_ex_alu (
      .op     (idex_aluop_q),
      .a      (ex_src1),
      .b      (ex_alu_b),
      .result (ex_alu_result),
      .result2(ex_alu_result2)
  );

  assign ex_branch_taken = idex_branch_q &&
                             ((idex_beq_q  && (ex_src1 == ex_src2)) ||
                              (idex_bne_q  && (ex_src1 != ex_src2)) ||
                              (idex_bltu_q && (ex_src1 < ex_src2)));
  assign ex_target = idex_jalr_q ?
                       ((ex_src1 + idex_imm_q) & 32'hffff_fffe) :
                       (idex_pc_q + idex_imm_q);
  wire ex_controlflow = idex_valid_q && (idex_branch_q || idex_jal_q || idex_jalr_q);
  wire ex_redirect_valid = ex_controlflow &&
                             (idex_branch_q ?
                              ((idex_pred_taken_q != ex_branch_taken) ||
                               (idex_pred_taken_q && ex_branch_taken &&
                                (idex_pred_target_q != ex_target))) : 1'b1);
  wire [31:0] ex_redirect_pc =
        (idex_branch_q && !ex_branch_taken) ? (idex_pc_q + 32'd4) : ex_target;

  reg [31:0] ex_store_data;
  reg [3:0] ex_store_wstrb;
  always @* begin
    ex_store_data  = ex_src2;
    ex_store_wstrb = 4'b0;
    if (idex_mem_write_q) begin
      if (idex_mem_byte_q) begin
        case (ex_alu_result[1:0])
          2'd0: begin
            ex_store_data  = {24'b0, ex_src2[7:0]};
            ex_store_wstrb = 4'b0001;
          end
          2'd1: begin
            ex_store_data  = {16'b0, ex_src2[7:0], 8'b0};
            ex_store_wstrb = 4'b0010;
          end
          2'd2: begin
            ex_store_data  = {8'b0, ex_src2[7:0], 16'b0};
            ex_store_wstrb = 4'b0100;
          end
          default: begin
            ex_store_data  = {ex_src2[7:0], 24'b0};
            ex_store_wstrb = 4'b1000;
          end
        endcase
      end else begin
        ex_store_data  = ex_src2;
        ex_store_wstrb = 4'b1111;
      end
    end
  end

  wire ex_led_event = idex_valid_q && idex_ecall_q && (ex_src1 == 32'd34);
  wire ex_halt_event = idex_valid_q && idex_ecall_q && (ex_src1 != 32'd34);

  // A load in EX followed by a consumer in ID needs one bubble.  ALU and
  // branch dependencies are handled by the forwarding network above.
  wire load_use_hazard = ifid_valid_q && idex_valid_q && idex_mem_to_reg_q &&
                           (idex_rd_q != 5'd0) &&
                           ((d_uses_rs1 && (d_src1_idx == idex_rd_q)) ||
                            (d_uses_rs2 && (d_src2_idx == idex_rd_q)));

  // -------------------------------------------------------------------------
  // Interrupt sampling and priority selection.
  // IRQ3 has the highest priority, then IRQ2, then IRQ1.  A nested request
  // is admitted only when its priority is higher than the current level.
  // -------------------------------------------------------------------------
  wire [2:0] irq_event = irq_sync2_q & ~irq_prev_q;
  reg irq_selected_valid;
  reg [1:0] irq_selected_level;
  always @* begin
    irq_selected_valid = 1'b0;
    irq_selected_level = 2'd0;
    if (irq_pending_q[2] && (irq_current_q < 2'd3)) begin
      irq_selected_valid = 1'b1;
      irq_selected_level = 2'd3;
    end else if (irq_pending_q[1] && (irq_current_q < 2'd2)) begin
      irq_selected_valid = 1'b1;
      irq_selected_level = 2'd2;
    end else if (irq_pending_q[0] && (irq_current_q < 2'd1)) begin
      irq_selected_valid = 1'b1;
      irq_selected_level = 2'd1;
    end
  end

  wire ex_uret_redirect = idex_valid_q && idex_uret_q;
  // uepc_q is the active context's architectural return PC.  The stack
  // stores the interrupted outer contexts; using uepc_q here preserves the
  // course-book sequence that saves/restores uepc with CSRRW.
  wire [31:0] ex_return_pc = uepc_q;
  wire take_irq = irq_selected_valid && ustatus_q[0] &&
                    (irq_depth_q < IRQ_STACK_DEPTH) && !halted_q &&
                    !ex_redirect_valid && !ex_uret_redirect && !ex_halt_event;
  // The EX instruction is allowed to complete when an interrupt is taken.
  // Resume at the next architectural PC; if EX is a correctly predicted
  // taken branch, that PC is its target.  If EX is empty, IF/ID is the
  // oldest instruction that has not executed yet.
  wire [31:0] irq_save_pc = idex_valid_q ?
        ((idex_branch_q && ex_branch_taken) ? ex_target : (idex_pc_q + 32'd4)) :
        (ifid_valid_q ? ifid_pc_q : pc_q);
  reg [31:0] irq_vector;
  always @* begin
    case (irq_selected_level)
      2'd1: irq_vector = IRQ1_VECTOR;
      2'd2: irq_vector = IRQ2_VECTOR;
      2'd3: irq_vector = IRQ3_VECTOR;
      default: irq_vector = IRQ1_VECTOR;
    endcase
  end

  reg [ 2:0] irq_pending_d;
  reg [31:0] ustatus_d;
  reg [31:0] uepc_d;
  always @* begin
    irq_pending_d = irq_pending_q | irq_event;
    if (take_irq) begin
      case (irq_selected_level)
        2'd1: irq_pending_d[0] = 1'b0;
        2'd2: irq_pending_d[1] = 1'b0;
        2'd3: irq_pending_d[2] = 1'b0;
        default: irq_pending_d = irq_pending_d;
      endcase
    end

    ustatus_d = ustatus_q;
    uepc_d = uepc_q;
    if (idex_valid_q && idex_csr_set_q) begin
      if (idex_csr_addr_q == 12'h004) ustatus_d = ustatus_q | idex_imm_q;
      else if (idex_csr_addr_q == 12'h041) uepc_d = uepc_q | idex_imm_q;
    end else if (idex_valid_q && idex_csr_clear_q) begin
      if (idex_csr_addr_q == 12'h004) ustatus_d = ustatus_q & ~idex_imm_q;
      else if (idex_csr_addr_q == 12'h041) uepc_d = uepc_q & ~idex_imm_q;
    end else if (idex_valid_q && idex_csr_write_q) begin
      if (idex_csr_addr_q == 12'h004) ustatus_d = ex_src1;
      else if (idex_csr_addr_q == 12'h041) uepc_d = ex_src1;
    end

    if (take_irq) ustatus_d[0] = 1'b0;
    else if (ex_uret_redirect && (irq_depth_q != 0)) ustatus_d = status_stack[irq_depth_q-1'b1];

    if (take_irq) uepc_d = irq_save_pc;
    else if (ex_uret_redirect && (irq_depth_q > 1)) uepc_d = epc_stack[irq_depth_q-2];
    else if (ex_uret_redirect && (irq_depth_q == 1)) uepc_d = 32'b0;
  end

  // -------------------------------------------------------------------------
  // External/debug outputs.
  // -------------------------------------------------------------------------
  assign instr_addr_o = pc_q;
  assign data_addr_o  = exmem_alu_result_q;
  assign data_wdata_o = exmem_write_data_q;
  assign data_wstrb_o = (exmem_valid_q && exmem_mem_write_q) ? exmem_wstrb_q : 4'b0;
  assign data_we_o    = |data_wstrb_o;

  assign led_data_o = led_data_q;
  assign led_valid_o = led_valid_q;
  assign if_pc_o = pc_q;
  assign id_pc_o = ifid_valid_q ? ifid_pc_q : 32'b0;
  assign ex_pc_o = idex_valid_q ? idex_pc_q : 32'b0;
  assign mem_pc_o = exmem_valid_q ? exmem_pc_q : 32'b0;
  assign wb_pc_o = memwb_valid_q ? memwb_pc_q : 32'b0;
  assign if_ir_o = instr_i;
  assign id_ir_o = ifid_valid_q ? ifid_ir_q : 32'b0;
  assign ex_ir_o = idex_valid_q ? idex_ir_q : 32'b0;
  assign mem_ir_o = exmem_valid_q ? exmem_ir_q : 32'b0;
  assign wb_ir_o = memwb_valid_q ? memwb_ir_q : 32'b0;
  assign rdin_o = wb_value;
  assign mdin_o = exmem_write_data_q;
  assign reg_write_o = memwb_valid_q && memwb_reg_write_q;
  assign mem_write_o = exmem_valid_q && exmem_mem_write_q;
  assign halted_o = halted_q;
  assign irq_pending_o = irq_pending_q;
  assign irq_current_level_o = irq_current_q;
  assign uepc_o = uepc_q;
  assign ustatus_o = ustatus_q;
  assign bpb_predict_hit_o = bpb_predict_hit;
  assign bpb_predict_taken_o = bpb_predict_taken;
  assign bpb_mispredict_o = ex_redirect_valid && idex_branch_q;
  assign cycle_count_o = cycle_count_q;
  assign stall_count_o = stall_count_q;
  assign bubble_count_o = bubble_count_q;
  assign conditional_taken_count_o = conditional_taken_count_q;
  assign unconditional_branch_count_o = unconditional_branch_count_q;
  assign prediction_success_count_o = prediction_success_count_q;
  assign prediction_failure_count_o = prediction_failure_count_q;

  wire flush_younger = take_irq || ex_uret_redirect || ex_halt_event || ex_redirect_valid;
  wire pipeline_stall = load_use_hazard && !flush_younger && !halted_q;

  // -------------------------------------------------------------------------
  // State update.  Ordering follows the five-stage pipeline: WB commit,
  // MEM/WB capture, EX/MEM capture, then ID/EX and IF/ID/PC control.
  // -------------------------------------------------------------------------
  integer r;
  integer s;
  always @(posedge clk or posedge reset) begin
    if (reset) begin
      pc_q <= RESET_PC;
      ifid_valid_q <= 1'b0;
      ifid_pc_q <= 32'b0;
      ifid_ir_q <= 32'b0;
      ifid_pred_taken_q <= 1'b0;
      ifid_pred_target_q <= 32'b0;

      idex_valid_q <= 1'b0;
      idex_pc_q <= 32'b0;
      idex_ir_q <= 32'b0;
      idex_rs1_value_q <= 32'b0;
      idex_rs2_value_q <= 32'b0;
      idex_rs1_idx_q <= 5'b0;
      idex_rs2_idx_q <= 5'b0;
      idex_rd_q <= 5'b0;
      idex_imm_q <= 32'b0;
      idex_aluop_q <= ALU_ADD;
      idex_alu_src_q <= 1'b0;
      idex_reg_write_q <= 1'b0;
      idex_mem_to_reg_q <= 1'b0;
      idex_mem_write_q <= 1'b0;
      idex_mem_byte_q <= 1'b0;
      idex_wb_sel_q <= 3'b0;
      idex_csr_addr_q <= 12'b0;
      idex_branch_q <= 1'b0;
      idex_beq_q <= 1'b0;
      idex_bne_q <= 1'b0;
      idex_bltu_q <= 1'b0;
      idex_jal_q <= 1'b0;
      idex_jalr_q <= 1'b0;
      idex_ecall_q <= 1'b0;
      idex_uret_q <= 1'b0;
      idex_csr_set_q <= 1'b0;
      idex_csr_clear_q <= 1'b0;
      idex_csr_write_q <= 1'b0;
      idex_pred_taken_q <= 1'b0;
      idex_pred_target_q <= 32'b0;

      exmem_valid_q <= 1'b0;
      exmem_pc_q <= 32'b0;
      exmem_ir_q <= 32'b0;
      exmem_alu_result_q <= 32'b0;
      exmem_alu_result2_q <= 32'b0;
      exmem_csr_old_q <= 32'b0;
      exmem_write_data_q <= 32'b0;
      exmem_rd_q <= 5'b0;
      exmem_reg_write_q <= 1'b0;
      exmem_mem_to_reg_q <= 1'b0;
      exmem_mem_write_q <= 1'b0;
      exmem_wstrb_q <= 4'b0;
      exmem_wb_sel_q <= 3'b0;

      memwb_valid_q <= 1'b0;
      memwb_pc_q <= 32'b0;
      memwb_ir_q <= 32'b0;
      memwb_alu_result_q <= 32'b0;
      memwb_alu_result2_q <= 32'b0;
      memwb_csr_old_q <= 32'b0;
      memwb_mem_data_q <= 32'b0;
      memwb_rd_q <= 5'b0;
      memwb_reg_write_q <= 1'b0;
      memwb_mem_to_reg_q <= 1'b0;
      memwb_wb_sel_q <= 3'b0;

      led_data_q <= 32'b0;
      led_valid_q <= 1'b0;
      halted_q <= 1'b0;
      ustatus_q <= USTATUS_INIT;
      uepc_q <= 32'b0;
      irq_current_q <= 2'b0;
      irq_pending_q <= 3'b0;
      irq_sync1_q <= 3'b0;
      irq_sync2_q <= 3'b0;
      irq_prev_q <= 3'b0;
      irq_depth_q <= 3'b0;
      cycle_count_q <= 16'b0;
      stall_count_q <= 16'b0;
      bubble_count_q <= 16'b0;
      conditional_taken_count_q <= 16'b0;
      unconditional_branch_count_q <= 16'b0;
      prediction_success_count_q <= 16'b0;
      prediction_failure_count_q <= 16'b0;
      for (r = 0; r < 32; r = r + 1) regfile[r] <= 32'b0;
      for (s = 0; s < IRQ_STACK_DEPTH; s = s + 1) begin
        epc_stack[s] <= 32'b0;
        status_stack[s] <= 32'b0;
        priority_stack[s] <= 2'b0;
      end
    end else begin
      if (!halted_q) cycle_count_q <= cycle_count_q + 16'd1;
      led_valid_q <= 1'b0;

      // WB
      if (memwb_valid_q && memwb_reg_write_q && (memwb_rd_q != 5'd0))
        regfile[memwb_rd_q] <= wb_value;
      regfile[0] <= 32'b0;

      // Interrupt synchronizers and pending latches.
      irq_sync1_q <= irq_i;
      irq_sync2_q <= irq_sync1_q;
      irq_prev_q <= irq_sync2_q;
      irq_pending_q <= irq_pending_d;
      ustatus_q <= ustatus_d;
      uepc_q <= uepc_d;

      if (ex_led_event) begin
        led_data_q  <= ex_src2;
        led_valid_q <= 1'b1;
      end
      if (go_i) halted_q <= 1'b0;
      if (ex_halt_event) halted_q <= 1'b1;

      if (take_irq) begin
        if (irq_depth_q < IRQ_STACK_DEPTH) begin
          epc_stack[irq_depth_q] <= irq_save_pc;
          status_stack[irq_depth_q] <= ustatus_q;
          priority_stack[irq_depth_q] <= irq_current_q;
          irq_depth_q <= irq_depth_q + 3'd1;
        end
        irq_current_q <= irq_selected_level;
      end else if (ex_uret_redirect) begin
        if (irq_depth_q != 0) begin
          irq_depth_q   <= irq_depth_q - 3'd1;
          irq_current_q <= priority_stack[irq_depth_q-1'b1];
        end
      end

      // MEM/WB
      memwb_valid_q <= exmem_valid_q;
      memwb_pc_q <= exmem_pc_q;
      memwb_ir_q <= exmem_ir_q;
      memwb_alu_result_q <= exmem_alu_result_q;
      memwb_alu_result2_q <= exmem_alu_result2_q;
      memwb_csr_old_q <= exmem_csr_old_q;
      memwb_mem_data_q <= data_rdata_i;
      memwb_rd_q <= exmem_rd_q;
      memwb_reg_write_q <= exmem_reg_write_q;
      memwb_mem_to_reg_q <= exmem_mem_to_reg_q;
      memwb_wb_sel_q <= exmem_wb_sel_q;

      // EX/MEM
      exmem_valid_q <= idex_valid_q;
      exmem_pc_q <= idex_pc_q;
      exmem_ir_q <= idex_ir_q;
      exmem_alu_result_q <= ex_alu_result;
      exmem_alu_result2_q <= ex_alu_result2;
      exmem_csr_old_q <= ex_csr_old_value;
      exmem_write_data_q <= ex_store_data;
      exmem_rd_q <= idex_rd_q;
      exmem_reg_write_q <= idex_reg_write_q;
      exmem_mem_to_reg_q <= idex_mem_to_reg_q;
      exmem_mem_write_q <= idex_mem_write_q;
      exmem_wstrb_q <= ex_store_wstrb;
      exmem_wb_sel_q <= idex_wb_sel_q;

      // Control priority: interrupt, URET, ecall halt, branch redirect,
      // then load-use stall, then ordinary pipeline advance.
      if (flush_younger || pipeline_stall || halted_q) begin
        idex_valid_q <= 1'b0;
        idex_pred_taken_q <= 1'b0;
        idex_pred_target_q <= 32'b0;
      end else begin
        idex_valid_q <= ifid_valid_q;
        idex_pc_q <= ifid_pc_q;
        idex_ir_q <= ifid_ir_q;
        idex_rs1_value_q <= d_rs1_value;
        idex_rs2_value_q <= d_rs2_value;
        idex_rs1_idx_q <= d_src1_idx;
        idex_rs2_idx_q <= d_src2_idx;
        idex_rd_q <= d_rd;
        idex_imm_q <= d_imm;
        idex_aluop_q <= d_aluop;
        idex_alu_src_q <= d_alu_src;
        idex_reg_write_q <= d_reg_write;
        idex_mem_to_reg_q <= d_mem_to_reg;
        idex_mem_write_q <= d_mem_write;
        idex_mem_byte_q <= d_mem_byte;
        idex_wb_sel_q <= d_wb_sel;
        idex_csr_addr_q <= d_csr_addr;
        idex_branch_q <= d_branch;
        idex_beq_q <= d_beq;
        idex_bne_q <= d_bne;
        idex_bltu_q <= d_bltu;
        idex_jal_q <= d_jal;
        idex_jalr_q <= d_jalr;
        idex_ecall_q <= d_ecall;
        idex_uret_q <= d_uret;
        idex_csr_set_q <= d_csr_set;
        idex_csr_clear_q <= d_csr_clear;
        idex_csr_write_q <= d_csr_write;
        idex_pred_taken_q <= ifid_pred_taken_q;
        idex_pred_target_q <= ifid_pred_target_q;
      end

      if (take_irq) begin
        pc_q <= irq_vector;
        ifid_valid_q <= 1'b0;
        ifid_pred_taken_q <= 1'b0;
        ifid_pred_target_q <= 32'b0;
      end else if (ex_uret_redirect) begin
        pc_q <= ex_return_pc;
        ifid_valid_q <= 1'b0;
        ifid_pred_taken_q <= 1'b0;
        ifid_pred_target_q <= 32'b0;
      end else if (ex_halt_event) begin
        pc_q <= idex_pc_q + 32'd4;
        ifid_valid_q <= 1'b0;
        ifid_pred_taken_q <= 1'b0;
        ifid_pred_target_q <= 32'b0;
      end else if (ex_redirect_valid) begin
        pc_q <= ex_redirect_pc;
        ifid_valid_q <= 1'b0;
        ifid_pred_taken_q <= 1'b0;
        ifid_pred_target_q <= 32'b0;
      end else if (pipeline_stall) begin
        pc_q <= pc_q;
        ifid_valid_q <= ifid_valid_q;
        ifid_pc_q <= ifid_pc_q;
        ifid_ir_q <= ifid_ir_q;
        ifid_pred_taken_q <= ifid_pred_taken_q;
        ifid_pred_target_q <= ifid_pred_target_q;
      end else if (halted_q) begin
        pc_q <= pc_q;
        ifid_valid_q <= 1'b0;
      end else begin
        pc_q <= fetch_next_pc;
        ifid_valid_q <= 1'b1;
        ifid_pc_q <= pc_q;
        ifid_ir_q <= instr_i;
        ifid_pred_taken_q <= f_is_branch && bpb_predict_hit && bpb_predict_taken;
        ifid_pred_target_q <= bpb_predict_target;
      end

      if (pipeline_stall) begin
        stall_count_q  <= stall_count_q + 16'd1;
        bubble_count_q <= bubble_count_q + 16'd1;
      end else if (flush_younger) bubble_count_q <= bubble_count_q + 16'd2;
      if (idex_valid_q && idex_branch_q && ex_branch_taken)
        conditional_taken_count_q <= conditional_taken_count_q + 16'd1;
      if (idex_valid_q && (idex_jal_q || idex_jalr_q))
        unconditional_branch_count_q <= unconditional_branch_count_q + 16'd1;
      if (idex_valid_q && idex_branch_q) begin
        if (ex_redirect_valid) prediction_failure_count_q <= prediction_failure_count_q + 16'd1;
        else prediction_success_count_q <= prediction_success_count_q + 16'd1;
      end
    end
  end
endmodule

`default_nettype wire
