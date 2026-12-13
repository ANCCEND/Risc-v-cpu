`timescale 1ns / 1ps
`default_nettype none
`ifdef SAOLEI_PIXEL
// Pixel-art scanout. Map -> shared 8x8 patterns -> RGB444 palette. The
// pipeline advances only on pixel enables; sync, blanking and cursor follow
// the same delays as RGB. The CPU, its data bus and the ROM are unchanged.
module cpu21_saolei_video #(
    parameter integer CLK_HZ=50000000
) (
    input wire clk, reset, tick,
    output wire [9:0] fb_raddr_o,
    input wire [31:0] fb_word_i, ctrl_i, cursor_i,
    input wire [31:0] led_i, seg_i,
    input wire level_i, flag_i, hid_i,
    output reg [3:0] vga_r,vga_g,vga_b,
    output reg vga_hs,vga_vs,frame_tick_o,
    output wire [127:0] report_o
);
    reg [9:0] hx,vy;
    wire de=(hx<640 && vy<480);
    wire hs=!(hx>=656 && hx<752);
    wire vs=!(vy>=490 && vy<492);
    wire frame_end=hx==799 && vy==524;
    wire blank_start=tick && hx==0 && vy==480;
    always @(posedge clk) begin
        if (reset) begin hx<=0; vy<=0; end
        else if (tick) begin
            if (hx==799) begin
                hx<=0;
                vy<=(vy==524) ? 0 : vy+1'b1;
            end else hx<=hx+1'b1;
        end
    end
    wire [2:0] scene;
    wire [5:0] col;
    wire [4:0] row;
    wire won,lost,negative,mouse_mode,flag_mode;
    wire [15:0] elapsed;
    wire [11:0] opened,remaining;
    wire [7:0] progress,tile_pair;
    wire [9:0] tile_addr;
    cpu21_pixel_state #(.CLK_HZ(CLK_HZ)) state (
        .clk(clk),.reset(reset),.tick(tick),.blank_start(blank_start),
        .fb_raddr_o(fb_raddr_o),.fb_word_i(fb_word_i),.cursor_i(cursor_i),
        .led_i(led_i),.seg_i(seg_i),.level_i(level_i),.hid_i(hid_i),.flag_i(flag_i),
        .scene(scene),.col(col),.row(row),.won(won),.lost(lost),
        .flag_mode(flag_mode),.mouse_mode(mouse_mode),
        .elapsed(elapsed),.opened(opened),.remaining(remaining),
        .negative(negative),.progress(progress),.tile_addr(tile_addr),.tile_pair(tile_pair)
    );

    // The firmware addresses a centered 40x30 logical grid. The screen uses
    // larger cells and retains an addressable one-cell perimeter for return.
    wire game=scene>=3;
    wire easy=scene==3;
    wire hard=scene==5;
    wire [5:0] c0=easy ? 15 : hard ? 5 : 12;
    wire [4:0] r0=easy ? 10 : 7;
    wire [5:0] cols=easy ? 9 : hard ? 30 : 16;
    wire [4:0] rows=easy ? 9 : 16;
    wire [9:0] x0=easy ? 176 : hard ? 20 : 160;
    wire [9:0] x1=640-x0;
    wire [9:0] y0=easy ? 120 : 104;
    wire [9:0] y1=easy ? 408 : 424;
    wire [4:0] end_px=easy ? 31 : 19;
    wire in_x=(hx>=x0 && hx<x1);
    wire in_y=(vy>=y0 && vy<y1);
    reg [4:0] sx,sy,cx;
    reg [3:0] cy;
    always @(posedge clk) begin
        if (reset) begin sx<=0; sy<=0; cx<=0; cy<=0; end
        else if (tick) begin
            if (!in_x) begin sx<=0; cx<=0; end
            else if (sx==end_px) begin sx<=0; cx<=cx+1'b1; end
            else sx<=sx+1'b1;
            if (hx==799) begin
                if (!in_y) begin sy<=0; cy<=0; end
                else if (sy==end_px) begin sy<=0; cy<=cy+1'b1; end
                else sy<=sy+1'b1;
            end
        end
    end
    wire [5:0] gx=c0+cx;
    wire [4:0] gy=r0+cy;
    assign tile_addr=gy*10'd20+gx[5:1];

    // Focus ring also follows the cursor around the outside of the board.
    wire hover_x=in_x ? gx==col :
        (col==c0-1 && hx>=x0-16 && hx<x0) || (col==c0+cols && hx>=x1 && hx<x1+14);
    wire hover_y=in_y ? gy==row :
        (row==r0-1 && vy>=y0-16 && vy<y0) || (row==r0+rows && vy>=y1 && vy<y1+8);
    wire [4:0] ux=in_x ? sx : (hx<x0 ? hx+16-x0 : hx-x1);
    wire [4:0] uy=in_y ? sy : (vy<y0 ? vy+16-y0 : vy-y1);
    wire [4:0] xmax=in_x ? end_px : (hx<x0 ? 15 : 13);
    wire [4:0] ymax=in_y ? end_px : (vy<y0 ? 15 : 7);
    wire rim=ux==0 || uy==0 || ux==xmax || uy==ymax;
    wire inner=ux<=2 || uy<=2 || ux>=xmax-2 || uy>=ymax-2;
    wire cursor_on=game && !won && !lost && ctrl_i[0] && hover_x && hover_y;
    wire [9:0] mx=hx-{col,4'd0};
    wire [9:0] my=vy-{row,4'd0};
    wire focus_row=(row==14 || row==16 || row==18) && vy[8:4]==row;
    wire start_focus=(row==20 && col>=17 && col<=22);
    wire marker=!game && ((focus_row && hx>=170 && hx<=179 &&
                     (vy[3:0]>=hx-170 && vy[3:0]+hx<186)) ||
                     (start_focus && hx>=255 && hx<266 && vy>=323 && vy<344 &&
                     vy-323>=hx-255 && vy+hx<599));
    wire pointer=!game && !start_focus && ctrl_i[0] && mx>=5 && mx<=15 &&
                 my>=3 && my<=15 && mx-5<=my-3;
    wire edge_ptr=mx==5 || my==15 || mx-5==my-3;
    wire meter=game && !won && !lost && vy>=454 && vy<458 &&
               hx>=344 && hx<344+progress;
    reg [2:0] paint;
    always @* begin
        paint=0;
        if (meter) paint=1;
        if (marker) paint=2;
        if (pointer) paint=edge_ptr ? 3 : 4;
        if (cursor_on && inner) paint=rim ? 3 : 5;
    end

    // Fully static map entries for scenery, text, and beveled controls.
    // HUD patches use the same map/atlas read port. See make_art.py.
    localparam [14:0] CELLS=28800, DIGITS=29824, ENDING=29876, BADGES=30196;
    wire [6:0] tx=hx[9:3];
    wire [5:0] ty=vy[8:3];
    wire [14:0] base_addr=scene*15'd4800 + ty*15'd80 + tx;
    reg [14:0] map_in;
    reg [3:0] digit;
    always @* begin
        digit=15;
        if (game && vy>=72 && vy<88) begin
            case (hx[9:4])
                11: digit=(negative && remaining[11:8]!=0) ? 10 : 11;
                12: digit=(remaining[11:8]!=0) ? remaining[11:8] : negative ? 10 : 11;
                13: digit=remaining[7:4];
                14: digit=remaining[3:0];
                25: digit=elapsed[15:12];
                26: digit=elapsed[11:8];
                27: digit=12;
                28: digit=elapsed[7:4];
                29: digit=elapsed[3:0];
            endcase
        end
        if (game && vy>=436 && vy<452 && !won && !lost) begin
            case (hx[9:4])
                21: digit=(opened[11:8]!=0) ? opened[11:8] : 11;
                22: digit=(opened[11:4]!=0) ? opened[7:4] : 11;
                23: digit=opened[3:0];
            endcase
        end
        map_in=base_addr;
        if (vy>=8 && vy<24 && hx>=320 && hx<512)
            map_in=BADGES+(hx>=416 ? 48 : 0)+
                   ((hx>=416 ? mouse_mode : flag_mode) ? 24 : 0)+
                   (vy>=16 ? 12 : 0)+tx-(hx>=416 ? 52 : 40);
        else if ((won || lost) && vy>=432 && vy<464 && hx>=160 && hx<480)
            map_in=ENDING+(lost ? 160 : 0)+(ty-54)*40+tx-20;
        else if (digit!=15)
            map_in=DIGITS+{digit,2'b0}+(vy>=436 ? ((vy>=444)?2:0) : ((vy>=80)?2:0))+hx[3];
    end
    wire [2:0] digit_y=(vy>=436) ? (vy[2:0]-3'd4) : vy[2:0];

    (* rom_style="block" *) reg [11:0] tile_map[0:32767];
    // One packed row per word. This matches the depth of the map memory
    // and keeps synthesis from optimizing a 262144-entry byte ROM.
    (* rom_style="block" *) reg [63:0] atlas[0:32767];
    (* rom_style="distributed" *) reg [11:0] palette[0:255];
    initial begin
        $readmemh("pixel_map.mem",tile_map);
        $readmemh("pixel_atlas.mem",atlas);
        $readmemh("pixel_palette.mem",palette);
    end

    reg [14:0] map0;
    reg board0,large0,checker0,odd0;
    reg [3:0] quadrant0;
    reg [5:0] offset0,offset1;
    reg [11:0] pattern1;
    reg [63:0] tile_row2;
    reg [2:0] lane2;
    wire [7:0] index2=tile_row2[{lane2,3'b000} +: 8];
    wire [3:0] glyph0=odd0 ? tile_pair[7:4] : tile_pair[3:0];
    wire [14:0] addr0=board0 ? CELLS+{large0,checker0,glyph0,quadrant0} : map0;
    reg [2:0] ink0,ink1,ink2;
    reg [3:0] sync0,sync1,sync2;
    reg de3;
    reg [11:0] rgb2;
    always @* begin
        case (ink2)
            1: rgb2=12'h198;
            2: rgb2=12'hf63;
            3: rgb2=12'h123;
            4: rgb2=12'hfff;
            5: rgb2=12'hfe4;
            default: rgb2=palette[index2];
        endcase
    end
    always @(posedge clk) if (tick) begin
        map0<=map_in;
        board0<=game && in_x && in_y;
        large0<=easy;
        checker0<=cx[0]^cy[0];
        odd0<=gx[0];
        quadrant0<={sy[4:3],sx[4:3]};
        offset0<=game && in_x && in_y ? {sy[2:0],sx[2:0]} :
                  {(digit!=15 ? digit_y : vy[2:0]),hx[2:0]};
        pattern1<=tile_map[addr0];
        offset1<=offset0;
        tile_row2<=atlas[{pattern1,offset1[5:3]}];
        lane2<=offset1[2:0];
        ink0<=paint; ink1<=ink0; ink2<=ink1;
    end
    always @(posedge clk) begin
        if (reset) begin
            sync0<=4'b0110; sync1<=4'b0110; sync2<=4'b0110;
            {vga_r,vga_g,vga_b}<=0;
            vga_hs<=1; vga_vs<=1; de3<=0; frame_tick_o<=0;
        end else begin
            frame_tick_o<=0;
            if (tick) begin
                sync0<={frame_end,hs,vs,de}; sync1<=sync0; sync2<=sync1;
                {frame_tick_o,vga_hs,vga_vs,de3}<=sync2;
                {vga_r,vga_g,vga_b}<=sync2[0] ? rgb2 : 12'h000;
            end
        end
    end

    // A frame fingerprint of the actual registered RGB outputs in scan order.
    // Not used to drive video. Stripped by synthesis when report_o is unconnected.
    reg [31:0] signature,digest;
    reg [15:0] frame_number;
    always @(posedge clk) begin
        if (reset) begin
            digest<=32'hffff_ffff; signature<=0; frame_number<=0;
        end else if (frame_tick_o) begin
            signature<=digest;
            frame_number<=frame_number+1'b1;
            digest<=32'hffff_ffff;
        end else if (tick && de3)
            digest<={digest[30:0],1'b0} ^ (digest[31] ? 32'h04c1_1db7 : 0) ^
                    {20'b0,vga_r,vga_g,vga_b};
    end
    assign report_o={8'ha7,scene,won,lost,flag_mode,mouse_mode,negative,
                     2'b0,col,3'b0,row,4'b0,opened,4'b0,remaining,
                     frame_number,elapsed,signature};
endmodule
`endif
`default_nettype wire
