# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

from pathlib import Path
import struct
import tempfile
import unittest

from traffic import attribute, bodies


HEADER = struct.pack("<4I24x", 0x4A695444, 1, 40, 62)


def entry(address, name, code):
    payload = name + b"\0" + code
    return struct.pack("<II24xQQ8x", 0, 56 + len(payload), address, len(code)) + payload


class Traffic(unittest.TestCase):
    def test_ranges_and_moves(self):
        # Load from RBP, store through RSP, copy RAX into RDX, return.
        first = entry(100, b"T1:f", bytes.fromhex("488b45f8 48890424 4889c2 c3"))
        second = entry(112, b"T2:f", b"\xc3")
        with tempfile.TemporaryDirectory() as tmp:
            counts = attribute(HEADER + second + first + first,
                               [99, 100, 100, 101, 104, 108, 111, 112, 113],
                               Path(tmp) / "code")
        self.assertEqual(counts["T1:f"], dict(stack_load=2, stack_store=1,
                                               reg_move=1, other=1, undecoded=1))
        self.assertEqual(counts["T2:f"], dict(other=1))
        self.assertEqual(counts["unmapped"], dict(other=2))

    def test_ambiguous_ranges(self):
        first = entry(100, b"T1:f", b"\x90\xc3")
        for bad in [first[:-1], first + entry(100, b"T2:f", b"\xc3"),
                    first + entry(101, b"T2:f", b"\xc3")]:
            with self.assertRaises(ValueError):
                bodies(HEADER + bad)


if __name__ == "__main__":
    unittest.main()
