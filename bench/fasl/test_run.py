# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run after make build with python3 bench/fasl/test_run.py."""
from pathlib import Path
import tempfile
import unittest

from run import ROOT, prepare, run


class FreshLoad(unittest.TestCase):
    def test_source_free(self):
        engines = [["sbcl", "--script"],
                   [str(ROOT / "target/release/egcl"), "--no-init", "--load"]]
        for command in engines:
            with self.subTest(command=command), tempfile.TemporaryDirectory() as tmp:
                directory = Path(tmp) / "tiny"
                paths, script = prepare(command, directory, 1, None)
                self.assertFalse((directory / "fixture.lisp").exists())
                self.assertGreater(paths[0].stat().st_size, 0)
                lines, startup = run(command, directory, script)
                self.assertGreater(startup, 0)
                [row] = [line for line in lines if line.startswith("RESULT ")]
                load, first, result, traversal = map(int, row.split()[1:])
                self.assertGreater(load, 0)
                self.assertGreaterEqual(first, 0)
                self.assertEqual(result, 7)
                self.assertGreaterEqual(traversal, 0)


if __name__ == "__main__":
    unittest.main()
