`timescale 1ns / 1ps
`default_nettype none
`ifdef SAOLEI_PIXEL
// Read the existing 40x30 character RAM during vertical blank. At 50 MHz
// the 600-word scan + 128-step progress bar take < 15 us of a 1440 us blank.
// No access to processor registers, the mine bitmap, or software addresses.
module cpu21_pixel_state #(
    parameter integer CLK_HZ = 50000000
) (
    input wire clk, reset, blank_start,
    output reg [9:0] fb_raddr_o,
    input wire [31:0] fb_word_i, cursor_i, led_i, seg_i,
    input wire level_i, flag_i, hid_i,
    output reg [2:0] scene,
    output reg [5:0] col,
    output reg [4:0] row,
    output reg won, lost, flag_mode, mouse_mode,
    output reg [15:0] elapsed,
    output reg [11:0] opened, remaining,
    output reg negative,
    output reg [7:0] progress,
    input wire [9:0] tile_addr,
    input wire tick,
    output reg [7:0] tile_pair
);
    localparam IDLE=0, COPY=1, TOTALS=2, DECIMAL=3;
    reg [1:0] phase, choice;
    reg [8:0] cells, goal, hidden, flags;
    reg [6:0] mines;
    reg [8:0] opened_binary, remaining_binary;
    reg [6:0] serial;
    reg [15:0] threshold;
    reg counting;
    wire [3:0] a=fb_word_i[3:0], b=fb_word_i[19:16];
    wire [1:0] num_hidden={1'b0,(a>=9 && a<=12)}+{1'b0,(b>=9 && b<=12)};
    wire [1:0] num_flags={1'b0,(a==10)}+{1'b0,(b==10)};
    wire [8:0] visible=(hidden<=cells) ? (cells-hidden) : 0;
    wire level_ready=level_i && (seg_i==10 || seg_i==40 || seg_i==99);

    (* ram_style="block" *) reg [7:0] snapshot[0:599];
    always @(posedge clk) begin
        if (phase==COPY) snapshot[fb_raddr_o] <= {b,a};
        if (tick) tile_pair <= snapshot[tile_addr];
    end

    // A seconds clock in the CPU domain. The displayed digits change only
    // between frames, independent of the slightly non-60-Hz VGA refresh.
    // Convert 0..511 using a constant table. All three decimal digits are
    // fetched together, avoiding a mixed-width BCD incrementer in synthesis.
    (* rom_style="distributed" *) reg [11:0] bcd[0:511];
    integer k;
    initial begin
        for (k=0;k<512;k=k+1)
            bcd[k]=256*(k/100)+16*((k/10)%10)+(k%10);
    end
    reg [26:0] divider;
    reg [5:0] seconds;
    reg [6:0] minutes;
    wire [11:0] sec_code=bcd[{3'b000,seconds}];
    wire [11:0] min_code=bcd[{2'b00,minutes}];
    wire [15:0] stopwatch={min_code[7:0],sec_code[7:0]};
    always @(posedge clk) begin
        if (reset || !level_ready) begin
            seconds<=0;
            minutes<=0;
            divider<=0;
        end else if (counting && !(minutes==99 && seconds==59)) begin
            if (divider==CLK_HZ-1) begin
                divider<=0;
                if (seconds==59) begin
                    seconds<=0;
                    minutes<=minutes+7'd1;
                end else seconds<=seconds+6'd1;
            end else divider<=divider+1'b1;
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            phase<=IDLE;
            scene<=1;
            choice<=1;
            fb_raddr_o<=0;
            col<=19; row<=20;
            won<=0; lost<=0; negative<=0;
            remaining<=0; opened<=0; progress<=0;
            elapsed<=0; counting<=0;
            flag_mode<=0; mouse_mode<=0;
        end else if (blank_start) begin
            phase<=COPY;
            fb_raddr_o<=0;
            col<=cursor_i[5:0]; row<=cursor_i[12:8];
            flag_mode<=flag_i; mouse_mode<=hid_i;
            won<=level_ready && led_i==32'hF00D;
            lost<=level_ready && led_i==32'hDEAD;
            elapsed<=stopwatch;
            hidden<=0; flags<=0;
            progress<=0; threshold<=0;
            if (!level_ready) begin
                scene<={1'b0,choice};
                cells<=0; goal<=0; mines<=0;
                counting<=0;
            end else if (seg_i==10) begin
                scene<=3; cells<=81; goal<=71; mines<=10;
            end else if (seg_i==40) begin
                scene<=4; cells<=256; goal<=216; mines<=40;
            end else begin
                scene<=5; cells<=480; goal<=381; mines<=99;
            end
        end else case (phase)
            COPY: begin
                if (scene<3) begin
                    // Yellow foreground at (row 14/16/18, column 19) marks
                    // the active difficulty in the C menu. Test the glyph too.
                    if (fb_word_i[26:24]==6) begin
                        case (fb_raddr_o)
                            289: if (fb_word_i[21:16]==16) begin choice<=0; scene<=0; end // A
                            329: if (fb_word_i[21:16]==28) begin choice<=1; scene<=1; end // M
                            369: if (fb_word_i[21:16]==16) begin choice<=2; scene<=2; end // A
                        endcase
                    end
                end else begin
                    hidden<=hidden+num_hidden;
                    flags<=flags+num_flags;
                end
                if (fb_raddr_o==599) phase<=TOTALS;
                else fb_raddr_o<=fb_raddr_o+1'b1;
            end
            TOTALS: begin
                // Covered, flagged, mine and explosion are the only non-open
                // cell glyphs. Frame bars and the return key are 14 and 15.
                opened_binary<=visible;
                negative<=flags>mines;
                remaining_binary<=(flags>mines) ? flags-mines : mines-flags;
                counting<=scene>=3 && visible!=0 && !won && !lost;
                serial<=0;
                phase<=DECIMAL;
            end
            DECIMAL: begin
                opened<=bcd[opened_binary];
                remaining<=bcd[remaining_binary];
                if (goal!=0 && progress<128 && threshold+goal<={opened_binary,7'b0}) begin
                    threshold<=threshold+goal;
                    progress<=progress+1'b1;
                end
                if (serial==127) phase<=IDLE;
                else serial<=serial+1'b1;
            end
            default: phase<=IDLE;
        endcase
    end
endmodule
`endif
`default_nettype wire
