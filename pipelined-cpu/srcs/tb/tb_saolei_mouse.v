`timescale 1ns/1ps
`default_nettype none
// Desktop mouse -> 3-byte PS/2 packets -> board pins. No writes to DUT state.
// Run with SAOLEI_ROM and saolei/desktop/drive.tcl. Coordinates are zero-based
// columns/rows of the 40 x 30 framebuffer (not pixels or cells of the minefield).
module tb_saolei_mouse;
    reg clk100=0, rst_n=0;
    reg ps2_clk=1, ps2_data=1;
    reg [1:0] speed=2'b11; // desktop maps absolute coordinates using 8 counts/cell
    always #5 clk100=~clk100;

    cpu21_board_top #(.USE_PS2_MOUSE(1)) dut (
        .clk100(clk100), .rst_n(rst_n), .go(1'b0), .irq_sw(3'b000),
        .btnu(1'b0), .btnd(1'b0), .btnl(1'b0), .btnr(1'b0),
        .sw_flag(1'b0), .hid_sel(1'b1), .mouse_speed(speed),
        .music_volume(2'b00), .effect_volume(2'b00),
        .ps2_clk(ps2_clk), .ps2_data(ps2_data)
    );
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

    task send_report;
        input [7:0] dx, dy_up;
        input [1:0] buttons;
        begin
            send_byte({2'b00,dy_up[7],dx[7],2'b10,buttons});
            send_byte(dx);
            send_byte(dy_up);
            repeat(5) @(negedge dut.clk_cpu);
        end
    endtask

    task report_packet;
        input [7:0] dx, dy_up;
        input [1:0] buttons;
        begin
            send_report(dx,dy_up,buttons);
            settle;
            if (events!==reads || !dut.u_cpu.u_mmio.fifo_empty)
                fail("mouse FIFO did not drain");
        end
    endtask

    task packet;
        input [7:0] dx, dy_up;
        input [1:0] buttons;
        integer old_events;
        begin
            old_events=events;
            report_packet(dx,dy_up,buttons);
            if (events!==old_events+1) fail("PS/2 event missing");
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

    task snapshot;
        begin
            fd=$fopen("frame.tmp","w");
            if (fd==0) fail("cannot open output");
            $fwrite(fd,"V1 %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d\n",
                    seq,col,row,dut.disp_ctrl,dut.irq_level,dut.led_data,dut.seg_data,
                    cycles,events,dut.ps2_rx_count,reads,irq2_count,nested,writes,
                    last_pc,last_ir,last_data,dut.instr_addr);
            for (word_idx=0;word_idx<600;word_idx=word_idx+1)
                $fwrite(fd,"%08h\n",dut.fb[word_idx]);
            $fclose(fd);
            $stop;
        end
    endtask
`ifdef CHECK_MOUSE_SPEED
    integer flags_on=0, flags_off=0, wins=0, hits=0;
    always @(posedge dut.clk_cpu) begin
        case (dut.u_sound.cue)
            1: flags_on=flags_on+1;
            2: flags_off=flags_off+1;
            3: wins=wins+1;
            4: hits=hits+1;
        endcase
    end
    integer mine_index, old_reads;
    integer held_clicks=0;
    // Two genuine clicks separated by only one release report.
    task check_quick_clicks;
        integer mode, start_reads;
        begin
            for (mode=0;mode<4;mode=mode+1) begin
                speed=mode;
                repeat(5) @(negedge dut.clk_cpu);
                start_reads=reads;
                send_report(0,0,2);
                send_report(1,1,2);
                send_report(0,0,0);
                send_report(0,0,2);
                send_report(-1,-1,2);
                send_report(0,0,0);
                settle;
                // Two presses plus two releases, without either held report.
                if (reads!==start_reads+4 || dut.led_data!==40 || dut.ram['h7b8/4]!==0)
                    fail("quick separate right clicks lost or repeated");
            end
            $display("PASS consecutive right clicks at all four speeds");
        end
    endtask
    task held_click;
        input [1:0] buttons;
        integer before_reads, before_bytes;
        begin
            before_reads=reads;
            before_bytes=dut.ps2_rx_count;
            // No firmware wait between reports. Exercise a busy game loop and
            // a stationary hold, then movement while still holding after redraw.
            send_report(0,0,buttons);
            send_report(0,0,buttons);
            send_report(1,-1,buttons);
            send_report(-1,1,buttons);
            settle;
            report_packet(8,8,buttons);
            if (dut.ps2_rx_count!==before_bytes+15) fail("missing PS/2 bytes");
            if (reads!==before_reads+1) fail("one hold must produce one click");
            packet(0,0,0);
            if (dut.u_cpu.u_mmio.evcnt_q!==reads) fail("queued input after release");
            held_clicks=held_clicks+1;
        end
    endtask
    task move_only;
        input integer x,y;
        begin
            target_x=x; target_y=y; button=0;
            point_and_click;
        end
    endtask
    task check_all_clicks;
        integer k;
        begin
            speed=2'b11;
            move_only(19,18);
            held_click(1);
            if (dut.level_irq || row!==20 || dut.ram['h7a8/4]!==2) fail("difficulty auto-start");
            held_click(1);
            if (!dut.level_irq || dut.led_data!==99 || dut.ram['h7bc/4]!==0)
                fail("start also opened a cell");
            move_only(4,6);
            held_click(1);
            if (dut.level_irq || row!==20 || col!==19) fail("back arrow restarted game");
            $display("PASS difficulty, start and return arrow");
            move_only(19,14);
            held_click(1);
            held_click(1);
            if (!dut.level_irq || dut.led_data!==10 || dut.ram['h7bc/4]!==0) fail("easy start");
            held_click(2);
            if (dut.led_data!==9) fail("held flag");
            held_click(1);
            if (dut.ram['h7bc/4]!==0 || dut.led_data!==9) fail("protected tile");
            held_click(2);
            if (dut.led_data!==10) fail("held unflag");
            held_click(1);
            if (dut.ram['h7bc/4]===0) fail("no reveal");
            for (k=0;k<81;k=k+1)
                if (dut.ram['h7b4/4]==0 && !dut.ram['h874/4+k/32][k%32]) begin
                    move_only(15+k%9,10+k/9);
                    held_click(1);
                end
            if (!dut.level_irq || dut.led_data!==32'hf00d || dut.ram['h7bc/4]!==71)
                fail("held click dismissed victory");
            held_click(1);
            if (dut.level_irq || row!==20 || col!==19) fail("win return restarted game");
            $display("PASS protected tile, reveal, win and return held_clicks=%0d",held_clicks);
        end
    endtask
    task check_loss_click;
        begin
            speed=2'b11;
            packet(0,0,1);
            packet(0,0,0);
            // Same ROM map as tb_saolei. Observe the generated board, never write it.
            mine_index=0;
            while (mine_index<256 && !dut.ram['h874/4+mine_index/32][mine_index%32])
                mine_index=mine_index+1;
            if (mine_index>=256) fail("no mine on normal board");
            target_x=12+mine_index%16;
            target_y=7+mine_index/16;
            button=0;
            point_and_click;
            packet(0,0,1);
            if (dut.led_data!==32'hdead || !dut.level_irq) fail("did not hit a mine");
            old_reads=reads;
            report_packet(1,0,1);
            $display("LOSS hold led=%h level=%b extra_reads=%0d",dut.led_data,dut.level_irq,reads-old_reads);
            if (dut.led_data!==32'hdead || !dut.level_irq) fail("held left dismissed loss");
            report_packet(0,0,1);
            if (reads!==old_reads) fail("held button reached MMIO twice");
            packet(0,0,0);
            if (dut.led_data!==32'hdead || !dut.level_irq) fail("release dismissed loss");
            packet(8,-8,0);
            if (dut.led_data!==32'hdead || !dut.level_irq) fail("motion dismissed loss");
            packet(0,0,1);
            if (dut.level_irq || dut.led_data!==1) fail("fresh click did not return to menu");
            report_packet(2,1,1);
            if (dut.level_irq || col!==19 || row!==20) fail("return click started new game");
            packet(0,0,0);
            $display("PASS loss hold, release, fresh click and menu protection");
        end
    endtask
    // Slow settings can require more than one signed byte of travel.
    task travel;
        input integer distance, xdir, ydir;
        integer left, chunk;
        begin
            left=distance;
            while (left>0) begin
                chunk=(left>127)?127:left;
                packet(chunk*xdir,chunk*ydir,0);
                left=left-chunk;
            end
        end
    endtask
    task check_speed;
        input [1:0] mode;
        input integer counts;
        integer i;
        begin
            speed=mode;
            repeat(5) @(negedge dut.clk_cpu);
            // One count per packet. Neither axis may move early.
            for (i=1;i<counts;i=i+1) begin
                packet(1,1,0);
                if (col!==19 || row!==20) fail("positive motion reached a cell too soon");
            end
            packet(1,1,0);
            if (col!==20 || row!==19) fail("fine motion lost");
            travel(counts-1,-1,-1);
            if (col!==20 || row!==19) fail("negative motion reached a cell too soon");
            packet(-1,-1,0);
            if (col!==19 || row!==20) fail("reverse motion lost");
            travel(counts,-1,1);
            if (col!==18 || row!==19) fail("diagonal motion");
            travel(counts,1,-1);
            if (col!==19 || row!==20) fail("return to origin");
            $display("PASS speed SW5_SW4=%b counts=%0d",mode,counts);
        end
    endtask
    initial begin
        #2000; rst_n=1;
        settle;
        check_speed(2'b00,128);
        check_speed(2'b01,512);
        check_speed(2'b10,32);
        check_speed(2'b11,8);
        speed=2'b01;
        packet(63,-63,0);
        speed=2'b00;
        packet(127,-127,0);
        if (col!==19 || row!==20) fail("old fractional motion leaked after speed change");
        packet(-127,127,0);
        packet(0,0,1);
        packet(0,0,0);
        if (!dut.level_irq) fail("left click did not start game");
        packet(0,0,2);
        if (last_data!==32'h00020000) fail("right button corrupted");
        old_reads=reads;
        report_packet(1,0,2);
        report_packet(-1,1,2);
        if (reads!==old_reads || dut.led_data!==39) fail("held right toggled flag");
        packet(0,0,0);
        if (events!==reads) fail("packet lost");
        $display("PASS mouse speed regression packets=%0d",events);
        packet(0,0,2);
        packet(0,0,0);
        if (dut.led_data!==40) fail("fresh right did not clear flag");
        $display("PASS right hold and unflag");
        check_quick_clicks;
        check_loss_click;
        check_all_clicks;
        if (flags_on!=6 || flags_off!=6 || wins!=1 || hits!=1)
            fail("unexpected flag, unflag, win or hit audio count");
        $display("PASS audio events flag=%d unflag=%d win=%d mine=%d",flags_on,flags_off,wins,hits);
        $display("PASS mouse button regression");
        $finish;
    end
`else
    initial begin
        #2000; rst_n=1;
        settle;
        snapshot;
        forever begin
            @(negedge dut.clk_cpu);
            fd=$fopen("input.dat","r");
            if (fd==0) fail("cannot open input");
            rc=$fscanf(fd,"%d %d %d %d",seq,target_x,target_y,button);
            $fclose(fd);
            if (rc!=4) fail("bad input");
            point_and_click;
            snapshot;
        end
    end
`endif
endmodule
`default_nettype wire
