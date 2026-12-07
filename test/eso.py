"""Shared test support for eso-cordic: assembler, reference model, SPI RAM model.

Memory is CELL_WIDTH = 16-bit cells. Code is cells 0..255 (pc), data is cell
DATA_OFFSET + q. On the SPI wire a cell is 2 bytes at byte address 2 * cell,
MSB first.
"""

import math
import random

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge

# ---------------------------------------------------------------- constants

WIDTH = 13  # Q3.10
F = 10
SCALE = round(1 / 1.646760 * (1 << F))  # 622: SV int'(real) rounds
ATAN = [804, 475, 251, 127, 64, 32, 0, 0]  # cpu.sv LUT, i = 0..7
DATA_OFFSET = 256
CS_GAP = 16

X, Y, Z, Q = 0, 1, 2, 3
REG_NAMES = "xyzq"
JMP, JZ, JNZ, JN, JNN = 0, 1, 2, 3, 4

# cpu state encoding (dbg_state)
S_IDLE, S_FETCH, S_DECODE, S_EXECUTE = 0, 1, 2, 3

# CORDIC dir field
DIR_NATURAL, DIR_SUB, DIR_ADD = 0, 2, 3


def sx(v, bits=WIDTH):
    """Wrap v to a signed `bits`-bit value."""
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def to_fix(f):
    return sx(round(f * (1 << F)))


def to_float(v):
    return sx(v) / (1 << F)


def data_cell(q):
    """Cell index the cpu uses for mem[q]."""
    return (DATA_OFFSET + (q & ((1 << WIDTH) - 1))) & 0x7FFF


# ---------------------------------------------------------------- encoding


def enc_cordic(m, w, dir=DIR_NATURAL, i0=0, last=0, scale=0):
    return (0 << 13) | (m << 12) | (w << 11) | (dir << 9) | (i0 << 6) | (last << 3) | (scale << 2)


def enc_imm(dst):
    return (1 << 13) | (dst << 11)


def enc_mov(dst, src):
    return (2 << 13) | (dst << 11) | (src << 9)


def enc_br(cond, reg, target):
    return (3 << 13) | (cond << 10) | (reg << 8) | (target & 0xFF)


def enc_rd(dst):
    return (4 << 13) | (dst << 11)


def enc_wr(src):
    return (5 << 13) | (src << 11)


class Asm:
    """Tiny assembler with labels. Call .assemble() for the code words."""

    def __init__(self):
        self.words = []
        self.labels = {}
        self.fixups = []  # (index, label)
        self.starts = []  # word index of every instruction (not IMM constants)

    def _emit(self, w):
        self.starts.append(len(self.words))
        self.words.append(w & 0xFFFF)

    def here(self):
        return len(self.words)

    def label(self, name):
        assert name not in self.labels, name
        self.labels[name] = len(self.words)

    def imm(self, dst, value):
        self._emit(enc_imm(dst))
        self.words.append(value & 0xFFFF)

    def immf(self, dst, f):
        self.imm(dst, to_fix(f))

    def mov(self, dst, src):
        self._emit(enc_mov(dst, src))

    def rd(self, dst):
        self._emit(enc_rd(dst))

    def wr(self, src):
        self._emit(enc_wr(src))

    def cordic(self, m, w, dir=DIR_NATURAL, i0=0, last=0, scale=0):
        self._emit(enc_cordic(m, w, dir, i0, last, scale))

    def nop(self, op=6):
        self._emit(op << 13)

    def br(self, cond, reg, target):
        if isinstance(target, str):
            self.fixups.append((len(self.words), target))
            target = 0
        self._emit(enc_br(cond, reg, target))

    def jmp(self, target):
        self.br(JMP, X, target)

    def store(self, cell_q, src):
        """mem[cell_q] <- src (clobbers q)."""
        self.imm(Q, cell_q)
        self.wr(src)

    def halt(self):
        """JMP to itself. Returns its address."""
        addr = self.here()
        self.label(f"_halt{addr}")
        self.br(JMP, X, addr)
        return addr

    def assemble(self):
        words = list(self.words)
        for idx, name in self.fixups:
            words[idx] = enc_br((words[idx] >> 10) & 7, (words[idx] >> 8) & 3, self.labels[name])
        assert len(words) <= 256, "program does not fit in 256 code cells"
        return words


# ---------------------------------------------------------------- reference model


class Iss:
    """Bit-exact instruction-level model of cpu.sv.

    mem maps cell index -> 16-bit word; missing cells read as 0.
    """

    def __init__(self, mem, regs=(0, 0, 0, 0)):
        self.mem = mem
        self.r = list(regs)
        self.pc = 0
        self.i = 0

    def cell(self, c):
        return self.mem.get(c, 0)

    def step(self):
        w = self.cell(self.pc)
        op = w >> 13
        self.pc = (self.pc + 1) & 0xFF
        dst = (w >> 11) & 3
        if op == 0:
            self._cordic(w)
        elif op == 1:
            self.r[dst] = sx(self.cell(self.pc))
            self.pc = (self.pc + 1) & 0xFF
        elif op == 2:
            self.r[dst] = self.r[(w >> 9) & 3]
        elif op == 3:
            cond, v, t = (w >> 10) & 7, self.r[(w >> 8) & 3], w & 0xFF
            take = {0: True, 1: v == 0, 2: v != 0, 3: v < 0, 4: v >= 0}.get(cond, False)
            if take:
                self.pc = t
        elif op == 4:
            self.r[dst] = sx(self.cell(data_cell(self.r[Q])))
        elif op == 5:
            self.mem[data_cell(self.r[Q])] = self.r[dst] & 0xFFFF
        # 6, 7: nop

    def _cordic(self, w):
        m, wv = (w >> 12) & 1, (w >> 11) & 1
        dr, i0, last, scale = (w >> 9) & 3, (w >> 6) & 7, (w >> 3) & 7, (w >> 2) & 1
        x, y, z = self.r[X], self.r[Y], self.r[Z]
        self.i = i0
        if scale:
            x, y = SCALE, 0
        while True:
            i = self.i
            if dr >> 1:
                d = dr & 1
            else:
                d = int(y < 0) if wv else int(z >= 0)
            xs, ys = x >> i, y >> i  # arithmetic shift
            step = ATAN[i] if m else ((1 << F) >> i)
            nx = (x - ys if d else x + ys) if m else x
            ny = y + xs if d else y - xs
            nz = z if dr >> 1 else (z - step if d else z + step)
            x, y, z = sx(nx), sx(ny), sx(nz)
            self.i = (i + 1) & 7
            if i == last:
                break
        self.r[X], self.r[Y], self.r[Z] = x, y, z

    def run(self, halt_addr, max_steps=100_000):
        for _ in range(max_steps):
            if self.pc == halt_addr:
                return
            self.step()
        raise AssertionError("ISS did not reach halt")


def code_mem(words):
    return {i: w for i, w in enumerate(words)}


# ---------------------------------------------------------------- random programs


def random_program(rng, length=30):
    """Random program (an Asm), all branches forward. Data accesses stay in
    q = 0..31. Finish it with dump_and_halt().
    """
    a = Asm()
    # registers are not reset in hardware: give them values first
    for r in (X, Y, Z):
        a.imm(r, rng.randrange(1 << 16))
    a.imm(Q, rng.randrange(32))

    pending = []  # labels to place later
    n_labels = 0
    for _ in range(length):
        # place due labels
        while pending and pending[0][0] <= 0:
            a.label(pending.pop(0)[1])
        pending = [(c - 1, n) for c, n in pending]

        kind = rng.choices(
            ["imm", "immq", "mov", "rd", "wr", "br", "cordic", "nop"],
            weights=[3, 2, 3, 2, 3, 3, 4, 1],
        )[0]
        if kind == "imm":
            a.imm(rng.choice((X, Y, Z)), rng.randrange(1 << 16))
        elif kind == "immq":
            a.imm(Q, rng.randrange(32))
        elif kind == "mov":
            a.mov(rng.choice((X, Y, Z)), rng.randrange(4))
        elif kind == "rd":
            a.rd(rng.choice((X, Y, Z)))
        elif kind == "wr":
            a.wr(rng.randrange(4))
        elif kind == "br":
            name = f"L{n_labels}"
            n_labels += 1
            a.br(rng.randrange(8), rng.randrange(4), name)
            pending.append((rng.randrange(1, 6), name))
            pending.sort()
        elif kind == "cordic":
            a.cordic(
                rng.randrange(2), rng.randrange(2), rng.randrange(4),
                rng.randrange(8), rng.randrange(8), rng.randrange(2),
            )
        else:
            a.nop(rng.choice((6, 7)))
    for _, name in pending:
        a.label(name)
    return a


DUMP_Q = 64  # cells DATA_OFFSET + 64.. hold the register dump


def dump_and_halt(a):
    """Dump x, y, z to q = DUMP_Q.. and halt. Returns the halt address.

    q itself is checked through the addresses of the program's writes.
    """
    a.imm(Q, DUMP_Q + 0)
    a.wr(X)
    a.imm(Q, DUMP_Q + 1)
    a.wr(Y)
    a.imm(Q, DUMP_Q + 2)
    a.wr(Z)
    return a.halt()


# ---------------------------------------------------------------- SPI RAM model


class SpiRam:
    """SPI RAM slave (23LC512 / APS6404 style), sampled every clk falling edge.

    The DUT changes its outputs on clk rising edges, so sampling on falling
    edges sees settled values. MISO is driven at the falling edge too, half a
    clk before the DUT samples it.

    pins: object with read_cs(), read_sck(), read_mosi(), write_miso(bit),
          and optional write_ack(bit) for the handshake.
    addr_bits: 16 or 24.
    miso_edge: "fall" (real 23LC512: data changes after SCK falls) or
               "rise" (spi-ram-emu: data changes after SCK rises).
    hs: handshake host: delays ACK by hs_delay clk after the header, and drops
        it hs_release clk after CS_N rises.
    """

    def __init__(self, clk, pins, addr_bits=16, miso_edge="fall", hs=False,
                 hs_delay=(3, 12), hs_release=(0, 6), rng=None, log=None):
        self.clk = clk
        self.pins = pins
        self.addr_bits = addr_bits
        self.miso_edge = miso_edge
        self.hs = hs
        self.hs_delay = hs_delay
        self.hs_release = hs_release
        self.rng = rng or random.Random(1)
        self.log = log
        self.mem = bytearray(1 << 17)
        self.txns = []  # (cmd, addr, data_bytes, n_sck, gap_before)
        self.errors = []
        self.reads = []  # byte addresses of read transactions, in order
        self._task = None

    # memory helpers (cells)
    def load_cells(self, cells, base=0):
        for i, w in enumerate(cells):
            self.set_cell(base + i, w)

    def load_mem(self, mem):
        for c, w in mem.items():
            self.set_cell(c, w)

    def set_cell(self, c, w):
        self.mem[2 * c] = (w >> 8) & 0xFF
        self.mem[2 * c + 1] = w & 0xFF

    def cell(self, c):
        return (self.mem[2 * c] << 8) | self.mem[2 * c + 1]

    def error(self, msg):
        if self.log:
            self.log.error("SPI RAM: " + msg)
        self.errors.append(msg)

    def check(self):
        assert not self.errors, f"SPI RAM protocol errors: {self.errors[:5]}"

    def start(self):
        self._task = cocotb.start_soon(self._run())
        return self

    def stop(self):
        if self._task:
            self._task.cancel()
            self._task = None

    def _bit(self, k):
        """k-th data bit of the current read (MSB first, sequential bytes)."""
        a = (self.addr + k // 8) % len(self.mem)
        return (self.mem[a] >> (7 - k % 8)) & 1

    async def _run(self):
        p = self.pins
        rng = self.rng
        hdr_bits = 8 + self.addr_bits
        active = False
        prev_sck = 0
        gap = 10_000  # clocks with CS_N high
        ack = 0
        ack_countdown = None  # clocks until ACK rises (stall)
        release_countdown = None  # clocks until ACK falls
        if self.hs:
            p.write_ack(0)
        p.write_miso(rng.randrange(2))
        while True:
            await FallingEdge(self.clk)
            cs, sck, mosi = p.read_cs(), p.read_sck(), p.read_mosi()
            if cs is None or sck is None:
                prev_sck = 0
                continue

            if cs:
                if active:
                    # end of transaction
                    active = False
                    if sck:
                        self.error("SCK high when CS_N rose")
                    self.txns.append((self.cmd, self.addr, bytes(self.data), self.nbits, self.gap_before))
                    if self.cmd == 0x03:
                        self.reads.append(self.addr)
                    if self.hs:
                        release_countdown = rng.randint(*self.hs_release)
                gap += 1
                if self.hs and release_countdown is not None:
                    if release_countdown == 0:
                        ack = 0
                        p.write_ack(0)
                        release_countdown = None
                    else:
                        release_countdown -= 1
                p.write_miso(rng.randrange(2))
                prev_sck = sck
                continue

            if not active:
                # CS_N fell
                active = True
                if sck:
                    self.error("SCK high when CS_N fell (not mode 0)")
                if self.hs and ack:
                    self.error("transaction started while ACK still high")
                self.cmd = 0
                self.addr = 0
                self.nbits = 0
                self.data = bytearray()
                self.wbyte = 0
                self.gap_before = gap
                gap = 0
                ack_countdown = None

            rising = sck and not prev_sck
            falling = prev_sck and not sck

            if rising:
                n = self.nbits
                self.nbits += 1
                if self.hs and n == hdr_bits and not ack:
                    self.error("SCK rose during the handshake stall")
                if mosi is None:
                    self.error(f"MOSI undefined at bit {n}")
                    mosi = 0
                if n < 8:
                    self.cmd = (self.cmd << 1) | mosi
                elif n < hdr_bits:
                    self.addr = (self.addr << 1) | mosi
                else:
                    k = n - hdr_bits
                    if self.cmd == 0x02:
                        self.wbyte = (self.wbyte << 1) | mosi
                        if k % 8 == 7:
                            self.mem[(self.addr + k // 8) % len(self.mem)] = self.wbyte
                            self.data.append(self.wbyte)
                            self.wbyte = 0
                    elif self.cmd == 0x03:
                        if k % 8 == 0:
                            self.data.append(self.mem[(self.addr + k // 8) % len(self.mem)])
                    else:
                        self.error(f"unknown command {self.cmd:#04x}")
                if n == 7 and self.cmd not in (0x02, 0x03):
                    self.error(f"unknown command {self.cmd:#04x}")
                # spi-ram-emu style: next bit right after the rising edge
                if self.miso_edge == "rise" and self.cmd == 0x03 and self.nbits >= hdr_bits and not self.hs:
                    p.write_miso(self._bit(self.nbits - hdr_bits))

            if falling:
                if self.nbits == hdr_bits and self.hs:
                    # header done: stall the master
                    ack_countdown = rng.randint(*self.hs_delay)
                    p.write_miso(rng.randrange(2))
                elif self.cmd == 0x03 and self.nbits >= hdr_bits and (self.miso_edge == "fall" or self.hs):
                    p.write_miso(self._bit(self.nbits - hdr_bits))
                elif self.nbits < hdr_bits:
                    p.write_miso(rng.randrange(2))  # hi-Z on a real chip

            if ack_countdown is not None:
                if ack_countdown == 0:
                    if self.cmd == 0x03:
                        p.write_miso(self._bit(0))
                    ack = 1
                    p.write_ack(1)
                    ack_countdown = None
                else:
                    ack_countdown -= 1

            prev_sck = sck


def ival(sig):
    """int value of a signal, or None if it has X/Z bits."""
    try:
        return int(sig.value)
    except ValueError:
        return None


async def wait_for(clk, cond, max_cycles, what="condition"):
    for _ in range(max_cycles):
        if cond():
            return
        await ClockCycles(clk, 1)
    raise AssertionError(f"timeout waiting for {what}")


def close(a, b, tol):
    return math.isclose(a, b, abs_tol=tol)
