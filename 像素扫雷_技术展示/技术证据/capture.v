`timescale 1ns/1ps
`default_nettype none
// Full board, firmware and pixel outputs. Capture only values observed on
// the output pins, reconstructing x/y from a frame boundary and pixel clock.
module tb_saolei_video #(parameter HID_SEL=1'b1);
    reg ps2_clk=1,ps2_data=1;
    reg clk100=0, rst_n=0, flag=0;
    reg [4:0] keys=0;
    reg [31:0] captured_crc, previous_crc;
    wire [11:0] rgb;
    wire hs,vs;
    always #5 clk100=~clk100;
    cpu21_board_top #(.POINTER_SAMPLE_DIV(50)) dut (
        .clk100(clk100),.rst_n(rst_n),.irq_sw(3'b0),.go(keys[4]),
        .btnu(keys[3]),.btnd(keys[2]),.btnl(keys[1]),.btnr(keys[0]),
        .sw_flag(flag),.hid_sel(HID_SEL),.ps2_clk(ps2_clk),.ps2_data(ps2_data),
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
    wire [5:0] col = dut.disp_cursor[5:0];
    wire [4:0] row = dut.disp_cursor[12:8];
    wire [31:0] events = dut.u_cpu.u_mmio.evcnt_q;
    wire [31:0] cycles = dut.u_cpu.u_mmio.time_q;
    wire read_mouse = dut.u_cpu.u_mmio.mo_rd && dut.data_addr == 32'h1104;
    wire read_frame = dut.u_cpu.u_mmio.mo_rd && dut.data_addr == 32'h1118;
    integer irq2_count=0, nested=0, reads=0, writes=0;
    reg [31:0] last_data=0, last_pc=0, last_ir=0;
    reg [1:0] prev_irq=0;
    always @(posedge dut.clk_cpu) begin
        if (dut.irq_level==2 && prev_irq!=2) begin
            irq2_count <= irq2_count+1;
            if (prev_irq==1) nested <= nested+1;
        end
        prev_irq <= dut.irq_level;
        if (dut.fb_we) writes <= writes+1;
        if (read_mouse) begin
            reads <= reads+1;
            // Preserve the last movement / press across the all-zero release.
            if (dut.u_cpu.u_mmio.rdata_o!=0) begin
                last_data <= dut.u_cpu.u_mmio.rdata_o;
                last_pc <= dut.u_cpu.mem_pc_o;
                last_ir <= dut.u_cpu.mem_ir_o;
            end
        end
    end

    integer seq=0, target_x, target_y, button, rc, fd, word_idx;
    task fail;
        input [511:0] reason;
        begin
            $display("BRIDGE_ERROR seq=%0d %0s pc=%h cursor=%0d,%0d irq=%d",
                     seq,reason,dut.instr_addr,col,row,dut.irq_level);
            $finish;
        end
    endtask

    // The firmware polls REG_FRAME once per main/level loop in audio_tick().
    // Wait for the queue to drain and return to polling. This covers long flood
    // fills without depending on an ELF address, an arbitrary delay or heap data.
    task settle;
        integer polls, watchdog;
        begin
            polls=0;
            watchdog=0;
            while (polls<4) begin
                @(negedge dut.clk_cpu);
                if (dut.mouse_irq || dut.irq_level!={1'b0,dut.level_irq})
                    polls=0;
                else if (read_frame)
                    polls=polls+1;
                watchdog=watchdog+1;
                if (watchdog>1500000) fail("firmware not polling");
            end
        end
    endtask
    // Accelerated serial clock in simulation. Preserve setup, falling sampling
    // edge and hold time through the board's two synchronizer stages.
    task send_byte;
        input [7:0] d;
        integer i;
        reg [10:0] bits;
        begin
            bits={1'b1,~^d,d,1'b0};
            for(i=0;i<11;i=i+1) begin
                ps2_data=bits[i];
                repeat(2) @(negedge dut.clk_cpu);
                ps2_clk=0;
                repeat(3) @(negedge dut.clk_cpu);
                ps2_clk=1;
                repeat(2) @(negedge dut.clk_cpu);
            end
        end
    endtask

    task packet;
        input [7:0] dx, dy_up;
        input [1:0] buttons;
        integer old_events;
        begin
            old_events=events;
            send_byte({2'b00,dy_up[7],dx[7],2'b10,buttons});
            send_byte(dx);
            send_byte(dy_up);
            repeat(5) @(negedge dut.clk_cpu);
            if (events!==old_events+1) fail("PS/2 event missing");
            settle;
            if (events!==reads || !dut.u_cpu.u_mmio.fifo_empty)
                fail("mouse FIFO did not drain");
        end
    endtask

    function integer limit;
        input integer n;
        begin limit=(n>15)?15:((n< -15)?-15:n); end
    endfunction

    // Firmware consumes button packets before checking the motion fields.
    // Deliver movement and button edges separately, with 8 counts per cell.
    task point_and_click;
        integer dx, dy, prev_x, prev_y;
        begin
            if (target_x<0 || target_x>=40 || target_y<0 || target_y>=30 ||
                button<0 || button>2) fail("invalid mouse command");
            while (col!=target_x || row!=target_y) begin
                prev_x=col; prev_y=row;
                dx=limit(target_x-prev_x);
                dy=limit(target_y-prev_y);
                packet(dx*8,-dy*8,0);
                if (col!==prev_x+dx || row!==prev_y+dy)
                    fail("cursor did not reach requested cell");
            end
            if (button!=0) begin
                packet(0,0,button[1:0]);
                packet(0,0,0);
            end
        end
    endtask


    reg tracing=0;
    integer tr;
    always @(posedge dut.clk_cpu) if (tracing) begin
        $fwrite(tr,"%0d %h %h %h %h %h %h %h %h %b %b %b %h %h %h %b %b %d %d\n",
           cycles,dut.u_cpu.if_pc_o,dut.u_cpu.id_pc_o,dut.u_cpu.ex_pc_o,dut.u_cpu.mem_pc_o,dut.u_cpu.wb_pc_o,
           dut.u_cpu.mem_ir_o,dut.irq_level,dut.u_cpu.u_mmio.cnt_q,dut.mouse_irq,dut.ps2_valid,read_mouse,
           dut.u_cpu.u_mmio.rdata_o,dut.data_addr,dut.data_wdata,dut.data_wstrb,dut.fb_we,dut.ps2_clk,dut.ps2_data);
    end
    task click;
        input integer x,y,btn;
        begin target_x=x; target_y=y;button=btn;point_and_click; end
    endtask
    initial begin
        #2000;rst_n=1;settle;
        click(19,14,1);click(19,20,1);click(19,14,1);
        click(15,18,0);
        @(posedge dut.frame_tick); @(negedge dut.clk_cpu); #1;
        fork
            frame("before.rgb",3,12'h010);
            begin
                tr=$fopen("trace.txt","w");
                tracing=1;click(15,18,2);tracing=0;$fclose(tr);
                check(dut.fb[367][31:16]==16'h060a,"flag word");
                $display("PS2 flag confirmed VRAM 25be word=%h",dut.fb[367]);
            end
        join
        fork frame("flag.rgb",3,12'h009); click(15,18,1); join
        fork frame("protected.rgb",3,12'h009); click(15,18,2); join
        fork frame("clear.rgb",3,12'h010); click(15,10,1); join
        fork frame("easy21.rgb",3,12'h010); click(23,18,1); join
        fork frame("easy62.rgb",3,12'h010); begin click(15,12,1);click(17,12,1);click(18,12,1);end join
        fork frame("easy65.rgb",3,12'h010); begin click(21,12,1);click(21,14,1);click(23,11,1);end join
        fork frame("easy68.rgb",3,12'h010); begin click(23,10,1);click(22,10,1);end join
        fork frame("easy70.rgb",3,12'h010); click(21,10,1);join
        frame("win.rgb",3,0);
        check(dut.u_vga.won && dut.u_vga.opened==12'h071,"win");
        $display("PASS PS2 replay");
        $finish;
    end
    initial begin #220000000;check(0,"timeout");end
endmodule
