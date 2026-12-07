/*
Basys3 wrapper for tt_um_eso_cordic (../src/top.sv).

Pins (see eso_cordic.xdc):
    clk        100 MHz oscillator -> MMCM -> core clock (800 MHz / CLK_DIV)
    btnC       reset: rst_n is low while pressed and until the MMCM locks
    ui_in[i]   sw[i] | JB[i]  (JB has pulldowns, so either source works alone)
                   sw[0] PMOD, sw[1] ADDR24, sw[2] HS_EN: set, then press btnC
                   JB[3] HS_ACK from the RAM host (keep sw[3] off)
    uo_out     led[7:0] and JC[7:0] (cpu state, pc[4:0])
    uio        JA[7:0], bidirectional. Pmod pins 1-4 = uio[0..3], pins 7-10 =
               uio[4..7], the Tiny Tapeout uio Pmod layout, so the TT QSPI
               Pmod plugs straight into JA (sw[0] = 1).
    led[15:8]  uio pad levels (JA, or the internal bus when ext = 0)
    RsRx/RsTx  USB-UART (FTDI channel B): host port, see host.sv

Internal RAM: spi_ram.sv is a 64 KB SPI RAM in block RAM. With ext = 0 (set
over the UART) the core's SPI pins go to it instead of JA, and JA floats. The
host loads programs into it, runs the core, and reads results back, in every
mode (PMOD / ADDR24 / HS_EN; HS_ACK then comes from spi_ram). Power-up state
is ext = 1, run = 1: plain Pmod wrapper as before until a host takes over.

Core clock: io.sv runs SCK at clk / 2 and samples MISO one clk after it puts
out a bit, and every delay (CS_GAP, ...) is counted in clk cycles. 100 MHz is
too fast for that: APS6404 READ (0x03) is limited to 33 MHz SCK, and
spi-ram-emu needs CS_GAP >= 65 * f_clk / f_sys. The default 10 MHz (SCK
5 MHz) works with both and with jumper wires.
*/

`default_nettype none

module fpga_top #(
    // Core clock = 800 MHz (MMCM VCO) / CLK_DIV. 2.0 to 128.0 in steps of
    // 0.125. 80.0 = 10 MHz.
    parameter real CLK_DIV = 80.0,
    // UART baud rate; the core clock must be a multiple of it (within ~2%)
    parameter int  BAUD    = 1_000_000
)(
    input  wire        clk,   // 100 MHz
    input  wire        btnC,  // reset, active high
    input  wire [7:0]  sw,    // ui_in (OR JB)
    output wire [15:0] led,   // {uio pads, uo_out}
    inout  wire [7:0]  JA,    // uio
    input  wire [7:0]  JB,    // ui_in (OR sw)
    output wire [7:0]  JC,    // uo_out
    input  wire        RsRx,  // UART from the PC
    output wire        RsTx   // UART to the PC
);
    localparam int UART_DIV = int'(800.0e6 / CLK_DIV / BAUD);

    // Clock
    wire core_clk, locked;
`ifdef VERILATOR
    // Lint only: no Xilinx primitives
    assign core_clk = clk;
    assign locked   = 1'b1;
`else
    wire clk_fb, clk_mmcm;

    MMCME2_BASE #(
        .CLKIN1_PERIOD    (10.0),     // 100 MHz
        .DIVCLK_DIVIDE    (1),
        .CLKFBOUT_MULT_F  (8.0),      // VCO 800 MHz
        .CLKOUT0_DIVIDE_F (CLK_DIV)
    ) u_mmcm (
        .CLKIN1   (clk),
        .CLKFBIN  (clk_fb),
        .CLKFBOUT (clk_fb),
        .CLKOUT0  (clk_mmcm),
        .LOCKED   (locked),
        .PWRDWN   (1'b0),
        .RST      (1'b0)
    );

    BUFG u_bufg (.I(clk_mmcm), .O(core_clk));
`endif

    // Host reset: until the MMCM locks
    logic [1:0] host_rst_sync = 2'b00;
    always_ff @(posedge core_clk) host_rst_sync <= {host_rst_sync[0], locked};
    wire host_rst = ~host_rst_sync[1];

    // Host port and internal RAM
    wire        run, ext, hs_ack, rd_hdr, txn_end, ram_miso;
    wire [2:0]  host_mode;
    wire [7:0]  hs_delay;
    wire [23:0] hdr_addr;
    wire [14:0] b_addr;
    wire [1:0]  b_we;
    wire [15:0] b_din, b_dout;

    // Core reset: btnC, !locked and !run go through a 2-flop synchroniser.
    // Flops start at 0 after configuration, so the core is in reset at
    // power-up and for 2 core clocks after the MMCM locks.
    logic [1:0] rst_sync = 2'b00;
    always_ff @(posedge core_clk) begin
        rst_sync <= {rst_sync[0], locked & ~btnC & run};
    end
    wire rst_n = rst_sync[1];

    // Core
    wire [7:0] ui_in, uo_out, uio_in, uio_out, uio_oe;
    assign ui_in = sw | JB | {4'b0, ~ext & hs_ack, host_mode};

    tt_um_eso_cordic u_tt (
        .ui_in   (ui_in),
        .uo_out  (uo_out),
        .uio_in  (uio_in),
        .uio_out (uio_out),
        .uio_oe  (uio_oe),
        .ena     (1'b1),
        .clk     (core_clk),
        .rst_n   (rst_n)
    );

    // Mode as the core sees it: latched in reset, like ../src/top.sv
    logic [2:0] mode_q;
    always_ff @(posedge core_clk) if (!rst_n) mode_q <= ui_in[2:0];

    // SPI bus by pinout (../src/top.sv). An undriven pin reads 1 (pullup).
    wire [7:0] uio_bus = (uio_out & uio_oe) | ~uio_oe;
    wire       bus_cs_n = mode_q[0] ? uio_bus[6] : uio_bus[2];
    wire       bus_sck  = mode_q[0] ? uio_bus[3] : uio_bus[1];
    wire       bus_mosi = mode_q[0] ? uio_bus[1] : uio_bus[0];

    spi_ram #(.AW(15)) u_ram (
        .clk      (core_clk),
        .cs_n     (bus_cs_n | ~rst_n),
        .sck      (bus_sck),
        .mosi     (bus_mosi),
        .miso     (ram_miso),
        .addr24   (mode_q[1]),
        .hs_en    (mode_q[2]),
        .hs_delay (hs_delay),
        .hs_ack   (hs_ack),
        .rd_hdr   (rd_hdr),
        .hdr_addr (hdr_addr),
        .txn_end  (txn_end),
        .b_addr   (b_addr),
        .b_we     (b_we),
        .b_din    (b_din),
        .b_dout   (b_dout)
    );

    host #(.DIV(UART_DIV), .AW(15)) u_host (
        .clk          (core_clk),
        .rst          (host_rst),
        .rx           (RsRx),
        .tx           (RsTx),
        .b_addr       (b_addr),
        .b_we         (b_we),
        .b_din        (b_din),
        .b_dout       (b_dout),
        .run          (run),
        .mode         (host_mode),
        .ext          (ext),
        .hs_delay     (hs_delay),
        .rd_hdr       (rd_hdr),
        .hdr_addr     (hdr_addr),
        .txn_end      (txn_end),
        .core_running (rst_n),
        .hs_ack       (hs_ack),
        .uo_out       (uo_out)
    );

    // MISO on both pinouts' MISO pins: uio[3] (spi-ram-emu), uio[2] (Pmod SD1).
    // Each is an output in the other pinout, so the core ignores it there.
    assign uio_in = ext ? JA : {4'b0, ram_miso, ram_miso, 2'b0};

    // uio tristates (one IOBUF per pin); JA floats on the internal RAM
    for (genvar i = 0; i < 8; i++) begin : g_uio
        assign JA[i] = (ext && uio_oe[i]) ? uio_out[i] : 1'bz;
    end

    assign led = {ext ? JA : uio_bus, uo_out};
    assign JC  = uo_out;
endmodule

`default_nettype wire
