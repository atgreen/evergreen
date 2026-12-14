# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Guard against false passes when the matrix runner loses a sample."""
import contextlib
import csv
import io
from pathlib import Path
import tempfile
import unittest

import attribution
import summarize
from run import CHAINS, COLUMNS, REGISTER_CHAINS


class Gate(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "data.csv"
        self.populate(CHAINS)

    def populate(self, matrix):
        self.rows = []
        cases = [(k, t) for k, tiers in matrix.items() for t in tiers]
        for i in range(21):
            for j, (kernel, tier) in enumerate(cases):
                row = dict.fromkeys(COLUMNS, "NA")
                row.update(block=i, order=j, kernel=kernel, tier=tier,
                           ops=summarize.BATCH, sum=summarize.BATCH+17,
                           wall_ns=210000000, cpu_ns=200000000, allocated=0,
                           text=300, metadata=400, first_ns=100, install_ns=1000)
                self.rows.append(row)

    def read(self, matrix=CHAINS):
        with self.path.open("w") as f:
            writer = csv.DictWriter(f, fieldnames=COLUMNS)
            writer.writeheader()
            writer.writerows(self.rows)
        return summarize.read(self.path, matrix)

    def test_matrix(self):
        data = self.read()
        self.assertEqual(summarize.ratio(data["one", "TP"], data["one", "TT"]), (1,1,1))
        self.rows.pop()
        with self.assertRaises(ValueError):
            self.read()

    def test_real_tiers_are_a_comparison(self):
        self.populate(REGISTER_CHAINS)
        for row in self.rows:
            if row["tier"] == "OT":
                row["cpu_ns"] *= 2
                row["wall_ns"] *= 2
        with contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertTrue(summarize.summarize(self.read(REGISTER_CHAINS)))
        self.assertIn("T2/T1", output.getvalue())
        self.assertIn("2.0000", output.getvalue())
        self.rows.pop()
        with self.assertRaises(ValueError):
            self.read(REGISTER_CHAINS)

    def test_bad_observation(self):
        for k, v in [("allocated", 16), ("sum", 1), ("order", 1),
                     ("tier", "PP"), ("wall_ns", 199999999)]:
            with self.subTest(field=k):
                old = self.rows[0][k]
                self.rows[0][k] = v
                with self.assertRaises(ValueError):
                    self.read()
                self.rows[0][k] = old


class Placement(unittest.TestCase):
    def test_complete_diagnostics(self):
        for name in ("placement", "frontend", "pressure", "bank"):
            path = Path(__file__).with_name(f"{name}-x64.csv")
            with self.subTest(name=name):
                attribution.read(path, name == "pressure", name == "bank")

    def test_missing_or_repeated_row(self):
        rows = Path(__file__).with_name("placement-x64.csv").read_text().splitlines()
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "sample.csv"
            for broken in (rows[:-1], rows[:-1] + [rows[1]]):
                path.write_text("\n".join(broken))
                with self.assertRaises(ValueError):
                    attribution.read(path, False, False)


if __name__ == "__main__":
    unittest.main()
