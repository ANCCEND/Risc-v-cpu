`timescale 1ns/1ps
`default_nettype none
module tb_bgm;
    reg clk=0, reset=1;
    wire signed [5:0] pcm;
    always #5 clk=~clk;
    cpu21_bgm #(.CLK_HZ(62500)) dut(.clk(clk),.reset(reset),.sample_o(pcm));
    integer f, loop_id, i, length, clocks;
    initial begin
        f=$fopen("music_capture.hex","w");
        repeat (4) @(negedge clk);
        reset=0;
        repeat (4) @(negedge clk);
        length=dut.last-7;
        clocks=dut.track[0][31] ? 4 : 8;
        if (dut.terminal!==clocks-1) begin $display("FAIL sample rate"); $finish; end
        if (!f || ^dut.last===1'bx || length<1 || length>262136) begin
            $display("FAIL invalid BGM header"); $finish;
        end
        for (loop_id=0;loop_id<2;loop_id=loop_id+1) begin
            for (i=0;i<length;i=i+1) begin
                if (dut.pos!==i+8) begin $display("FAIL address %d",i); $finish; end
                repeat (clocks) @(negedge clk);
                if (^pcm===1'bx) begin $display("FAIL unknown sample %d",i); $finish; end
                $fwrite(f,"%02h\n",{2'b0,pcm});
            end
        end
        $fclose(f);
        $display("PASS two hardware decoder loops length=%0d clocks=%0d",length,clocks);
        $finish;
    end
endmodule
`default_nettype wire
