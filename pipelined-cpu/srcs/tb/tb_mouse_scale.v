`timescale 1ns/1ps
`default_nettype none
// Check synthesized arithmetic against an independent integer reference.
module tb_mouse_scale;
    reg clk=0, reset=1, enabled=0, motion=0;
    reg [1:0] speed=0;
    reg signed [7:0] dx=0,dy=0;
    wire signed [7:0] x,y;
    cpu21_mouse_scale dut (.clk(clk), .reset(reset), .speed(speed),
        .enabled(enabled), .motion(motion), .dx(dx), .dy(dy), .out_x(x), .out_y(y));
    always #10 clk=~clk;

    integer mode, divisor, i, j, rx, ry, ax, ay, ex, ey, checked=0;
    task step;
        input integer a,b;
        begin
            dx=a; dy=b; motion=1;
            ax=rx+a; ay=ry+b;
            ex=ax/divisor; ey=ay/divisor;
            rx=ax-ex*divisor; ry=ay-ey*divisor;
            #8;
            if (x!==ex[7:0] || y!==ey[7:0]) begin
                $display("FAIL mode=%b delta=%d,%d expected=%d,%d got=%d,%d",speed,dx,dy,ex,ey,x,y);
                $finish;
            end
            checked=checked+1;
            @(negedge clk);
        end
    endtask
    initial begin
        repeat(12) @(negedge clk);
        reset=0;
        for (mode=0;mode<4;mode=mode+1) begin
            case (mode)
                0: divisor=16;
                1: divisor=64;
                2: divisor=4;
                3: divisor=1;
            endcase
            speed=mode;
            motion=0;
            repeat(5) @(negedge clk);
            for (j=1-divisor;j<divisor;j=j+1)
                for (i=-128;i<128;i=i+1) begin
                    enabled=0; motion=0;
                    @(negedge clk);
                    enabled=1; rx=0; ry=0;
                    step(j,-j);
                    motion=0;
                    @(negedge clk);
                    step(i,-1-i);
                end
        end
        $display("PASS mouse netlist vectors=%0d",checked);
        $finish;
    end
endmodule
`default_nettype wire
