"""Tiny Tapeout top level (user_project): cpu + io through the real pins.

Runs programs from an SPI RAM model on the uio pins in every mode (pinout,
address width, handshake) and checks the result against the reference model.
Uses only the top-level ports, so it also runs on the gate-level netlist.
"""

import math
import random

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge, Timer

from common import GL, setup
from spincore import (
    DIR_NATURAL, DIR_SUB, JN, JNZ, Q, S_DECODE, S_FETCH, X, Y, Z, Asm, Iss,
    SpiRam, code_mem, data_cell, dump_and_halt, ival, random_program, sx,
    to_float,
)

# mode pins
PMOD, ADDR24, HS_EN, HS_ACK = 1, 2, 4, 8

OE_EMU = 0b0000_0111
OE_PMOD = 0b1111_1011
PMOD_HIGH = 0b1011_0001  # CS2, SD3, SD2, CS0 held high


class Board:
    """The board side of the pins: shadows ui_in / uio_in so single bits can
    be driven, and maps the SPI signals for the selected pinout. A pin the
    chip is not driving reads as None."""

    def __init__(self, dut, mode):
        self.dut = dut
        self.pmod = bool(mode & PMOD)
        self.ui = mode & 7
        self.uio = 0
        dut.ui_in.value = self.ui
        dut.uio_in.value = self.uio
        self.cs_bit, self.sck_bit, self.mosi_bit, self.miso_bit = (6, 3, 1, 2) if self.pmod else (2, 1, 0, 3)

    def _out(self, bit):
        oe, out = ival(self.dut.uio_oe), ival(self.dut.uio_out)
        if oe is None or out is None or not (oe >> bit) & 1:
            return None
        return (out >> bit) & 1

    def read_cs(self):
        return self._out(self.cs_bit)

    def read_sck(self):
        return self._out(self.sck_bit)

    def read_mosi(self):
        return self._out(self.mosi_bit)

    def write_miso(self, b):
        self.uio = (self.uio & ~(1 << self.miso_bit)) | (b << self.miso_bit)
        self.dut.uio_in.value = self.uio

    def write_ack(self, b):
        self.ui = (self.ui & ~HS_ACK) | (HS_ACK if b else 0)
        self.dut.ui_in.value = self.ui

    def set_ui(self, v):
        self.ui = v
        self.dut.ui_in.value = v


async def check_pins(dut, pmod, errors):
    """Every falling edge: uio_oe is 0 in reset, else the pinout's; in Pmod
    mode the unused chip selects and SD2/SD3 are high."""
    while True:
        await FallingEdge(dut.clk)
        rst_n, oe, out = ival(dut.rst_n), ival(dut.uio_oe), ival(dut.uio_out)
        if rst_n == 0:
            if oe != 0:
                errors.append(f"uio_oe={oe} in reset")
            continue
        want = OE_PMOD if pmod else OE_EMU
        if oe != want:
            errors.append(f"uio_oe={oe:#010b}, want {want:#010b}")
        if pmod and (out is None or out & PMOD_HIGH != PMOD_HIGH):
            errors.append(f"uio_out={out} in Pmod mode: CS0/CS2/SD2/SD3 not high")


async def run_top(dut, prog, mode, data=None, miso_edge="fall", seed=0, hs_delay=(3, 12),
                  change_ui_after_reset=None, max_cycles=2_000_000):
    """Run an Asm program (ending in halt()) on the chip with an SPI RAM model
    in the given mode. Checks memory against the reference model. Returns the RAM."""
    words = prog.assemble()
    halt = max(v for k, v in prog.labels.items() if k.startswith("_halt"))
    mem = code_mem(words)
    mem.update(data or {})
    iss = Iss(dict(mem))
    iss.run(halt)

    pmod, aw, hs = bool(mode & PMOD), 24 if mode & ADDR24 else 16, bool(mode & HS_EN)
    dut.rst_n.value = 0
    board = Board(dut, mode)
    await ClockCycles(dut.clk, 3)
    ram = SpiRam(dut.clk, board, addr_bits=aw, miso_edge=miso_edge, hs=hs, hs_delay=hs_delay,
                 rng=random.Random(seed), log=dut._log)
    ram.load_mem(mem)
    ram.start()
    errors = []
    checker = cocotb.start_soon(check_pins(dut, pmod, errors))
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    if change_ui_after_reset is not None:
        await ClockCycles(dut.clk, 2)
        board.set_ui(change_ui_after_reset)
    try:
        for _ in range(max_cycles // 64):
            await ClockCycles(dut.clk, 64)
            if 2 * halt in ram.reads or ram.errors or errors:
                break
        else:
            raise AssertionError("did not reach halt")
    finally:
        ram.stop()
        checker.cancel()
        dut.rst_n.value = 0
    ram.check()
    assert not errors, errors[:5]
    written = {a // 2 for cmd, a, *_ in ram.txns if cmd == 0x02}
    for c in sorted(set(iss.mem) | written):
        got, want = ram.cell(c), iss.mem.get(c, 0)
        assert got == want, f"cell {c}: chip {got:#06x}, reference {want:#06x}"
    for cmd, a, *_ in ram.txns:
        assert a % 2 == 0, f"odd byte address {a:#x}"
    return ram


def demo_program():
    """A bit of everything: IMM, MOV, RD, WR, branches, a loop, CORDIC."""
    a = Asm()
    a.imm(X, 100)
    a.store(20, X)
    a.imm(Q, 21)
    a.rd(Y)  # preloaded
    a.store(22, Y)
    # loop: mem[y] = y for y = 3..1
    a.imm(X, 1)
    a.imm(Y, 3)
    a.label("loop")
    a.mov(Q, Y)
    a.wr(Y)
    a.cordic(0, 0, DIR_SUB, 0, 0)
    a.br(JNZ, Y, "loop")
    # sin/cos(0.6)
    a.immf(Z, 0.6)
    a.cordic(1, 0, DIR_NATURAL, 0, 5, scale=1)
    a.store(10, X)
    a.store(11, Y)
    # branch on negative
    a.imm(Z, -3)
    a.br(JN, Z, "neg")
    a.imm(X, 1)
    a.jmp("out")
    a.label("neg")
    a.imm(X, 2)
    a.label("out")
    a.store(12, X)
    dump_and_halt(a)
    return a


DEMO_DATA = {data_cell(21): 0x0ABC}


def check_demo(ram):
    cell = lambda q: sx(ram.cell(data_cell(q)), 16)  # noqa: E731
    assert cell(20) == 100
    assert cell(22) == 0x0ABC
    assert [cell(k) for k in (0, 1, 2, 3)] == [0, 1, 2, 3]
    assert math.isclose(to_float(cell(10)), math.cos(0.6), abs_tol=0.05)
    assert math.isclose(to_float(cell(11)), math.sin(0.6), abs_tol=0.05)
    assert cell(12) == 2


@cocotb.test()
async def test_bus_released_in_reset(dut):
    """uio_oe is 0 while rst_n is low in every mode (the host owns the bus),
    and the pinout's outputs come up with CS_N high after reset."""
    await setup(dut)
    for mode in range(8):
        dut.ui_in.value = mode
        dut.rst_n.value = 0
        await ClockCycles(dut.clk, 3)
        await FallingEdge(dut.clk)
        assert ival(dut.uio_oe) == 0, mode
        dut.rst_n.value = 1
        await FallingEdge(dut.clk)
        oe, out = ival(dut.uio_oe), ival(dut.uio_out)
        if mode & PMOD:
            assert oe == OE_PMOD, mode
            assert out & PMOD_HIGH == PMOD_HIGH
            assert (out >> 6) & 1 == 1  # CS1 (RAM A) deselected
        else:
            assert oe == OE_EMU, mode
            assert (out >> 2) & 1 == 1  # CS_N deselected
        # pulling reset releases the bus at once (no clock edge needed)
        await ClockCycles(dut.clk, 50)
        await FallingEdge(dut.clk)
        dut.rst_n.value = 0
        await Timer(10, unit="ns")  # a few cell delays in the GL netlist
        assert ival(dut.uio_oe) == 0
    dut.ui_in.value = 0


@cocotb.test()
async def test_all_modes(dut):
    """The demo program in all 8 combinations of PMOD / ADDR24 / HS_EN."""
    await setup(dut)
    for mode in range(8):
        dut._log.info(f"mode PMOD={mode & 1} ADDR24={mode >> 1 & 1} HS_EN={mode >> 2 & 1}")
        ram = await run_top(dut, demo_program(), mode, DEMO_DATA, seed=mode)
        check_demo(ram)


@cocotb.test()
async def test_spi_ram_emu_timing(dut):
    """spi-ram-emu changes MISO after SCK rises rather than falls."""
    await setup(dut)
    for mode in (0, ADDR24):
        ram = await run_top(dut, demo_program(), mode, DEMO_DATA, miso_edge="rise")
        check_demo(ram)


@cocotb.test()
async def test_slow_handshake_host(dut):
    """A very slow host (MicroPython): 50-200 clocks to answer each access."""
    await setup(dut)
    for mode in (HS_EN, HS_EN | PMOD | ADDR24):
        ram = await run_top(dut, demo_program(), mode, DEMO_DATA, hs_delay=(50, 200))
        check_demo(ram)


@cocotb.test()
async def test_mode_latched_in_reset(dut):
    """Changing the mode pins after reset has no effect."""
    await setup(dut)
    for mode, later in ((0, PMOD | ADDR24 | HS_EN), (PMOD | ADDR24, 0), (HS_EN, PMOD)):
        ram = await run_top(dut, demo_program(), mode, DEMO_DATA, change_ui_after_reset=later)
        check_demo(ram)


@cocotb.test()
async def test_debug_outputs(dut):
    """uo_out = {state, pc[4:0]}: at the halt loop pc stays at the halt address
    and the state alternates FETCH / DECODE."""
    await setup(dut)
    a = Asm()
    a.imm(X, 1)
    for _ in range(9):
        a.nop()
    halt = a.halt()
    words = a.assemble()
    board = Board(dut, 0)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 3)
    ram = SpiRam(dut.clk, board, log=dut._log)
    ram.load_cells(words)
    ram.start()
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1
    pcs = []
    for _ in range(20_000):
        await FallingEdge(dut.clk)
        uo = ival(dut.uo_out)
        pcs.append(uo & 31)
        if 2 * halt in ram.reads:
            break
    await ClockCycles(dut.clk, 500)
    states = set()
    for _ in range(500):
        await FallingEdge(dut.clk)
        uo = ival(dut.uo_out)
        assert uo & 31 == halt & 31
        states.add(uo >> 5)
    ram.stop()
    ram.check()
    dut.rst_n.value = 0
    assert states == {S_FETCH, S_DECODE}
    # pc walked 0 .. halt (1 is the IMM constant's fetch)
    assert list(dict.fromkeys(pcs)) == list(range(halt + 1)), pcs


@cocotb.test()
async def test_random_programs(dut):
    """Random programs in random modes against the reference model."""
    await setup(dut)
    n = 4 if GL else 24
    for seed in range(n):
        rng = random.Random(1000 + seed)
        a = random_program(rng, rng.randrange(10, 40))
        dump_and_halt(a)
        await run_top(dut, a, rng.randrange(8), seed=seed,
                      miso_edge=rng.choice(("fall", "rise")))
