`timescale 1ns / 1ps
`default_nettype none

module tb_audio_mmio;
  reg clk = 1'b0;
  always #62.5 clk = ~clk;  // 8 MHz, short simulation with realistic PWM/note ratio
  reg reset = 1'b1;
  reg mem_valid = 1'b0, mem_write = 1'b0, mem_read = 1'b0;
  reg [31:0] addr = 32'd0, wdata = 32'd0;
  wire [31:0] rdata;
  wire hit;
  wire [31:0] audio_ctrl;
  wire [7:0] bg_note, fx_note, fx_ms;
  wire fx_trigger, fx_busy, pwm_low;
  integer bg_edges = 0, fx_edges = 0, pwm_high = 0, pwm_low_count = 0;
  integer cycles = 0, bg_last = -1, fx_last = -1, pwm_last = -1;
  integer bg_half_cycles = 0, fx_half_cycles = 0, pwm_cycles = 0;
  reg bg_prev = 1'b0, fx_prev = 1'b0;

  cpu21_mmio u_mmio (
      .clk(clk), .reset(reset), .mem_valid_i(mem_valid),
      .mem_write_i(mem_write), .mem_read_i(mem_read),
      .addr_i(addr), .wdata_i(wdata), .wstrb_i(4'b1111),
      .rdata_o(rdata), .rdata_hit_o(hit),
      .fb_rdata_i(32'd0), .mouse_ev_valid_i(1'b0),
      .mouse_dx_i(8'd0), .mouse_dy_i(8'd0), .mouse_btn_i(5'd0),
      .sw_i(16'd0), .frame_tick_i(1'b0),
      .audio_ctrl_o(audio_ctrl), .audio_bg_note_o(bg_note),
      .audio_fx_trigger_o(fx_trigger), .audio_fx_note_o(fx_note),
      .audio_fx_duration_ms_o(fx_ms), .audio_fx_busy_i(fx_busy)
  );

  cpu21_audio #(.CLK_HZ(8000000)) u_audio (
      .clk(clk), .reset(reset), .ctrl_i(audio_ctrl),
      .bg_note_i(bg_note), .fx_trigger_i(fx_trigger),
      .fx_note_i(fx_note), .fx_duration_ms_i(fx_ms),
      .fx_busy_o(fx_busy), .pwm_low_o(pwm_low)
  );

  task write_reg;
    input [31:0] a, d;
    begin
      @(negedge clk);
      addr = a; wdata = d; mem_valid = 1'b1; mem_write = 1'b1;
      @(negedge clk);
      mem_valid = 1'b0; mem_write = 1'b0;
    end
  endtask

  task check_reg;
    input [31:0] a, expected;
    begin
      @(negedge clk);
      addr = a; mem_valid = 1'b1; mem_read = 1'b1;
      #1;
      if (hit !== 1'b1 || rdata !== expected) begin
        $display("FAIL read %h: hit=%b data=%h expected=%h", a, hit, rdata, expected);
        $finish;
      end
      @(negedge clk);
      mem_valid = 1'b0; mem_read = 1'b0;
    end
  endtask

  always @(posedge clk) begin
    if (!reset) begin
      cycles = cycles + 1;
      if (u_audio.bg_wave_q != bg_prev) begin
        bg_edges = bg_edges + 1;
        if (bg_last >= 0) bg_half_cycles = cycles - bg_last;
        bg_last = cycles;
      end
      if (u_audio.fx_wave_q != fx_prev) begin
        fx_edges = fx_edges + 1;
        if (fx_busy && fx_last >= 0) fx_half_cycles = cycles - fx_last;
        fx_last = cycles;
      end
      if (u_audio.pwm_count_q == 8'd0) begin
        if (pwm_last >= 0) pwm_cycles = cycles - pwm_last;
        pwm_last = cycles;
      end
      bg_prev <= u_audio.bg_wave_q;
      fx_prev <= u_audio.fx_wave_q;
      if (pwm_low) pwm_low_count = pwm_low_count + 1;
      else pwm_high = pwm_high + 1;
    end
  end

  initial begin
    repeat (5) @(negedge clk);
    reset = 1'b0;
    if (pwm_low !== 1'b0) begin
      $display("FAIL output enabled after reset"); $finish;
    end
    write_reg(32'h1184, 32'd1);  // C4 BGM
    write_reg(32'h1180, 32'd1);  // audio enable
    check_reg(32'h1184, 32'd1);
    check_reg(32'h1180, 32'd1);
    repeat (40000) @(negedge clk);  // 5 ms: background waveform must toggle
    if (bg_edges < 2 || bg_half_cycles != 15267 || pwm_cycles != 256 ||
        pwm_high == 0 || pwm_low_count == 0) begin
      $display("FAIL BGM/PWM bg_edges=%0d half=%0d pwm_period=%0d", bg_edges, bg_half_cycles, pwm_cycles);
      $finish;
    end
    write_reg(32'h1188, 32'h0000_030c);  // C6 for 3 ms
    check_reg(32'h118c, 32'd1);
    repeat (8000) @(negedge clk);  // 1 ms
    check_reg(32'h118c, 32'd1);
    repeat (24000) @(negedge clk); // 3 ms more
    check_reg(32'h118c, 32'd0);
    if (fx_edges < 2 || fx_half_cycles != 3820) begin
      $display("FAIL FX edges=%0d half=%0d", fx_edges, fx_half_cycles); $finish;
    end
    write_reg(32'h1180, 32'd0);
    if (pwm_low !== 1'b0) begin
      $display("FAIL output remains enabled"); $finish;
    end
    $display("PASS audio MMIO, BGM C4 half=%0d cycles, FX C6 half=%0d cycles, PWM=%0d cycles, FX timeout", bg_half_cycles, fx_half_cycles, pwm_cycles);
    $finish;
  end
endmodule

`default_nettype wire
