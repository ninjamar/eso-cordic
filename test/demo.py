"""Board demo: the CPU computes sin and cos on the FPGA with its CORDIC unit.

Assembles a small program, sends the bytecode to the board's SPI RAM, runs
the core until it halts, reads the results back and plots them.

    uv run python test/demo.py            (bridge: SPINCORE_BOARD, see board.py)
"""

import math
import time

from board import Board
from spincore import DIR_NATURAL, X, Y, Z, Asm, Iss, code_mem, data_cell, sx, to_float

ANGLES = [-1.5 + 0.25 * k for k in range(13)]  # radians
COS_Q, SIN_Q = 0, 16  # results: cos(a_k) at q = k, sin(a_k) at q = 16 + k


def program():
    a = Asm()
    for k, angle in enumerate(ANGLES):
        a.immf(Z, angle)                                    # z = angle
        a.cordic(1, 0, DIR_NATURAL, 0, 5, scale=1)          # x, y = cos z, sin z
        a.store(COS_Q + k, X)                               # mem[k]      = x
        a.store(SIN_Q + k, Y)                               # mem[16 + k] = y
    halt = a.halt()
    return a.assemble(), halt


def bar(v, width=24):
    """Text bar for v in [-1, 1], centred."""
    n = round(abs(v) * width)
    return (" " * (width - n) + "█" * n + "│" + " " * width) if v < 0 else (" " * width + "│" + "█" * n + " " * (width - n))


def main():
    words, halt = program()
    print(f"program: {len(words)} words of bytecode, halts at pc {halt}")
    for i in range(0, len(words), 12):
        print(f"  {i:3d}: " + " ".join(f"{w:04x}" for w in words[i:i + 12]))

    with Board() as b:
        t0 = time.monotonic()
        b.control(run=False)
        b.write_cells(0, words)
        b.write_cells(data_cell(0), [0] * 32)
        st = b.run(halt_cell=halt)
        res = b.read_cells(data_cell(0), 32)
        dt = time.monotonic() - t0
        b.release()

    print(f"\nboard: halted after {st.cycles} cycles ({st.cycles / 10:.0f} µs at 10 MHz), "
          f"{st.txns} SPI transactions; round trip {dt * 1000:.0f} ms\n")

    iss = Iss(code_mem(words))
    iss.run(halt)

    print(f"{'angle':>6} {'cos':>7} {'err':>7} {'sin':>7} {'err':>7}   sin(angle)")
    worst = 0.0
    for k, angle in enumerate(ANGLES):
        c, s = to_float(sx(res[COS_Q + k], 16)), to_float(sx(res[SIN_Q + k], 16))
        ec, es = c - math.cos(angle), s - math.sin(angle)
        worst = max(worst, abs(ec), abs(es))
        print(f"{angle:6.2f} {c:7.3f} {ec:+7.3f} {s:7.3f} {es:+7.3f}   {bar(s)}")

    match = all(res[q] == iss.mem.get(data_cell(q), 0) for q in range(32))
    print(f"\nworst error vs math.sin/cos: {worst:.3f}")
    print(f"bit-exact with the reference model: {'yes' if match else 'NO'}")


if __name__ == "__main__":
    main()
