`timescale 1ns/1ps
`default_nettype none
// IMA ADPCM loop. Header = inclusive last nibble offset. Each 32-bit ROM
// word carries eight samples, least significant nibble first.
module cpu21_bgm #(parameter integer CLK_HZ=50000000) (
    input wire clk, reset,
    output wire signed [5:0] sample_o
);
    localparam integer DIV_SLOW=(CLK_HZ*2+7812)/15625;
    localparam integer DIV_FAST=(CLK_HZ+7812)/15625;
    reg [13:0] terminal;
    (* rom_style="block" *) reg [31:0] track [0:32767];
    (* rom_style="block" *) reg [22:0] steps [0:1023];
    initial begin
        $readmemh("bgm.mem", track);
        $readmemh("bgm_steps.mem", steps);
    end
    reg [17:0] pos, last;
    reg [13:0] divider;
    reg [6:0] step_index;
    reg signed [15:0] predictor;
    reg [31:0] word_q;
    reg [22:0] step_q;
    reg negative;
    wire [3:0] code = word_q[{pos[2:0],2'b00} +: 4];
    // Both synchronous reads settle well before the next sample tick.
    always @(posedge clk) begin
        word_q <= track[pos[17:3]];
        step_q <= steps[{step_index,code[2:0]}];
        negative <= code[3];
    end
    wire signed [17:0] delta = {2'b00,step_q[15:0]};
    wire signed [17:0] sum = negative ? predictor-delta : predictor+delta;
    wire signed [15:0] clipped = sum>32767 ? 16'h7fff :
                                 sum< -32768 ? 16'h8000 : sum[15:0];
    reg signed [5:0] output_q;
    assign sample_o=output_q;
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            pos<=0; last<=0; divider<=0; step_index<=0; predictor<=0; output_q<=0;
            terminal<=DIV_SLOW-1;
        end else if (pos==0 && divider==3) begin
            last<=word_q[17:0];
            terminal<=word_q[31] ? DIV_FAST-1 : DIV_SLOW-1;
            pos<=8;
            divider<=0;
        end else if (divider==terminal) begin
            divider<=0;
            output_q<=clipped[15:10];
            if (pos==last) begin
                pos<=8; step_index<=0; predictor<=0;
            end else begin
                pos<=pos+1'b1; step_index<=step_q[22:16]; predictor<=clipped;
            end
        end else divider<=divider+1'b1;
    end
endmodule
`default_nettype wire
