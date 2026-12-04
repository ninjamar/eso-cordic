/*
ESO-CORDIC CPU

A small, esoteric cpu with cordic as the main arithmetic unit. Designed to fit
on 1 TinyTapeout tile (~= 1000 gates), the CPU uses fixed point arithmetic in
the Q-format to store numbers.

Q-format (fixed point):
    - 6.5 = 4 + 2 + 0.5 = 2^2 + 2^1 + 2^-2
    - Computer just sees the 8 bits: 01101000. As a whole number this is 104.
    - As 4 bits are after the decimal point, divide by 2^4 = 16. 104 / 16 = 6.5
    - Qm.F means: m is the number of bits before the point, and F is the number
    of bits after. For the example, it's Q4.4.
    - For signed: there's no agreed upon convention if the sign bit is included
    in m. For this project, sign bit **is included**.
Q-format operations:
    - addition: A + B if same F
    - subtraction: A - B if same F
    - multiplication: (A x B) >> f // requires double sized intermediate
    - division: (A << F) x B  // requires double sized intermediate
    - float to fixed: fixed = round(float * 2^F) // round to nearest integer
    - fixed to float: float = fixed / 2^F

In this project, the Q format Q4.4 is used.
*/



module cpu #(
    parameter CORDIC_N = 8,
    parameter M = 8,
    parameter F = 8
)(
    input logic clk,
    input logic rst
);
    localparam WIDTH = M + F;
    // TODO: Compute lookup table in rust script and then read from memory
    // because synthesizer tool might have different results and stuff
    typedef logic signed [CORDIC_N-1:0][1:0][WIDTH-1:0] lut_t;
    function automatic lut_t init_cordic_lut();
        lut_t lut;
        real p;
        for (int i = 0; i < CORDIC_N; i++) begin
            // p = real'(2) ** (-real'(i)); // bit shifted on fly
            lut[i] = '{WIDTH'(i), WIDTH'(int'($atan(real'(2 << i)) * (2**F)))};
        end
        return lut;
    endfunction
    
    function automatic [WIDTH-1:0] scale();
        return WIDTH'(int'(1 / 1.646760 * (2**F)));
    endfunction

    typedef struct packed {
        lut_t lut;
        // TODO: pre or post scale and what are implications
        // logic [WIDTH-1:0] scale; // 1 / gain
        logic signed [WIDTH-1:0] x;
        logic signed [WIDTH-1:0] y;
        logic signed [WIDTH-1:0] z;
    } cordic_regs_t;
    
    cordic_regs_t cordic_regs;

    logic [WIDTH-1:0] row;


    always_ff @(posedge clk) begin
        if (rst) begin
            cordic_regs <= '{
                lut: init_cordic_lut(),
                x: scale(),
                y: '0,
                z: '0
            };
            row <= 0;
        end else begin
            /*
            Sign bit multiplcation truth table
            d, x, output
                1 1 0
                1 0 1
                0 1 1
                0 0 0
            use xor gate
            */
            logic d =
            x <= x - (d ^ x) 
            row <= row + 1;
        end
    end
endmodule