# SpinCore tests

[cocotb](https://docs.cocotb.org/en/stable/) tests for `tt_um_spincore`. They run under
Verilator for RTL and under Icarus for the gate-level netlist. The Python environment comes from
`uv` (see `../pyproject.toml`).

## Layout

| File | What it is |
|---|---|
| `tb.v` | Testbench top: `tt_um_spincore` (`user_project`), plus `cpu_dut` and `io_dut` in RTL simulation |
| `unit_wrap.sv` | Flat-port wrappers around `cpu` and `io`, so cocotb can drive their `io_if` port |
| `common.py` | Clock and reset setup shared by the test modules |
| `spincore.py` | Assembler, reference model (`Iss`) and SPI RAM model |
| `test_cpu.py` | CPU unit tests (`cpu_dut`, RTL only) |
| `test_io.py` | SPI controller unit tests (`io_dut`, RTL only) |
| `test_top.py` | Top-level tests against the reference model, for every mode-pin setting |
| `test_board.py`, `board.py` | The top-level tests on the Basys3 (pytest), through the UART host port |
| `demo.py` | Board demo: computes sin/cos on the FPGA |
| `tb.gtkw` | GTKWave save file |

## Running

From the repo root:

```sh
just test         # all RTL tests
just lint         # Verilator lint, as LibreLane runs it
```

From `test/`, for finer control:

```sh
uv run make                                   # all tests
uv run make COCOTB_TEST_MODULES=test_cpu      # one module
uv run make COCOTB_TEST_FILTER=test_branches  # one test
uv run make clean
```

### Gate level

The GDS workflow copies the hardened netlist to `gate_level_netlist.v` and runs
the top-level tests on it. To run them locally, copy the netlist from a hardening run (or from the
GDS workflow's artifacts) to `gate_level_netlist.v`, set `PDK_ROOT`, and
then run:

```sh
uv run make GATES=yes
```

### On the board

See [../fpga/README.md](../fpga/README.md). In short: run `just fpga all flash` and
`just fpga bridge` next to the board, then `just test-board` from the repo root.

## Waveforms

Each run writes `tb.fst`:

```sh
gtkwave tb.fst tb.gtkw
surfer tb.fst
```
