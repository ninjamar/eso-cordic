"""Client for the Basys3 host port (fpga/host.sv): load programs into the
on-board SPI RAM, run the core, read results back.

Connects over TCP to fpga/scripts/uart_bridge.py (which runs where the board's
USB is attached, e.g. the OrbStack `vivado` machine), or straight to a serial
port. Pick with SPINCORE_BOARD:
    SPINCORE_BOARD=tcp://vivado.orb.local:4000     (default)
    SPINCORE_BOARD=serial:///dev/ttyUSB1           (needs pyserial)
"""

import os
import socket
import struct
import time
from dataclasses import dataclass
from urllib.parse import urlparse

DEFAULT_URL = "tcp://vivado.orb.local:4000"
BAUD = 1_000_000
CORE_HZ = 10_000_000

# mode bits (ui_in[2:0])
PMOD, ADDR24, HS_EN = 1, 2, 4

RAM_BYTES = 1 << 16
CHUNK = 4096  # bytes per W/R command


class BoardError(Exception):
    pass


@dataclass
class Status:
    run: bool
    halted: bool
    hs_ack: bool
    mode: int
    ext: bool
    uo_out: int
    cycles: int
    txns: int

    @classmethod
    def parse(cls, b):
        flags, uo, cycles, txns = struct.unpack(">BBII", b)
        return cls(bool(flags & 1), bool(flags & 2), bool(flags & 4), (flags >> 3) & 7,
                   bool(flags & 64), uo, cycles, txns)


class _Tcp:
    def __init__(self, host, port, timeout):
        self.timeout_s = timeout
        self.s = socket.create_connection((host, port), timeout=timeout)
        self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.s.settimeout(timeout)

    def write(self, b):
        self.s.sendall(b)

    def read(self, n):
        out = bytearray()
        while len(out) < n:
            try:
                chunk = self.s.recv(n - len(out))
            except socket.timeout:
                break
            if not chunk:
                raise BoardError("bridge closed the connection")
            out += chunk
        return bytes(out)

    def flush_input(self):
        self.s.setblocking(False)
        try:
            while self.s.recv(4096):
                pass
        except (BlockingIOError, socket.timeout):
            pass
        finally:
            self.s.setblocking(True)
            self.s.settimeout(self.timeout_s)

    def close(self):
        self.s.close()


class _Serial:
    def __init__(self, path, timeout):
        import serial  # pyserial
        self.p = serial.Serial(path, BAUD, timeout=timeout)

    def write(self, b):
        self.p.write(b)

    def read(self, n):
        return self.p.read(n)

    def flush_input(self):
        self.p.reset_input_buffer()

    def close(self):
        self.p.close()


class Board:
    def __init__(self, url=None, timeout=2.0):
        url = url or os.environ.get("SPINCORE_BOARD", DEFAULT_URL)
        u = urlparse(url)
        if u.scheme == "tcp":
            self.io = _Tcp(u.hostname, u.port or 4000, timeout)
        elif u.scheme == "serial":
            self.io = _Serial(u.path, timeout)
        else:
            raise ValueError(f"bad SPINCORE_BOARD url {url!r}")
        self.sync()

    def close(self):
        self.io.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    # ------------------------------------------------------------ protocol

    def _read(self, n, what):
        b = self.io.read(n)
        if len(b) != n:
            raise BoardError(f"{what}: got {len(b)} of {n} bytes")
        return b

    def _ok(self, what):
        b = self._read(1, what)
        if b != b"K":
            raise BoardError(f"{what}: answer {b!r}, want b'K'")

    def sync(self):
        """Drop any half-sent command (the board times out after ~0.2 s) and
        check the board answers."""
        for _ in range(3):
            self.io.flush_input()
            self.io.write(b"I")
            if self.io.read(4) == b"SPC1":
                return
            time.sleep(0.3)
            self.io.flush_input()
        raise BoardError("no answer from the board (is the bitstream loaded and the bridge running?)")

    def write(self, addr, data):
        """Write bytes at a byte address."""
        data = bytes(data)
        for off in range(0, len(data), CHUNK):
            part = data[off:off + CHUNK]
            self.io.write(struct.pack(">cHH", b"W", (addr + off) & 0xFFFF, len(part)) + part)
            self._ok("W")

    def read(self, addr, n):
        out = bytearray()
        for off in range(0, n, CHUNK):
            k = min(CHUNK, n - off)
            self.io.write(struct.pack(">cHH", b"R", (addr + off) & 0xFFFF, k))
            out += self._read(k, "R")
        return bytes(out)

    def control(self, run, mode=0, ext=False):
        self.io.write(bytes([ord("C"), int(run) | (mode & 7) << 1 | int(ext) << 4]))
        self._ok("C")

    def set_halt(self, byte_addr):
        """Stop the core when it reads byte_addr (None: never)."""
        self.io.write(struct.pack(">cH", b"H", 0xFFFF if byte_addr is None else byte_addr))
        self._ok("H")

    def set_hs_delay(self, clocks):
        self.io.write(bytes([ord("D"), clocks & 0xFF]))
        self._ok("D")

    def status(self):
        self.io.write(b"S")
        return Status.parse(self._read(10, "S"))

    # ------------------------------------------------------------ cells

    def write_cells(self, cell, words):
        self.write(2 * cell, b"".join(struct.pack(">H", w & 0xFFFF) for w in words))

    def read_cells(self, cell, n):
        return list(struct.unpack(f">{n}H", self.read(2 * cell, 2 * n)))

    # ------------------------------------------------------------ running

    def run(self, mode=0, halt_cell=None, timeout=5.0, hs_delay=8):
        """Reset the core, start it on the internal RAM in `mode`, and wait
        until it fetches halt_cell (if given). Returns the final Status."""
        self.control(run=False, mode=mode)
        self.set_hs_delay(hs_delay)
        self.set_halt(None if halt_cell is None else 2 * halt_cell)
        self.control(run=True, mode=mode)
        if halt_cell is None:
            return self.status()
        deadline = time.monotonic() + timeout
        while True:
            st = self.status()
            if st.halted:
                return st
            if time.monotonic() > deadline:
                self.control(run=False, mode=mode)
                raise BoardError(f"core did not reach cell {halt_cell} in {timeout} s: {st}")
            time.sleep(0.005)

    def release(self):
        """Back to the power-up state: core on the JA Pmod, free running."""
        self.set_halt(None)
        self.control(run=True, mode=0, ext=True)
