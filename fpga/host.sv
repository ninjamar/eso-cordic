/*
UART host port: lets a PC load and read the SPI RAM (spi_ram.sv), choose the
mode pins, and run the core until it reads a given address.

Protocol (8N1, big-endian). Every command but R/S/I answers 'K' when done.
    'W' a[2] n[2] d[n]  write n bytes at byte address a
    'R' a[2] n[2]       answer n bytes from byte address a
    'C' c               control:  c[0] run    1: core out of reset
                                  c[3:1]      mode pins ui_in[2:0] (PMOD, ADDR24, HS_EN)
                                  c[4] ext    1: core on the JA Pmod, 0: on the internal RAM
                        Setting run clears halted and the counters.
    'H' a[2]            halt watch: when the core sends a READ of byte address a
                        (low 16 bits), run is cleared (core held in reset) and
                        halted set. a = 0xFFFF (odd: never read by the cpu) = off.
    'D' d               handshake delay, clocks from header to HS_ACK
    'S'                 status, 10 bytes: flags, uo_out, cycles[4], txns[4]
                        flags  = {1'b0, ext, mode[2:0], hs_ack, halted, run}
                        cycles = core clocks out of reset since run was set
                        txns   = SPI transactions since run was set
    'I'                 identify: answers "SPC1"

A command left half-sent for TIMEOUT clocks is dropped, so a client can
resynchronise by waiting and sending 'I'.

Power-up state: run = 1, ext = 1, mode = 0, watch off: the board behaves as
the plain Pmod wrapper until a host takes over.
*/

`default_nettype none

module host #(
    parameter int DIV     = 10,       // clocks per UART bit
    parameter int AW      = 15,
    parameter int TIMEOUT = 1 << 21
)(
    input  wire           clk,
    input  wire           rst,
    input  wire           rx,
    output logic          tx,

    // RAM port B
    output logic [AW-1:0] b_addr,
    output logic [1:0]    b_we,
    output logic [15:0]   b_din,
    input  wire  [15:0]   b_dout,

    // control
    output logic          run,
    output logic [2:0]    mode,
    output logic          ext,
    output logic [7:0]    hs_delay,

    // status
    input  wire           rd_hdr,     // spi_ram READ header pulse
    input  wire  [23:0]   hdr_addr,
    input  wire           txn_end,
    input  wire           core_running,
    input  wire           hs_ack,
    input  wire  [7:0]    uo_out
);
    // UART
    logic [7:0] rx_data, tx_data;
    logic       rx_valid, tx_start, tx_busy;

    uart_rx #(.DIV(DIV)) u_rx (
        .clk(clk), .rst(rst), .rx(rx), .data(rx_data), .valid(rx_valid)
    );
    uart_tx #(.DIV(DIV)) u_tx (
        .clk(clk), .rst(rst), .data(tx_data), .start(tx_start), .tx(tx), .busy(tx_busy)
    );

    logic tx_ready;
    assign tx_ready = !tx_busy && !tx_start;

    // status
    logic        halted;
    logic [15:0] watch;
    logic [31:0] cycles, txns;

    typedef enum logic [2:0] {S_IDLE, S_ARGS, S_WDATA, S_RADDR, S_RWAIT, S_RSEND, S_SEND} state_t;
    state_t      state;
    logic [7:0]  cmd;
    logic [2:0]  nargs;
    logic [31:0] args;
    logic [15:0] addr, cnt;
    logic [79:0] buf_q;  // bytes to send, first byte in [79:72]
    logic [3:0]  buf_n;
    logic [$clog2(TIMEOUT+1)-1:0] idle;
    logic        start_run;

    function automatic logic [2:0] arg_count(input logic [7:0] c);
        case (c)
            "W", "R": return 3'd4;
            "H":      return 3'd2;
            "C", "D": return 3'd1;
            default:  return 3'd0;
        endcase
    endfunction

    always_ff @(posedge clk) begin
        tx_start  <= 1'b0;
        b_we      <= 2'b00;
        start_run <= 1'b0;

        if (rst) begin
            state    <= S_IDLE;
            run      <= 1'b1;
            mode     <= 3'b000;
            ext      <= 1'b1;
            hs_delay <= 8'd8;
            watch    <= 16'hFFFF;
            halted   <= 1'b0;
            idle     <= '0;
        end else begin
            // halt watch
            if (run && rd_hdr && hdr_addr[15:0] == watch) begin
                run    <= 1'b0;
                halted <= 1'b1;
            end

            // drop a half-sent command
            if (state == S_ARGS || state == S_WDATA) begin
                if (rx_valid)                         idle <= '0;
                else if (idle == $bits(idle)'(TIMEOUT)) state <= S_IDLE;
                else                                  idle <= idle + 1'b1;
            end else begin
                idle <= '0;
            end

            case (state)
                S_IDLE: if (rx_valid) begin
                    cmd   <= rx_data;
                    nargs <= arg_count(rx_data);
                    args  <= '0;
                    if (arg_count(rx_data) != 0) begin
                        state <= S_ARGS;
                    end else if (rx_data == "S") begin
                        buf_q <= {1'b0, ext, mode, hs_ack, halted, run, uo_out, cycles, txns};
                        buf_n <= 4'd10;
                        state <= S_SEND;
                    end else if (rx_data == "I") begin
                        buf_q <= {"SPC1", 48'b0};
                        buf_n <= 4'd4;
                        state <= S_SEND;
                    end
                end

                S_ARGS: if (rx_valid) begin
                    args  <= {args[23:0], rx_data};
                    nargs <= nargs - 1'b1;
                    if (nargs == 3'd1) begin
                        // args complete: {args[23:0], rx_data}
                        buf_q <= {"K", 72'b0};
                        buf_n <= 4'd1;
                        state <= S_SEND;
                        case (cmd)
                            "W": begin
                                addr <= args[23:8];
                                cnt  <= {args[7:0], rx_data};
                                if ({args[7:0], rx_data} != 0) state <= S_WDATA;
                            end
                            "R": begin
                                addr  <= args[23:8];
                                cnt   <= {args[7:0], rx_data};
                                state <= ({args[7:0], rx_data} != 0) ? S_RADDR : S_IDLE;
                            end
                            "C": begin
                                run  <= rx_data[0];
                                mode <= rx_data[3:1];
                                ext  <= rx_data[4];
                                if (rx_data[0]) begin
                                    halted    <= 1'b0;
                                    start_run <= 1'b1;
                                end
                            end
                            "H": begin
                                watch  <= {args[7:0], rx_data};
                                halted <= 1'b0;
                            end
                            "D": hs_delay <= rx_data;
                            default: ;
                        endcase
                    end
                end

                S_WDATA: if (rx_valid) begin
                    b_addr <= addr[AW:1];
                    b_din  <= {rx_data, rx_data};
                    b_we   <= addr[0] ? 2'b01 : 2'b10;
                    addr   <= addr + 1'b1;
                    cnt    <= cnt - 1'b1;
                    if (cnt == 16'd1) begin
                        buf_q <= {"K", 72'b0};
                        buf_n <= 4'd1;
                        state <= S_SEND;
                    end
                end

                S_RADDR: begin
                    b_addr <= addr[AW:1];
                    state  <= S_RWAIT;
                end

                S_RWAIT: state <= S_RSEND;  // b_dout valid next cycle

                S_RSEND: if (tx_ready) begin
                    tx_data  <= addr[0] ? b_dout[7:0] : b_dout[15:8];
                    tx_start <= 1'b1;
                    addr     <= addr + 1'b1;
                    cnt      <= cnt - 1'b1;
                    state    <= (cnt == 16'd1) ? S_IDLE : S_RADDR;
                end

                S_SEND: if (tx_ready) begin
                    tx_data  <= buf_q[79:72];
                    tx_start <= 1'b1;
                    buf_q    <= {buf_q[71:0], 8'b0};
                    buf_n    <= buf_n - 1'b1;
                    if (buf_n == 4'd1) state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // counters, cleared when a run starts
    always_ff @(posedge clk) begin
        if (rst || start_run) begin
            cycles <= '0;
            txns   <= '0;
        end else begin
            if (core_running) cycles <= cycles + 1'b1;
            if (txn_end)      txns   <= txns + 1'b1;
        end
    end
endmodule

`default_nettype wire
