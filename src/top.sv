/*
Tiny Tapeout top level: wires cpu <-> io and io <-> pins.

Mode pins (ui_in[2:0]) are latched while rst_n is low; changing them later has
no effect until the next reset. All zero = spi-ram-emu pinout, 16-bit address,
no handshake.
    ui_in[0] PMOD    0: spi-ram-emu pinout   1: TT QSPI Pmod pinout (RAM A)
    ui_in[1] ADDR24  0: 16-bit SPI address   1: 24-bit SPI address
    ui_in[2] HS_EN   0: free running         1: wait for HS_ACK (see io.sv)
    ui_in[3] HS_ACK  handshake acknowledge from the host (asynchronous)
    ui_in[7:4] unused

While rst_n is low every uio pin is an input (uio_oe = 0), so the board's
RP2350 can drive the SPI bus itself, e.g. to preload a Pmod PSRAM.

PMOD = 0, for upstream MichaelBell/spi-ram-emu, whose PIO code needs
SCK = MOSI + 1 and CS = MOSI + 2 (consecutive GPIOs). On the ETR board
uio[0..3] = RP2350 GPIO25..28, so sram.h is:
    SIM_SRAM_SPI_MOSI 25, SIM_SRAM_SPI_SCK 26, SIM_SRAM_SPI_CS 27, SIM_SRAM_SPI_MISO 28
    uio[0] MOSI  (out)
    uio[1] SCK   (out)
    uio[2] CS_N  (out)
    uio[3] MISO  (in)
    uio[7:4] unused (inputs)

PMOD = 1, the standard Tiny Tapeout QSPI Pmod (flash + 2x APS6404 PSRAM),
single-bit SPI to RAM A. Use ADDR24 = 1 with the PSRAM, and a project clock
of 12-15 MHz: an access holds CS_N low for 96 clocks, which must stay under
the APS6404's 8 us tCEM, and timing closes at ~12.8 MHz (ss, 125 C) / ~17 MHz
(tt, 25 C).
    uio[0] CS0 flash (out, held high)
    uio[1] SD0 MOSI  (out)
    uio[2] SD1 MISO  (in)
    uio[3] SCK       (out)
    uio[4] SD2       (out, held high)
    uio[5] SD3       (out, held high)
    uio[6] CS1 RAM A (out, CS_N)
    uio[7] CS2 RAM B (out, held high)

uo_out[7:5] cpu state, uo_out[4:0] pc[4:0] (debug)
*/

`default_nettype none

module tt_um_spincore (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);
    logic rst;
    assign rst = ~rst_n;

    // Memory parameters

    // Bits per memory cell (multiple of 8)
    localparam int MEM_CELL_WIDTH = 16;
    // Bytes per memory cell
    localparam int MEM_CELL_BYTES = 2;
    // Cell index width
    localparam int MEM_CELL_ADDR_WIDTH = 15;
    // Data cells start right after code: cell 256 + q; cell 256 is 2^8 from pc
    localparam int MEM_DATA_OFFSET = 256;

    // Mode, latched in reset
    logic mode_pmod, mode_addr24, mode_hs;
    always_ff @(posedge clk) begin
        if (rst) {mode_hs, mode_addr24, mode_pmod} <= ui_in[2:0];
    end

    // cpu <-> io
    io_if #(
        .CELL_WIDTH      (MEM_CELL_WIDTH),
        .CELL_ADDR_WIDTH (MEM_CELL_ADDR_WIDTH)
    ) mem ();

    logic [2:0]  dbg_state;
    logic [7:0]  dbg_pc;

    // SPI
    logic spi_cs_n, spi_sck, spi_mosi, spi_miso;

    cpu #(
        .CELL_WIDTH      (MEM_CELL_WIDTH),
        .CELL_ADDR_WIDTH (MEM_CELL_ADDR_WIDTH),
        .DATA_MEM_OFFSET (MEM_DATA_OFFSET)
    ) u_cpu (
        .clk       (clk),
        .rst       (rst),
        .mem       (mem),
        .dbg_state (dbg_state),
        .dbg_pc    (dbg_pc)
    );

    io #(
        .CELL_WIDTH (MEM_CELL_WIDTH),
        .CELL_BYTES (MEM_CELL_BYTES)
    ) u_io (
        .clk      (clk),
        .rst      (rst),
        .mem      (mem),
        .addr24   (mode_addr24),
        .hs_en    (mode_hs),
        .hs_ack   (ui_in[3]),
        .spi_cs_n (spi_cs_n),
        .spi_sck  (spi_sck),
        .spi_mosi (spi_mosi),
        .spi_miso (spi_miso)
    );

    // Pinout
    logic [7:0] pins_out, pins_oe;
    always_comb begin
        if (mode_pmod) begin
            //          CS2   CS1       SD3   SD2   SCK      SD1   SD0       CS0
            pins_out = {1'b1, spi_cs_n, 1'b1, 1'b1, spi_sck, 1'b0, spi_mosi, 1'b1};
            pins_oe  = 8'b1111_1011;
        end else begin
            pins_out = {5'b0, spi_cs_n, spi_sck, spi_mosi};
            pins_oe  = 8'b0000_0111;
        end
    end

    assign spi_miso = mode_pmod ? uio_in[2] : uio_in[3];
    assign uio_out  = pins_out;
    // Every uio pin is an input while in reset, so the host can own the bus.
    assign uio_oe   = rst ? 8'b0 : pins_oe;

    assign uo_out   = {dbg_state, dbg_pc[4:0]};

    wire _unused = &{ena, ui_in[7:4], uio_in[7:4], uio_in[1:0], dbg_pc[7:5], 1'b0};
endmodule
