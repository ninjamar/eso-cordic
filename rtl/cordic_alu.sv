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



module alu #(
    parameter CORDIC_N = 'd6,
    parameter M = 3,
    parameter F = 10,
    localparam WIDTH = M + F

)(
    input logic clk,
    input logic rst, // rst also restarts computation
    input logic start,

    // Cordic is clocked but operations are not
    input logic [$clog2(4)-1:0] op, // 0 = cordic, 1 = add, 2 = sub, 3 = shift

    // Cordic
    input logic signed [WIDTH-1:0] cordic_x_in,
    input logic signed [WIDTH-1:0] cordic_y_in,
    input logic signed [WIDTH-1:0] cordic_z_in,
    input logic cordic_m, // m = 1: circular, m = 0: linear
    input logic cordic_w, // 0 = rotation, 1 = vectoring

    output logic signed [WIDTH-1:0] cordic_x_out,
    output logic signed [WIDTH-1:0] cordic_y_out,
    output logic signed [WIDTH-1:0] cordic_z_out,

    // Instr args
    input logic signed [WIDTH-1:0] op_in1,
    input logic signed [WIDTH-1:0] op_in2,
    output logic signed [WIDTH-1:0] op_out,

    // Status
    output busy::status_t status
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
    assign cordic_x_out = cordic_regs.x;
    assign cordic_y_out = cordic_regs.y;
    assign cordic_z_out = cordic_regs.z;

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
    
    logic d;
    assign d = cordic_w ? cordic_regs.y[WIDTH-1] : ~cordic_regs.z[WIDTH-1]; // d = 1 when z > 0. 
    
    logic signed [WIDTH-1:0] x_sh;
    logic signed [WIDTH-1:0] y_sh;
    logic signed [WIDTH-1:0] step;
    logic signed [WIDTH-1:0] x_add;
    logic signed [WIDTH-1:0] y_add;
    logic signed [WIDTH-1:0] z_add;


    // Only x shifter is actually wired up to operators
    assign x_sh = (op == 0 ? cordic_regs.x : op_in1) >>> (op == 0 ? cordic_regs.i : $unsigned(op_in2));
    assign y_sh = cordic_regs.y >>> cordic_regs.i;
    assign step = cordic_m ? $signed(atan_value) : $signed(WIDTH'(1 << F) >> cordic_regs.i);
    
    assign y_add = op == 0 ? (d ? cordic_regs.x - y_sh : cordic_regs.x + y_sh) : op_in1 + op_in2;
    // assign y_add = d ? cordic_regs.x - y_sh : cordic_regs.x + y_sh;

    assign x_add = op == 0 ? (~d ? cordic_regs.y - x_sh : cordic_regs.y + x_sh) : op_in1 - op_in2;
    assign z_add = d ? cordic_regs.z - step : cordic_regs.z + step;

    always_comb begin
        case (op)
            0: op_out = '0;
            // Add
            1: op_out = y_add;
            // Sub
            2: op_out = x_add;
            // Shift right
            3: op_out = x_sh;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            status <= busy::IDLE;
        end else if (status == busy::IDLE && start) begin // only start if not running (reset before)
            // TODO: Should rst drive both reset and start?
            case (cordic_m)
                1: begin // circular
                // TODO: are these options correct here
                // m = 0: linear, m = 1: vectoring
                    cordic_regs <= '{
                        x: cordic_w ? cordic_x_in : SCALE,
                        y: cordic_w ? cordic_y_in : 'sd0,
                        z: cordic_w ? 0 : cordic_z_in,
                        i: 0
                    };
                end
                0: begin // linear
                // TODO: Do I need gain compensation
                cordic_regs <= '{
                        x: cordic_x_in,
                        y: cordic_y_in,
                        z: cordic_z_in,
                        i: 0
                    }; 
                end
                default: ;
            endcase
            status <= busy::BUSY;
        end else if (status == busy::BUSY) begin
            /*
            Sign bit multiplcation truth table
            d, x, output
                1 1 0
                1 0 1
                0 1 1
                0 0 0
            use xor gate
            */
            cordic_regs.x <= cordic_m ? y_add : cordic_regs.x;
            // x = x - d * (y >> i)
            // y = y + d * (x >> i)
            cordic_regs.y <= x_add;
            // z = z - d * lut[i];
            cordic_regs.z <= z_add;

            cordic_regs.i <= cordic_regs.i + 1;
            if (cordic_regs.i + 1 == CORDIC_N) begin
                status <= busy::IDLE;
            end
        end
    end
endmodule

/*

Number format: Q3.10 so range [-pi, pi] can be included
- Q3.10 has max range [-4, 3.999]

Registers:
- x
- y
- z
- q

CPU ISA:
- ALU
    - CORDIC; m (1=circular, 0=linear), w (0=rotation, 1=vectoring) in instr
    - ADD (a, b)/SUB (a,b)/SHIFT (a,b)
- IMM (load immediate from instruction)
- MOV
- READ/WRITE (to/from addr from host; chip stalls)
- JMP/JZ (if zero)/JNZ (if not zero)/JN (if negative)/JNN (positive or 0)
*/