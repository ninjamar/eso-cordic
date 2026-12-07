## How it works

ESO-CORDIC is a small, esoteric CPU designed to fit within a single Tiny Tapeout tile. It uses a CORDIC unit as its sole arithmetic engine: addition, subtraction, shifting and register moves are all performed by configuring the CORDIC inputs. Numbers are stored in Q3.10 signed fixed-point format, which covers the range [-π, π].

The CPU has four registers (x, y, z, q) and supports CORDIC, arithmetic, immediate load, move, memory read/write and conditional jump instructions. Program code and data reside in external SPI RAM, accessed one 16-bit cell at a time.

## How to test

Load a program into the SPI RAM, select the operating mode with `ui_in[2:0]` while reset is held, and then release reset. The program counter and CPU state are shown on `uo_out` for debugging.

## External hardware

An SPI RAM is required, either the Tiny Tapeout QSPI Pmod or an emulated SPI RAM (spi-ram-emu) running on the board's RP2350.
