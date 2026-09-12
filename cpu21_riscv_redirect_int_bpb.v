`timescale 1ns / 1ps
`default_nettype none

// -----------------------------------------------------------------------------
// cpu21-riscv-4.circ -> 可综合 Verilog 实现
//
// 本文件保留 Logisim 原设计所使用的指令编码。处理器为五级流水线
// IF/ID/EX/MEM/WB，主要特性：
//   * EX 级前递（forwarding）与 load-use 冒险互锁；
//   * EX 级控制流裁决与流水线重定向；
//   * 八表项全相联分支目标缓冲（BPB）；
//   * 三路采样的中断源，带优先级与可嵌套的 URET 返回；
//   * 沿用原 ecall 约定：a7==34 时写出 LED 值，否则流水线等待 go_i。
//
// 存储器接口约定：
//   instr_addr_o 与 data_addr_o 均为字节地址。data_wstrb_o 是字节写掩码，
//   因此外部字宽 RAM 可用 data_addr_o[11:2] 作为字索引，再依据
//   data_wstrb_o 完成字节合并。
// -----------------------------------------------------------------------------

// ALU：纯组合运算单元。result2 作为第二结果输出，用于 MUL 的高 32 位
// 以及 DIVU 的余数；除法则以 b==0 作为除零保护。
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


// 八表项全相联分支目标缓冲（BPB/BTB）。
// tag = PC[11:2]，与 Logisim 版 BPB 中的十位 tag 拆分保持一致。
// count 为两位饱和计数器：00/01 表示不跳转，10/11 表示跳转。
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

  // 预测命中查找：按 tag 全相联匹配，命中则给出目标地址与方向预测。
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

  // 更新时先找匹配表项；若无匹配则优先使用无效表项，否则淘汰最旧表项。
  // 下方的 age 自增实现了类似 LRU 的替换策略。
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

  // 表项状态更新（含替换与两位饱和计数器更新）。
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
        // 新表项采用较弱的初始状态，避免立刻产生错误预测。
        count[selected_index] <= update_taken ? 2'b10 : 2'b01;
      end else if (update_taken) begin
        // 实际跳转：计数器加一（饱和到 11）。
        if (count[selected_index] != 2'b11) count[selected_index] <= count[selected_index] + 2'b01;
      end else begin
        // 实际不跳转：计数器减一（饱和到 00）。
        if (count[selected_index] != 2'b00) count[selected_index] <= count[selected_index] - 2'b01;
      end

      for (k = 0; k < 8; k = k + 1) begin
        if (valid[k] && (k != selected_index) && (age[k] != 3'b111)) age[k] <= age[k] + 3'b001;
      end
    end
  end
endmodule


// 顶层模块：五级流水线 RISC-V 处理器，内置分支预测与多级中断支持。
module cpu21_riscv_redirect_int_bpb #(
    parameter RESET_PC    = 32'h0000_0000,
    parameter IRQ1_VECTOR = 32'h0000_30ac,
    parameter IRQ2_VECTOR = 32'h0000_31e4,
    parameter IRQ3_VECTOR = 32'h0000_3310,
    parameter IRQ_STACK_DEPTH = 4,
    // ustatus 复位值。bit0 为 MIE。课程的中断测试程序只会在中断处理
    // 程序中设置 MIE，若复位后不立即置位 MIE，主程序将永远无法响应
    // 第一次中断，因此这里默认打开 MIE。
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
  // CPU21 自定义操作码（取自所提供的真值表）。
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

  // 当前取指 PC。
  reg  [31:0] pc_q;

  // IF/ID 流水寄存器（含本条指令所携带的分支预测信息）。
  reg         ifid_valid_q;
  reg  [31:0] ifid_pc_q;
  reg  [31:0] ifid_ir_q;
  reg         ifid_pred_taken_q;
  reg  [31:0] ifid_pred_target_q;

  // ID/EX 流水寄存器：保存译码结果与操作数。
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

  // EX/MEM 流水寄存器：保存 ALU/存储结果与写回控制。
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

  // MEM/WB 流水寄存器：保存访存数据与最终写回信息。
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

  // 寄存器堆、LED 输出、停机标志。
  reg  [31:0] regfile                       [               0:31];
  reg  [31:0] led_data_q;
  reg         led_valid_q;
  reg         halted_q;

  // 中断相关状态。ustatus[0] 即电路中的 MIE 位。用一个小的硬件栈
  // 保存 EPC/状态/优先级，使嵌套中断能够正确返回。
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

  // 性能计数器，用于统计周期数、停顿、气泡与分支预测效果。
  reg  [15:0] cycle_count_q;
  reg  [15:0] stall_count_q;
  reg  [15:0] bubble_count_q;
  reg  [15:0] conditional_taken_count_q;
  reg  [15:0] unconditional_branch_count_q;
  reg  [15:0] prediction_success_count_q;
  reg  [15:0] prediction_failure_count_q;

  // -------------------------------------------------------------------------
  // ID 级译码。
  // -------------------------------------------------------------------------
  // Logisim 控制器接收的是标准 RISC-V 操作码字段 IR[6:2]（真值表中
  // 以十六进制形式存储该五位字段）。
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

  // 默认控制信号：全部为"无操作/不写回"，再由下面的 case 覆盖。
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
      // R 型运算：由 funct3/funct7 决定具体操作。
      OP_R: begin
        d_uses_rs1  = 1'b1;
        d_uses_rs2  = 1'b1;
        d_reg_write = 1'b1;
        // 电路中额外的 REMU 控制对应标准 R 型的 funct7=1/funct3=111
        // 形式；此时 ALU 的 result2 即为余数。
        if ((d_funct7 == 7'b0000001) && (d_funct3 == 3'b111)) begin
          d_aluop  = ALU_DIVU;
          d_wb_sel = 3'd3;
        end else if ((d_funct7 == 7'b0000001) && (d_funct3 == 3'b000)) begin
          d_aluop = ALU_MUL;
        end else begin
          // 标准 R 型 funct3 译码；add/sub 与 sra/srl 由 funct7[5] 区分。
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

      // I 型运算（addi/slli/slti/xori/srai/srli/ori/andi）。
      OP_I: begin
        d_uses_rs1  = 1'b1;
        d_alu_src   = 1'b1;
        d_reg_write = 1'b1;
        case (d_funct3)
          3'b000: d_aluop = ALU_ADD;  // addi：立即数加
          3'b001: d_aluop = ALU_SLL;  // slli：立即数逻辑左移
          3'b010: d_aluop = ALU_SLT;  // slti：有符号小于置 1
          3'b100: d_aluop = ALU_XOR;  // xori：立即数异或
          3'b101:
          d_aluop = (d_funct7[5] ? ALU_SRA : ALU_SRL);  // srai/srli：立即数算术/逻辑右移
          3'b110: d_aluop = ALU_OR;  // ori：立即数或
          3'b111: d_aluop = ALU_AND;  // andi：立即数与
          default: d_reg_write = 1'b0;
        endcase
      end

      // 加载指令，当前仅支持 lw（funct3=010）。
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

      // 存储指令：sw（funct3=010）与 sb（funct3=000）。
      OP_STORE: begin
        if ((d_funct3 == 3'b010) || (d_funct3 == 3'b000)) begin
          d_uses_rs1  = 1'b1;
          d_uses_rs2  = 1'b1;
          d_alu_src   = 1'b1;
          d_aluop     = ALU_ADD;
          d_mem_write = 1'b1;
          d_mem_byte  = (d_funct3 == 3'b000);  // sb：字节存储
          d_imm       = {{20{ifid_ir_q[31]}}, ifid_ir_q[31:25], ifid_ir_q[11:7]};
        end
      end

      // 条件分支：beq（000）/bne（001）/bltu（110）。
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

      // 无条件跳转并链接：jal（写回 PC+4）。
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

      // 寄存器间接跳转并链接：jalr。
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

      // 系统指令：ecall / uret / CSR 读写。
      OP_SYS: begin
        // 电路用 IR[21] 区分 URET 与 ecall。
        if (d_funct3 == 3'b000) begin
          if (ifid_ir_q[21]) begin
            d_uret = 1'b1;
          end else begin
            d_ecall    = 1'b1;
            // 按文档说明，ecall 读取 a7(rs17) 与 a0(rs10)。
            d_uses_rs1 = 1'b1;
            d_uses_rs2 = 1'b1;
            d_src1_idx = 5'd17;
            d_src2_idx = 5'd10;
          end
        end else if (d_funct3 == 3'b001) begin
          d_csr_write = 1'b1;  // CSRRW：写 CSR，并把旧值写回 rd
          d_uses_rs1  = 1'b1;
          d_alu_src   = 1'b1;
          d_imm       = {27'b0, ifid_ir_q[19:15]};
          d_reg_write = (d_rd != 5'd0);
          d_wb_sel    = 3'd4;
        end else if (d_funct3 == 3'b110) begin
          d_csr_set   = 1'b1;  // CSRRSI：置位 CSR 中的指定位
          d_imm       = {27'b0, ifid_ir_q[19:15]};
          d_reg_write = (d_rd != 5'd0);
          d_wb_sel    = 3'd4;
        end else if (d_funct3 == 3'b111) begin
          d_csr_clear = 1'b1;  // CSRRCI：清除 CSR 中的指定位
          d_imm       = {27'b0, ifid_ir_q[19:15]};
          d_reg_write = (d_rd != 5'd0);
          d_wb_sel    = 3'd4;
        end
      end

      default: begin
      end
    endcase
  end

  // 写回值选择：wb_sel 0=ALU 结果，1=访存数据，2=PC+4，3=MUL 高位/余数，
  // 4=CSR 旧值。
  wire [31:0] wb_value;
  assign wb_value = (memwb_wb_sel_q == 3'd1) ? memwb_mem_data_q :
                      (memwb_wb_sel_q == 3'd2) ? (memwb_pc_q + 32'd4) :
                      (memwb_wb_sel_q == 3'd3) ? memwb_alu_result2_q :
                      (memwb_wb_sel_q == 3'd4) ? memwb_csr_old_q :
                                                  memwb_alu_result_q;
  // ID 级读寄存器：x0 恒为 0，并对同周期 WB 的结果做写优先旁路。
  wire [31:0] d_rs1_value = (d_src1_idx == 5'd0) ? 32'b0 :
                               ((memwb_valid_q && memwb_reg_write_q &&
                                 (memwb_rd_q == d_src1_idx)) ? wb_value :
                                                                 regfile[d_src1_idx]);
  wire [31:0] d_rs2_value = (d_src2_idx == 5'd0) ? 32'b0 :
                               ((memwb_valid_q && memwb_reg_write_q &&
                                 (memwb_rd_q == d_src2_idx)) ? wb_value :
                                                                 regfile[d_src2_idx]);

  // -------------------------------------------------------------------------
  // IF 级分支预测。JAL/JALR 在 EX 级裁决，条件分支则可以直接依据 BPB
  // 给出的目标地址重定向取指 PC。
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
  // BPB 更新端口：在 EX 级用条件分支的实际结果训练预测器。
  wire bpb_update_enable = idex_valid_q && idex_branch_q;
  wire bpb_update_taken = ex_branch_taken;
  wire [31:0] bpb_update_target = ex_target;

  // 分支目标缓冲实例。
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

  // 下一取指 PC：预测跳转命中时使用 BPB 目标地址，否则顺序加 4。
  wire [31:0] fetch_next_pc =
        (f_is_branch && bpb_predict_hit && bpb_predict_taken) ?
            bpb_predict_target : (pc_q + 32'd4);

  // -------------------------------------------------------------------------
  // EX 级：前递网络、ALU 运算与控制流裁决。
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

  // 前递优先级：EX/MEM 的结果最新，其次为 MEM/WB 写回值，最后才是
  // 译码时读到的寄存器值。
  always @* begin
    ex_src1 = idex_rs1_value_q;
    ex_src2 = idex_rs2_value_q;
    if (ex_mem_forward_valid && (exmem_rd_q == idex_rs1_idx_q)) ex_src1 = exmem_forward_value;
    else if (wb_forward_valid && (memwb_rd_q == idex_rs1_idx_q)) ex_src1 = wb_value;

    if (ex_mem_forward_valid && (exmem_rd_q == idex_rs2_idx_q)) ex_src2 = exmem_forward_value;
    else if (wb_forward_valid && (memwb_rd_q == idex_rs2_idx_q)) ex_src2 = wb_value;
  end

  // ALU 的 B 端：立即数或 rs2。
  wire [31:0] ex_alu_b = idex_alu_src_q ? idex_imm_q : ex_src2;
  wire [31:0] ex_alu_result;
  wire [31:0] ex_alu_result2;
  // 读取 CSR 旧值（ustatus=0x004、uepc=0x041），供 CSR 指令回写 rd。
  wire [31:0] ex_csr_old_value =
        (idex_csr_addr_q == 12'h004) ? ustatus_q :
        (idex_csr_addr_q == 12'h041) ? uepc_q : 32'b0;
  // ALU 实例（纯组合逻辑）。
  cpu21_riscv_alu u_ex_alu (
      .op     (idex_aluop_q),
      .a      (ex_src1),
      .b      (ex_alu_b),
      .result (ex_alu_result),
      .result2(ex_alu_result2)
  );

  // 条件分支裁决：beq 相等、bne 不等、bltu 无符号小于。
  assign ex_branch_taken = idex_branch_q &&
                             ((idex_beq_q  && (ex_src1 == ex_src2)) ||
                              (idex_bne_q  && (ex_src1 != ex_src2)) ||
                              (idex_bltu_q && (ex_src1 < ex_src2)));
  // 跳转目标：jalr 为 (rs1+imm) 且最低位清零；jal 为 PC+imm。
  assign ex_target = idex_jalr_q ?
                       ((ex_src1 + idex_imm_q) & 32'hffff_fffe) :
                       (idex_pc_q + idex_imm_q);
  // EX 级存在需要裁决的控制流指令。
  wire ex_controlflow = idex_valid_q && (idex_branch_q || idex_jal_q || idex_jalr_q);
  // 需要重定向的条件：条件分支的预测方向/目标与实际不符；JAL/JALR 则
  // 一定在 EX 级才解析出目标，因此总是需要重定向。
  wire ex_redirect_valid = ex_controlflow &&
                             (idex_branch_q ?
                              ((idex_pred_taken_q != ex_branch_taken) ||
                               (idex_pred_taken_q && ex_branch_taken &&
                                (idex_pred_target_q != ex_target))) : 1'b1);
  wire [31:0] ex_redirect_pc =
        (idex_branch_q && !ex_branch_taken) ? (idex_pc_q + 32'd4) : ex_target;

  // 存储数据对齐：依据字节地址低两位生成写数据与字节写掩码。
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

  // ecall 约定：a7==34 时输出 LED；否则令处理器停机，等待 go_i 重新启动。
  wire ex_led_event = idex_valid_q && idex_ecall_q && (ex_src1 == 32'd34);
  wire ex_halt_event = idex_valid_q && idex_ecall_q && (ex_src1 != 32'd34);

  // EX 级为 load、而 ID 级指令立即使用其结果时，需要插入一个气泡。
  // ALU 与分支的数据相关由上面的前递网络解决。
  wire load_use_hazard = ifid_valid_q && idex_valid_q && idex_mem_to_reg_q &&
                           (idex_rd_q != 5'd0) &&
                           ((d_uses_rs1 && (d_src1_idx == idex_rd_q)) ||
                            (d_uses_rs2 && (d_src2_idx == idex_rd_q)));

  // -------------------------------------------------------------------------
  // 中断采样与优先级选择。
  // IRQ3 优先级最高，其次 IRQ2，最后 IRQ1。嵌套请求只有在优先级高于
  // 当前级别时才会被接纳。
  // -------------------------------------------------------------------------
  // 上升沿检测：只在 irq_i 由 0 变 1 的那一拍产生中断事件。
  wire [2:0] irq_event = irq_sync2_q & ~irq_prev_q;
  reg irq_selected_valid;
  reg [1:0] irq_selected_level;
  // 优先级仲裁：在当前级别允许的条件下选出优先级最高的中断源。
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
  // uepc_q 是当前运行上下文的架构返回 PC，栈中缓存的是被中断的外层
  // 上下文。这里使用 uepc_q，与课程讲义中用 CSRRW 保存/恢复 uepc 的
  // 流程保持一致。
  wire [31:0] ex_return_pc = uepc_q;
  // 响应中断的条件：有已选中中断、MIE 使能、栈未溢出、未停机，且没有
  // 正在处理的重定向/URET/停机事件。
  wire take_irq = irq_selected_valid && ustatus_q[0] &&
                    (irq_depth_q < IRQ_STACK_DEPTH) && !halted_q &&
                    !ex_redirect_valid && !ex_uret_redirect && !ex_halt_event;
  // 响应中断时允许 EX 级指令正常完成。恢复地址取"下一个架构 PC"：若
  // EX 是一条预测正确且已跳转的分支，则该 PC 就是它的目标地址；若 EX
  // 为空，则 IF/ID 中保存的就是尚未执行的最老指令。
  wire [31:0] irq_save_pc = idex_valid_q ?
        ((idex_branch_q && ex_branch_taken) ? ex_target : (idex_pc_q + 32'd4)) :
        (ifid_valid_q ? ifid_pc_q : pc_q);
  // 依据被选中的优先级选择对应的中断入口地址。
  reg [31:0] irq_vector;
  always @* begin
    case (irq_selected_level)
      2'd1: irq_vector = IRQ1_VECTOR;
      2'd2: irq_vector = IRQ2_VECTOR;
      2'd3: irq_vector = IRQ3_VECTOR;
      default: irq_vector = IRQ1_VECTOR;
    endcase
  end

  // 组合逻辑计算下一拍的挂起位与 CSR（ustatus/uepc）取值。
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
  // 对外输出与调试信号。
  // -------------------------------------------------------------------------
  // 存储器接口：指令地址来自取指 PC；数据地址/写数据/写掩码来自 MEM 级。
  assign instr_addr_o = pc_q;
  assign data_addr_o  = exmem_alu_result_q;
  assign data_wdata_o = exmem_write_data_q;
  assign data_wstrb_o = (exmem_valid_q && exmem_mem_write_q) ? exmem_wstrb_q : 4'b0;
  assign data_we_o    = |data_wstrb_o;

  // LED 输出与流水线各级 PC/指令回显（用于调试与波形观察）。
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

  // 需要冲刷年轻指令/气泡的情况：中断、URET、ecall 停机、分支重定向。
  wire flush_younger = take_irq || ex_uret_redirect || ex_halt_event || ex_redirect_valid;
  // load-use 冒险且无需冲刷时，插入一个气泡（停顿一拍）。
  wire pipeline_stall = load_use_hazard && !flush_younger && !halted_q;

  // -------------------------------------------------------------------------
  // 状态更新。顺序遵循五级流水线：先 WB 写回，再捕获 MEM/WB、EX/MEM，
  // 最后处理 ID/EX 与 IF/ID/PC 的控制。
  // -------------------------------------------------------------------------
  integer r;
  integer s;
  // 复位时清空所有流水寄存器、寄存器堆、中断状态与性能计数器。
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

      // WB 级：写回寄存器堆（x0 恒为 0）。
      if (memwb_valid_q && memwb_reg_write_q && (memwb_rd_q != 5'd0))
        regfile[memwb_rd_q] <= wb_value;
      regfile[0] <= 32'b0;

      // 中断输入打两拍同步，并锁存挂起状态与 CSR。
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

      // MEM/WB 流水寄存器捕获。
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

      // EX/MEM 流水寄存器捕获。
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

      // 控制优先级：中断 > URET > ecall 停机 > 分支重定向 >
      // load-use 停顿 > 正常流水推进。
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

      // 性能计数器：停顿/气泡、条件分支实际跳转数、无条件跳转数，
      // 以及分支预测的成功/失败次数。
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
