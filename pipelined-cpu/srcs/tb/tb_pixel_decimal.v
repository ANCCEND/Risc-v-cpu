`timescale 1ns / 1ps
`default_nettype none
// Exercise the synthesized LUTs, not just the behavioral arithmetic.
module tb_pixel_decimal;
    reg clk=0,reset=1,blank=0;
    wire [9:0] addr;
    wire [11:0] opened,remaining;
    wire [7:0] progress;
    wire negative;
    integer n,closed,flags;
    always #10 clk=~clk;
    function [7:0] pixel;
        input integer i,flag_count,covered_count;
        begin pixel=i<flag_count?10:(i<covered_count?9:1); end
    endfunction
    wire [31:0] word_in={8'd0,pixel(2*addr+1,flags,closed),8'd0,pixel(2*addr,flags,closed)};
    cpu21_pixel_state dut(
        .clk(clk),.reset(reset),.blank_start(blank),.tick(1'b1),.fb_raddr_o(addr),
        .fb_word_i(word_in),.cursor_i(32'b0),.led_i(32'd99),.seg_i(32'd99),
        .level_i(1'b1),.flag_i(1'b0),.hid_i(1'b0),.tile_addr(10'b0),
        .opened(opened),.remaining(remaining),.negative(negative),.progress(progress)
    );
    function integer as_int;
        input [11:0] d;
        begin as_int=d[11:8]*100+d[7:4]*10+d[3:0]; end
    endfunction
    initial begin
        closed=480; flags=0;
        repeat(25) @(negedge clk);
        reset=0;
        for(n=0;n<=381;n=n+1) begin
            closed=480-n;
            flags=closed;
            blank=1; @(negedge clk); blank=0;
            if (n==0 && (addr!==0 || word_in!==32'h000a000a)) begin
                $display("FAIL stimulus %h at %h",word_in,addr);
                $finish;
            end
            repeat(750) @(negedge clk);
            if (as_int(opened)!==n || as_int(remaining)!==381-n ||
                negative!==(n<381) || progress!==(n*128/381)) begin
                $display("FAIL decimal n=%0d opened=%h remaining=%h negative=%d progress=%d",
                         n,opened,remaining,negative,progress);
                $finish;
            end
        end
        $display("PASS netlist 382 counts and signed remaining values");
        $finish;
    end
endmodule
`default_nettype wire
