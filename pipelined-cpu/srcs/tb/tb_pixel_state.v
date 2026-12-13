`timescale 1ns / 1ps
`default_nettype none
// Focused HUD regression. Use a faster timebase and inject character RAM,
// not CPU state. Includes over-flagging, new games, rollover and saturation.
module tb_pixel_state;
    reg clk=0,reset=1,blank=0,level=0;
    reg [31:0] led=1,seg=0;
    reg [31:0] fb[0:599];
    wire [9:0] addr;
    wire [2:0] scene;
    wire [11:0] opened,remaining;
    wire [15:0] elapsed;
    wire negative,won,lost;
    wire [7:0] progress;
    integer i;
    always #5 clk=~clk;
    // Allow scanout to settle before observing the first minute rollover.
    cpu21_pixel_state #(.CLK_HZ(16)) u (
        .clk(clk),.reset(reset),.blank_start(blank),.tick(1'b1),
        .fb_raddr_o(addr),.fb_word_i(fb[addr]),.cursor_i(32'd0),
        .led_i(led),.seg_i(seg),.level_i(level),.flag_i(1'b0),.hid_i(1'b0),
        .scene(scene),.opened(opened),.remaining(remaining),.negative(negative),
        .won(won),.lost(lost),.elapsed(elapsed),.progress(progress),.tile_addr(10'b0)
    );
    task check;
        input ok;
        input [383:0] message;
        begin
            if (ok!==1) begin
                $display("FAIL %0s scene=%d open=%h rem=%h timer=%h",message,scene,opened,remaining,elapsed);
                $finish;
            end
        end
    endtask
    task scan;
        begin
            @(negedge clk); blank=1;
            @(negedge clk); blank=0;
            repeat(1100) @(negedge clk);
        end
    endtask
    task setup_board;
        input integer closed_count,flagged;
        integer k;
        begin
            for(k=0;k<600;k=k+1) fb[k]=0;
            for(k=0;k<closed_count;k=k+1)
                fb[k/2][(k%2)*16 +: 8]=(k<flagged)?10:9;
        end
    endtask
    initial begin
        setup_board(0,0);
        repeat(10) @(negedge clk);
        reset=0;
        fb[369]=32'h0610_0000;
        scan;
        check(scene==2 && !won && !lost,"hard menu");
        level=1; seg=99;
        setup_board(480,480);
        scan;
        check(negative && remaining==12'h381 && opened==0,"negative full count");
        scan;
        check(elapsed==0,"flags must not start time");
        setup_board(290,12);
        scan;
        check(!negative && remaining==12'h087 && opened==12'h190 && progress==63,"progress");
        wait(u.stopwatch==16'h0059);
        repeat(16) @(negedge clk);
        @(negedge clk);
        check(u.stopwatch==16'h0100,"minutes rollover");
        repeat(96000) @(negedge clk);
        scan;
        check(elapsed==16'h9959,"saturating timer");
        setup_board(99,99);
        led=32'hf00d;
        scan;
        check(remaining==0 && opened==12'h381 && won && progress==128 && !u.counting,"win");
        level=0;seg=0;led=1;
        setup_board(0,0);
        fb[289]=32'h0610_0000;
        scan;
        check(scene==0 && !won && elapsed==0,"timer clear on exit");
        level=1;seg=10;
        setup_board(60,0);
        scan;
        check(opened==12'h021,"21 open cells");
        setup_board(19,0);
        scan;
        check(opened==12'h062,"62 open cells");
        setup_board(10,10);
        led=32'hf00d;
        scan;
        check(opened==12'h071 && progress==128 && won,"71 open cells");
        level=0;seg=0;led=0;
        scan;
        level=1;seg=10;
        setup_board(81,11);
        scan;
        check(scene==3 && negative && remaining==1 && opened==0,"one flag over");
        setup_board(54,1);
        fb[1]=32'h040c_040b;
        led=32'hdead;
        scan;
        check(lost && !won && !negative && opened==12'h027 && remaining==9 && !u.counting,"loss");
        $display("PASS HUD menu, flags, timer, saturation, progress, win, loss");
        $finish;
    end
    initial begin #2000000; check(0,"timeout"); end
endmodule
`default_nettype wire
