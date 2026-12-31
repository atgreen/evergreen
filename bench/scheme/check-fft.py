#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise the pinned in-place FFT on nonzero complex inputs outside timing."""
import cmath
import math
import subprocess

from run import checkout, command, program


def check():
    checkout()
    sizes = [2, 4, 8, 32, 128]
    source = program("auto", "fft").removesuffix("(run-benchmark)\n")
    reference = []
    for size in sizes:
        data = [complex(i % 5 - 2, (3 * i + 1) % 11 - 5) for i in range(size)]
        # four1 uses the positive sign and interleaved real and imaginary parts.
        for k in range(size):
            value = sum(x * cmath.exp(2j * math.pi * k * i / size)
                        for i, x in enumerate(data))
            reference.extend((value.real, value.imag))
        args = " ".join(str(c) for x in data for c in (x.real, x.imag))
        source += f"""(let ((v (vector-copy #({args}))))
  (four1 v)
  (vector-for-each (lambda (x) (write x) (newline)) v))
"""
    for tier in ("t1", "t2", "auto"):
        cmd, env = command(tier, "-")
        p = subprocess.run(cmd, env=env, input=source, capture_output=True,
                           text=True, timeout=90)
        if p.returncode or p.stderr:
            raise ValueError(p.stderr)
        values = [float(x) for x in p.stdout.splitlines()]
        # The O(n²) sum and FFT round their intermediate values differently.
        error = max(abs(a - b) for a, b in zip(reference, values, strict=True))
        if not math.isfinite(error) or error > 1e-9 or not all(map(math.isfinite, values)):
            raise ValueError(f"{tier} FFT error {error}")
        print(tier, len(values), "components, maximum absolute error", error)


if __name__ == "__main__":
    check()
