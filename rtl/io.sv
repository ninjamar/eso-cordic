/*
SPI-RAM master (23LC512 framing), compatible with MichaelBell/spi-ram-emu.

Transaction (SPI mode 0, MSB first, 8 + ADDR_WIDTH + CELL_WIDTH SCK cycles):
    CS_N low
    cmd   [8]          0x03 = READ, 0x02 = WRITE
    addr  [ADDR_WIDTH] byte address = CELL_BYTES * cell index (spi-ram-emu / 23LC512: 16)
    data  [CELL_WIDTH] one cell = CELL_BYTES consecutive bytes, first byte = MSBs
                       (16-bit cells: {ram[2c], ram[2c+1]})
    CS_N high, then held high for CS_GAP clocks before the next transaction

Timing:
    - SCK = clk / 2, generated from a flop (no gated clock).
    - MOSI changes with SCK falling, so it is stable around SCK rising, where
      the slave samples it.
    - MISO is registered on the clk edge that raises SCK, i.e. the value just
      before the SCK rising edge. The slave may change MISO after the rising or
      the falling edge of the previous bit (upstream spi-ram-emu does the first,
      a real 23LC512 the second); both work while half an SCK period (one clk)
      is longer than the slave's output delay.
    - Every delay is counted in clk cycles, never in real time.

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
    // SPI byte address width in bits (memory size = 2**ADDR_WIDTH bytes).
    // spi-ram-emu / 23LC512: 16.
    parameter int ADDR_WIDTH = 16,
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

    // SPI side
    output logic        spi_cs_n,
    output logic        spi_sck,
    output logic        spi_mosi,
    input  logic        spi_miso
);
    localparam int CMD_BITS   = 8;
    localparam int DATA_BITS  = CELL_WIDTH;
    localparam int DATA_START = CMD_BITS + ADDR_WIDTH;         // 24 for 16-bit addr
    localparam int LAST_BIT   = DATA_START + DATA_BITS - 1;    // 39 for 16-bit addr
    // cnt counts bits in S_XFER and the CS gap in S_GAP
    localparam int CNT_MAX    = (LAST_BIT > CS_GAP - 1) ? LAST_BIT : CS_GAP - 1;
    localparam int CNT_W      = $clog2(CNT_MAX + 1);
    localparam int AIDX_W     = $clog2(ADDR_WIDTH);          // index into byte_addr

    typedef enum logic [1:0] {S_IDLE, S_XFER, S_GAP} state_t;

    state_t      state;
    logic [CNT_W-1:0] cnt; // bit index in S_XFER, gap counter in S_GAP
    logic        we_q;    // latched at the start of a transaction
    logic [CELL_WIDTH-1:0] sh; // read: MISO shifts in; write: wdata shifts out

    logic in_cmd, in_addr, in_data;
    assign in_cmd  = cnt < CNT_W'(CMD_BITS);
    assign in_data = cnt >= CNT_W'(DATA_START);
    assign in_addr = !in_cmd && !in_data;

    // Byte address on the wire: CELL_BYTES * cell index
    logic [ADDR_WIDTH-1:0] byte_addr;
    assign byte_addr = ADDR_WIDTH'(mem.addr * CELL_BYTES);

    // Bit on MOSI for the current cnt. Driven from flops only (state, cnt,
    // we_q, sh) plus mem.addr, which the CPU holds stable during the request.
    // cmd 0x03 = 0000_0011, 0x02 = 0000_0010: only bits 6 and 7 can be 1.
    logic cmd_bit;
    assign cmd_bit = (cnt == CNT_W'(6)) || (cnt == CNT_W'(7) && !we_q);

    always_comb begin
        spi_mosi = 1'b0;
        if (state == S_XFER) begin
            if (in_cmd)       spi_mosi = cmd_bit;
            else if (in_addr) spi_mosi = byte_addr[AIDX_W'(DATA_START - 1 - cnt)];
            else if (we_q)    spi_mosi = sh[CELL_WIDTH-1];
        end
    end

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
                    if (mem.req) begin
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
                        spi_sck <= 1'b1;
                        if (in_data && !we_q) sh <= {sh[CELL_WIDTH-2:0], spi_miso};
                    end else begin
                        // SCK falling: move to the next bit.
                        spi_sck <= 1'b0;
                        if (cnt == CNT_W'(LAST_BIT)) begin
                            state    <= S_GAP;
                            cnt      <= '0;
                            spi_cs_n <= 1'b1;
                            mem.done <= 1'b1;
                        end else begin
                            cnt <= cnt + 1'b1;
                            if (in_data && we_q) sh <= {sh[CELL_WIDTH-2:0], 1'b0};
                        end
                    end
                end

                S_GAP: begin
                    // done fired on entry; this counts the CS_N-high time.
                    if (cnt == CNT_W'(CS_GAP - 1)) state <= S_IDLE;
                    else                       cnt   <= cnt + 1'b1;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
