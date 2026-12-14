`timescale 1ns / 1ps
`default_nettype none
// Observe the game's committed status writes. The first count of a level
// initializes the reference; a click on a protected tile does not change it.
module cpu21_game_sound #(parameter integer CLK_HZ=50000000) (
    input wire clk, reset, level, status_write, new_click,
    input wire [31:0] status,
    output wire active,
    output wire [7:0] pcm
);
    localparam integer TICKS=(CLK_HZ+8000)/16000;
    localparam [2:0] NONE=0, FLAG=1, UNFLAG=2, WIN=3, HIT=4;
    reg initialized;
    reg [31:0] previous;
    reg [2:0] cue;
    always @* begin
        cue=NONE;
        if (level && status_write && initialized) begin
            if (status==32'h0000f00d) cue=WIN;
            else if (status==32'h0000dead) cue=HIT;
            else if (status==previous-32'd1) cue=FLAG;
            else if (status==previous+32'd1) cue=UNFLAG;
        end
    end

    (* rom_style="block" *) reg [7:0] samples[0:40959];
    initial $readmemh("game_sound.mem",samples);
    reg [15:0] addr, last_addr, divider;
    reg playing, valid;
    reg [7:0] sample_q;
    always @(posedge clk) begin
        if (playing) sample_q <= samples[addr];
    end
    assign active=valid;
    assign pcm=valid ? sample_q : 8'd0;

    // Each slot includes a short silent tail. The hit slot runs directly
    // into the distinct loss jingle at address 27648, without CPU delays.
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            initialized<=0; previous<=0; playing<=0; valid<=0;
            addr<=0; last_addr<=0; divider<=0;
        end else begin
            valid<=playing;
            if (!level) initialized<=0;
            else if (status_write) begin
                initialized<=1;
                previous<=status;
            end
            if (cue!=NONE) begin
                playing<=1; divider<=0;
                case (cue)
                    FLAG:   begin addr<=0;     last_addr<=2047; end
                    UNFLAG: begin addr<=2048;  last_addr<=5119; end
                    WIN:    begin addr<=5120;  last_addr<=19455; end
                    default:begin addr<=19456; last_addr<=40959; end
                endcase
            end else if (!level || new_click) begin
                playing<=0;
            end else if (playing) begin
                if (divider==TICKS-1) begin
                    divider<=0;
                    if (addr==last_addr) playing<=0;
                    else addr<=addr+1'b1;
                end else divider<=divider+1'b1;
            end
        end
    end
endmodule
`default_nettype wire
