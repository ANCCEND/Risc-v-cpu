`timescale 1ns/1ps
`default_nettype none
module tb_game_sound;
    reg clk=0, reset=1, level=0, wr=0, click=0;
    reg [31:0] led=0;
    always #5 clk=~clk;
    wire active;
    wire [7:0] pcm;
    // Four clocks per sample to exercise both the address divider and ROM latency.
    cpu21_game_sound #(.CLK_HZ(64000)) player(
        .clk(clk),.reset(reset),.level(level),.status_write(wr),.status(led),
        .new_click(click),.active(active),.pcm(pcm));
    reg [7:0] expected[0:40959];
    reg [1:0] bg=0, fx=0;
    reg [7:0] probe=0;
    reg signed [5:0] song=0;
    wire pwm, busy;
    cpu21_audio #(.CLK_HZ(8000000),.GAME_AUDIO(1)) mixer(
        .clk(clk),.reset(reset),.ctrl_i(32'd1),.bg_note_i(8'd1),
        .fx_trigger_i(1'b0),.fx_note_i(8'd0),.fx_duration_ms_i(8'd0),
        .music_i(song),.pcm_active_i(1'b1),.pcm_i(probe),.music_volume_i(bg),.effect_volume_i(fx),
        .pwm_low_o(pwm),.fx_busy_o(busy));

    task write_status;
        input [31:0] value;
        begin
            led=value; wr=1;
            @(negedge clk); wr=0;
            @(negedge clk);
        end
    endtask
    task play;
        input [31:0] value;
        input integer first, limit;
        integer pos, phase, nonzero;
        begin
            write_status(value);
            nonzero=0;
            for (pos=first;pos<limit;pos=pos+1) begin
                for (phase=0;phase<4;phase=phase+1) begin
                    if (!active || pcm!==expected[pos] || ^pcm===1'bx) begin
                        $display("FAIL sample pos=%d phase=%d expected=%h got=%h",pos,phase,expected[pos],pcm);
                        $finish;
                    end
                    @(negedge clk);
                end
                if (expected[pos]!=0) nonzero=nonzero+1;
            end
            if (active || pcm!==0 || nonzero<100) begin
                $display("FAIL clip duration or silence"); $finish;
            end
        end
    endtask
    integer b,f,polarity,music,effect,i,duty;
    initial begin
        $readmemh("game_sound.mem",expected);
        repeat (5) @(negedge clk); reset=0;
        write_status(1); level=1;
        write_status(10);
        if (active) begin $display("FAIL false flag at start"); $finish; end
        play(9,0,2048);
        play(10,2048,5120);
        play('hf00d,5120,19456);
        level=0; write_status(1); level=1;
        write_status(40);
        play('hdead,19456,40960);
        level=0; write_status(1); level=1;
        write_status(0);
        write_status(32'hffffffff);
        if (!active || player.last_addr!=2047) begin $display("FAIL overflag wrap"); $finish; end
        click=1; repeat (3) @(negedge clk); click=0;
        if (active) begin $display("FAIL stale effect"); $finish; end
        for (b=0;b<4;b=b+1) for (f=0;f<4;f=f+1) begin
            bg=b; fx=f;
            case (b)
              0: music=10; 1: music=5; 2: music=20; 3: music=0;
            endcase
            case (f)
              0: effect=32; 1: effect=16; 2: effect=64; 3: effect=0;
            endcase
            for (polarity=-1;polarity<=1;polarity=polarity+2) begin
                probe=64*polarity;
                song=-20*polarity;
                repeat (5) @(negedge clk);
                while (mixer.pwm_count_q!=1) @(negedge clk);
                duty=128+(effect-music)*polarity;
                if (mixer.pwm_sample_q!==duty[7:0] || !busy) begin
                    $display("FAIL gains bg=%d fx=%d expected=%d got=%d",b,f,duty,mixer.pwm_sample_q); $finish;
                end
                for (i=1;i<256;i=i+1) begin
                    if (pwm!==(i>=duty)) begin $display("FAIL PWM"); $finish; end
                    @(negedge clk);
                end
            end
        end
        $display("PASS 40960 PCM samples, negative flag count, cancellation, 16 gain pairs and PWM");
        $finish;
    end
endmodule
`default_nettype wire
