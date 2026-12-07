"""io on its own (io_dut): the test drives the cpu side and plays the SPI RAM.

The SPI RAM model (spincore.SpiRam) decodes the wire and checks the protocol:
mode 0, command, 16/24-bit address, data, SCK idle at CS edges, and the
handshake stall.
"""

import random

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge

from common import GL, setup
from spincore import CS_GAP, SpiRam, ival

skip_gl = dict(skip=GL)


class IoPins:
    def __init__(self, dut):
        self.dut = dut

    def read_cs(self):
        return ival(self.dut.io_cs_n)

    def read_sck(self):
        return ival(self.dut.io_sck)

    def read_mosi(self):
        return ival(self.dut.io_mosi)

    def write_miso(self, b):
        self.dut.io_miso.value = b

    def write_ack(self, b):
        self.dut.io_hs_ack.value = b


async def io_reset(dut, addr24=0, hs=0):
    dut.io_rst.value = 1
    dut.io_req.value = 0
    dut.io_addr24.value = addr24
    dut.io_hs_en.value = hs
    await ClockCycles(dut.clk, 3)
    await FallingEdge(dut.clk)
    dut.io_rst.value = 0


async def access(dut, we, addr, wdata=0, max_cycles=10_000):
    """One request on the cpu side. Returns (rdata, cycles until done).

    Checks done is a one-cycle pulse.
    """
    await FallingEdge(dut.clk)
    dut.io_req.value = 1
    dut.io_we.value = we
    dut.io_addr.value = addr
    dut.io_wdata.value = wdata
    for n in range(1, max_cycles):
        await FallingEdge(dut.clk)
        if ival(dut.io_done) == 1:
            rdata = ival(dut.io_rdata)
            dut.io_req.value = 0
            await FallingEdge(dut.clk)
            assert ival(dut.io_done) == 0, "done longer than one cycle"
            return rdata, n
    raise AssertionError("no done")


def make_ram(dut, **kw):
    ram = SpiRam(dut.clk, IoPins(dut), rng=random.Random(kw.pop("seed", 1)), log=dut._log, **kw)
    return ram


async def read_write_case(dut, addr24, miso_edge="fall", hs=False, n=40, seed=1, **ramkw):
    aw = 24 if addr24 else 16
    await io_reset(dut, addr24, int(hs))
    ram = make_ram(dut, addr_bits=aw, miso_edge=miso_edge, hs=hs, seed=seed, **ramkw)
    rng = random.Random(seed)
    for c in range(0, 1 << 15, 97):
        ram.set_cell(c, rng.randrange(1 << 16))
    ram.start()
    shadow = {}
    try:
        for _ in range(n):
            cell = rng.choice([0, 1, 0x7FFF, 0x4000, rng.randrange(1 << 15)])
            if rng.random() < 0.5:
                w = rng.randrange(1 << 16)
                _, cycles = await access(dut, 1, cell, w)
                shadow[cell] = w
                cmd, addr, data, nbits, _ = ram.txns[-1]
                assert cmd == 0x02
                assert data == bytes([w >> 8, w & 0xFF]), (cell, w, data)
            else:
                rdata, cycles = await access(dut, 0, cell)
                want = shadow.get(cell, ram.cell(cell))
                cmd, addr, data, nbits, _ = ram.txns[-1]
                assert cmd == 0x03
                assert rdata == want, f"read cell {cell:#x}: got {rdata:#06x}, want {want:#06x}"
            assert addr == 2 * cell, f"wire address {addr:#x} for cell {cell:#x}"
            assert nbits == 8 + aw + 16, f"{nbits} SCK cycles"
            assert ram.cell(cell) == shadow.get(cell, ram.cell(cell))
            if not hs:
                # 2 clk per bit, +1 to start; plus what is left of the CS gap
                # after the previous access
                lo = 2 * nbits + 1
                assert lo <= cycles <= lo + CS_GAP, cycles
        assert len(ram.txns) == n
        for t in ram.txns[1:]:
            assert t[4] >= CS_GAP, f"CS_N high for only {t[4]} clk"
    finally:
        ram.stop()
    ram.check()
    return ram


@cocotb.test(**skip_gl)
async def test_idle_after_reset(dut):
    """CS_N high, SCK and MOSI low, no done, and nothing happens without req."""
    await setup(dut)
    await io_reset(dut)
    for _ in range(50):
        await FallingEdge(dut.clk)
        assert (ival(dut.io_cs_n), ival(dut.io_sck), ival(dut.io_mosi), ival(dut.io_done)) == (1, 0, 0, 0)


@cocotb.test(**skip_gl)
async def test_rw_addr16(dut):
    """Reads and writes, 16-bit address (spi-ram-emu / 23LC512)."""
    await setup(dut)
    await read_write_case(dut, addr24=0)


@cocotb.test(**skip_gl)
async def test_rw_addr24(dut):
    """Reads and writes, 24-bit address (APS6404 PSRAM)."""
    await setup(dut)
    await read_write_case(dut, addr24=1)


@cocotb.test(**skip_gl)
async def test_rw_miso_after_rise(dut):
    """A slave that changes MISO right after SCK rises (spi-ram-emu)."""
    await setup(dut)
    await read_write_case(dut, addr24=0, miso_edge="rise")
    await read_write_case(dut, addr24=1, miso_edge="rise")


@cocotb.test(**skip_gl)
async def test_header_bits(dut):
    """Exact header on MOSI: 0x03 / 0x02 then the byte address, MSB first."""
    await setup(dut)
    for addr24, aw in ((0, 16), (1, 24)):
        await io_reset(dut, addr24)
        ram = make_ram(dut, addr_bits=aw).start()
        for cell in (0x5555, 0x2AAA, 0x7FFF, 1):
            await access(dut, 0, cell)
            await access(dut, 1, cell, 0x1234)
        ram.stop()
        ram.check()
        for i, cell in enumerate((0x5555, 0x2AAA, 0x7FFF, 1)):
            assert ram.txns[2 * i][:2] == (0x03, 2 * cell)
            assert ram.txns[2 * i + 1][:2] == (0x02, 2 * cell)


@cocotb.test(**skip_gl)
async def test_req_held(dut):
    """req held high: one transaction per CS_GAP, never two at once."""
    await setup(dut)
    await io_reset(dut)
    ram = make_ram(dut).start()
    await FallingEdge(dut.clk)
    dut.io_req.value = 1
    dut.io_we.value = 0
    dut.io_addr.value = 3
    dones = 0
    for n in range(1200):
        await FallingEdge(dut.clk)
        dones += ival(dut.io_done) or 0
        if n == 1000:
            dut.io_req.value = 0
    ram.stop()
    ram.check()
    assert dones == len(ram.txns) >= 5
    for t in ram.txns[1:]:
        assert t[4] >= CS_GAP


@cocotb.test(**skip_gl)
async def test_handshake(dut):
    """Handshake: io stalls before the data until ACK, with any host delay."""
    await setup(dut)
    for addr24 in (0, 1):
        for delay in ((0, 0), (1, 5), (30, 60)):
            await read_write_case(
                dut, addr24, hs=True, n=20, seed=delay[1] + addr24,
                hs_delay=delay, hs_release=(0, 10),
            )


@cocotb.test(**skip_gl)
async def test_handshake_stall_length(dut):
    """The transaction is longer by the host's delay plus synchroniser latency,
    and SCK stays low with CS_N low during the stall."""
    await setup(dut)
    for delay in (0, 10, 100):
        await io_reset(dut, 0, 1)
        ram = make_ram(dut, hs=True, hs_delay=(delay, delay), hs_release=(0, 0)).start()
        _, cycles = await access(dut, 0, 5)
        ram.stop()
        ram.check()
        base = 2 * (8 + 16 + 16) + 1
        assert base + delay + 2 <= cycles <= base + delay + 4, (delay, cycles)


@cocotb.test(**skip_gl)
async def test_handshake_ack_blocks_start(dut):
    """While ACK is high (the host is not ready) no transaction starts."""
    await setup(dut)
    await io_reset(dut, 0, 1)
    dut.io_hs_ack.value = 1
    await ClockCycles(dut.clk, 3)  # through the synchroniser
    await FallingEdge(dut.clk)
    dut.io_req.value = 1
    dut.io_we.value = 0
    dut.io_addr.value = 9
    for _ in range(100):
        await FallingEdge(dut.clk)
        assert ival(dut.io_cs_n) == 1
    dut.io_hs_ack.value = 0
    for n in range(10):
        await FallingEdge(dut.clk)
        if ival(dut.io_cs_n) == 0:
            break
    else:
        raise AssertionError("no transaction after ACK fell")
    assert n <= 4, n
    dut.io_req.value = 0


@cocotb.test(**skip_gl)
async def test_handshake_off_ignores_ack(dut):
    """With the handshake off, ACK does nothing."""
    await setup(dut)
    await io_reset(dut, 0, 0)
    ram = make_ram(dut).start()
    dut.io_hs_ack.value = 1
    _, cycles = await access(dut, 0, 1)
    dut.io_hs_ack.value = 0
    await ClockCycles(dut.clk, CS_GAP + 2)
    _, cycles2 = await access(dut, 0, 2)
    ram.stop()
    ram.check()
    assert cycles == cycles2 == 2 * 40 + 1


@cocotb.test(**skip_gl)
async def test_reset_mid_transaction(dut):
    """Reset during a transfer: CS_N high and SCK low right away, then the
    next transfer is clean."""
    await setup(dut)
    await io_reset(dut)
    await FallingEdge(dut.clk)
    dut.io_req.value = 1
    dut.io_we.value = 1
    dut.io_addr.value = 7
    dut.io_wdata.value = 0xBEEF
    await ClockCycles(dut.clk, 37)
    await FallingEdge(dut.clk)
    assert ival(dut.io_cs_n) == 0
    dut.io_rst.value = 1
    await FallingEdge(dut.clk)  # synchronous reset: one edge
    assert (ival(dut.io_cs_n), ival(dut.io_sck), ival(dut.io_done)) == (1, 0, 0)
    dut.io_req.value = 0
    await FallingEdge(dut.clk)
    dut.io_rst.value = 0
    ram = make_ram(dut).start()
    ram.set_cell(7, 0x1234)
    rdata, _ = await access(dut, 0, 7)
    ram.stop()
    ram.check()
    assert rdata == 0x1234
