`default_nettype none
`timescale 1ns / 1ps

/* Testbench: the Tiny Tapeout top level (user_project), plus, in RTL
   simulation only, cpu and io on their own (cpu_dut, io_dut) for unit tests.
   All three share clk; each has its own reset.
*/
module tb ();

  // Dump the signals to a FST file. You can view it with gtkwave or surfer.
  initial begin
    $dumpfile("tb.fst");
    $dumpvars(0, tb);
    #1;
  end

  // Wire up the inputs and outputs:
  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;
  reg [7:0] uio_in;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
`ifdef GL_TEST
  wire VPWR = 1'b1;
  wire VGND = 1'b0;
`endif

  tt_um_eso_cordic user_project (

      // Include power ports for the Gate Level test:
`ifdef GL_TEST
      .VPWR(VPWR),
      .VGND(VGND),
`endif

      .ui_in  (ui_in),    // Dedicated inputs
      .uo_out (uo_out),   // Dedicated outputs
      .uio_in (uio_in),   // IOs: Input path
      .uio_out(uio_out),  // IOs: Output path
      .uio_oe (uio_oe),   // IOs: Enable path (active high: 0=input, 1=output)
      .ena    (ena),      // enable - goes high when design is selected
      .clk    (clk),      // clock
      .rst_n  (rst_n)     // not reset
  );

`ifndef GL_TEST
  // cpu alone; the test drives the memory side
  reg         cpu_rst;
  wire        cpu_req, cpu_we;
  wire [14:0] cpu_addr;
  wire [15:0] cpu_wdata;
  reg  [15:0] cpu_rdata;
  reg         cpu_done;
  wire [2:0]  cpu_dbg_state;
  wire [7:0]  cpu_dbg_pc;

  cpu_wrap cpu_dut (
      .clk(clk), .rst(cpu_rst),
      .req(cpu_req), .we(cpu_we), .addr(cpu_addr), .wdata(cpu_wdata),
      .rdata(cpu_rdata), .done(cpu_done),
      .dbg_state(cpu_dbg_state), .dbg_pc(cpu_dbg_pc)
  );

  // io alone; the test drives the cpu side and plays the SPI RAM
  reg         io_rst;
  reg         io_req, io_we;
  reg  [14:0] io_addr;
  reg  [15:0] io_wdata;
  wire [15:0] io_rdata;
  wire        io_done;
  reg         io_addr24, io_hs_en, io_hs_ack;
  wire        io_cs_n, io_sck, io_mosi;
  reg         io_miso;

  io_wrap io_dut (
      .clk(clk), .rst(io_rst),
      .req(io_req), .we(io_we), .addr(io_addr), .wdata(io_wdata),
      .rdata(io_rdata), .done(io_done),
      .addr24(io_addr24), .hs_en(io_hs_en), .hs_ack(io_hs_ack),
      .spi_cs_n(io_cs_n), .spi_sck(io_sck), .spi_mosi(io_mosi), .spi_miso(io_miso)
  );
`endif

endmodule
