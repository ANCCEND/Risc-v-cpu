`timescale 1ns/1ps
`default_nettype none
// Full board, firmware and pixel outputs. Capture only values observed on
// the output pins, reconstructing x/y from a frame boundary and pixel clock.
module tb_saolei_video #(parameter HID_SEL=1'b1);
    reg clk100=0, rst_n=0, flag=0;
    reg [4:0] keys=0;
    reg [31:0] captured_crc, previous_crc;
    wire [11:0] rgb;
    wire hs,vs;
    always #5 clk100=~clk100;
    cpu21_board_top #(.POINTER_SAMPLE_DIV(50)) dut (
        .clk100(clk100),.rst_n(rst_n),.irq_sw(3'b0),.go(keys[4]),
        .btnu(keys[3]),.btnd(keys[2]),.btnl(keys[1]),.btnr(keys[0]),
        .sw_flag(flag),.hid_sel(HID_SEL),.mouse_speed(2'b00),.ps2_clk(1'b1),.ps2_data(1'b1),
        .music_volume(2'b00),.effect_volume(2'b00),
        .vga_r(rgb[11:8]),.vga_g(rgb[7:4]),.vga_b(rgb[3:0]),.vga_hs(hs),.vga_vs(vs)
    );

    task check;
        input pass;
        input [511:0] msg;
        begin
            if (pass!==1'b1) begin
                $display("FAIL %0s at time %0t",msg,$time);
                $finish;
            end
        end
    endtask
    task press;
        input [4:0] key;
        begin
            keys=key; #4000; keys=0; #60000;
        end
    endtask
    task frame;
        input [255:0] filename;
        input [2:0] scene;
        input [11:0] remaining;
        integer x,y,fd;
        reg [31:0] crc;
        reg [11:0] open_at_start;
        reg [5:0] cursor_col;
        reg [4:0] cursor_row;
        reg [31:0] display_word;
        begin
            check(dut.u_vga.scene==scene && dut.u_vga.remaining==remaining,"incorrect frame metadata");
            open_at_start=dut.u_vga.opened;
            cursor_col=dut.u_vga.col;
            cursor_row=dut.u_vga.row;
            display_word=dut.led_data;
            fd=$fopen(filename,"w");
            check(fd!=0,"capture open");
            crc=32'hffffffff;
            for (y=0;y<525;y=y+1)
                for (x=0;x<800;x=x+1) begin
                    @(negedge dut.clk_cpu);
                    check(!dut.frame_tick,"frame strobe must be one CPU clock");
                    @(negedge dut.clk_cpu);
                    check(hs==!(x>=656 && x<752),"HS position or width");
                    check(vs==!(y>=490 && y<492),"VS position or width");
                    check(dut.frame_tick==(x==799 && y==524),"frame length");
                    if (y<480 && x<640) begin
                        check(^rgb!==1'bx,"unknown RGB");
                        $fwrite(fd,"%03h",rgb);
                        if (x==639) $fwrite(fd,"\n");
                        crc={crc[30:0],1'b0}^(crc[31] ? 32'h04c11db7 : 0)^{20'd0,rgb};
                    end else check(rgb==0,"blanking is not black");
                end
            $fclose(fd);
            #1;
            $display("FRAME %0s SCENE=%0d REM=%h OPEN=%h XY=%0d,%0d SIG=%08h LED=%08h",
                    filename,scene,remaining,open_at_start,cursor_col,cursor_row,crc,display_word);
            // State has already been captured for the next frame. The
            // values belonging to this frame were checked at its start.
            if (crc===32'h00000000) check(0,"empty signature");
            captured_crc=crc;
        end
    endtask
    task ready;
        input [2:0] expected_scene;
        input [11:0] remaining;
        begin
            check(dut.u_vga.scene==expected_scene,"wrong scene");
            check(dut.u_vga.remaining==remaining,"bad remaining count");
        end
    endtask
    // Reproduce the easy-level on-board VIO test using only board controls.
    task reveal;
        input integer idx;
        integer x,y,dx,dy;
        begin
            x=15+idx%9; y=10+idx/9;
            dx=x-dut.disp_cursor[5:0];
            dy=y-dut.disp_cursor[12:8];
            if (dy<0) repeat(-dy) press(8); else repeat(dy) press(4);
            if (dx<0) repeat(-dx) press(2); else repeat(dx) press(1);
            check(dut.disp_cursor[5:0]==x && dut.disp_cursor[12:8]==y,"landing");
            press(16);
            #250000;
        end
    endtask
    // Drive inputs while the frame being displayed is held in the tile buffer.
    initial begin
        #2000; rst_n=1;
`ifdef CHECK_VICTORY
        #1400000;
        repeat(6) press(8); press(16);
        #1200000; press(16);
        #1200000; reveal(40);
        #1400000; reveal(0);
        @(posedge dut.frame_tick); @(negedge dut.clk_cpu); #1;
        check(dut.u_vga.opened==12'h021,"21 visible cells");
        fork
            frame("easy21.rgb",3,12'h010);
            reveal(80);
        join
        check(dut.u_vga.opened==12'h062,"62 visible cells");
        fork
            frame("easy62.rgb",3,12'h010);
            begin
                reveal(18); reveal(20); reveal(21); reveal(24);
                reveal(42); reveal(17); reveal(8); reveal(7); reveal(6);
            end
        join
        check(dut.u_vga.opened==12'h071 && dut.u_vga.won &&
              dut.led_data==32'hf00d && dut.u_vga.progress==128,"victory");
        frame("win.rgb",3,0);
        #100;
        check(dut.u_vga.signature==captured_crc,"win signature");
        $display("PASS 3 complete VGA frames and easy victory");
        $finish;
`else
        @(posedge dut.frame_tick);
        @(negedge dut.clk_cpu); #1;
        ready(1,0);
        fork
            frame("menu.rgb",1,0);
            press(16);
        join
        ready(4,12'h040);
        check(dut.u_vga.opened==0,"initial board");
        previous_crc=captured_crc;
        fork
            frame("normal.rgb",4,12'h040);
            begin #100; check(dut.u_vga.signature==previous_crc,"menu signature"); press(16); end
        join
        ready(4,12'h040);
        check(dut.u_vga.opened==12'h044,"center flood fill");
        previous_crc=captured_crc;
        fork
            frame("open.rgb",4,12'h040);
            begin
                #100; check(dut.u_vga.signature==previous_crc,"board signature");
                repeat(8) press(8);
                repeat(5) press(2);
                flag=1; press(16); flag=0;
            end
        join
        ready(4,12'h039);
        check(dut.u_vga.col==15 && dut.u_vga.row==7,"cursor move");
        previous_crc=captured_crc;
        fork
            frame("flag.rgb",4,12'h039);
            begin
                #100; check(dut.u_vga.signature==previous_crc,"flood fill signature");
                flag=1; press(16); flag=0; press(16);
            end
        join
        check(dut.u_vga.lost && !dut.u_vga.won,"loss");
        previous_crc=captured_crc;
        fork
            frame("lost.rgb",4,12'h040);
            begin
                #100; check(dut.u_vga.signature==previous_crc,"flag signature"); press(16);
                #1800000;
                repeat(6) press(8);
                press(16);
            end
        join
        ready(0,0);
        previous_crc=captured_crc;
        fork
            frame("easy_menu.rgb",0,0);
            begin #100; check(dut.u_vga.signature==previous_crc,"loss signature"); press(16); end
        join
        ready(3,12'h010);
        fork
            frame("easy.rgb",3,12'h010);
            begin
                repeat(5) press(8); repeat(5) press(2); press(16);
                #1500000;
                repeat(2) press(8); press(16);
                #1500000; press(16);
            end
        join
        ready(5,12'h099);
        frame("hard.rgb",5,12'h099);
        #100;
        check(dut.u_vga.signature==captured_crc,"hard signature");
        $display("PASS 8 complete VGA frames and firmware interaction");
        $finish;
`endif
    end
    initial begin #205000000; check(0,"watchdog"); end
endmodule
`default_nettype wire
