"""
Small script to generate LUT to ensure consistency
"""
import sys
import math

if __name__ == "__main__":
    N = int(sys.argv[1])
    qmf = sys.argv[2].split('.')
    Q = int(''.join([x for x in qmf[0] if x.isdigit()]))
    F = int(qmf[1])

    # float to fixed
    conv = lambda n: round(n * (2**F))

    data = [(i, conv(2**(-i)), conv(math.atan(2**(-i)))) for i in range(0, N)]
    print([f"{x[0]} {x[1]:b} {x[2]:b}" for x in data])