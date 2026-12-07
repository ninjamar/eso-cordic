![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

# eso-cordic
A tiny CPU on 1 Tiny Tapeout tile based around a [CORDIC](https://en.wikipedia.org/wiki/CORDIC) arithmetic logic unit (ALU). It has 4 registers (x, y, z, q) with the Q3.10 number format, and it runs programs out of SPI ram.

See [docs/info.md](docs/info.md) for details. Run the tests with `just test`, lint with `just lint`, and see [fpga/README.md](fpga/README.md) for the Basys3 build.

## License

All original code in this repository is licensed under the MIT License (see [LICENSE](LICENSE)).

The build, CI, devcontainer and testbench scaffolding is derived from [TinyTapeout/ttgf-verilog-template](https://github.com/TinyTapeout/ttgf-verilog-template), © Tiny Tapeout contributors, licensed under the Apache License 2.0 (see [LICENSE-APACHE](LICENSE-APACHE)), and has been modified by ninjamar. The template's portions remain under the Apache License 2.0; modifications made in this repository are licensed under the MIT License.
