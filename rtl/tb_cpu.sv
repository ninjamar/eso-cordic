module tb_cpu;
    localparam N = 6;
    localparam M = 2;
    localparam F = 10;
    localparam WIDTH = M + F;

    logic clk = 0;
    logic rst = 0;
    logic signed [WIDTH-1:0] angle = WIDTH'(int'(0.785398163397 * (2**F)));

    cpu #(
        .CORDIC_N(N /* default 'd6 */),
        .M       (M /* default 2 */),
        .F       (F)
    ) dut (
        .clk  (clk),
        .angle(angle),
        .rst  (rst)
    );

    always #5 clk = ~clk;
    initial begin
        $dumpfile("waveforms/cpu.fst");
        $dumpvars(3, dut);  // depth 2

        $display("Starting CPU");
        @(posedge clk);
        rst = 1; 
        @(posedge clk);
        rst = 0;
        repeat (100) @(posedge clk);
        $display("x=%d, y=%d", dut.cordic_regs.x, dut.cordic_regs.y);
        $finish;
    end
endmodule