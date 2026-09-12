// Compile together with cpu21_riscv_redirect_int_bpb.v.
// Example:
//   iverilog -g2012 -o cpu21_sim cpu21_riscv_redirect_int_bpb.v tb_cpu21_riscv_redirect_int_bpb.v
//   vvp cpu21_sim
// The simulation writes cpu21_riscv_redirect_int_bpb.vcd for GTKWave.
//
// The program image is loaded into the ROM model with $readmemh from
// ROM_FILE.  A failed $readmemh only prints a warning and leaves the memory
// untouched, so a wrong path used to make the ROM look like all-NOP
// (0x00000013).  The simulator working directory is not fixed (Vivado xsim
// runs in <proj>.sim/sim_1/behav/xsim), so this testbench probes a list of
// candidate paths and reports which one worked.  An explicit path always
// wins:
//   vvp cpu21_sim +ROM_FILE=<path>            (iverilog/vvp)
//   xelab ... -generic_top "ROM_FILE=<path>" (Vivado xsim)
module tb_cpu21_riscv_redirect_int_bpb #(
    parameter ROM_FILE = "risc-v-benchmark_ccab.hex"
    // risc-v-benchmark_ccab.hex
    // cpu21_riscv_redirect_int_bpb_rom.hex
    // risc-v-branch-predict.hex
);
  localparam integer ROM_WORDS = 1024;
  localparam integer RAM_WORDS = 1024;
  localparam integer PATH_LEN = 512;
  // Sentinel that cannot appear as the first ROM word of a RISC-V image.
  localparam [31:0] EMPTY_ROM_WORD = 32'hFFFF_FFFF;

  // Interrupt entry addresses, shared by the DUT instance and the trace
  // condition below.  The DUT addresses the ROM with PC[11:2], so these three
  // entries live at words 43 / 120 / 192 of the program image (the first
  // "sw ..., 0(sp)" of each handler prologue).
  localparam [31:0] IRQ1_VECTOR = 32'h0000_30ac;
  localparam [31:0] IRQ2_VECTOR = 32'h0000_31e0;
  localparam [31:0] IRQ3_VECTOR = 32'h0000_3300;

  reg                      clk;
  reg                      reset;
  reg     [          31:0] instr_i;
  reg     [          31:0] data_rdata_i;
  reg     [           2:0] irq_i;
  reg                      go_i;

  reg     [          31:0] rom                          [0:ROM_WORDS-1];
  reg     [          31:0] ram                          [0:RAM_WORDS-1];

  wire    [          31:0] instr_addr_o;
  wire    [          31:0] data_addr_o;
  wire    [          31:0] data_wdata_o;
  wire    [           3:0] data_wstrb_o;
  wire                     data_we_o;
  wire    [          31:0] led_data_o;
  wire                     led_valid_o;
  wire    [          31:0] if_pc_o;
  wire    [          31:0] id_pc_o;
  wire    [          31:0] ex_pc_o;
  wire    [          31:0] mem_pc_o;
  wire    [          31:0] wb_pc_o;
  wire    [          31:0] if_ir_o;
  wire    [          31:0] id_ir_o;
  wire    [          31:0] ex_ir_o;
  wire    [          31:0] mem_ir_o;
  wire    [          31:0] wb_ir_o;
  wire    [          31:0] rdin_o;
  wire    [          31:0] mdin_o;
  wire                     reg_write_o;
  wire                     mem_write_o;
  wire                     halted_o;

  wire    [           2:0] irq_pending_o;
  wire    [           1:0] irq_current_level_o;
  wire    [          31:0] uepc_o;
  wire    [          31:0] ustatus_o;
  wire                     bpb_predict_hit_o;
  wire                     bpb_predict_taken_o;
  wire                     bpb_mispredict_o;

  wire    [          15:0] cycle_count_o;
  wire    [          15:0] stall_count_o;
  wire    [          15:0] bubble_count_o;
  wire    [          15:0] conditional_taken_count_o;
  wire    [          15:0] unconditional_branch_count_o;
  wire    [          15:0] prediction_success_count_o;
  wire    [          15:0] prediction_failure_count_o;

  integer                  i;
  integer                  tb_cycle;
  reg                      rom_loaded;
  reg     [8*PATH_LEN-1:0] rom_file_path;

  cpu21_riscv_redirect_int_bpb #(
      .RESET_PC   (32'h0000_0000),
      .IRQ1_VECTOR(IRQ1_VECTOR),
      .IRQ2_VECTOR(IRQ2_VECTOR),
      .IRQ3_VECTOR(IRQ3_VECTOR),
      // The interrupt test program writes MIE only inside its handlers, so
      // the testbench starts with MIE already set (ustatus[0] = 1).
      .USTATUS_INIT(32'h0000_0001)
  ) dut (
      .clk                         (clk),
      .reset                       (reset),
      .instr_i                     (instr_i),
      .data_rdata_i                (data_rdata_i),
      .irq_i                       (irq_i),
      .go_i                        (go_i),
      .instr_addr_o                (instr_addr_o),
      .data_addr_o                 (data_addr_o),
      .data_wdata_o                (data_wdata_o),
      .data_wstrb_o                (data_wstrb_o),
      .data_we_o                   (data_we_o),
      .led_data_o                  (led_data_o),
      .led_valid_o                 (led_valid_o),
      .if_pc_o                     (if_pc_o),
      .id_pc_o                     (id_pc_o),
      .ex_pc_o                     (ex_pc_o),
      .mem_pc_o                    (mem_pc_o),
      .wb_pc_o                     (wb_pc_o),
      .if_ir_o                     (if_ir_o),
      .id_ir_o                     (id_ir_o),
      .ex_ir_o                     (ex_ir_o),
      .mem_ir_o                    (mem_ir_o),
      .wb_ir_o                     (wb_ir_o),
      .rdin_o                      (rdin_o),
      .mdin_o                      (mdin_o),
      .reg_write_o                 (reg_write_o),
      .mem_write_o                 (mem_write_o),
      .halted_o                    (halted_o),
      .irq_pending_o               (irq_pending_o),
      .irq_current_level_o         (irq_current_level_o),
      .uepc_o                      (uepc_o),
      .ustatus_o                   (ustatus_o),
      .bpb_predict_hit_o           (bpb_predict_hit_o),
      .bpb_predict_taken_o         (bpb_predict_taken_o),
      .bpb_mispredict_o            (bpb_mispredict_o),
      .cycle_count_o               (cycle_count_o),
      .stall_count_o               (stall_count_o),
      .bubble_count_o              (bubble_count_o),
      .conditional_taken_count_o   (conditional_taken_count_o),
      .unconditional_branch_count_o(unconditional_branch_count_o),
      .prediction_success_count_o  (prediction_success_count_o),
      .prediction_failure_count_o  (prediction_failure_count_o)
  );

  always #5 clk = ~clk;

  // The Logisim ROM uses PC[11:2] as its word address.  This also maps
  // the three original interrupt vectors to the same ROM entries.
  always @* begin
    instr_i = 32'h00000013;
    if (instr_addr_o[11:2] < ROM_WORDS) instr_i = rom[instr_addr_o[11:2]];
  end

  // Asynchronous read model for data memory.
  always @* begin
    data_rdata_i = 32'b0;
    if (data_addr_o[11:2] < RAM_WORDS) data_rdata_i = ram[data_addr_o[11:2]];
  end

  // Synchronous write model with byte enables.
  always @(posedge clk) begin
    if (!reset && data_we_o && (data_addr_o[11:2] < RAM_WORDS)) begin
      if (data_wstrb_o[0]) ram[data_addr_o[11:2]][7:0] <= data_wdata_o[7:0];
      if (data_wstrb_o[1]) ram[data_addr_o[11:2]][15:8] <= data_wdata_o[15:8];
      if (data_wstrb_o[2]) ram[data_addr_o[11:2]][23:16] <= data_wdata_o[23:16];
      if (data_wstrb_o[3]) ram[data_addr_o[11:2]][31:24] <= data_wdata_o[31:24];
    end
  end

  always @(posedge clk) begin
    if (reset) begin
      tb_cycle = 0;
    end else begin
      tb_cycle = tb_cycle + 1;
      if ((tb_cycle <= 20) || data_we_o || led_valid_o ||
                (irq_pending_o != 3'b000) ||
                (instr_addr_o == IRQ1_VECTOR) ||
                (instr_addr_o == IRQ2_VECTOR) ||
                (instr_addr_o == IRQ3_VECTOR)) begin
        $display(
            "t=%0t cyc=%0d PC=%08h ID=%08h EX=%08h MEM=%08h WB=%08h irq=%b pend=%b uepc=%08h LEDv=%b LED=%08h memwe=%b addr=%08h wdata=%08h wstrb=%b",
            $time, tb_cycle, if_pc_o, id_ir_o, ex_ir_o, mem_ir_o, wb_ir_o, irq_i, irq_pending_o,
            uepc_o, led_valid_o, led_data_o, data_we_o, data_addr_o, data_wdata_o, data_wstrb_o);
      end
    end
  end

  // Try to load the ROM image from "fname".  "loaded" is 1 when the file
  // existed and contained at least one word.  A sentinel in rom[0] makes a
  // silent load failure impossible to miss.
  task load_rom_image;
    input [8*PATH_LEN-1:0] fname;
    output loaded;
    integer fh;
    begin
      loaded = 1'b0;
      fh     = $fopen(fname, "r");
      if (fh != 0) begin
        $fclose(fh);
        rom[0] = EMPTY_ROM_WORD;
        $readmemh(fname, rom);
        if (rom[0] === EMPTY_ROM_WORD) begin
          // Opened but empty: restore the default NOP fill.
          rom[0] = 32'h0000_0013;
        end else begin
          rom_file_path = fname;
          loaded        = 1'b1;
          $display("NOTE: ROM image loaded from \"%0s\".", fname);
        end
      end
    end
  endtask

  initial begin
    clk = 1'b0;
    reset = 1'b1;
    irq_i = 3'b000;
    go_i = 1'b0;
    tb_cycle = 0;

    for (i = 0; i < ROM_WORDS; i = i + 1) rom[i] = 32'h00000013;
    for (i = 0; i < RAM_WORDS; i = i + 1) ram[i] = 32'b0;

    // Seed a few words so memory activity is visible in the waveform.
    ram[1] = 32'h1234_5678;
    ram[2] = 32'h89ab_cdef;

    // Probe the usual locations for the ROM image.  The first readable
    // candidate wins; failed probes below are harmless (the ROM keeps its
    // 0x00000013 fill until a real image is found).
    $display("NOTE: searching for ROM image \"%0s\" ...", ROM_FILE);

    rom_loaded = 1'b0;
    if ($value$plusargs("ROM_FILE=%s", rom_file_path)) load_rom_image(rom_file_path, rom_loaded);
    if (!rom_loaded) load_rom_image(ROM_FILE, rom_loaded);
    if (!rom_loaded) load_rom_image({"testbench/", ROM_FILE}, rom_loaded);
    if (!rom_loaded) load_rom_image({"../testbench/", ROM_FILE}, rom_loaded);
    if (!rom_loaded) load_rom_image({"../../../testbench/", ROM_FILE}, rom_loaded);
    if (!rom_loaded) load_rom_image({"../../../../../testbench/", ROM_FILE}, rom_loaded);
    if (!rom_loaded)
      $display(
          "WARNING: no ROM image found for \"%0s\" - the ROM stays filled with NOPs (0x00000013).",
          ROM_FILE
      );

    $dumpfile("cpu21_riscv_redirect_int_bpb.vcd");
    $dumpvars(0, tb_cpu21_riscv_redirect_int_bpb);

    #22 reset = 1'b0;

    // Button-like interrupt pulses.  The DUT synchronizes and latches them.
    repeat (80) @(negedge clk);
    irq_i[0] = 1'b1;
    @(negedge clk);
    irq_i[0] = 1'b0;

    repeat (180) @(negedge clk);
    irq_i[1] = 1'b1;
    @(negedge clk);
    irq_i[1] = 1'b0;

    repeat (180) @(negedge clk);
    irq_i[2] = 1'b1;
    @(negedge clk);
    irq_i[2] = 1'b0;

    repeat (5560) @(negedge clk);
    $display(
        "FINAL: tb_cycles=%0d dut_cycles=%0d stalls=%0d bubbles=%0d cond_taken=%0d uncond=%0d pred_ok=%0d pred_fail=%0d halted=%b",
        tb_cycle, cycle_count_o, stall_count_o, bubble_count_o, conditional_taken_count_o,
        unconditional_branch_count_o, prediction_success_count_o, prediction_failure_count_o,
        halted_o);
    $finish;
  end
endmodule

