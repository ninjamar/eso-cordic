/*
Tiny Tapeout top level: wires cpu <-> io and io <-> pins.

Pinout for upstream MichaelBell/spi-ram-emu, whose PIO code needs
SCK = MOSI + 1 and CS = MOSI + 2 (consecutive GPIOs). On the ETR board
uio[0..3] = RP2350 GPIO25..28, so sram.h is:
    SIM_SRAM_SPI_MOSI 25, SIM_SRAM_SPI_SCK 26, SIM_SRAM_SPI_CS 27, SIM_SRAM_SPI_MISO 28
    uio[0] MOSI  (out)
    uio[1] SCK   (out)
    uio[2] CS_N  (out)
    uio[3] MISO  (in)
    uio[7:4] unused (inputs)
    uo_out[7:5] cpu state, uo_out[4:0] pc[4:0] (debug)
    ui_in   unused
*/

`default_nettype none

module tt_um_eso_cordic (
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

    // Width of bit memory address
    localparam int MEM_ADDR_WIDTH = 16;
    // Bits per memory cell (multiple of 8)
    localparam int MEM_CELL_WIDTH = 16;

    // Bytes per memory cell
    localparam int MEM_CELL_BYTES = 2;
    // Cell index width
    localparam int MEM_CELL_ADDR_WIDTH = 15;
    // Data cells start right after code: cell 256 + q; cell 256 is 2^8 from pc
    localparam int MEM_DATA_OFFSET = 256;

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
        .ADDR_WIDTH (MEM_ADDR_WIDTH),
        .CELL_WIDTH (MEM_CELL_WIDTH),
        .CELL_BYTES (MEM_CELL_BYTES)
    ) u_io (
        .clk      (clk),
        .rst      (rst),
        .mem      (mem),
        .spi_cs_n (spi_cs_n),
        .spi_sck  (spi_sck),
        .spi_mosi (spi_mosi),
        .spi_miso (spi_miso)
    );

    assign spi_miso = uio_in[3];
    // CS_N is driven high while in reset (io resets it), so the RAM is deselected.
    assign uio_out  = {5'b0, spi_cs_n, spi_sck, spi_mosi};
    assign uio_oe   = 8'b0000_0111;

    assign uo_out   = {dbg_state, dbg_pc[4:0]};

    wire _unused = &{ena, ui_in, uio_in[7:4], uio_in[2:0], dbg_pc[7:5], 1'b0};
endmodule
