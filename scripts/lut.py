"""
Small script to generate LUT to ensure consistency
"""

import sys
import math
import textwrap

if __name__ == "__main__":
    # Note: maximum useful N is F+1 (i = 0 to F). at i = F = 1, the round goes to 0
    N = int(sys.argv[1])
    qmf = sys.argv[2].split(".")
    Q = int("".join([x for x in qmf[0] if x.isdigit()]))
    F = int(qmf[1])

    # float to fixed
    conv = lambda n: round(n * (2**F))

    data = []
    for i in range(0, N):
        j = 2 ** (-i)
        data.append((i, j, math.atan(j)))

    rows = "\n".join(f"'d{i}: atan_value = {Q+F}'d{conv(j)};" for i, _, j in data)
    print(
        textwrap.dedent(
            f"""
    // Generated using lut.py with N={N}, {sys.argv[2]}
    logic [WIDTH-1:0] atan_value;
    always_comb begin
        case (cordic_regs.i)
{rows}
            default: atan_value = '0;
        endcase
    end"""))