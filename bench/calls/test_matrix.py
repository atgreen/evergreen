"""Guard against false passes when the matrix runner loses a sample."""
import csv
from pathlib import Path
import tempfile
import unittest

import summarize
from run import CHAINS, COLUMNS


class Gate(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "data.csv"
        self.rows = []
        cases = [(k, t) for k, tiers in CHAINS.items() for t in tiers]
        for i in range(21):
            for j, (kernel, tier) in enumerate(cases):
                row = dict.fromkeys(COLUMNS, "NA")
                row.update(block=i, order=j, kernel=kernel, tier=tier,
                           ops=summarize.BATCH, sum=summarize.BATCH+17,
                           wall_ns=210000000, cpu_ns=200000000, allocated=0,
                           text=300, metadata=400, first_ns=100, install_ns=1000)
                self.rows.append(row)

    def read(self):
        with self.path.open("w") as f:
            writer = csv.DictWriter(f, fieldnames=COLUMNS)
            writer.writeheader()
            writer.writerows(self.rows)
        return summarize.read(self.path)

    def test_matrix(self):
        data = self.read()
        self.assertEqual(summarize.ratio(data["one", "TP"], data["one", "TT"]), (1,1,1))
        self.rows.pop()
        with self.assertRaises(ValueError):
            self.read()

    def test_bad_observation(self):
        for k, v in [("allocated", 16), ("sum", 1), ("order", 1),
                     ("tier", "PP"), ("wall_ns", 199999999)]:
            with self.subTest(field=k):
                old = self.rows[0][k]
                self.rows[0][k] = v
                with self.assertRaises(ValueError):
                    self.read()
                self.rows[0][k] = old


if __name__ == "__main__":
    unittest.main()
