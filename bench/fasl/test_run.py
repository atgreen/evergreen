# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run after make build with python3 bench/fasl/test_run.py."""
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

from compare import evaluate
from run import ROOT, cold_files, prepare, run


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

    def test_cold_handshake(self):
        for command in (["sbcl", "--script"],
                        [str(ROOT / "target/release/egcl"), "--no-init", "--load"]):
            with self.subTest(command=command), tempfile.TemporaryDirectory() as tmp:
                directory = Path(tmp) / "tiny"
                paths, script = prepare(command, directory, 1, None, cold=True)
                # /tmp may be tmpfs. Test the rendezvous independently of
                # whether the test host can evict file pages.
                with patch("run.cold_files") as verify:
                    lines, startup = run(command, directory, script, paths)
                    verify.assert_called_once_with(paths)
                self.assertGreater(startup, 0)
                [row] = [line for line in lines if line.startswith("RESULT ")]
                self.assertEqual(int(row.split()[3]), 7)

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux file advice")
    def test_cold_checks_every_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            paths = [Path(tmp) / name for name in ("a.fasl", "b.fasl")]
            for path in paths:
                path.write_bytes(b"data")
            with patch("run.os.posix_fadvise") as advise, patch("run.subprocess.check_output") as count:
                count.return_value = "0\n0\n"
                cold_files(paths)
                self.assertEqual(advise.call_count, 2)
                self.assertEqual(count.call_args.args[0][-2:], paths)
                for counts in ("0\n", "1\n0\n", "0\n3\n", "unknown"):
                    count.return_value = counts
                    with self.assertRaises(RuntimeError):
                        cold_files(paths)
                alias = Path(tmp) / "alias.fasl"
                alias.hardlink_to(paths[0])
                advise.reset_mock()
                with self.assertRaises(ValueError):
                    cold_files([alias])
                advise.assert_not_called()

    def test_exclusive_native_counters(self):
        from native_phases import counters
        log = ("startup.load 4000 1\nnative.load 700 1\nnative.read_native 200 1\n"
               "native.read 100 1\nnative.checksum 50 1\noutside.install 1500 1\n")
        phases = counters(log, 1, 1000)
        self.assertEqual(sum(pair[0] for pair in phases.values()), 1050)
        for broken, files in ((log, 17), ("", 1), (log + "native.load 400 1\n", 1),
                              (log + "native.install 1001 1\n", 1),
                              (log + "native.worker -1 1\n", 1)):
            with self.assertRaises(ValueError):
                counters(broken, files, 1000)

    def test_cache_evidence(self):
        warm = dict(workload="tiny", engine="sbcl", sample="0", load_ns="12",
                    first_ns="1", total_ns="13", result="7")
        cold = dict(warm, engine="eg2", cache="cold", resident_pages="0")
        for rows in ([warm, cold], [cold, warm], [dict(cold, cache="unknown")],
                     [{**warm, None: ["cold", "0"]}]):
            with self.assertRaisesRegex(ValueError, "cache conditions"):
                evaluate(rows)
        for pages in ("1", "", None):
            with self.assertRaisesRegex(ValueError, "unverified"):
                evaluate([dict(cold, resident_pages=pages)])
        with self.assertRaisesRegex(ValueError, "21 complete pairs"):
            evaluate([dict(cold, engine="sbcl"), cold])


if __name__ == "__main__":
    unittest.main()
