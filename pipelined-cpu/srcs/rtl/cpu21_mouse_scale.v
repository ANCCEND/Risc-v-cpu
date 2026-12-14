`timescale 1ns / 1ps
`default_nettype none

// PS/2 only. The ROM consumes 8 MMIO motion units per logical cell.
// Accumulate fractions of one unit separately on each axis. Signed division
// rounds toward zero so a single negative count cannot cause an early step.
module cpu21_mouse_scale (
    input wire clk, reset,
    input wire [1:0] speed,
    input wire enabled, motion,
    input wire signed [7:0] dx, dy,
    output wire signed [7:0] out_x, out_y
);
    (* ASYNC_REG = "TRUE" *) reg [1:0] sync1, sync2;
    reg [1:0] previous;
    // One MMIO unit = 64 substeps. Signed remainders range from -63 to 63.
    reg signed [6:0] rx, ry;
    wire carry_ok = enabled && (sync2 == previous);

    function automatic signed [14:0] weighted;
        input signed [7:0] delta;
        input [1:0] mode;
        reg signed [14:0] wide;
        begin
            wide = {{7{delta[7]}},delta};
            case (mode)  // {SW5,SW4}
                2'b00: weighted = wide <<< 2; // default 1/16
                2'b01: weighted = wide;       // precision 1/64
                2'b10: weighted = wide <<< 4; // faster 1/4
                default: weighted = wide <<< 6; // original 1x
            endcase
        end
    endfunction

    wire signed [6:0] old_x = carry_ok ? rx : 7'sd0;
    wire signed [6:0] old_y = carry_ok ? ry : 7'sd0;
    wire signed [14:0] sum_x = weighted(dx,sync2) + old_x;
    wire signed [14:0] sum_y = weighted(dy,sync2) + old_y;
    assign out_x = sum_x / 15'sd64;
    assign out_y = sum_y / 15'sd64;

    always @(posedge clk or posedge reset) begin
        if (reset) begin
            sync1 <= 0;
            sync2 <= 0;
            previous <= 0;
            rx <= 0;
            ry <= 0;
        end else begin
            sync1 <= speed;
            sync2 <= sync1;
            previous <= sync2;
            if (motion && enabled) begin
                rx <= sum_x % 15'sd64;
                ry <= sum_y % 15'sd64;
            end else if (!carry_ok) begin
                rx <= 0;
                ry <= 0;
            end
        end
    end
endmodule

`default_nettype wire
