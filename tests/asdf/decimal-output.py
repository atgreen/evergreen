# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Verify actual printed decimals against exact intervals, without reading floats back."""
from decimal import Decimal
from fractions import Fraction
from pathlib import Path
from random import Random
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"


def cases(width, bias):
    hidden = 1 << width
    limit = (2 * bias + 1) * hidden
    # Every power of two and its neighbours. Include gradual underflow,
    # the normal transition, the last finite binade and arbitrary mantissas.
    samples = {1, 2, 3, limit - 1}
    for power in [1 << i for i in range(width)] + [i * hidden for i in range(1, 2 * bias + 1)]:
        samples.update((power - 1, power, power + 1))
    rng = Random(width)
    samples.update(rng.randrange(1, limit) for _ in range(2000))
    return sorted(samples - {0})


def check(bits, width, bias, text):
    field, fraction = divmod(bits, 1 << width)
    m = fraction + ((1 << width) if field else 0)
    step = Fraction(2) ** (max(field, 1) - bias - width)
    x = m * step
    lo = x - step / (4 if field > 1 and not fraction else 2)
    hi = x + step / 2

    def fits(y):
        return lo < y < hi if m & 1 else lo <= y <= hi

    dec = Decimal(text.lower().replace("d", "e"))
    y = Fraction(dec)
    assert fits(y), (bits, text, lo, hi)
    # Ignore the mandatory fractional zero in e.g. 1.0d23 without
    # rounding the number to the Decimal context precision.
    digits = dec.as_tuple().digits
    trailing = 0
    while digits[-1 - trailing] == 0:
        trailing += 1
    unit = Fraction(10) ** (dec.as_tuple().exponent + trailing)
    # Any shorter candidate is a multiple of ten units. Test both
    # neighbours of X on that coarser grid, including a possible carry.
    if len(digits) - trailing > 1:
        coarse = 10 * unit
        below = (x // coarse) * coarse
        assert not fits(below) and not fits(below + coarse), (bits, text)
    # Check nearest and ties-to-even among candidates of the same length.
    for neighbour in (y - unit, y + unit):
        if fits(neighbour):
            assert abs(x - y) <= abs(x - neighbour), (bits, text)
            if abs(x - y) == abs(x - neighbour):
                assert (y // unit) % 2 == 0, (bits, text)


def run(width, bias):
    values = cases(width, bias)
    operation = ("(egcl-prim:bits-single bits)" if width == 23 else
                 "(egcl-prim:words-double (ldb (byte 32 0) bits) (ash bits -32))")
    forms = []
    for i in range(0, len(values), 64):
        numbers = " ".join(map(str, values[i:i + 64]))
        forms.append(f"(dolist (bits '({numbers})) (let ((x {operation})) "
                     '(write-line (prin1-to-string x)) (write-line (format nil "~F" x))))')
    result = subprocess.run([binary, "--no-sysinit", "--no-userinit"], text=True,
                            input="\n".join(forms) + "\n", capture_output=True,
                            check=True, timeout=180)
    lines = [line for line in result.stdout.splitlines() if line != "NIL"]
    assert not result.stderr, result.stderr[:500]
    assert len(lines) == len(values) * 2, len(lines)
    for bits, text, fixed in zip(values, lines[::2], lines[1::2], strict=True):
        check(bits, width, bias, text)
        # The same digits must survive fixed-point placement, including
        # hundreds of leading or trailing zeroes for extreme exponents.
        expected = format(Decimal(text.lower().replace("d", "e")), "f")
        if "." in expected:
            expected = expected.rstrip("0").rstrip(".")
        if "." not in expected:
            expected += ".0"
        assert fixed == expected, (bits, fixed, expected)
    print(f"Verified {len(values)} printed values with {width} fraction bits")


if __name__ == "__main__":
    run(23, 127)
    run(52, 1023)
