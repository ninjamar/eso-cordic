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
        - Add: (m=0,w=0,x=b,y=a, z>=0, i0=0, n=1). result = y
        - Sub: (m=0,w=0,x=b,y=a, z<0 , i0=0, n=1). result = y
        - Shift (m=0, w=0,x=a,y=0, z>=0, i0=n, n=1). result = y 
- IMM (load immediate from instruction)
- MOV
    - Cordic (m=0,w=0,x=a,y=0,z>=0,i0=0,n=1). result=y
- READ/WRITE (to/from addr from host; chip stalls)
- JMP/JZ (if zero)/JNZ (if not zero)/JN (if negative)/JNN (positive or 0)

As many operations as possible run via some sort of CORDIC inputs
*/



module cpu #(
    parameter M = 3,
    parameter F = 10,
    localparam WIDTH = M + F
)(
    input logic clk,
    input logic rst // rst also restarts computation
);
    localparam SCALE = WIDTH'(int'(1 / 1.646760 * (2**F)));

    typedef struct packed {
        // Normal registers for CORDIC
        logic signed [WIDTH-1:0] x;
        logic signed [WIDTH-1:0] y;
        logic signed [WIDTH-1:0] z;
        // Address register
        logic signed [WIDTH-1:0] q;
    } regs_in_t;
    
    typedef struct packed {
        regs_in_t ext;
        logic [WIDTH-1:0] atan_value;
        logic [WIDTH-1:0] i;
    } regs_t;

    regs_t regs;

    logic [15:0] instr; // TODO: Read from SPI

    typedef enum logic [2:0] {IDLE, FETCH, DECODE, EXECUTE, WRITE} state_t;
    typedef struct packed {
        state_t state;
        logic stall;
    } ctrl_t;
    ctrl_t ctrl;

    regs_t regs_next;
    ctrl_t ctrl_next;
    always_comb begin
        regs_next = regs;
        ctrl_next = ctrl;

        // LUT: i, 2^(-i), atan(2^(-i))
        // Generated using lut.py with N=6, Q2.10
        case (regs_next.i)
            'd0: regs_next.atan_value = 12'd804;
            'd1: regs_next.atan_value = 12'd475;
            'd2: regs_next.atan_value = 12'd251;
            'd3: regs_next.atan_value = 12'd127;
            'd4: regs_next.atan_value = 12'd64;
            'd5: regs_next.atan_value = 12'd32;
            default: regs_next.atan_value = '0;
        endcase
        case (ctrl.state)
            IDLE: ctrl_next.state = FETCH;
            FETCH: begin
               // TODO: Read memory from SPI
               // Read from mem to instr (2x 8 bit read)
            end
            DECODE: begin
                // TODO: Decode instr
                case (instr[15:13])
                    'b000: begin
                        // CORDIC
                            
                     end
                    'b001: begin
                        
                    end 
                    'b010: begin
                        
                    end 
                    'b011: begin
                        
                    end 
                    'b100: begin
                        
                    end
                    'b101: begin
                        
                    end
                    'b110: begin
                        
                    end
                    'b111: begin
                        
                    end
                    // TODO: Does systemverilog lint /tool have a way to check if default is needed as case is already exhastuive 
                    default: ;
                endcase
            end
            EXECUTE: begin
                // TODO: Execute
            end
            WRITE: begin
                // TODO: Write memory to SPI
            end
        endcase
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            ctrl.state <= IDLE;
            ctrl.stall <= 0;
        end else if (!ctrl.stall) begin
            ctrl <= ctrl_next;
            regs <= regs_next;
           // FETCH, DECODE, EXECUTE
        end
    end
endmodule
