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
    parameter CORDIC_N = 'd6,
    parameter M = 2,
    parameter F = 10,
    localparam WIDTH = M + F

)(
    input logic clk,
    input logic signed [WIDTH-1:0] angle,
    input logic rst
);
    localparam SCALE = WIDTH'(int'(1 / 1.646760 * (2**F)));

    typedef struct packed {
        // TODO: pre or post scale and what are implications
        // logic [WIDTH-1:0] scale; // 1 / gain
        logic signed [WIDTH-1:0] x;
        logic signed [WIDTH-1:0] y;
        logic signed [WIDTH-1:0] z;
        logic [WIDTH-1:0] i;
    } cordic_regs_t;
    
    cordic_regs_t cordic_regs;

    // LUT: i, 2^(-i), atan(2^(-i))
    // Generated using lut.py with N=6, Q2.10
    logic [WIDTH-1:0] atan_value;
    always_comb begin
        case (cordic_regs.i)
            'd0: atan_value = 12'd804;
            'd1: atan_value = 12'd475;
            'd2: atan_value = 12'd251;
            'd3: atan_value = 12'd127;
            'd4: atan_value = 12'd64;
            'd5: atan_value = 12'd32;
            default: atan_value = '0;
        endcase
    end
    
    logic stall = 0;


    logic d;
    assign d = ~cordic_regs.z[WIDTH-1]; // d = 1 when z > 0. 
    always_ff @(posedge clk) begin
        if (rst) begin
            cordic_regs <= '{
                x: SCALE,
                y: '0,
                z: angle, // todo: take in angle
                i: 0
            };
            stall <= 0;
        end else if (!stall) begin
            /*
            Sign bit multiplcation truth table
            d, x, output
                1 1 0
                1 0 1
                0 1 1
                0 0 0
            use xor gate
            */
            cordic_regs.x <= d ? cordic_regs.x - (cordic_regs.y >>> cordic_regs.i) : cordic_regs.x + (cordic_regs.y >>> cordic_regs.i);
            // x = x - d * (y >> i)
            // y = y + d * (x >> i)
            cordic_regs.y <= ~d ? cordic_regs.y - (cordic_regs.x >>> cordic_regs.i) : cordic_regs.y + (cordic_regs.x >>> cordic_regs.i);
            // z = z - d * lut[i];
            cordic_regs.z <= d ? cordic_regs.z - $signed(atan_value) : cordic_regs.z + $signed(atan_value);

            cordic_regs.i <= cordic_regs.i + 1;
            if (cordic_regs.i + 1 == CORDIC_N) begin
                stall <= 1;
            end
        end
    end
endmodule