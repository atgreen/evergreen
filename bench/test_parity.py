# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise the preview timing gate without perf or a native toolchain."""
import contextlib
import csv
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import adaptive
import pairs
import parity
import report


class Parity(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "samples.csv"
        self.rows = []
        checksum = report.checksum()
        for block in range(21):
            order = 0
            for kernel, tiers in parity.TIERS.items():
                for item in tiers:
                    row = dict.fromkeys(pairs.COLUMNS, 1)
                    row.update(dict.fromkeys((*parity.PROMOTION, *parity.EXECUTION,
                                              "offset", "decision"), ""))
                    row.update(kernel=kernel, block=block, order=order, ops=report.BATCH,
                               sum=checksum, wall_ns=200000000, cpu_ns=190000000)
                    if item in parity.CONTROLS:
                        row.update(tier=item, wall_ns=300000000)
                    else:
                        tier, offset = item
                        row.update(tier=tier, offset=offset, entry_pc=4096+offset,
                                   loop_pc=4100+offset, text=256, steady_exits=0, timed_calls=1,
                                   recovery_exits=1 if kernel == "ARITHMETIC" else
                                   (3 if tier == "AUTO" else 2))
                        if tier == "AUTO":
                            row.update(decision="INLINE" if kernel == "NAMED" else "GROUPED",
                                       site=14, heat=16384, t1_calls=2, warm_ns=10,
                                       publication_ns=50, t2_compile_ns=30)
                    self.rows.append(row)
                    order += 1

    def read(self, inline_study=False):
        with self.path.open("w") as file:
            out = csv.DictWriter(file, self.rows[0].keys())
            out.writeheader()
            out.writerows(self.rows)
        return parity.read(self.path, inline_study)

    def test_inline_study(self):
        self.rows = [r for r in self.rows if r["kernel"] == "NAMED"
                     and r["tier"] in ("TYPED", "SPEED", "AUTO")]
        for index, row in enumerate(self.rows):
            row["order"] = index % 6
            if row["tier"] == "SPEED":
                row["tier"] = "INLINE"
        groups = self.read(inline_study=True)["NAMED"]
        self.assertEqual(len(groups["INLINE"]), 21)
        with self.assertRaises(ValueError):
            self.read()
        next(r for r in self.rows if r["tier"] == "AUTO")["decision"] = "ASSIGNED"
        with self.assertRaisesRegex(ValueError, "Expected guarded inlining"):
            self.read(inline_study=True)

    def test_incomplete(self):
        for count in (1, 21):
            del self.rows[-count:]
            with self.assertRaises(ValueError):
                self.read()

    def test_reject_invalid_auto(self):
        row = next(r for r in self.rows if r["tier"] == "AUTO")
        for field, value in (("heat", 8192), ("decision", "DECLINED"), ("entry_pc", 4097),
                             ("offset", 16), ("timed_calls", 0), ("steady_exits", 1),
                             ("recovery_exits", 0), ("loop_pc", 5000), ("cycles", "NA"),
                             ("sum", 0), ("publication_ns", 1)):
            with self.subTest(field=field), patch.dict(row, {field: value}):
                with self.assertRaises(ValueError):
                    self.read()

    def test_thresholds(self):
        data = self.read()
        auto = data["NAMED"]["AUTO", 48]
        self.assertEqual(auto[0]["first"], 63)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertTrue(parity.summarize(data))
            for r in auto:
                r["cpu_ns"] += 1
            self.assertFalse(parity.summarize(data))
            for r in auto:
                r["cpu_ns"] -= 1
            for r in data["ARITHMETIC"]["SBCL"]:
                r["wall_ns"] = 200000000
            self.assertFalse(parity.summarize(data))

    def test_break_even(self):
        other = dict(wall=2, first=100)
        self.assertEqual(parity.crossover(dict(wall=1, first=300), other), 200)
        self.assertEqual(parity.crossover(dict(wall=1, first=50), other), 0)
        self.assertEqual(parity.crossover(dict(wall=2, first=100), other), 0)
        self.assertEqual(parity.crossover(dict(wall=3, first=300), other), float("inf"))

    def test_archive_checks_each_placement(self):
        root = self.path.with_suffix(".evidence")
        output = self.path.with_suffix(".txt")
        rows, decoded = {}, {}
        for order, offset in enumerate((0, 16)):
            source = root / f"0-{order}"
            source.mkdir(parents=True)
            entry = 4096 + offset
            body = source / "BENCH-ARITHMETIC-SPEC.bin"
            body.write_bytes(bytes(64))
            listing = (f"{entry:x}: push %rbp\n{entry+4:x}: cmpb $0x0,0x157(%r15)\n"
                       f"{entry+12:x}: jne 0x{entry+4:x}\n")
            decoded[body, entry] = listing
            (source / "disassembly").write_text(listing)
            rows["SPEC", offset] = [dict(block=0, order=order, text=64,
                                          entry_pc=entry, loop_pc=entry+4)]
        data = {"ARITHMETIC": rows}
        with patch("parity.disassemble", side_effect=lambda path, pc: decoded[path, pc]):
            parity.archive(self.path, data, output)
            for offset in (0, 16):
                self.assertIn(f"entry offset {offset}\n", output.read_text())
            # A stale instruction can leave the poll and backedge unchanged.
            stale = root / "0-1" / "disassembly"
            stale.write_text(stale.read_text().replace("push", "pop"))
            with self.assertRaisesRegex(ValueError, "Mismatched installed body"):
                parity.archive(self.path, data, self.path.with_suffix(".bad"))

    def test_backedge(self):
        # Ignore the cold jump into a preceding function and the short tail.
        asm = """1000: mov %rax,%rcx
1010: cmpq $0x0,0x50(%r15)
1020: jae 0x1000
1026: jmp 0x1008
1028: jmp 0xf08"""
        self.assertEqual(adaptive.loop_pc(asm, 4096), 4096)
        flag = asm.replace("cmpq $0x0,0x50", "cmpb $0x0,0x157")
        self.assertEqual(adaptive.loop_pc(flag, 4096), 4096)
        for bad in (flag.replace("cmpb", "cmpq"), flag.replace("0x157", "0x50"),
                    flag.replace("%r15", "%rax"), asm + "\n" + flag):
            with self.assertRaisesRegex(ValueError, "Expected one x86 loop poll"):
                adaptive.loop_pc(bad, 4096)
        with self.assertRaises(ValueError):
            adaptive.loop_pc(asm.replace("cmpq", "nop"), 4096)


if __name__ == "__main__":
    unittest.main()
