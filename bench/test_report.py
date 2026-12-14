# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Reject incomplete or mismatched performance evidence."""
import contextlib
import csv
import io
from pathlib import Path
import tempfile
import unittest

import named_layout
import pairs
import report


class Gate(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "raw.csv"
        self.make_rows(report.TIERS)

    def make_rows(self, tiers):
        self.tiers = tiers
        self.rows = []
        checksum = report.checksum()
        for block in range(21):
            order = 0
            for kernel, group in tiers.items():
                for tier in group:
                    sample = dict.fromkeys(pairs.COLUMNS, "NA")
                    sample.update(block=block, order=order, kernel=kernel, tier=tier,
                                  ops=report.BATCH, sum=checksum, wall_ns=200000000,
                                  cpu_ns=199000000, install_ns=0, first_ns=1000,
                                  compile_ns=100)
                    self.rows.append(sample)
                    order += 1

    def read(self):
        with self.path.open("w") as f:
            writer = csv.DictWriter(f, fieldnames=pairs.COLUMNS)
            writer.writeheader()
            writer.writerows(self.rows)
        return report.read(self.path, self.tiers)

    def test_policies(self):
        self.make_rows(pairs.POLICIES)
        self.assertEqual(len(self.read()["NAMED"]["INLINE"]), 21)
        with self.assertRaises(ValueError):
            report.read(self.path)
        self.rows.pop()
        with self.assertRaises(ValueError):
            self.read()

    def test_declared(self):
        self.make_rows(pairs.DECLARED)
        self.assertEqual(len(self.read()["NAMED"]["STATIC"]), 21)
        with self.assertRaises(ValueError):
            report.read(self.path, pairs.POLICIES)

    def test_named_layout(self):
        self.make_rows(named_layout.TIERS)
        for row in self.rows:
            runs = 1 + row["order"] % 3
            row["ops"] *= runs
            row["sum"] *= runs
            row.update(allocated=0, text=700, metadata=600, instructions=100,
                       cycles=row["ops"] * (2 if "BOTTOM" in row["tier"] else 1))
        groups = named_layout.validate(self.read())
        self.assertEqual(len(groups), 32)
        for leaf in ("T1", "T2"):
            comparisons = list(named_layout.comparisons(leaf))
            self.assertEqual(len(comparisons), 6)
            for (change, _), cells in comparisons:
                self.assertEqual(len(cells), 8 if change in ("caller", "leaf") else 4)
                expected = 2 if change == "rotation" else 1
                self.assertEqual(named_layout.ratios(groups, cells, "cycles"), (expected,)*3)
        for key, bad in (("cycles", "NA"), ("allocated", 1), ("text", 123)):
            saved = self.rows[0][key]
            self.rows[0][key] = bad
            with self.assertRaises(ValueError):
                named_layout.validate(self.read())
            self.rows[0][key] = saved

    def test_matched(self):
        self.make_rows(pairs.MATCHED)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="BOUNDS4")
        self.assertEqual(output.getvalue().count("MATCH4/BOUNDS4 "), 2)
        pairs.check_header("ARITHMETIC", "  2c5: e9 28 fe ff ff   jmp    0xf2")
        for src, dst in [("2c5", "ef"), ("10", "f2")]:
            with self.assertRaises(ValueError):
                pairs.check_header("ARITHMETIC", f"  {src}: jmp 0x{dst}")

    def test_ties(self):
        self.make_rows(pairs.TIES)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="BOUNDS4")
        self.assertEqual(output.getvalue().count("TIES4/BOUNDS4 "), 2)
        self.assertEqual(output.getvalue().count("Compile + install"), 2)

    def test_bounds(self):
        self.make_rows(pairs.BOUNDS)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="PHI4")
        self.assertEqual(output.getvalue().count("BOUNDS4/PHI4 "), 2)
        for control in ("SPEED", "TYPED"):
            self.assertEqual(output.getvalue().count("BOUNDS4/" + control + " "), 1)

    def test_paired_cycles(self):
        self.make_rows(pairs.BOUNDS)
        for row in self.rows:
            row["cycles"] = report.BATCH * 2
            if row["tier"] == "BOUNDS4":
                row["ops"] *= 2
                row["sum"] *= 2
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="PHI4")
        self.assertEqual(output.getvalue().count("Cycles per element  BOUNDS4/PHI4 0.5000"), 2)

    def test_phis(self):
        self.make_rows(pairs.PHIS)
        for row in self.rows:
            row["install_ns"] = 900 if row["tier"] == "PHI4" else 1900
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="RANGE4")
        self.assertEqual(output.getvalue().count("PHI4/RANGE4 "), 2)
        self.assertEqual(output.getvalue().count("Compile + install  2.0 to 1.0 us  ratio 0.5000"), 2)
        for control in ("SPEED", "TYPED"):
            self.assertEqual(output.getvalue().count("PHI4/" + control + " "), 1)

    def test_ranges(self):
        self.make_rows(pairs.RANGES)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="POLL4")
        self.assertEqual(output.getvalue().count("RANGE4/POLL4 "), 2)

    def test_polls(self):
        self.make_rows(pairs.POLLS)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="DIRECT4")
        self.assertEqual(output.getvalue().count("POLL4/TEST4 "), 2)
        for mode in ("TEST4", "POLL4"):
            self.assertEqual(output.getvalue().count(mode + "/DIRECT4 "), 2)

    def test_direct(self):
        self.make_rows(pairs.DIRECT)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="ENTRY4")
        self.assertEqual(output.getvalue().count("DIRECT4/ENTRY4 "), 2)

    def test_entry(self):
        self.make_rows(pairs.ENTRY)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="PGO")
        self.assertEqual(output.getvalue().count("ENTRY/PGO "), 2)
        self.assertEqual(output.getvalue().count("ENTRY4/PGO4 "), 2)

    def test_moves(self):
        self.make_rows(pairs.MOVES)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="HOMES")
        self.assertEqual(output.getvalue().count("PGO4/HOMES"), 2)

    def test_trained(self):
        self.make_rows(pairs.TRAINED)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="PGO")
        self.assertEqual(output.getvalue().count("PGO4/PGO"), 2)
        self.assertEqual(output.getvalue().count("TYPED/PGO"), 1)

    def test_grouping(self):
        self.make_rows(pairs.GROUPING)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), reference="TOP")
        self.assertEqual(output.getvalue().count("FOUR/TOP"), 2)

    def test_rotation(self):
        self.make_rows(pairs.ROTATION)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            report.policies(self.read(), "BOTTOM", "TOP")
        self.assertIn("BOTTOM-T2/TOP-T2", output.getvalue())
        self.assertIn("SIDE", output.getvalue())

    def test_loop_studies(self):
        for group in (pairs.LOOPS, pairs.ALIGNMENTS, pairs.UNROLL, pairs.GROUPS):
            self.make_rows(group)
            self.assertEqual(len(self.read()["ARITHMETIC"]["SBCL3"]), 21)
            self.rows.pop()
            with self.assertRaises(ValueError):
                self.read()

    def test_baseline_is_an_internal_reference(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertFalse(report.summarize(self.read()))
        lines = out.getvalue().splitlines()
        base = [line for line in lines if line.startswith("BASE ")]
        self.assertEqual(len(base), 2)
        self.assertTrue(all("not comparable to SBCL" in line for line in base))
        self.assertTrue(any(line.startswith("SPEC/BASE ") for line in lines))

    def test_complete(self):
        self.assertEqual(len(self.read()["NAMED"]["SPEC"]), 21)
        self.assertEqual(report.confidence([1.0]*21), (1.0, 1.0, 1.0))

    def test_reject_faults(self):
        for field, value in (("sum", 0), ("wall_ns", 199999999),
                             ("ops", 5), ("order", 1), ("tier", "bogus")):
            with self.subTest(field=field):
                saved = self.rows[0][field]
                self.rows[0][field] = value
                with self.assertRaises(ValueError):
                    self.read()
                self.rows[0][field] = saved
        self.rows.pop()
        with self.assertRaises(ValueError):
            self.read()


if __name__ == "__main__":
    unittest.main()
