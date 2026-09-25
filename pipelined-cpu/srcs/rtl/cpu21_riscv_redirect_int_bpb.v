`timescale 1ns / 1ps
`default_nettype none

// -----------------------------------------------------------------------------
// cpu21-risc-v-4.circ -> 可综合 Verilog 实现（顶层）
//
// 处理器为五级流水线 IF/ID/EX/MEM/WB。本文件只保留：
//   * 五级流水寄存器与各级之间的连线；
//   * 各功能子模块的例化；
//   * PC / IF-ID / ID-EX 的控制优先级（中断、URET、停机、重定向、停顿、
//     正常推进）；
//   * 对外输出与调试信号。
//
// 各功能单元已拆分为独立文件，便于单独仿真调试：
//   cpu21_riscv_alu.v            组合 ALU（result2 用于 MUL 高位 / 余数）
//   cpu21_bpb_8.v                八表项全相联分支目标缓冲
//   cpu21_riscv_decoder.v        ID 级组合译码器
//   cpu21_riscv_regfile.v        寄存器堆（写优先旁路）
//   cpu21_riscv_forward_unit.v   EX 级前递网络
//   cpu21_riscv_store_unit.v     EX 级存储数据对齐
//   cpu21_riscv_branch_unit.v    EX 级控制流裁决
//   cpu21_riscv_hazard_unit.v    load-use 冒险与冲刷/停顿判定
//   cpu21_riscv_irq_ctrl.v       中断控制、ustatus/uepc 与嵌套返回栈
//   cpu21_riscv_perf_counters.v  性能计数器
//   cpu21_mmio.v                 MMIO：LED 数据寄存器（可写、可读回）
//
// 主要特性：
//   * EX 级前递（forwarding）与 load-use 冒险互锁；
//   * EX 级控制流裁决与流水线重定向；
//   * 八表项全相联分支目标缓冲（BPB）；
//   * 三路采样的中断源，带优先级与可嵌套的 URET 返回；
//   * LED 显示通过 MMIO 完成：向 LED_ADDR（默认 0x0000_1000）存储即写 LED，
//     也可以从该地址读回 LED 当前值；
//   * ecall 仍用于停机：a7==34 的历史“显示”调用保留为无操作，其余（如 a7=10）
//     令流水线停机并等待 go_i。
//
// 存储器接口约定：
//   instr_addr_o 与 data_addr_o 均为字节地址。data_wstrb_o 是字节写掩码，
//   因此外部字宽 RAM 可用 data_addr_o[11:2] 作为字索引，再依据
//   data_wstrb_o 完成字节合并。
// -----------------------------------------------------------------------------
module cpu21_riscv_redirect_int_bpb #(
        parameter RESET_PC    = 32'h0000_0000,
        parameter IRQ1_VECTOR = 32'h0000_30ac,
        parameter IRQ2_VECTOR = 32'h0000_31e4,
        parameter IRQ3_VECTOR = 32'h0000_3310,
        parameter IRQ_STACK_DEPTH = 4,
        // MMIO：LED 数据寄存器地址（默认 0x0000_1000，位于 4 KB 数据 RAM 之外）。
        parameter [31:0] LED_ADDR = 32'h0000_1000,
        // ustatus 复位值。详见 cpu21_riscv_irq_ctrl 中的说明。
        parameter [31:0] USTATUS_INIT = 32'h0000_0001,
        // 显存字数：600 字 = 2400 字节 = 40x30 格、每格 2 字节（字形 + 颜色）。
        // 必须传给 cpu21_mmio：它的 fb_ok 是 (fb_widx < FB_WORDS)，不传就会
        // 把显存写卡在前 300 字（前 15 行），屏幕下半部分永远刷不出来。
        parameter integer FB_WORDS = 600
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
        // ---- 扫雷扩展外设（由 cpu21_mmio 驱动；板级顶层接 VGA/数码管/鼠标）----
        output wire [31:0] seg_data_o,        // 七段数码管：8 位十六进制数
        output wire        seg_valid_o,
        output wire        fb_we_o,           // 显存写端口（板级顶层的双口 RAM）
        output wire [ 9:0] fb_waddr_o,        // 显存字地址（0..599）
        output wire [31:0] fb_wdata_o,
        output wire [ 3:0] fb_wstrb_o,
        input  wire [31:0] fb_rdata_i,        // 显存读回（组合）
        output wire [31:0] disp_ctrl_o,       // 显示控制器寄存器（给 VGA）
        output wire [31:0] disp_cursor_o,
        output wire [31:0] audio_ctrl_o,
        output wire [ 7:0] audio_bg_note_o,
        output wire        audio_fx_trigger_o,
        output wire [ 7:0] audio_fx_note_o,
        output wire [ 7:0] audio_fx_duration_ms_o,
        input  wire        audio_fx_busy_i,
        input  wire        mouse_ev_valid_i,  // 鼠标事件源（板级顶层：按键去抖 / PS/2）
        input  wire [ 7:0] mouse_dx_i,        // 单位 1/8 格，有符号
        input  wire [ 7:0] mouse_dy_i,
        input  wire [ 4:0] mouse_btn_i,       // {BTNC,BTNU,BTND,BTNL,BTNR}
        input  wire [15:0] sw_i,              // 板载拨码（软件读 INPUT 寄存器）
        input  wire        frame_tick_i,      // VGA 每帧一个脉冲
        output wire        mouse_irq_o,       // 鼠标事件中断（板级顶层接 irq_i[0]）
        output wire        level_irq_o,       // 软件中断：关卡入口（接 irq_i[1]）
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
    // 顶层只用到少量常量，完整译码表见 cpu21_riscv_decoder.v。
    localparam OP_BRANCH = 5'h18;
    localparam ALU_ADD = 4'd5;

    // -------------------------------------------------------------------------
    // 流水线寄存器
    // -------------------------------------------------------------------------
    // 当前取指 PC。
    reg [31:0] pc_q;

    // IF/ID 流水寄存器（含本条指令所携带的分支预测信息）。
    reg ifid_valid_q;
    reg [31:0] ifid_pc_q;
    reg [31:0] ifid_ir_q;
    reg ifid_pred_taken_q;
    reg [31:0] ifid_pred_target_q;

    // ID/EX 流水寄存器：保存译码结果与操作数。
    reg idex_valid_q;
    reg [31:0] idex_pc_q;
    reg [31:0] idex_ir_q;
    reg [31:0] idex_rs1_value_q;
    reg [31:0] idex_rs2_value_q;
    reg [4:0] idex_rs1_idx_q;
    reg [4:0] idex_rs2_idx_q;
    reg [4:0] idex_rd_q;
    reg [31:0] idex_imm_q;
    reg [3:0] idex_aluop_q;
    reg idex_alu_src_q;
    reg idex_reg_write_q;
    reg idex_mem_to_reg_q;
    reg idex_mem_write_q;
    reg idex_mem_byte_q;
    reg [2:0] idex_wb_sel_q;
    reg [2:0] idex_md_op_q;  // 乘除法操作类型（0=非乘除法）
    reg [11:0] idex_csr_addr_q;
    reg idex_branch_q;
    reg idex_beq_q;
    reg idex_bne_q;
    reg idex_blt_q;
    reg idex_bge_q;
    reg idex_bltu_q;
    reg idex_bgeu_q;
    reg idex_jal_q;
    reg idex_jalr_q;
    reg idex_ecall_q;
    reg idex_uret_q;
    reg idex_csr_set_q;
    reg idex_csr_clear_q;
    reg idex_csr_write_q;
    reg idex_pred_taken_q;
    reg [31:0] idex_pred_target_q;

    // EX/MEM 流水寄存器：保存 ALU/存储结果与写回控制。
    reg exmem_valid_q;
    reg [31:0] exmem_pc_q;
    reg [31:0] exmem_ir_q;
    reg [31:0] exmem_alu_result_q;
    reg [31:0] exmem_alu_result2_q;
    reg [31:0] exmem_csr_old_q;
    reg [31:0] exmem_write_data_q;
    reg [4:0] exmem_rd_q;
    reg exmem_reg_write_q;
    reg exmem_mem_to_reg_q;
    reg exmem_mem_write_q;
    reg [3:0] exmem_wstrb_q;
    reg [2:0] exmem_wb_sel_q;

    // MEM/WB 流水寄存器：保存访存数据与最终写回信息。
    reg memwb_valid_q;
    reg [31:0] memwb_pc_q;
    reg [31:0] memwb_ir_q;
    reg [31:0] memwb_alu_result_q;
    reg [31:0] memwb_alu_result2_q;
    reg [31:0] memwb_csr_old_q;
    reg [31:0] memwb_mem_data_q;
    reg [4:0] memwb_rd_q;
    reg memwb_reg_write_q;
    reg memwb_mem_to_reg_q;
    reg [2:0] memwb_wb_sel_q;

    // 停机标志（LED 寄存器已移入 cpu21_mmio.v）。
    reg halted_q;

    // -------------------------------------------------------------------------
    // IF 级：分支预测。JAL/JALR 在 EX 级裁决，条件分支则可以直接依据 BPB
    // 给出的目标地址重定向取指 PC。
    // -------------------------------------------------------------------------
    wire [4:0] f_opcode = instr_i[6:2];
    wire [2:0] f_funct3 = instr_i[14:12];
    wire f_is_branch = (f_opcode == OP_BRANCH) &&
         ((f_funct3 == 3'b000) || (f_funct3 == 3'b001) ||
          (f_funct3 == 3'b100) || (f_funct3 == 3'b101) ||
          (f_funct3 == 3'b110) || (f_funct3 == 3'b111));
    wire [31:0] bpb_predict_target;
    wire bpb_predict_hit;
    wire bpb_predict_taken;
    wire ex_branch_taken;
    wire [31:0] ex_target;
    wire ex_controlflow;
    wire ex_redirect_valid;
    wire [31:0] ex_redirect_pc;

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
    // ID 级：译码与寄存器堆读取
    // -------------------------------------------------------------------------
    wire [4:0] d_src1_idx;
    wire [4:0] d_src2_idx;
    wire [4:0] d_rd;
    wire [31:0] d_imm;
    wire [3:0] d_aluop;
    wire [2:0] d_wb_sel;
    wire [2:0] d_md_op;
    wire [11:0] d_csr_addr;
    wire d_uses_rs1;
    wire d_uses_rs2;
    wire d_reg_write;
    wire d_mem_to_reg;
    wire d_mem_write;
    wire d_mem_byte;
    wire d_alu_src;
    wire d_branch;
    wire d_beq;
    wire d_bne;
    wire d_blt;
    wire d_bge;
    wire d_bltu;
    wire d_bgeu;
    wire d_jal;
    wire d_jalr;
    wire d_ecall;
    wire d_uret;
    wire d_csr_set;
    wire d_csr_clear;
    wire d_csr_write;

    cpu21_riscv_decoder u_decoder (
                            .ir_i        (ifid_ir_q),
                            .rs1_idx_o   (d_src1_idx),
                            .rs2_idx_o   (d_src2_idx),
                            .rd_o        (d_rd),
                            .imm_o       (d_imm),
                            .alu_op_o    (d_aluop),
                            .wb_sel_o    (d_wb_sel),
                            .md_op_o     (d_md_op),
                            .csr_addr_o  (d_csr_addr),
                            .uses_rs1_o  (d_uses_rs1),
                            .uses_rs2_o  (d_uses_rs2),
                            .reg_write_o (d_reg_write),
                            .mem_to_reg_o(d_mem_to_reg),
                            .mem_write_o (d_mem_write),
                            .mem_byte_o  (d_mem_byte),
                            .alu_src_o   (d_alu_src),
                            .branch_o    (d_branch),
                            .beq_o       (d_beq),
                            .bne_o       (d_bne),
                            .blt_o       (d_blt),
                            .bge_o       (d_bge),
                            .bltu_o      (d_bltu),
                            .bgeu_o      (d_bgeu),
                            .jal_o       (d_jal),
                            .jalr_o      (d_jalr),
                            .ecall_o     (d_ecall),
                            .uret_o      (d_uret),
                            .csr_set_o   (d_csr_set),
                            .csr_clear_o (d_csr_clear),
                            .csr_write_o (d_csr_write)
                        );

    // 写回值选择：wb_sel 0=ALU 结果，1=访存数据，2=PC+4（已存在 alu_result 里），
    // 3=MUL 高位/余数，4=CSR 旧值。
    wire [31:0] wb_value;
    assign wb_value = (memwb_wb_sel_q == 3'd1) ? memwb_mem_data_q :
           (memwb_wb_sel_q == 3'd3) ? memwb_alu_result2_q :
           (memwb_wb_sel_q == 3'd4) ? memwb_csr_old_q :
           memwb_alu_result_q;

    // WB 级写回使能（同时用于寄存器堆的写端口与写优先旁路）。
    wire memwb_reg_write_en = memwb_valid_q && memwb_reg_write_q;

    // ID 级读寄存器：x0 恒为 0，并对同周期 WB 的结果做写优先旁路。
    wire [31:0] d_rs1_value;
    wire [31:0] d_rs2_value;

    cpu21_riscv_regfile u_regfile (
                            .clk       (clk),
                            .reset     (reset),
                            .rs1_idx_i (d_src1_idx),
                            .rs2_idx_i (d_src2_idx),
                            .rs1_data_o(d_rs1_value),
                            .rs2_data_o(d_rs2_value),
                            .we_i      (memwb_reg_write_en),
                            .waddr_i   (memwb_rd_q),
                            .wdata_i   (wb_value)
                        );

    // 中断/CSR 相关连线（中断控制器实例见下方"中断 / CSR"小节）。
    wire take_irq;
    wire [31:0] irq_vector;
    wire [31:0] ex_return_pc;
    wire [2:0] irq_pending;
    wire [1:0] irq_current_level;
    wire [31:0] uepc_value;
    wire [31:0] ustatus_value;

    // -------------------------------------------------------------------------
    // EX 级：前递网络、ALU 运算、存储对齐与控制流裁决
    // -------------------------------------------------------------------------
    // EX/MEM 级要前递的值（按 wb_sel 选取）。JAL/JALR 的链接地址（PC+4）已在
    // EX 级预先算好并存入 exmem_alu_result_q，所以这里 wb_sel=2 直接取该寄存器，
    // 前递路径上不再有 PC+4 加法器（100 MHz 下这是最长路径之一）。
    wire [31:0] exmem_forward_value =
         (exmem_wb_sel_q == 3'd3) ? exmem_alu_result2_q :
         (exmem_wb_sel_q == 3'd4) ? exmem_csr_old_q :
         exmem_alu_result_q;

    // 前递优先级：EX/MEM 的结果最新，其次为 MEM/WB 写回值，最后才是
    // 译码时读到的寄存器值。
    wire [31:0] ex_src1;
    wire [31:0] ex_src2;

    cpu21_riscv_forward_unit u_forward_unit (
                                 .rs1_value_i       (idex_rs1_value_q),
                                 .rs2_value_i       (idex_rs2_value_q),
                                 .rs1_idx_i         (idex_rs1_idx_q),
                                 .rs2_idx_i         (idex_rs2_idx_q),
                                 .exmem_valid_i     (exmem_valid_q),
                                 .exmem_reg_write_i (exmem_reg_write_q),
                                 .exmem_mem_to_reg_i(exmem_mem_to_reg_q),
                                 .exmem_rd_i        (exmem_rd_q),
                                 .exmem_value_i     (exmem_forward_value),
                                 .memwb_valid_i     (memwb_valid_q),
                                 .memwb_reg_write_i (memwb_reg_write_q),
                                 .memwb_rd_i        (memwb_rd_q),
                                 .memwb_value_i     (wb_value),
                                 .src1_o            (ex_src1),
                                 .src2_o            (ex_src2)
                             );

    // ALU 的 B 端：立即数或 rs2。
    wire [31:0] ex_alu_b = idex_alu_src_q ? idex_imm_q : ex_src2;
    wire [31:0] ex_alu_result;
    wire [31:0] ex_alu_result2;
    // 读取 CSR 旧值（ustatus=0x004、uepc=0x041），供 CSR 指令回写 rd。
    wire [31:0] ex_csr_old_value =
         (idex_csr_addr_q == 12'h004) ? ustatus_value :
         (idex_csr_addr_q == 12'h041) ? uepc_value : 32'b0;

    // ALU 实例（只做单拍运算；乘除法见下面的多周期单元）。
    cpu21_riscv_alu u_ex_alu (
                        .op     (idex_aluop_q),
                        .a      (ex_src1),
                        .b      (ex_alu_b),
                        .result (ex_alu_result),
                        .result2(ex_alu_result2)
                    );

    // -------------------------------------------------------------------------
    // 多周期乘除法单元：EX 级停留若干拍等待结果，不再把 32x32 乘法/除法
    // 放在组合路径上（原来这部分的组合延时约 94 ns，100 MHz 下无法收敛）。
    // 指令在 EX 级期间 ex_md_stall 有效：ID/EX 保持不变、EX/MEM 插气泡、
    // 取指/译码冻结；迭代结束（md_done）后照常推进。
    // -------------------------------------------------------------------------
    wire        md_busy;
    wire        md_done;
    wire [31:0] md_result;
    wire [31:0] md_result2;

    wire        ex_is_muldiv = idex_valid_q && (idex_md_op_q != 3'd0);
    wire        ex_md_stall = ex_is_muldiv && !md_done;

    cpu21_riscv_muldiv u_muldiv (
                           .clk      (clk),
                           .reset    (reset),
                           .start_i  (ex_is_muldiv),
                           .op_i     (idex_md_op_q),
                           .a_i      (ex_src1),
                           .b_i      (ex_alu_b),
                           .busy_o   (md_busy),
                           .done_o   (md_done),
                           .result_o (md_result),
                           .result2_o(md_result2)
                       );

    // EX 级最终结果：乘除法取多周期单元的输出；JAL/JALR（wb_sel=2）的链接地址
    // PC+4 在这里算好随流水寄存器传下去，避免“写回值 → 前递 → 停机判定 →
    // 流水寄存器时钟使能”这条组合路径上出现 32 位加法器。
    wire [31:0] ex_result =
         ex_is_muldiv            ? md_result :
         (idex_wb_sel_q == 3'd2) ? (idex_pc_q + 32'd4) :
         ex_alu_result;
    wire [31:0] ex_result2 = ex_is_muldiv ? md_result2 : ex_alu_result2;

    // 控制流裁决：条件分支方向/目标、JAL/JALR 目标、是否需要重定向。
    cpu21_riscv_branch_unit u_branch_unit (
                                .valid_i         (idex_valid_q),
                                .pc_i            (idex_pc_q),
                                .imm_i           (idex_imm_q),
                                .src1_i          (ex_src1),
                                .src2_i          (ex_src2),
                                .branch_i        (idex_branch_q),
                                .beq_i           (idex_beq_q),
                                .bne_i           (idex_bne_q),
                                .blt_i           (idex_blt_q),
                                .bge_i           (idex_bge_q),
                                .bltu_i          (idex_bltu_q),
                                .bgeu_i          (idex_bgeu_q),
                                .jal_i           (idex_jal_q),
                                .jalr_i          (idex_jalr_q),
                                .pred_taken_i    (idex_pred_taken_q),
                                .pred_target_i   (idex_pred_target_q),
                                .branch_taken_o  (ex_branch_taken),
                                .controlflow_o   (ex_controlflow),
                                .target_o        (ex_target),
                                .redirect_valid_o(ex_redirect_valid),
                                .redirect_pc_o   (ex_redirect_pc)
                            );

    // 存储数据对齐：依据字节地址低两位生成写数据与字节写掩码。
    wire [31:0] ex_store_data;
    wire [ 3:0] ex_store_wstrb;

    cpu21_riscv_store_unit u_store_unit (
                               .addr_i       (ex_alu_result),
                               .data_i       (ex_src2),
                               .mem_write_i  (idex_mem_write_q),
                               .mem_byte_i   (idex_mem_byte_q),
                               .store_data_o (ex_store_data),
                               .store_wstrb_o(ex_store_wstrb)
                           );

    // -------------------------------------------------------------------------
    // MMIO：LED 等外设映射到数据地址空间，在 MEM 级做地址译码。
    // -------------------------------------------------------------------------
    wire [31:0] mmio_rdata;
    wire        mmio_rdata_hit;

    cpu21_mmio #(
                   .LED_ADDR(LED_ADDR),
                   .FB_WORDS(FB_WORDS)
               ) u_mmio (
                   .clk        (clk),
                   .reset      (reset),
                   .mem_valid_i(exmem_valid_q),
                   .mem_write_i(exmem_mem_write_q),
                   .mem_read_i (exmem_mem_to_reg_q),
                   .addr_i     (exmem_alu_result_q),
                   .wdata_i    (exmem_write_data_q),
                   .wstrb_i    (exmem_wstrb_q),
                   .rdata_o    (mmio_rdata),
                   .rdata_hit_o(mmio_rdata_hit),
                   // LED（原样）
                   .led_data_o (led_data_o),
                   .led_valid_o(led_valid_o),
                   // 七段数码管
                   .seg_data_o (seg_data_o),
                   .seg_valid_o(seg_valid_o),
                   // 显存（本体在板级顶层）
                   .fb_we_o    (fb_we_o),
                   .fb_waddr_o (fb_waddr_o),
                   .fb_wdata_o (fb_wdata_o),
                   .fb_wstrb_o (fb_wstrb_o),
                   .fb_rdata_i (fb_rdata_i),
                   // 显示控制器
                   .disp_ctrl_o  (disp_ctrl_o),
                   .disp_cursor_o(disp_cursor_o),
                   .audio_ctrl_o(audio_ctrl_o),
                   .audio_bg_note_o(audio_bg_note_o),
                   .audio_fx_trigger_o(audio_fx_trigger_o),
                   .audio_fx_note_o(audio_fx_note_o),
                   .audio_fx_duration_ms_o(audio_fx_duration_ms_o),
                   .audio_fx_busy_i(audio_fx_busy_i),
                   // 鼠标事件源与中断
                   .mouse_ev_valid_i(mouse_ev_valid_i),
                   .mouse_dx_i      (mouse_dx_i),
                   .mouse_dy_i      (mouse_dy_i),
                   .mouse_btn_i     (mouse_btn_i),
                   .sw_i            (sw_i),
                   .frame_tick_i    (frame_tick_i),
                   .mouse_irq_o     (mouse_irq_o),
                   .level_irq_o     (level_irq_o)
               );

    // 访存读数据：命中 MMIO 时用外设数据，否则用外部存储器数据。
    wire [31:0] mem_rdata = mmio_rdata_hit ? mmio_rdata : data_rdata_i;

    // ecall 约定：LED 显示已改由 MMIO 存储完成（见上方的 cpu21_mmio 例化）。
    // a7==34 的历史“显示”调用保留为无操作；其余（例如 a7=10）令处理器停机，
    // 等待 go_i 重新启动。
    wire ex_halt_event = idex_valid_q && idex_ecall_q && (ex_src1 != 32'd34);

    // -------------------------------------------------------------------------
    // 中断 / CSR / 嵌套返回栈
    // -------------------------------------------------------------------------
    wire ex_uret_redirect = idex_valid_q && idex_uret_q;
    // EX 级正在 URET，或乘除法还没算完时，不响应中断：前者与中断同时发生会丢掉
    // URET 的返回地址，后者会在结果未定型时推进流水线，向 rd 写回错误值。
    // 这里不再包含 ex_redirect_valid / ex_halt_event：它们本身就会让
    // flush_younger 有效（流水线照常被冲刷），而中断优先于重定向时返回地址由
    // irq_save_pc 给出（已正确跳转的分支取目标地址）。这样就把
    // “分支判决 → 中断控制器 → flush → 流水寄存器控制”这条 100 MHz 下的
    // 关键路径切断了（原来要绕经中断控制器再回到 flush）。
    wire ex_block_irq = ex_uret_redirect || ex_md_stall;
    // 中断发生时要保存的返回地址取"下一个架构 PC"：若 EX 是一条预测正确
    // 且已跳转的分支，则该 PC 就是它的目标地址；若 EX 为空，则 IF/ID 中
    // 保存的就是尚未执行的最老指令。
    wire [31:0] irq_save_pc = idex_valid_q ?
         ((idex_branch_q && ex_branch_taken) ? ex_target : (idex_pc_q + 32'd4)) :
         (ifid_valid_q ? ifid_pc_q : pc_q);


    cpu21_riscv_irq_ctrl #(
                             .IRQ1_VECTOR    (IRQ1_VECTOR),
                             .IRQ2_VECTOR    (IRQ2_VECTOR),
                             .IRQ3_VECTOR    (IRQ3_VECTOR),
                             .IRQ_STACK_DEPTH(IRQ_STACK_DEPTH),
                             .USTATUS_INIT   (USTATUS_INIT)
                         ) u_irq_ctrl (
                             .clk        (clk),
                             .reset      (reset),
                             .irq_i      (irq_i),
                             .halted_i   (halted_q),
                             .ex_block_i (ex_block_irq),
                             .save_pc_i  (irq_save_pc),
                             .uret_i     (ex_uret_redirect),
                             .csr_valid_i(idex_valid_q),
                             .csr_set_i  (idex_csr_set_q),
                             .csr_clear_i(idex_csr_clear_q),
                             .csr_write_i(idex_csr_write_q),
                             .csr_addr_i (idex_csr_addr_q),
                             .csr_imm_i  (idex_imm_q),
                             .csr_wdata_i(ex_src1),
                             .take_irq_o (take_irq),
                             .vector_o   (irq_vector),
                             .return_pc_o(ex_return_pc),
                             .pending_o  (irq_pending),
                             .level_o    (irq_current_level),
                             .uepc_o     (uepc_value),
                             .ustatus_o  (ustatus_value)
                         );

    // -------------------------------------------------------------------------
    // 冒险 / 停顿 / 冲刷判定
    // -------------------------------------------------------------------------
    wire load_use_hazard;
    wire flush_younger;
    wire pipeline_stall;

    cpu21_riscv_hazard_unit u_hazard_unit (
                                .ifid_valid_i     (ifid_valid_q),
                                .idex_valid_i     (idex_valid_q),
                                .idex_mem_to_reg_i(idex_mem_to_reg_q),
                                .idex_rd_i        (idex_rd_q),
                                .d_uses_rs1_i     (d_uses_rs1),
                                .d_uses_rs2_i     (d_uses_rs2),
                                .d_src1_idx_i     (d_src1_idx),
                                .d_src2_idx_i     (d_src2_idx),
                                .take_irq_i       (take_irq),
                                .uret_redirect_i  (ex_uret_redirect),
                                .halt_event_i     (ex_halt_event),
                                .redirect_valid_i (ex_redirect_valid),
                                .halted_i         (halted_q),
                                .load_use_hazard_o(load_use_hazard),
                                .flush_younger_o  (flush_younger),
                                .pipeline_stall_o (pipeline_stall)
                            );

    // -------------------------------------------------------------------------
    // 对外输出与调试信号。
    // -------------------------------------------------------------------------
    // 存储器接口：指令地址来自取指 PC；数据地址/写数据/写掩码来自 MEM 级。
    assign instr_addr_o = pc_q;
    assign data_addr_o  = exmem_alu_result_q;
    assign data_wdata_o = exmem_write_data_q;
    assign data_wstrb_o = (exmem_valid_q && exmem_mem_write_q) ? exmem_wstrb_q : 4'b0;
    assign data_we_o    = |data_wstrb_o;

    // LED 输出由 cpu21_mmio 驱动，这里只保留流水线各级 PC/指令回显。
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
    assign irq_pending_o = irq_pending;
    assign irq_current_level_o = irq_current_level;
    assign uepc_o = uepc_value;
    assign ustatus_o = ustatus_value;
    assign bpb_predict_hit_o = bpb_predict_hit;
    assign bpb_predict_taken_o = bpb_predict_taken;
    assign bpb_mispredict_o = ex_redirect_valid && idex_branch_q;

    // -------------------------------------------------------------------------
    // 状态更新。顺序遵循五级流水线：先捕获 MEM/WB、EX/MEM，再处理
    // ID/EX 与 IF/ID/PC 的控制。
    // -------------------------------------------------------------------------
    // 复位时清空所有流水寄存器与 LED/停机标志（寄存器堆、中断状态与
    // 性能计数器在各自的子模块内复位）。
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
            idex_md_op_q <= 3'b0;
            idex_csr_addr_q <= 12'b0;
            idex_branch_q <= 1'b0;
            idex_beq_q <= 1'b0;
            idex_bne_q <= 1'b0;
            idex_blt_q <= 1'b0;
            idex_bge_q <= 1'b0;
            idex_bltu_q <= 1'b0;
            idex_bgeu_q <= 1'b0;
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

            halted_q <= 1'b0;
        end
        else begin
            if (go_i)
                halted_q <= 1'b0;
            if (ex_halt_event)
                halted_q <= 1'b1;

            // MEM/WB 流水寄存器捕获。
            memwb_valid_q <= exmem_valid_q;
            memwb_pc_q <= exmem_pc_q;
            memwb_ir_q <= exmem_ir_q;
            memwb_alu_result_q <= exmem_alu_result_q;
            memwb_alu_result2_q <= exmem_alu_result2_q;
            memwb_csr_old_q <= exmem_csr_old_q;
            memwb_mem_data_q <= mem_rdata;
            memwb_rd_q <= exmem_rd_q;
            memwb_reg_write_q <= exmem_reg_write_q;
            memwb_mem_to_reg_q <= exmem_mem_to_reg_q;
            memwb_wb_sel_q <= exmem_wb_sel_q;

            // EX/MEM 流水寄存器捕获。乘除法迭代期间（ex_md_stall）往 EX/MEM 插气泡，
            // 让乘除法指令继续占用 EX，结果在 md_done 那一拍才写入 EX/MEM。
            if (ex_md_stall) begin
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
            end
            else begin
                exmem_valid_q <= idex_valid_q;
                exmem_pc_q <= idex_pc_q;
                exmem_ir_q <= idex_ir_q;
                exmem_alu_result_q <= ex_result;
                exmem_alu_result2_q <= ex_result2;
                exmem_csr_old_q <= ex_csr_old_value;
                exmem_write_data_q <= ex_store_data;
                exmem_rd_q <= idex_rd_q;
                exmem_reg_write_q <= idex_reg_write_q;
                exmem_mem_to_reg_q <= idex_mem_to_reg_q;
                exmem_mem_write_q <= idex_mem_write_q;
                exmem_wstrb_q <= ex_store_wstrb;
                exmem_wb_sel_q <= idex_wb_sel_q;
            end

            // ---------------------------------------------------------------------
            // ID/EX 装载。
            //
            // payload（PC/IR/控制位/预测位）只在 load-use 停顿、乘除法迭代、停机时
            // 保持（时钟使能与“冲刷”无关），其余情况一律装载；只有 valid 位受冲刷
            // 控制，冲刷时清 0。这样“EX 级组合判决（分支/中断）→ 流水寄存器时钟
            // 使能”这条 100 MHz 下最长的路径就只剩下一个触发器（valid），payload
            // 即使装进错误路径的数据也无害——所有使用者都以 idex_valid_q 为前提。
            // ---------------------------------------------------------------------
            if (!(pipeline_stall || halted_q || ex_md_stall)) begin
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
                idex_md_op_q <= d_md_op;
                idex_csr_addr_q <= d_csr_addr;
                idex_branch_q <= d_branch;
                idex_beq_q <= d_beq;
                idex_bne_q <= d_bne;
                idex_blt_q <= d_blt;
                idex_bge_q <= d_bge;
                idex_bltu_q <= d_bltu;
                idex_bgeu_q <= d_bgeu;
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

            if (halted_q || ex_md_stall) begin
                // 停机 / 乘除法迭代：valid 保持不变（指令继续占用 EX）。
            end
            else if (pipeline_stall || flush_younger) begin
                // load-use 停顿：load 已经进 EX/MEM，这里给 EX 装一个气泡（payload 保持
                // 原值，valid=0 时无害）；冲刷同理。
                idex_valid_q <= 1'b0;
            end
            else begin
                idex_valid_q <= ifid_valid_q;
            end

            if (take_irq) begin
                pc_q <= irq_vector;
                ifid_valid_q <= 1'b0;
                ifid_pred_taken_q <= 1'b0;
                ifid_pred_target_q <= 32'b0;
            end
            else if (ex_uret_redirect) begin
                pc_q <= ex_return_pc;
                ifid_valid_q <= 1'b0;
                ifid_pred_taken_q <= 1'b0;
                ifid_pred_target_q <= 32'b0;
            end
            else if (ex_halt_event) begin
                pc_q <= idex_pc_q + 32'd4;
                ifid_valid_q <= 1'b0;
                ifid_pred_taken_q <= 1'b0;
                ifid_pred_target_q <= 32'b0;
            end
            else if (ex_redirect_valid) begin
                pc_q <= ex_redirect_pc;
                ifid_valid_q <= 1'b0;
                ifid_pred_taken_q <= 1'b0;
                ifid_pred_target_q <= 32'b0;
            end
            else if (pipeline_stall || ex_md_stall) begin
                pc_q <= pc_q;
                ifid_valid_q <= ifid_valid_q;
                ifid_pc_q <= ifid_pc_q;
                ifid_ir_q <= ifid_ir_q;
                ifid_pred_taken_q <= ifid_pred_taken_q;
                ifid_pred_target_q <= ifid_pred_target_q;
            end
            else if (halted_q) begin
                pc_q <= pc_q;
                ifid_valid_q <= 1'b0;
            end
            else begin
                pc_q <= fetch_next_pc;
                ifid_valid_q <= 1'b1;
                ifid_pc_q <= pc_q;
                ifid_ir_q <= instr_i;
                ifid_pred_taken_q <= f_is_branch && bpb_predict_hit && bpb_predict_taken;
                ifid_pred_target_q <= bpb_predict_target;
            end
        end
    end

    // -------------------------------------------------------------------------
    // 性能计数器（只影响统计量，不参与控制）。
    // -------------------------------------------------------------------------
    cpu21_riscv_perf_counters u_perf_counters (
                                  .clk                         (clk),
                                  .reset                       (reset),
                                  .inc_cycle_i                 (!halted_q),
                                  .stall_i                     (pipeline_stall || ex_md_stall),
                                  .flush_i                     (flush_younger),
                                  .cond_taken_i                (idex_valid_q && idex_branch_q && ex_branch_taken),
                                  .cond_valid_i                (idex_valid_q && idex_branch_q),
                                  .mispredict_i                (ex_redirect_valid),
                                  .uncond_i                    (idex_valid_q && (idex_jal_q || idex_jalr_q)),
                                  .cycle_count_o               (cycle_count_o),
                                  .stall_count_o               (stall_count_o),
                                  .bubble_count_o              (bubble_count_o),
                                  .conditional_taken_count_o   (conditional_taken_count_o),
                                  .unconditional_branch_count_o(unconditional_branch_count_o),
                                  .prediction_success_count_o  (prediction_success_count_o),
                                  .prediction_failure_count_o  (prediction_failure_count_o)
                              );
endmodule

`default_nettype wire
