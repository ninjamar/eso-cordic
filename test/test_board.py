"""The top-level tests, on the Basys3 instead of a simulator (pytest).

The board runs fpga/ (the core plus an internal 64 KB SPI RAM and a UART host
port). Each test loads a program, runs the core in a given mode until it
fetches its halt address, reads the RAM back and checks it against the
reference model (spincore.Iss), like test_top.run_top.

    just test-board                          (or: pytest test/test_board.py)
    SPINCORE_BOARD=tcp://host:4000 ...       bridge address (see board.py)
    SPINCORE_BOARD_N=500 ...                 number of random programs

Needs the bitstream loaded (just fpga all flash) and fpga/scripts/uart_bridge.py
running next to the board; skips otherwise.
"""

import os
import random

import pytest

from board import ADDR24, HS_EN, PMOD, Board, BoardError
from spincore import DATA_OFFSET, WIDTH, Asm, Iss, X, Y, Z, code_mem, data_cell, dump_and_halt, random_program
from test_top import DEMO_DATA, check_demo, demo_program

# every cell the cpu can reach: code 0..255 and data_cell(q) for any 13-bit q
CELLS = DATA_OFFSET + (1 << WIDTH)
N_RANDOM = int(os.environ.get("SPINCORE_BOARD_N", "50"))


@pytest.fixture(scope="module")
def board():
    try:
        b = Board()
    except (OSError, BoardError) as e:
        pytest.skip(f"no board: {e}")
    yield b
    b.release()
    b.close()


class Ram:
    """Cells read back from the board, with SpiRam's .cell() for check_demo."""

    def __init__(self, cells):
        self.cells = cells

    def cell(self, c):
        return self.cells[c]


def run_board(board, prog, mode, data=None, hs_delay=8):
    """Run an Asm program (ending in halt()) on the board in `mode` and check
    every reachable cell against the reference model. Returns (Ram, Status)."""
    words = prog.assemble()
    halt = max(v for k, v in prog.labels.items() if k.startswith("_halt"))
    mem = code_mem(words)
    mem.update(data or {})
    iss = Iss(dict(mem))
    iss.run(halt)

    board.control(run=False, mode=mode)
    board.write_cells(0, [mem.get(c, 0) for c in range(CELLS)])
    st = board.run(mode=mode, halt_cell=halt, hs_delay=hs_delay)
    got = board.read_cells(0, CELLS)
    bad = [(c, got[c], iss.mem.get(c, 0)) for c in range(CELLS) if got[c] != iss.mem.get(c, 0)]
    assert not bad, "mode {}: {} cells differ, first: {}".format(
        mode, len(bad), ", ".join(f"cell {c}: board {g:#06x}, reference {w:#06x}" for c, g, w in bad[:5]))
    return Ram(got), st


def test_ram(board):
    """Host port: the whole 64 KB RAM holds a random pattern."""
    board.control(run=False)
    data = random.Random(7).randbytes(1 << 16)
    board.write(0, data)
    assert board.read(0, 1 << 16) == data


@pytest.mark.parametrize("mode", range(8), ids=lambda m: f"PMOD{m & 1}-ADDR24{m >> 1 & 1}-HS{m >> 2 & 1}")
def test_all_modes(board, mode):
    """The demo program in all 8 combinations of PMOD / ADDR24 / HS_EN."""
    ram, st = run_board(board, demo_program(), mode, DEMO_DATA)
    check_demo(ram)
    assert st.mode == mode and not st.ext and st.halted and not st.run


@pytest.mark.parametrize("delay", [0, 1, 50, 255])
def test_handshake_delays(board, delay):
    """A host that takes 0 to 255 clocks to answer each access."""
    for mode in (HS_EN, HS_EN | PMOD | ADDR24):
        ram, _ = run_board(board, demo_program(), mode, DEMO_DATA, hs_delay=delay)
        check_demo(ram)


def test_cycle_count(board):
    """The handshake costs clocks; the plain modes are deterministic."""
    _, a = run_board(board, demo_program(), 0, DEMO_DATA)
    _, b = run_board(board, demo_program(), 0, DEMO_DATA)
    _, c = run_board(board, demo_program(), HS_EN, DEMO_DATA, hs_delay=100)
    assert a.cycles == b.cycles and a.txns == b.txns
    assert c.cycles > a.cycles and c.txns == a.txns


def test_data_extremes(board):
    """Writes to the first and last data cells (q = 0, q = 2^13 - 1, q = -1)."""
    a = Asm()
    a.imm(Y, 0)  # registers are not reset in hardware
    a.imm(Z, 0)
    a.imm(X, 0x0234)
    a.store(0, X)
    a.imm(X, -0x0567)
    a.store((1 << WIDTH) - 1, X)
    a.imm(X, 0x0FED)
    a.store(-2, X)
    dump_and_halt(a)
    ram, _ = run_board(board, a, ADDR24)
    assert ram.cell(data_cell(0)) == 0x0234
    assert ram.cell(data_cell(-2)) == 0x0FED


@pytest.mark.parametrize("seed", range(N_RANDOM))
def test_random_programs(board, seed):
    """Random programs in random modes against the reference model."""
    rng = random.Random(1000 + seed)
    a = random_program(rng, rng.randrange(10, 60))
    dump_and_halt(a)
    run_board(board, a, rng.randrange(8), hs_delay=rng.randrange(256))
