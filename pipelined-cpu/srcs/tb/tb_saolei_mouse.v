`timescale 1ns/1ps
`default_nettype none
// Desktop mouse -> 3-byte PS/2 packets -> board pins. No writes to DUT state.
// Run with SAOLEI_ROM and saolei/desktop/drive.tcl. Coordinates are zero-based
// columns/rows of the 40 x 30 framebuffer (not pixels or cells of the minefield).
module tb_saolei_mouse;
    reg clk100=0, rst_n=0;
    reg ps2_clk=1, ps2_data=1;
    always #5 clk100=~clk100;

    cpu21_board_top #(.USE_PS2_MOUSE(1)) dut (
        .clk100(clk100), .rst_n(rst_n), .go(1'b0), .irq_sw(3'b000),
        .btnu(1'b0), .btnd(1'b0), .btnl(1'b0), .btnr(1'b0),
        .sw_flag(1'b0), .hid_sel(1'b1),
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
endmodule
`default_nettype wire
