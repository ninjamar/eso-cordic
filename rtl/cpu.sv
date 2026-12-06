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
        logic [2:0] i;
        logic [7:0] pc;
    } regs_t;

    regs_t regs;

    logic [15:0] instr; // TODO: Read from SPI

    typedef enum logic [2:0] {IDLE, FETCH, DECODE, EXECUTE} state_t;
    typedef struct packed {
        state_t state;
        logic stall;
        logic imm_pending;
        logic [1:0] imm_dst;
    } ctrl_t;
    ctrl_t ctrl;

    regs_t regs_next;
    ctrl_t ctrl_next;

    /*
    Instruction format. Registers: 00=x 01=y 10=z 11=q
        CORDIC 000 | m[12] w[11] dir[10:9] i0[8:6] last[5:3] scale[2]
                     dir: 0x = natural, 10 = force d=0 (sub), 11 = force d=1 (add)
        IMM    001 | dst[12:11], next word is the constant
        MOV    010 | dst[12:11] src[10:9]
        BR     011 | cond[12:10] (0=always 1=Z 2=NZ 3=N 4=NN) reg[9:8] target[7:0]
        RD     100 | dst[12:11], dst <- mem[q]
        WR     101 | src[10:9], mem[q] <- src
        110/111    | nop
    */

    // Instructions
    logic [2:0] opcode;
    logic signed [WIDTH-1:0] mov_src;
    logic signed [WIDTH-1:0] br_val;


    // Cordic
    logic [WIDTH-1:0] atan_value;
    logic d;
    logic m;
    logic w;
    logic [1:0] dir;
    logic [2:0] last;
    logic signed [WIDTH-1:0] x_sh;
    logic signed [WIDTH-1:0] y_sh;
    logic signed [WIDTH-1:0] step;

    
    always_comb begin
        regs_next = regs;
        ctrl_next = ctrl;

        // LUT: i, 2^(-i), atan(2^(-i))
        // Generated using lut.py with N=6, Q2.10
        case (regs.i)
            'd0: atan_value = 12'd804;
            'd1: atan_value = 12'd475;
            'd2: atan_value = 12'd251;
            'd3: atan_value = 12'd127;
            'd4: atan_value = 12'd64;
            'd5: atan_value = 12'd32;
            default: atan_value = '0;
        endcase

        opcode = instr[15:13];
        // Prevent a latch so it goes here
        m = instr[12];
        w = instr[11];
        dir = instr[10:9];
        last = instr[5:3];

        d = dir[1] ? dir[0] : (w ? regs.ext.y[WIDTH-1] : ~regs.ext.z[WIDTH-1]); // d = 1 when z > 0. 
        x_sh = regs.ext.x >>> regs.i;
        y_sh = regs.ext.y >>> regs.i;
        step = m ? $signed(atan_value) : $signed(WIDTH'(1 << F) >> regs.i);

        // Mov (source is instr[10:9])
        case (instr[10:9])
            0: mov_src = regs.ext.x;
            1: mov_src = regs.ext.y;
            2: mov_src = regs.ext.z;
            3: mov_src = regs.ext.q;
        endcase
        case (instr[9:8])
            0: br_val = regs.ext.x;
            1: br_val = regs.ext.y;
            2: br_val = regs.ext.z;
            3: br_val = regs.ext.q;
        endcase

        case (ctrl.state)
            IDLE: ctrl_next.state = FETCH;
            FETCH: begin
               // TODO: Read memory from SPI
               // Read from mem to instr (2x 8 bit read)
            end
            DECODE: begin
                // TODO: Decode instr
                regs_next.pc = regs.pc + 1;
                ctrl_next.state = FETCH;
                case (opcode)
                    'b000: begin
                        // CORDIC
                        regs_next.i = instr[8:6]; // i0
                        if (instr[2]) begin // scale
                            regs_next.ext.x = SCALE;
                            regs_next.ext.y = 0;
                        end
                        ctrl_next.state = EXECUTE;
                     end
                    'b001: begin
                        // IMM
                        // Immediate instruction does not store the constant
                        // The constant follows in the next instruction
                        ctrl_next.imm_pending = 1;
                        ctrl_next.imm_dst = instr[12:11];
                    end 
                    'b010: begin
                        // MOV
                        case (instr[12:11])
                            0: regs_next.ext.x = mov_src;
                            1: regs_next.ext.y = mov_src;
                            2: regs_next.ext.z = mov_src;
                            3: regs_next.ext.q = mov_src;
                        endcase
                    end 
                    'b011: begin
                        // BR
                        case (instr[12:10])
                            // JMP
                            0: regs_next.pc = instr[7:0];
                            // JE
                            1: if (br_val == 0) regs_next.pc = instr[7:0];
                            // JNE
                            2: if (br_val != 0) regs_next.pc = instr[7:0];
                            // JN (jump if negative) -- check sign bit
                            3: if (br_val[WIDTH-1]) regs_next.pc = instr[7:0];
                            // JNN (jump if not negative)
                            4: if (~br_val[WIDTH-1]) regs_next.pc = instr[7:0];
                        endcase
                    end 
                    'b100: begin
                        // RD
                        ctrl_next.state = EXECUTE;
                    end
                    'b101: begin
                        // WR
                        ctrl_next.state = EXECUTE;
                    end
                    'b110: begin
                        // reserved
                    end
                    'b111: begin
                        // reserved
                    end
                    // TODO: Does systemverilog lint /tool have a way to check if default is needed as case is already exhastuive 
                    default: ;
                endcase
            end
            EXECUTE: begin
                ctrl_next.state = FETCH;
                if (ctrl.imm_pending) begin
                    case (ctrl.imm_dst)
                        0: regs_next.ext.x = $signed(instr[WIDTH-1:0]);
                        1: regs_next.ext.y = $signed(instr[WIDTH-1:0]);
                        2: regs_next.ext.z = $signed(instr[WIDTH-1:0]);
                        3: regs_next.ext.q = $signed(instr[WIDTH-1:0]);
                    endcase
                    regs_next.pc = regs.pc + 1;
                    ctrl_next.imm_pending = 0;
                end else begin
                   case (opcode)
                        'b000: begin
                            // CORDIC (from i0 to last)
                            // x = x - d * (y >> i)
                            regs_next.ext.x = m ? (d ? regs.ext.x - y_sh : regs.ext.x + y_sh) : regs.ext.x;
                            // y = y + d * (x >> i)
                            regs_next.ext.y = ~d ? regs.ext.y - x_sh : regs.ext.y + x_sh;
                            // z = z - d * lut[i]; (held when dir is forced)
                            regs_next.ext.z = dir[1] ? regs.ext.z : (d ? regs.ext.z - step : regs.ext.z + step);

                            regs_next.i = regs.i + 1;
                            if (regs.i != last) begin
                                ctrl_next.state = EXECUTE;
                            end
                        end
                        'b100: begin
                            // RD
                        end
                        'b101: begin
                            // WR
                        end
                    endcase 
                end
            end
        endcase
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            ctrl.state <= IDLE;
            ctrl.stall <= 0;
            ctrl.imm_pending <= 0;
            regs.pc <= 0;
        end else if (!ctrl.stall) begin
            ctrl <= ctrl_next;
            regs <= regs_next;
        end
    end
endmodule