/*
SPI-RAM master (23LC512 / APS6404 framing, SPI mode 0, MSB first).

Transaction (8 + 16|24 + CELL_WIDTH SCK cycles):
    CS_N low
    cmd   [8]       0x03 = READ, 0x02 = WRITE
    addr  [16|24]   byte address = CELL_BYTES * cell index
                    addr24 = 0: 16 bits (23LC512, MichaelBell/spi-ram-emu)
                    addr24 = 1: 24 bits (APS6404 PSRAM on the TT QSPI Pmod, 23LC1024)
    data  [CELL_WIDTH] one cell = CELL_BYTES consecutive bytes, first byte = MSBs
                       (16-bit cells: {ram[2c], ram[2c+1]})
    CS_N high, then held high for at least CS_GAP clocks

Timing:
    - SCK = clk / 2, generated from a flop (no gated clock).
    - MOSI changes with SCK falling, so it is stable around SCK rising, where
      the slave samples it.
    - MISO is registered on the clk edge that raises SCK, i.e. the value just
      before the SCK rising edge. The slave may change MISO after the rising or
      the falling edge of the previous bit; both work while half an SCK period
      (one clk) is longer than the slave's output delay plus pad delays.
    - Every delay is counted in clk cycles, never in real time. The clock comes
      from the board's RP2350, so the RAM host controls all timing.

Handshake (hs_en = 1), for a slow host such as MicroPython + PIO:
    - After the last address bit io holds SCK low (CS_N low) until it sees
      hs_ack high. For a READ the host puts the first data bit (cell MSB) on
      MISO before raising hs_ack. The data bits then run at full SCK rate.
    - io does not start the next transaction until it sees hs_ack low. The host
      lowers hs_ack once it is ready for the next command.
    - hs_ack is asynchronous: it passes through a 2-flop synchroniser.
    - Do not use the handshake with a real PSRAM: stalling stretches CS_N low
      past the APS6404's 8 us tCEM limit.

CPU interface: io_if (below), request / done handshake.
    - The CPU sees memory as CELL_WIDTH-bit cells: addr is a cell index. Only
      io knows the RAM is byte-addressed and scales the address on the wire.
    - cpu raises req with we, addr, wdata valid and holds them until done.
    - io pulses done for one clk when the transaction is over. For a read,
      rdata is valid from that cycle and holds until the next read.
    - req is ignored while a transaction or the CS gap is in progress, so req
      may stay high in the done cycle.
*/

interface io_if #(
    parameter int CELL_WIDTH      = 16, // bits per cell
    parameter int CELL_ADDR_WIDTH = 15  // width of a cell index
);
    logic                       req;
    logic                       we;
    logic [CELL_ADDR_WIDTH-1:0] addr;   // cell index
    logic [CELL_WIDTH-1:0]      wdata;  // one cell
    logic [CELL_WIDTH-1:0]      rdata;
    logic                       done;

    modport cpu (output req, we, addr, wdata, input  rdata, done);
    modport io  (input  req, we, addr, wdata, output rdata, done);
endinterface

module io #(
    // Bits per memory cell, a multiple of 8. Must match the io_if instance.
    parameter int CELL_WIDTH = 16,
    // Bytes per memory cell (CELL_WIDTH / 8). The wire address is cell * CELL_BYTES.
    parameter int CELL_BYTES = 2,
    // CS_N high time between transactions, in clk cycles (>= 1).
    // spi-ram-emu needs roughly 50-65 of ITS system clocks to re-arm:
    // CS_GAP >= 65 * f_clk / f_sys, plus margin.
    parameter int CS_GAP = 16
)(
    input  logic        clk,
    input  logic        rst,

    // CPU side
    io_if.io            mem,

    // Mode (static: top latches these while in reset)
    input  logic        addr24,  // 1: 24-bit address, 0: 16-bit address
    input  logic        hs_en,   // 1: wait for hs_ack (see header)
    input  logic        hs_ack,  // asynchronous, from the host

    // SPI side
    output logic        spi_cs_n,
    output logic        spi_sck,
    output logic        spi_mosi,
    input  logic        spi_miso
);
    localparam int CMD_BITS   = 8;
    localparam int DATA_START = 32;                          // 8 cmd + 24 addr
    localparam int LAST_BIT   = DATA_START + CELL_WIDTH - 1; // 47 for 16-bit cells
    // 16-bit address mode sends only the low 16 address bits: cnt jumps from
    // the last cmd bit straight to the first of them.
    localparam int ADDR16_START = DATA_START - 16;           // 16
    // cnt counts bits in S_XFER and the CS gap in S_GAP
    localparam int CNT_MAX    = (LAST_BIT > CS_GAP - 1) ? LAST_BIT : CS_GAP - 1;
    localparam int CNT_W      = $clog2(CNT_MAX + 1);

    typedef enum logic [1:0] {S_IDLE, S_XFER, S_GAP} state_t;

    state_t           state;
    logic [CNT_W-1:0] cnt;  // bit index in S_XFER, gap counter in S_GAP
    logic             we_q; // latched at the start of a transaction
    logic [CELL_WIDTH-1:0] sh; // read: MISO shifts in; write: wdata shifts out

    // hs_ack synchroniser
    logic ack_meta, ack;
    always_ff @(posedge clk) begin
        if (rst) {ack, ack_meta} <= 2'b00;
        else     {ack, ack_meta} <= {ack_meta, hs_ack};
    end

    logic in_data;
    assign in_data = cnt >= CNT_W'(DATA_START);

    // Command and address: 32 bits, sent MSB first while cnt < DATA_START,
    // so bit (31 - cnt) = bit ~cnt[4:0]. mem.addr is held stable by the CPU
    // for the whole request.
    logic [7:0]  cmd;
    logic [23:0] byte_addr;
    logic [31:0] hdr;
    assign cmd       = we_q ? 8'h02 : 8'h03;
    assign byte_addr = 24'(mem.addr) * 24'(CELL_BYTES);
    assign hdr       = {cmd, byte_addr};

    always_comb begin
        spi_mosi = 1'b0;
        if (state == S_XFER) spi_mosi = in_data ? (we_q & sh[CELL_WIDTH-1]) : hdr[~cnt[4:0]];
    end

    // Handshake stalls
    logic hold_data, hold_start;
    assign hold_data  = hs_en && !ack && cnt == CNT_W'(DATA_START);
    assign hold_start = hs_en && ack;

    assign mem.rdata = sh;

    always_ff @(posedge clk) begin
        if (rst) begin
            state    <= S_IDLE;
            cnt      <= '0;
            we_q     <= 1'b0;
            spi_cs_n <= 1'b1;
            spi_sck  <= 1'b0;
            mem.done <= 1'b0;
        end else begin
            mem.done <= 1'b0;
            case (state)
                S_IDLE: begin
                    if (mem.req && !hold_start) begin
                        state    <= S_XFER;
                        cnt      <= '0;
                        we_q     <= mem.we;
                        spi_cs_n <= 1'b0;   // MOSI gets cmd bit 7 now, SCK still low
                        if (mem.we) sh <= mem.wdata;
                    end
                end

                S_XFER: begin
                    if (!spi_sck) begin
                        // SCK rising: the slave samples MOSI; we sample MISO.
                        if (!hold_data) begin
                            spi_sck <= 1'b1;
                            if (in_data && !we_q) sh <= {sh[CELL_WIDTH-2:0], spi_miso};
                        end
                    end else begin
                        // SCK falling: move to the next bit.
                        spi_sck <= 1'b0;
                        if (cnt == CNT_W'(LAST_BIT)) begin
                            state    <= S_GAP;
                            cnt      <= '0;
                            spi_cs_n <= 1'b1;
                            mem.done <= 1'b1;
                        end else begin
                            if (!addr24 && cnt == CNT_W'(CMD_BITS - 1)) cnt <= CNT_W'(ADDR16_START);
                            else                                        cnt <= cnt + 1'b1;
                            if (in_data && we_q) sh <= {sh[CELL_WIDTH-2:0], 1'b0};
                        end
                    end
                end

                S_GAP: begin
                    // done fired on entry; this counts the CS_N-high time.
                    if (cnt == CNT_W'(CS_GAP - 1)) state <= S_IDLE;
                    else                           cnt   <= cnt + 1'b1;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
