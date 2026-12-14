`timescale 1ns / 1ps
// =============================================================================
// tb_saolei —— 没有 VGA 显示器时的"扫雷调试台"
//
// 做法：跑真实的板级顶层 cpu21_board_top（宏 SAOLEI_ROM = 扫雷程序），用 5 向按键
// 模拟鼠标（板上 BTNC = 左键、BTNU/D/L/R = 上下左右，R15=SW3 = 插旗模式），
// 定期把显存 2400 字节 dump 成文本；再由 saolei/tools/fb2png.py 按 cpu21_vga.v
// 里的 8x8 字库与 3 位调色板还原成 PNG —— 等价于给 VGA 画面"截图"。
//
// 编译（注意两个 -d 都要带 SAOLEI_ROM）：
//   xvlog -d SAOLEI_ROM -i srcs/board -i srcs/rtl srcs/rtl/*.v \
//         srcs/board/cpu21_board_top.v srcs/tb/tb_saolei.v
//   xelab -d SAOLEI_ROM -top tb_saolei -snapshot saolei_sim
//   xsim   saolei_sim -tclbatch run_all.tcl
//
// 说明：为了在仿真里按键快一点，通过参数把 cpu21_pointer 的去抖采样周期
// 从 50000 个 CPU 周期（1 ms @50 MHz）压到 50（1 us），这样每次"按键"只要几微秒
// 就能产生一个事件；上板时那个参数仍然是 50000，行为不变。
// =============================================================================

module tb_saolei;

    // ---- 板级顶层端口 ----
    reg         clk100 = 1'b0;
    reg         rst_n  = 1'b0;
    reg         go     = 1'b0;
    reg  [ 2:0] irq_sw = 3'b000;
    reg         btnu   = 1'b0;
    reg         btnd   = 1'b0;
    reg         btnl   = 1'b0;
    reg         btnr   = 1'b0;
    reg         sw_flag = 1'b0;

    wire [15:0] led;
    wire        led_we;
    wire [ 7:0] an;
    wire [ 6:0] seg;
    wire        dp;
    wire [ 3:0] vga_r, vga_g, vga_b;
    wire        vga_hs, vga_vs;

    // 100 MHz 参考时钟
    always #5 clk100 = ~clk100;

    cpu21_board_top #(
                        .POINTER_SAMPLE_DIV(50)      // 仿真里加速按键去抖（上板默认 50000）
                    ) dut (
                        .clk100  (clk100),
                        .rst_n   (rst_n),
                        .go      (go),
                        .irq_sw  (irq_sw),
                        .btnu    (btnu),
                        .btnd    (btnd),
                        .btnl    (btnl),
                        .btnr    (btnr),
                        .sw_flag (sw_flag),
                        .hid_sel (1'b0),
                        .mouse_speed (2'b00),
                        .led     (led),
                        .led_we  (led_we),
                        .an      (an),
                        .seg     (seg),
                        .dp      (dp),
                        .vga_r   (vga_r),
                        .vga_g   (vga_g),
                        .vga_b   (vga_b),
                        .vga_hs  (vga_hs),
                        .vga_vs  (vga_vs),
                        .ps2_clk (1'b1),
                        .ps2_data(1'b1)
                    );

    // （按键去抖已通过上面的 POINTER_SAMPLE_DIV(50) 参数加速，不用 defparam）

    // Only board pins are driven. RAM is read for the oracle, never written.
    // Symbols and idle-loop PCs are from the distributed 1354-word audio ROM.
    localparam MINES='h874, OPENED='h7bc, FLAGS='h7b8, STATE='h7b4,
               LOST='h8c8, HEAD='h8d0, TAIL='h8cc, DIFF='h7a8, IN_LEVEL=8;
    wire [4:0] row = dut.u_vga.cursor_i[12:8];
    wire [5:0] col = dut.u_vga.cursor_i[5:0];
    wire [31:0] pc = dut.u_cpu.ex_pc_o;
    integer events=0, nested=0, frames=0;
    always @(posedge dut.clk_cpu) begin
        if (dut.ptr_valid) events=events+1;
        if (dut.irq_level_q==1 && dut.irq_level==2) nested=nested+1;
        if (dut.px_tick && dut.u_vga.hx==799 && dut.u_vga.vy==524) frames=frames+1;
    end
    task check;
        input ok;
        input [511:0] what;
        begin
            if (ok!==1'b1) begin
                $display("FAIL %0s pc=%h irq=%d cursor=%d,%d state=%d opened=%d flags=%d lost=%d",
                         what,pc,dut.irq_level,row,col,dut.ram[STATE/4],dut.ram[OPENED/4],
                         dut.ram[FLAGS/4],dut.ram[LOST/4]);
                $finish;
            end
        end
    endtask
    initial begin
        #250000000;
        check(0,"timeout waiting for firmware");
    end
    task dump_fb;
        input [1023:0] fname;
        integer f,w,b;
        begin
            f=$fopen(fname,"w");
            check(f!=0,"open dump");
            $fwrite(f,"CURSOR %0d %0d\nCTRL 0x%02X\nFB 2400\n",row,col,dut.u_vga.ctrl_i[7:0]);
            for(w=0;w<600;w=w+1)
                for(b=0;b<4;b=b+1)
                    $fwrite(f,"%02X\n",dut.fb[w][b*8 +: 8]);
            $fclose(f);
        end
    endtask
    function [7:0] glyph;
        input integer r,c;
        begin glyph=dut.fb[r*20+c/2] >> ((c%2)*16); end
    endfunction
    function integer mine;
        input integer i;
        begin mine=(dut.ram[MINES/4+i/32] >> (i%32)) & 1; end
    endfunction
    // Synchronize on completed event processing instead of guessing flood-fill delays.
    task idle;
        begin
            @(negedge dut.clk_cpu);
            while (!((pc===32'h1424 || pc===32'h1310) &&
                     dut.ram[HEAD/4]===dut.ram[TAIL/4]))
                @(negedge dut.clk_cpu);
            check(dut.ram[LOST/4]==0,"software queue overflow");
        end
    endtask
    task press;
        input [4:0] keys;
        integer prev;
        begin
            prev=events;
            {go,btnu,btnd,btnl,btnr}=keys;
            #4000;
            {go,btnu,btnd,btnl,btnr}=0;
            #4000;
            idle;
            check(events==prev+1,"button event count");
        end
    endtask
    task move_to;
        input integer r,c;
        integer n;
        begin
            for(n=0;n<72 && (row!=r || col!=c);n=n+1)
                if(row>r) press(8);
                else if(row<r) press(4);
                else if(col>c) press(2);
                else press(1);
            check(row==r && col==c,"move");
        end
    endtask
    task menu;
        begin
            check(dut.ram[IN_LEVEL/4]==0 && dut.irq_level==0 && row==20 && col==19 &&
                  glyph(20,17)==34 && glyph(20,21)==35 && dut.led_data==1,"menu/URET");
        end
    endtask
    integer width_cells,height_cells,r0,c0,total,goal;
    task start_game;
        input integer difficulty,w,h,m;
        integer i,n,dr,dc;
        begin
            width_cells=w; height_cells=h; total=w*h; goal=total-m;
            r0=(30-h)/2; c0=(40-w)/2;
            if(dut.ram[DIFF/4]!=difficulty) begin
                move_to(14+difficulty*2,19);
                press(16);
                menu;
            end
            check(dut.ram[DIFF/4]==difficulty,"difficulty selection");
            press(16);
            check(dut.irq_level==1 && dut.ram[IN_LEVEL/4]==1 && dut.led_data==m &&
                  dut.ram[STATE/4]==0 && dut.ram[OPENED/4]==0 && dut.ram[FLAGS/4]==0 &&
                  row==r0+h/2 && col==c0+w/2,"level entry");
            for(i=0;i<total;i=i+1)
                check(glyph(r0+i/w,c0+i%w)==9,"covered board");
            if(difficulty==1) dump_fb("fb_01_level.txt");
            press(16);
            n=0;
            for(i=0;i<total;i=i+1) begin
                n=n+mine(i);
                dr=i/w-h/2; dc=i%w-w/2;
                if(dr>=-1 && dr<=1 && dc>=-1 && dc<=1)
                    check(!mine(i) && glyph(r0+i/w,c0+i%w)<=8,"first click protection");
            end
            check(n==m && dut.ram[STATE/4]==0 && dut.ram[OPENED/4]>=9,"mine count and flood fill");
            $display("START %0dx%0d mines=%0d first_open=%0d",w,h,n,dut.ram[OPENED/4]);
        end
    endtask
    task toggle;
        begin
            sw_flag=1; press(16); sw_flag=0;
        end
    endtask
    task win_game;
        integer r,c,i,j,a,b,adj;
        begin
            for(r=0;r<height_cells;r=r+1)
                for(j=0;j<width_cells;j=j+1) begin
                    c=(r%2==0)?j:width_cells-1-j;
                    i=r*width_cells+c;
                    if(dut.ram[STATE/4]==0 && glyph(r0+r,c0+c)==9) begin
                        move_to(r0+r,c0+c);
                        if(mine(i)) toggle;
                        else press(16);
                    end
                end
            check(dut.ram[STATE/4]==1 && dut.led_data=='hF00D &&
                  dut.ram[OPENED/4]==goal,"win");
            for(i=0;i<total;i=i+1) begin
                r=i/width_cells; c=i%width_cells;
                if(mine(i)) check(glyph(r0+r,c0+c)==10,"winning flag");
                else begin
                    adj=0;
                    for(a=r-1;a<=r+1;a=a+1)
                        for(b=c-1;b<=c+1;b=b+1)
                            if(a>=0 && b>=0 && a<height_cells && b<width_cells)
                                adj=adj+mine(a*width_cells+b);
                    check(glyph(r0+r,c0+c)==adj,"adjacent mine digit");
                end
            end
            $display("WIN opened=%0d/%0d checked_tiles=%0d flags_before_auto=%0d",dut.ram[OPENED/4],goal,total,dut.ram[FLAGS/4]);
        end
    endtask
    integer target;
    initial begin
        #2000; rst_n=1;
        idle; menu; dump_fb("fb_00_start.txt");
        start_game(1,16,16,40);
        dump_fb("fb_02_firstclick.txt");
        win_game;
        dump_fb("fb_13_after_sweep.txt");
        press(16); menu; dump_fb("fb_14_back_to_start.txt");
        start_game(0,9,9,10);
        for(target=0;target<total && !mine(target);target=target+1) begin end
        move_to(r0+target/width_cells,c0+target%width_cells);
        toggle;
        check(glyph(row,col)==10 && dut.ram[FLAGS/4]==1 && dut.led_data==9,"flag");
        press(16);
        check(glyph(row,col)==10 && dut.ram[STATE/4]==0,"flag blocks reveal");
        toggle;
        check(glyph(row,col)==9 && dut.ram[FLAGS/4]==0 && dut.led_data==10,"unflag");
        press(16);
        check(glyph(row,col)==12 && dut.ram[STATE/4]==2 && dut.led_data=='hDEAD,"loss");
        $display("LOSE flag, protected click, unflag and explosion verified");
        dump_fb("fb_15_lose.txt");
        press(16); menu;
        start_game(0,9,9,10);
        win_game; dump_fb("fb_easy_win.txt");
        press(16); menu;
        start_game(2,30,16,99);
        dump_fb("fb_16_hard.txt");
        win_game; dump_fb("fb_hard_win.txt");
        press(16); menu;
        start_game(1,16,16,40);
        move_to(r0-1,c0-1); press(16); menu;
        dump_fb("fb_final_menu.txt");
        if (frames!=dut.u_cpu.u_mmio.frame_q)
            $display("NOTE VGA and MMIO frame counts differ, check BGM tempo");
        check(nested>0 && dut.ram[LOST/4]==0,"IRQ2 during IRQ1");
        $display("PASS saolei WIN/LOSE/EXIT events=%0d nested=%0d lost=%0d frames=%0d MMIO_frames=%0d",
                 events,nested,dut.ram[LOST/4],frames,dut.u_cpu.u_mmio.frame_q);
        $finish;
    end
endmodule
