/*
Flat-port wrappers so cocotb can test cpu and io on their own.

cpu and io take an interface port (io_if), which cocotb can't drive directly.
These wrappers expose it as plain ports. The Makefile adds this file in RTL
simulation only.
*/

`default_nettype none

module cpu_wrap (
    input  logic        clk,
    input  logic        rst,
    output logic        req,
    output logic        we,
    output logic [14:0] addr,
    output logic [15:0] wdata,
    input  logic [15:0] rdata,
    input  logic        done,
    output logic [2:0]  dbg_state,
    output logic [7:0]  dbg_pc
);
    io_if #(.CELL_WIDTH(16), .CELL_ADDR_WIDTH(15)) mem ();

    assign req       = mem.req;
    assign we        = mem.we;
    assign addr      = mem.addr;
    assign wdata     = mem.wdata;
    assign mem.rdata = rdata;
    assign mem.done  = done;

    cpu #(
        .CELL_WIDTH      (16),
        .CELL_ADDR_WIDTH (15),
        .DATA_MEM_OFFSET (256)
    ) u_cpu (
        .clk       (clk),
        .rst       (rst),
        .mem       (mem),
        .dbg_state (dbg_state),
        .dbg_pc    (dbg_pc)
    );
endmodule

module io_wrap (
    input  logic        clk,
    input  logic        rst,
    input  logic        req,
    input  logic        we,
    input  logic [14:0] addr,
    input  logic [15:0] wdata,
    output logic [15:0] rdata,
    output logic        done,
    input  logic        addr24,
    input  logic        hs_en,
    input  logic        hs_ack,
    output logic        spi_cs_n,
    output logic        spi_sck,
    output logic        spi_mosi,
    input  logic        spi_miso
);
    io_if #(.CELL_WIDTH(16), .CELL_ADDR_WIDTH(15)) mem ();

    assign mem.req   = req;
    assign mem.we    = we;
    assign mem.addr  = addr;
    assign mem.wdata = wdata;
    assign rdata     = mem.rdata;
    assign done      = mem.done;

    io #(.CELL_WIDTH(16), .CELL_BYTES(2)) u_io (
        .clk      (clk),
        .rst      (rst),
        .mem      (mem),
        .addr24   (addr24),
        .hs_en    (hs_en),
        .hs_ack   (hs_ack),
        .spi_cs_n (spi_cs_n),
        .spi_sck  (spi_sck),
        .spi_mosi (spi_mosi),
        .spi_miso (spi_miso)
    );
endmodule
