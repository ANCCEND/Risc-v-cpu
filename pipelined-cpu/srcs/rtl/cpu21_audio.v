`timescale 1ns / 1ps
`default_nettype none

// Streamed game music or legacy square-wave BGM plus effects on 8-bit PWM.
// The board top drives AUD_PWM as open-drain: low for pwm_low_o=1, Z otherwise.
// BGM note changes are software controlled; an effect write starts a timed voice.
module cpu21_audio #(
    parameter integer CLK_HZ = 50000000,
    parameter integer GAME_AUDIO = 0
) (
    input  wire        clk,
    input  wire        reset,
    input  wire [31:0] ctrl_i,
    input  wire [ 7:0] bg_note_i,
    input  wire signed [5:0] music_i,
    input  wire        fx_trigger_i,
    input  wire [ 7:0] fx_note_i,
    input  wire [ 7:0] fx_duration_ms_i,
    input  wire [ 1:0] music_volume_i, effect_volume_i,
    input  wire        pcm_active_i,
    input  wire [ 7:0] pcm_i,
    output wire        fx_busy_o,
    output wire        pwm_low_o
);
  // Note IDs 1..12: C4 D4 E4 F4 G4 A4 B4 C5 D5 E5 G5 C6.
  // Each division has a constant denominator and is folded at synthesis time.
  function [19:0] half_period;
    input [7:0] note;
    begin
      case (note)
        8'd1:  half_period = CLK_HZ / 524;
        8'd2:  half_period = CLK_HZ / 588;
        8'd3:  half_period = CLK_HZ / 660;
        8'd4:  half_period = CLK_HZ / 698;
        8'd5:  half_period = CLK_HZ / 784;
        8'd6:  half_period = CLK_HZ / 880;
        8'd7:  half_period = CLK_HZ / 988;
        8'd8:  half_period = CLK_HZ / 1046;
        8'd9:  half_period = CLK_HZ / 1174;
        8'd10: half_period = CLK_HZ / 1318;
        8'd11: half_period = CLK_HZ / 1568;
        8'd12: half_period = CLK_HZ / 2094;
        default: half_period = 20'd0;
      endcase
    end
  endfunction

  reg [7:0] bg_note_q;
  reg [19:0] bg_count_q;
  reg bg_wave_q;
  wire [19:0] bg_half = half_period(bg_note_q);

  always @(posedge clk or posedge reset) begin
    if (reset) begin
      bg_note_q  <= 8'd0;
      bg_count_q <= 20'd0;
      bg_wave_q  <= 1'b0;
    end else if (bg_note_q != bg_note_i) begin
      bg_note_q  <= bg_note_i;
      bg_count_q <= 20'd0;
      bg_wave_q  <= 1'b1;
    end else if (bg_half == 20'd0) begin
      bg_count_q <= 20'd0;
      bg_wave_q  <= 1'b0;
    end else if (bg_count_q >= bg_half - 20'd1) begin
      bg_count_q <= 20'd0;
      bg_wave_q  <= ~bg_wave_q;
    end else begin
      bg_count_q <= bg_count_q + 20'd1;
    end
  end

  localparam integer MS_TICKS = CLK_HZ / 1000;
  reg [16:0] ms_count_q;
  wire ms_tick = (ms_count_q == MS_TICKS - 1);
  always @(posedge clk or posedge reset) begin
    if (reset) ms_count_q <= 17'd0;
    else if (ms_tick) ms_count_q <= 17'd0;
    else ms_count_q <= ms_count_q + 17'd1;
  end

  reg [7:0] fx_note_q;
  reg [7:0] fx_ms_left_q;
  reg [19:0] fx_count_q;
  reg fx_wave_q;
  wire [19:0] fx_half = half_period(fx_note_q);
  wire sample_active = GAME_AUDIO ? pcm_active_i : 1'b0;
  assign fx_busy_o = (fx_ms_left_q != 8'd0) || sample_active;

  always @(posedge clk or posedge reset) begin
    if (reset) begin
      fx_note_q    <= 8'd0;
      fx_ms_left_q <= 8'd0;
      fx_count_q   <= 20'd0;
      fx_wave_q    <= 1'b0;
    end else if (fx_trigger_i) begin
      fx_note_q    <= fx_note_i;
      fx_ms_left_q <= fx_duration_ms_i;
      fx_count_q   <= 20'd0;
      fx_wave_q    <= 1'b1;
    end else begin
      if (ms_tick && fx_ms_left_q != 8'd0)
        fx_ms_left_q <= fx_ms_left_q - 8'd1;
      if (fx_ms_left_q == 8'd0 || fx_half == 20'd0) begin
        fx_count_q <= 20'd0;
        fx_wave_q  <= 1'b0;
      end else if (fx_count_q >= fx_half - 20'd1) begin
        fx_count_q <= 20'd0;
        fx_wave_q  <= ~fx_wave_q;
      end else begin
        fx_count_q <= fx_count_q + 20'd1;
      end
    end
  end

  // 50 MHz / 256 = 195 kHz PWM carrier (100 MHz mode: 391 kHz).
  // Each pair of switches selects medium, quiet, loud, mute (00..11).
  // Effects peak at +/-95. Music spans -32..31, so the PWM sum fits.
  (* ASYNC_REG="TRUE" *) reg [3:0] volume_meta, volume;
  always @(posedge clk or posedge reset) begin
    if (reset) begin volume_meta<=0; volume<=0; end
    else begin volume_meta<={effect_volume_i,music_volume_i}; volume<=volume_meta; end
  end
  reg [7:0] fx_amp, pcm_amp;
  reg signed [7:0] music;
  reg [7:0] mixed_sample;
  always @* begin
    case (volume[1:0])
      2'b01: music=music_i >>> 2;
      2'b10: music=music_i;
      2'b11: music=0;
      default: music=music_i >>> 1;
    endcase
    case (volume[3:2])
      2'b01: begin fx_amp=6;  pcm_amp=$signed(pcm_i) >>> 2; end
      2'b10: begin fx_amp=24; pcm_amp=pcm_i; end
      2'b11: begin fx_amp=0;  pcm_amp=0; end
      default: begin fx_amp=12; pcm_amp=$signed(pcm_i) >>> 1; end
    endcase
    if (!GAME_AUDIO) begin
      music=bg_wave_q ? 8'sd20 : -8'sd20;
      fx_amp=45; pcm_amp=0;
    end
    mixed_sample = 8'd128;
    if (GAME_AUDIO || bg_half != 20'd0)
      mixed_sample = mixed_sample + music;
    if (sample_active)
      mixed_sample = mixed_sample + pcm_amp;
    else if (fx_busy_o && fx_half != 20'd0)
      mixed_sample = mixed_sample + (fx_wave_q ? fx_amp : -fx_amp);
  end

  reg [7:0] pwm_count_q;
  reg [7:0] pwm_sample_q;
  always @(posedge clk or posedge reset) begin
    if (reset) begin
      pwm_count_q  <= 8'd0;
      pwm_sample_q <= 8'd128;
    end else begin
      pwm_count_q <= pwm_count_q + 8'd1;
      if (pwm_count_q == 8'd0) pwm_sample_q <= mixed_sample;
    end
  end

  assign pwm_low_o = ctrl_i[0] && (pwm_count_q >= pwm_sample_q);
endmodule

`default_nettype wire
