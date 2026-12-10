"""fpga_top through its UART: load a program into the internal SPI RAM, run it
in every mode, read the RAM back and check it against the reference model.
Uses the same protocol as test/board.py, bit-banged on RsRx / RsTx."""

import random
import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

from spincore import Iss, code_mem, data_cell, dump_and_halt, random_program
from test_top import DEMO_DATA, check_demo, demo_program

DIV = 10  # clocks per UART bit (10 MHz / 1 Mbaud)


class Uart:
    def __init__(self, dut):
        self.dut = dut
        self.rx = bytearray()
        dut.RsRx.value = 1
        cocotb.start_soon(self._receive())

    async def send(self, data):
        for b in bytes(data):
            for bit in [0] + [(b >> i) & 1 for i in range(8)] + [1]:
                self.dut.RsRx.value = bit
                await ClockCycles(self.dut.clk, DIV)

    async def _receive(self):
        clk, tx = self.dut.clk, self.dut.RsTx
        while True:
            await FallingEdge(clk)
            if tx.value.is_resolvable and int(tx.value) == 0:
                await ClockCycles(clk, DIV // 2)
                b = 0
                for i in range(8):
                    await ClockCycles(clk, DIV)
                    b |= int(tx.value) << i
                await ClockCycles(clk, DIV)
                assert int(tx.value) == 1, "bad stop bit"
                self.rx.append(b)

    async def recv(self, n, max_cycles=None):
        max_cycles = max_cycles or (n + 4) * DIV * 12 + 1000
        for _ in range(max_cycles):
            if len(self.rx) >= n:
                out = bytes(self.rx[:n])
                del self.rx[:n]
                return out
            await RisingEdge(self.dut.clk)
        raise AssertionError(f"UART: got {len(self.rx)} of {n} bytes")

    async def ok(self):
        assert await self.recv(1) == b"K"

    async def write(self, addr, data):
        await self.send(struct.pack(">cHH", b"W", addr, len(data)) + bytes(data))
        await self.ok()

    async def read(self, addr, n):
        await self.send(struct.pack(">cHH", b"R", addr, n))
        return await self.recv(n)

    async def control(self, run, mode=0, ext=0):
        await self.send(bytes([ord("C"), run | mode << 1 | ext << 4]))
        await self.ok()

    async def status(self):
        await self.send(b"S")
        flags, uo, cycles, txns = struct.unpack(">BBII", await self.recv(10))
        return flags, uo, cycles, txns


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())
    dut.btnC.value = 0
    dut.sw.value = 0
    dut.JB.value = 0
    u = Uart(dut)
    await ClockCycles(dut.clk, 10)
    await u.send(b"I")
    assert await u.recv(4) == b"SPC1"
    return u


async def run_prog(dut, u, prog, mode, data=None, cells=400, hs_delay=8):
    words = prog.assemble()
    halt = max(v for k, v in prog.labels.items() if k.startswith("_halt"))
    mem = code_mem(words)
    mem.update(data or {})
    iss = Iss(dict(mem))
    iss.run(halt)

    image = [mem.get(c, 0) for c in range(cells)]
    await u.control(0, mode)
    await u.send(bytes([ord("D"), hs_delay]))
    await u.ok()
    await u.write(0, b"".join(struct.pack(">H", w) for w in image))
    await u.send(struct.pack(">cH", b"H", 2 * halt))
    await u.ok()
    await u.control(1, mode)
    for _ in range(2000):
        await ClockCycles(dut.clk, 500)
        flags, uo, cycles, txns = await u.status()
        if flags & 2:
            break
    else:
        raise AssertionError("did not halt")
    assert not flags & 1, "run not cleared at halt"
    got = struct.unpack(f">{cells}H", await u.read(0, 2 * cells))
    for c in range(cells):
        assert got[c] == iss.mem.get(c, 0), f"mode {mode} cell {c}: {got[c]:#06x} want {iss.mem.get(c, 0):#06x}"
    dut._log.info(f"mode {mode}: halted after {cycles} cycles, {txns} SPI transactions")
    return got


class Ram:
    def __init__(self, cells):
        self.cells = cells

    def cell(self, c):
        return self.cells[c]


@cocotb.test()
async def test_demo_all_modes(dut):
    u = await start(dut)
    for mode in range(8):
        got = await run_prog(dut, u, demo_program(), mode, DEMO_DATA)
        check_demo(Ram(got))


@cocotb.test()
async def test_random(dut):
    u = await start(dut)
    for seed in range(4):
        rng = random.Random(seed)
        a = random_program(rng, rng.randrange(10, 40))
        dump_and_halt(a)
        await run_prog(dut, u, a, rng.randrange(8), hs_delay=rng.randrange(256))
