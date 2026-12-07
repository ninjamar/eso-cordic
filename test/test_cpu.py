"""cpu on its own (cpu_dut): the test plays the memory on the io_if side.

Every program also runs on the reference model (spincore.Iss); memory must match
it cell for cell. Directed tests additionally check values worked out by hand
or with floating point, so the reference model is checked too.
"""

import math
import random

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge

from common import GL, setup
from spincore import (
    DATA_OFFSET, DIR_ADD, DIR_NATURAL, DIR_SUB, DUMP_Q, F, JNZ,
    Q, S_DECODE, S_EXECUTE, S_FETCH, S_IDLE, X, Y, Z, Asm, Iss, code_mem,
    data_cell, dump_and_halt, ival, random_program, sx, to_fix, to_float,
)


class CpuMem:
    """Memory on the io_if side, with a random latency per access.

    Checks the request protocol: we/addr/wdata stay stable while req is held,
    and req is never dropped before done.
    """

    def __init__(self, dut, mem, rng, latency=(0, 3)):
        self.dut = dut
        self.mem = dict(mem)
        self.rng = rng
        self.latency = latency
        self.fetches = []  # cell addresses of code fetches, in order
        self.accesses = 0
        self.errors = []
        self._task = cocotb.start_soon(self._run())

    def stop(self):
        self._task.cancel()

    async def _run(self):
        dut, rng = self.dut, self.rng
        pending = None
        while True:
            await FallingEdge(dut.clk)
            dut.cpu_done.value = 0
            dut.cpu_rdata.value = rng.randrange(1 << 16)  # rdata only valid with done
            if ival(dut.cpu_rst) != 0:
                pending = None
                continue
            req = ival(dut.cpu_req)
            if pending is None:
                if req:
                    we, addr, wdata = ival(dut.cpu_we), ival(dut.cpu_addr), ival(dut.cpu_wdata)
                    if we is None or addr is None or (we and wdata is None):
                        self.errors.append(f"X on request: we={we} addr={addr} wdata={wdata}")
                        continue
                    pending = [rng.randint(*self.latency), we, addr, wdata]
                    if not we and ival(dut.cpu_dbg_state) == S_FETCH:
                        self.fetches.append(addr)
            else:
                cur = [ival(dut.cpu_we), ival(dut.cpu_addr), ival(dut.cpu_wdata) if pending[1] else pending[3]]
                if req != 1:
                    self.errors.append("req dropped before done")
                elif cur != pending[1:]:
                    self.errors.append(f"request changed while waiting: {pending[1:]} -> {cur}")
            if pending is not None:
                if pending[0] == 0:
                    _, we, addr, wdata = pending
                    if we:
                        self.mem[addr] = wdata
                    else:
                        dut.cpu_rdata.value = self.mem.get(addr, 0)
                    dut.cpu_done.value = 1
                    self.accesses += 1
                    pending = None
                else:
                    pending[0] -= 1


async def run_program(dut, prog, data=None, latency=(0, 3), seed=0, max_cycles=200_000):
    """Run an Asm program (must end in halt()) on cpu_dut and on the ISS.

    Returns the final memory (dict cell -> word), already checked against the ISS.
    """
    words = prog.assemble()
    halt = max(v for k, v in prog.labels.items() if k.startswith("_halt"))
    mem = code_mem(words)
    mem.update(data or {})

    iss = Iss(dict(mem))
    iss.run(halt)

    dut.cpu_rst.value = 1
    await ClockCycles(dut.clk, 3)
    m = CpuMem(dut, mem, random.Random(seed), latency)
    await FallingEdge(dut.clk)
    dut.cpu_rst.value = 0
    try:
        for _ in range(max_cycles):
            await FallingEdge(dut.clk)
            if m.fetches and m.fetches[-1] == halt:
                break
        else:
            raise AssertionError("cpu did not reach halt")
    finally:
        m.stop()
        dut.cpu_rst.value = 1
    assert not m.errors, m.errors[:5]
    for c in sorted(set(iss.mem) | set(m.mem)):
        got, want = m.mem.get(c, 0), iss.mem.get(c, 0)
        assert got == want, f"cell {c}: cpu {got:#06x}, reference {want:#06x}"
    return m.mem


def cell_val(mem, q):
    return sx(mem.get(data_cell(q), 0), 16)


def dump(a):
    """Write q to mem[q], x/y/z to DUMP_Q..+2, then halt (q must be small)."""
    a.wr(Q)
    return dump_and_halt(a)


def regs_from(mem, q):
    return [cell_val(mem, DUMP_Q + i) for i in range(3)] + [cell_val(mem, q)]


skip_gl = dict(skip=GL)


@cocotb.test(**skip_gl)
async def test_reset_and_fetch(dut):
    """After reset: IDLE then FETCH at pc 0; the cpu waits for done."""
    await setup(dut)
    await FallingEdge(dut.clk)
    assert ival(dut.cpu_dbg_state) == S_IDLE
    assert ival(dut.cpu_dbg_pc) == 0
    assert ival(dut.cpu_req) == 0
    dut.cpu_rst.value = 0
    # IDLE lasts until the first clock edge with reset low
    await FallingEdge(dut.clk)
    assert ival(dut.cpu_dbg_state) == S_FETCH
    assert ival(dut.cpu_req) == 1 and ival(dut.cpu_we) == 0 and ival(dut.cpu_addr) == 0
    # no done: it stalls
    await ClockCycles(dut.clk, 20)
    await FallingEdge(dut.clk)
    assert ival(dut.cpu_dbg_state) == S_FETCH and ival(dut.cpu_req) == 1
    # give it a NOP
    dut.cpu_rdata.value = 6 << 13
    dut.cpu_done.value = 1
    await FallingEdge(dut.clk)
    dut.cpu_done.value = 0
    assert ival(dut.cpu_dbg_state) == S_DECODE and ival(dut.cpu_req) == 0
    await FallingEdge(dut.clk)
    assert ival(dut.cpu_dbg_state) == S_FETCH and ival(dut.cpu_addr) == 1 and ival(dut.cpu_dbg_pc) == 1
    # reset in the middle goes back to pc 0
    dut.cpu_rst.value = 1
    await FallingEdge(dut.clk)
    assert ival(dut.cpu_dbg_state) == S_IDLE and ival(dut.cpu_dbg_pc) == 0


@cocotb.test(**skip_gl)
async def test_imm_wr(dut):
    """IMM loads the low 13 bits of the next word; WR stores sign-extended to 16."""
    await setup(dut)
    values = [0, 1, -1, 4095, -4096, 1234, -777, 0xE005, 0x1FFF]
    a = Asm()
    for k, v in enumerate(values):
        a.imm(X, v)
        a.store(10 + k, X)
    a.halt()
    mem = await run_program(dut, a)
    for k, v in enumerate(values):
        want = sx(v)  # 13-bit
        assert cell_val(mem, 10 + k) == want, (v, cell_val(mem, 10 + k))
        assert mem[data_cell(10 + k)] == want & 0xFFFF


@cocotb.test(**skip_gl)
async def test_mov(dut):
    """MOV for every (dst, src) pair."""
    await setup(dut)
    init = [11, 22, 33, 44]
    for dst in range(4):
        for src in range(4):
            a = Asm()
            for r in range(4):
                a.imm(r, init[r])
            a.mov(dst, src)
            dump(a)
            mem = await run_program(dut, a)
            want = list(init)
            want[dst] = init[src]
            assert regs_from(mem, want[Q]) == want, (dst, src)


@cocotb.test(**skip_gl)
async def test_rd(dut):
    """RD into every register; only the low 13 bits of a cell are used."""
    await setup(dut)
    cells = {5: 100, 6: 0xA005, 7: 0x1FFF, 8: 0x0FFF, 9: 30}
    data = {data_cell(q): w for q, w in cells.items()}
    for dst, q in ((X, 5), (Y, 6), (Z, 7), (Q, 9)):
        a = Asm()
        for r in range(4):
            a.imm(r, 1 + r)
        a.imm(Q, q)
        a.rd(dst)
        dump(a)
        mem = await run_program(dut, a, data)
        want = [1, 2, 3, q]
        want[dst] = sx(cells[q])
        assert regs_from(mem, want[Q]) == want, (dst, q)


@cocotb.test(**skip_gl)
async def test_rd_wr_q_addressing(dut):
    """Data cell = 256 + q's raw 13 bits (negative q wraps to the top)."""
    await setup(dut)
    a = Asm()
    a.imm(X, 77)
    for q in (0, 1, 100, 4095, -1, -4096):
        a.imm(Q, q)
        a.wr(X)
    a.halt()
    mem = await run_program(dut, a)
    for q in (0, 1, 100, 4095, -1, -4096):
        c = DATA_OFFSET + (q & 0x1FFF)
        assert mem.get(c) == 77, (q, c)


@cocotb.test(**skip_gl)
async def test_branches(dut):
    """Every condition (and the unused 5..7) with zero, positive and negative
    values, through every register."""
    await setup(dut)
    expect = {
        0: lambda v: True,
        1: lambda v: v == 0,
        2: lambda v: v != 0,
        3: lambda v: v < 0,
        4: lambda v: v >= 0,
        5: lambda v: False,
        6: lambda v: False,
        7: lambda v: False,
    }
    for cond in range(8):
        for v in (0, 5, -5, -4096):
            for reg in range(4):
                a = Asm()
                a.imm(reg, v)
                a.br(cond, reg, "taken")
                a.imm(X, 1)  # not taken
                a.jmp("end")
                a.label("taken")
                a.imm(X, 2)
                a.label("end")
                a.store(3, X)
                a.halt()
                mem = await run_program(dut, a, latency=(0, 0))
                got = cell_val(mem, 3) == 2
                assert got == expect[cond](v), f"cond {cond} reg {reg} v {v}: taken={got}"


@cocotb.test(**skip_gl)
async def test_loop(dut):
    """Backward branch: count y down from 5, storing mem[y] = y each pass."""
    await setup(dut)
    a = Asm()
    a.imm(X, 1)  # raw 1: y -= x >> 0
    a.imm(Y, 5)
    a.imm(Z, 0)
    a.label("loop")
    a.mov(Q, Y)
    a.wr(Y)
    a.cordic(0, 0, DIR_SUB, 0, 0)
    a.br(JNZ, Y, "loop")
    a.halt()
    mem = await run_program(dut, a)
    for k in range(1, 6):
        assert cell_val(mem, k) == k
    assert data_cell(0) not in mem


@cocotb.test(**skip_gl)
async def test_nop(dut):
    """Opcodes 110 and 111 change nothing."""
    await setup(dut)
    a = Asm()
    for r in range(4):
        a.imm(r, 50 + r)
    a.nop(6)
    a.nop(7)
    a._emit((6 << 13) | 0x1FFF)
    a._emit((7 << 13) | 0x1FFF)
    dump(a)
    mem = await run_program(dut, a)
    assert regs_from(mem, 53) == [50, 51, 52, 53]


async def cordic_case(dut, x, y, z, m, w, dir=DIR_NATURAL, i0=0, last=0, scale=0):
    """Run one CORDIC instruction from raw x, y, z; returns raw (x, y, z)."""
    a = Asm()
    a.imm(X, x)
    a.imm(Y, y)
    a.imm(Z, z)
    a.imm(Q, 0)
    a.cordic(m, w, dir, i0, last, scale)
    dump(a)
    mem = await run_program(dut, a, latency=(0, 1))
    return regs_from(mem, 0)[:3]


@cocotb.test(**skip_gl)
async def test_cordic_linear_add_sub_shift(dut):
    """ADD / SUB / SHIFT / MOV-style uses of linear CORDIC (exact)."""
    await setup(dut)
    rng = random.Random(3)
    for _ in range(12):
        a, b = sx(rng.randrange(1 << 13)), sx(rng.randrange(1 << 13))
        # add: x=b, y=a, forced add
        x, y, z = await cordic_case(dut, b, a, 123, 0, 0, DIR_ADD)
        assert (x, y, z) == (b, sx(a + b), 123)
        # sub: forced sub
        x, y, z = await cordic_case(dut, b, a, 123, 0, 0, DIR_SUB)
        assert (x, y, z) == (b, sx(a - b), 123)
        # natural direction: z >= 0 adds and moves z by -1.0
        x, y, z = await cordic_case(dut, b, a, 0, 0, 0)
        assert (y, z) == (sx(a + b), sx(-(1 << F)))
        # shift: y = 0 + (x >>> n)
        n = rng.randrange(8)
        x, y, z = await cordic_case(dut, a, 0, 0, 0, 0, DIR_ADD, n, n)
        assert y == a >> n, (a, n, y)


@cocotb.test(**skip_gl)
async def test_cordic_linear_mul_div(dut):
    """Linear rotation multiplies (y = x*z), linear vectoring divides (z = y/x)."""
    await setup(dut)
    for xa, zb in ((1.5, 0.75), (-2.0, 0.5), (1.25, -1.5), (0.5, 1.9), (3.0, -0.3)):
        x, y, z = await cordic_case(dut, to_fix(xa), 0, to_fix(zb), 0, 0, DIR_NATURAL, 0, 7)
        assert math.isclose(to_float(y), xa * zb, abs_tol=abs(xa) / 128 + 0.01), (xa, zb, to_float(y))
    for xa, ya in ((2.0, 1.0), (1.5, -1.2), (1.0, 1.5), (3.5, 3.0)):  # x > 0 to converge
        x, y, z = await cordic_case(dut, to_fix(xa), to_fix(ya), 0, 0, 1, DIR_NATURAL, 0, 7)
        assert math.isclose(to_float(z), ya / xa, abs_tol=0.02), (xa, ya, to_float(z))


K6 = math.prod(math.sqrt(1 + 4.0 ** -i) for i in range(6))


@cocotb.test(**skip_gl)
async def test_cordic_circular(dut):
    """Rotation with scale gives cos/sin; vectoring gives atan and K*|v|."""
    await setup(dut)
    for th in (0.0, 0.5, -0.5, 1.0, -1.2, math.pi / 2 - 0.05, 1.5, -1.5):
        x, y, z = await cordic_case(dut, 0, 0, to_fix(th), 1, 0, DIR_NATURAL, 0, 5, scale=1)
        assert math.isclose(to_float(x), math.cos(th), abs_tol=0.05), (th, to_float(x))
        assert math.isclose(to_float(y), math.sin(th), abs_tol=0.05), (th, to_float(y))
        assert abs(to_float(z)) < 0.05, (th, to_float(z))
    for vx, vy in ((1.0, 1.0), (1.5, -0.5), (0.3, 0.9), (2.0, 0.1), (1.0, -1.5)):
        x, y, z = await cordic_case(dut, to_fix(vx), to_fix(vy), 0, 1, 1, DIR_NATURAL, 0, 5)
        assert math.isclose(to_float(z), math.atan2(vy, vx), abs_tol=0.05), (vx, vy, to_float(z))
        assert math.isclose(to_float(x), K6 * math.hypot(vx, vy), abs_tol=0.05), (vx, vy, to_float(x))
        assert abs(to_float(y)) < 0.15


@cocotb.test(**skip_gl)
async def test_cordic_iterations(dut):
    """i runs i0..last inclusive, one EXECUTE cycle each, wrapping 7 -> 0."""
    await setup(dut)
    for i0, last in ((0, 0), (0, 5), (3, 3), (6, 1), (7, 6)):
        n = (last - i0) % 8 + 1
        a = Asm()
        a.imm(X, 1000)
        a.imm(Y, 0)
        a.imm(Z, 0)
        a.cordic(0, 0, DIR_ADD, i0, last)
        a.store(0, Y)
        a.halt()
        # count EXECUTE cycles without a memory request: the CORDIC
        # iterations plus one per IMM (4 here)
        execs = 0

        async def count():
            nonlocal execs
            while True:
                await FallingEdge(dut.clk)
                if ival(dut.cpu_rst) == 0 and ival(dut.cpu_dbg_state) == S_EXECUTE and ival(dut.cpu_req) == 0:
                    execs += 1

        t = cocotb.start_soon(count())
        mem = await run_program(dut, a, latency=(0, 0))
        t.cancel()
        assert execs == n + 4, (i0, last, execs)
        assert cell_val(mem, 0) == sum(1000 >> ((i0 + k) % 8) for k in range(n))


@cocotb.test(**skip_gl)
async def test_memory_latency(dut):
    """The same program gives the same result with any memory latency."""
    await setup(dut)
    a = random_program(random.Random(99), 25)
    dump_and_halt(a)
    ref = await run_program(dut, a, latency=(0, 0))
    for lat in ((1, 1), (0, 8), (20, 30)):
        got = await run_program(dut, a, latency=lat, seed=lat[1])
        assert got == ref


@cocotb.test(**skip_gl)
async def test_random_programs(dut):
    """Random programs against the reference model."""
    await setup(dut)
    for seed in range(300):
        rng = random.Random(seed)
        a = random_program(rng, rng.randrange(10, 60))
        dump_and_halt(a)
        await run_program(dut, a, seed=seed)
