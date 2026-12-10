# SpinCore on Basys3

Runs the Tiny Tapeout design (`../src`, `tt_um_spincore`) on a Digilent
Basys3 through the board wrapper `top.sv` (`fpga_top`).

## Layout

- `top.sv` — board wrapper: clock (MMCM), reset, pin mapping
- `spi_ram.sv` — 64 KB SPI RAM slave in block RAM (the core's memory on the board)
- `host.sv`, `uart.sv` — UART host port: load/read the RAM, run/reset, mode, halt watch
- `sim/` — cocotb simulation of the whole wrapper through its UART
- `spincore.xdc` — Basys3 constraints
- `config.mk` — `TOP`, `PART`, `XDC`, `SRCS`
- `scripts/` — Vivado batch scripts

## Pins

| TT pin       | Basys3                     | Notes                                          |
|--------------|----------------------------|------------------------------------------------|
| `clk`        | 100 MHz → MMCM             | 10 MHz by default (`CLK_DIV` in `top.sv`)      |
| `rst_n`      | `btnC` (pressed = reset)   | also held in reset until the MMCM locks        |
| `ui_in[7:0]` | `sw[7:0]` OR `JB[7:0]`     | JB pulled down; HS_ACK from the host on `JB[3]` |
| `uo_out[7:0]`| `led[7:0]`, `JC[7:0]`      | cpu state, pc[4:0]                             |
| `uio[7:0]`   | `JA[7:0]` or internal RAM  | TT QSPI Pmod plugs straight in; bus on `led[15:8]` |
| host port    | USB-UART (`RsRx`/`RsTx`)   | 1 Mbaud 8N1, protocol in `host.sv`             |

Mode switches (`sw[2:0]` = PMOD, ADDR24, HS_EN) are latched while in reset:
set them, then press `btnC`. See `../src/top.sv` for the uio pinout per mode.

## Running programs from a PC

The core's SPI bus goes either to `JA` (ext = 1, the power-up state, so the
board works as before) or to `spi_ram.sv` (ext = 0). The host port, on the
Basys3's own USB-UART, loads the RAM, picks the mode pins, releases reset and
stops the core when it fetches a given address (its halt loop), then reads the
RAM back. `../test/board.py` is the client; `../test/test_board.py` runs the
top-level tests on the board against the reference model.

The UART is on the same FTDI chip as JTAG, so it appears wherever the USB is
attached (here the OrbStack `vivado` machine, `/dev/ttyUSB1`).
`scripts/uart_bridge.py` exposes it over TCP:

    # in the vivado machine, repo root
    just fpga all flash        # build and load the bitstream (JTAG)
    just fpga bridge           # leave running: tcp :4000 <-> /dev/ttyUSB1

    # on the Mac, repo root
    just test-board            # SPINCORE_BOARD=tcp://vivado.orb.local:4000 by default
    SPINCORE_BOARD_N=500 just test-board -x -q

## Usage

From the repo root:

    just fpga lint [--linter=verilator]
    just fpga all
    just fpga flash [--mode=flash]

Tests live in `../test` (cocotb): `just test` from the repo root.
