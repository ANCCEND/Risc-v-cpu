`timescale 1ns / 1ps
`default_nettype none

// ROM integration check: the compiled C game must enable BGM and trigger the
// menu selection effect through the real CPU/MMIO/board audio path.
module tb_saolei_audio;
  reg clk100 = 1'b0;
  always #5 clk100 = ~clk100;
  reg rst_n = 1'b0, go = 1'b0;
  wire aud_pwm, aud_sd;
  reg saw_select = 1'b0, saw_pwm_low = 1'b0, saw_pwm_release = 1'b0;
  reg heard_music=0;
  always @(posedge dut.clk_cpu)
    if (aud_sd && dut.music_sample!=0 && dut.u_audio.mixed_sample!=128)
        heard_music<=1;

  cpu21_board_top #(.POINTER_SAMPLE_DIV(50), .USE_PS2_MOUSE(0)) dut (
      .clk100(clk100), .rst_n(rst_n), .go(go), .irq_sw(3'b000),
      .btnu(1'b0), .btnd(1'b0), .btnl(1'b0), .btnr(1'b0),
      .sw_flag(1'b0), .hid_sel(1'b0), .mouse_speed(2'b00), .ps2_clk(1'b1), .ps2_data(1'b1),
      .aud_pwm(aud_pwm), .aud_sd(aud_sd),
      .music_volume(2'b00), .effect_volume(2'b00)
  );

  always @(posedge clk100) begin
    if (dut.audio_fx_trigger && dut.audio_fx_note == 8'd10)
      saw_select <= 1'b1;
    if (aud_sd) begin
      if (aud_pwm === 1'b0) saw_pwm_low <= 1'b1;
      if (aud_pwm === 1'bz) saw_pwm_release <= 1'b1;
    end
  end

  initial begin
    #2000;
    rst_n = 1'b1;
    #2000000;
    if (dut.audio_ctrl[0] !== 1'b1 || dut.audio_bg_note !== 8'd1 ||
        aud_sd !== 1'b1 || !saw_pwm_low || !saw_pwm_release) begin
      $display("FAIL audio boot ctrl=%h bg=%h sd=%b pwm=%b/%b",
               dut.audio_ctrl, dut.audio_bg_note, aud_sd,
               saw_pwm_low, saw_pwm_release);
      $finish;
    end
    go = 1'b1;
    #30000;
    go = 1'b0;
    #500000;
    if (!heard_music || (dut.u_bgm.track[0][31] ?
        (dut.u_bgm.pos<46 || dut.u_bgm.pos>48) : (dut.u_bgm.pos<25 || dut.u_bgm.pos>28))) begin
      $display("FAIL music output or sample cadence %d",dut.u_bgm.pos); $finish;
    end
    if (!saw_select) begin
      $display("FAIL no menu selection effect from compiled ROM");
      $finish;
    end
    $display("PASS compiled saolei ROM enables BGM and triggers menu selection effect");
    $finish;
  end
endmodule

`default_nettype wire
