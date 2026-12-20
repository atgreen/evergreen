# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

from collections import Counter
import unittest

import run
import score_events
import score_profile
import scoreboard


class Counts(unittest.TestCase):
    def test_invocation_totals(self):
        log = dict(events=[dict(kind="deopts-at-return", value=8),
                           dict(kind="install", value=32),
                           dict(kind="deopts-at-return", value=1)], dropped=0)
        self.assertEqual(score_events.summarize(log)["exits"], 9)
        with self.assertRaises(run.Failed):
            score_events.summarize(dict(log, deopts_at_return=10))
        log["dropped"] = 5
        self.assertIsNone(score_events.summarize(log)["exits"])
        self.assertEqual(score_events.summarize(dict(log, deopts_at_return=17))["exits"], 17)
        with self.assertRaises(run.Failed):
            score_events.summarize(dict(log, deopts_at_return=7))

    def test_perf_totals(self):
        lines = [f"{i},,cpu_core/{event}/u,123,100.00,,"
                 for i, event in enumerate(scoreboard.EVENTS.values())]
        self.assertEqual(scoreboard.parse_stat("\n".join(lines)),
                         dict(instructions=0, calls=1, branches=2, misses=3))
        for invalid in (lines[:-1], [lines[0].replace("0,", "<not counted>,", 1), *lines[1:]],
                        [lines[0].replace("100.00", "30.00"), *lines[1:]]):
            with self.assertRaises(run.Failed):
                scoreboard.parse_stat("\n".join(invalid))

    def test_exclusive_categories(self):
        op = "rax, qword ptr [rbp - 8]"
        self.assertEqual(score_profile.bucket("native", "mov", op), "native")
        self.assertEqual(score_profile.bucket("T2", "mov", op), "stack")
        self.assertEqual(score_profile.bucket("sbcl", "cmp", op), "conditions")
        self.assertEqual(score_profile.bucket("unknown", "push", "rax"), "unknown")
        self.assertEqual(score_profile.bucket("T1", "mov", "rbp, rsp"), "frames")
        self.assertEqual(score_profile.bucket("T2", "test", "eax, eax"), "conditions")

    def test_reconcile(self):
        counts = Counter({("stack", "T1", "a"): 1, ("stack", "T2", "b"): 1,
                          ("native", "native", "f"): 2, ("unknown", "unknown", "?"): 3})
        rows = scoreboard.split_counts(counts, 101, score_profile.BUCKETS)
        self.assertEqual(sum(rows.values()), 101)
        self.assertGreater(rows["unknown"], 0)
        self.assertEqual(rows["stack"], 29)
        self.assertEqual(scoreboard.split_counts(Counter(), 101, score_profile.BUCKETS), {})
        self.assertIsNone(scoreboard.difference(100, None))
        self.assertEqual(scoreboard.difference(0, 2), -2)

    def test_retry_discards_both_engines(self):
        from contextlib import nullcontext
        import json
        from pathlib import Path
        import tempfile
        from types import SimpleNamespace
        from unittest.mock import Mock, patch

        jobs = {lang: Mock(lisp=lang) for lang in run.LISPS}
        jobs["egcl"].tiers.side_effect = [{"old"}, {"new"}, {"new"}, {"new"}, {"new"}]
        args = SimpleNamespace(egcl=None, cpu=0, runs=1, no_profile=True, no_diagnostics=True)
        with (tempfile.TemporaryDirectory() as directory,
              patch.object(scoreboard, "session", side_effect=lambda path, lang, *a, **kw:
                           nullcontext(jobs[lang])),
              patch.object(scoreboard, "warmups", return_value=0),
              patch.object(scoreboard.run, "prelude", return_value=b""),
              patch.object(scoreboard, "execute") as execute,
              patch.object(scoreboard, "archive_attempt") as archive,
              patch.object(scoreboard.time, "sleep"),
              patch.object(scoreboard, "measure", side_effect=[9, 9, 1, 1, {}, {}])):
            args.output = Path(directory)
            scoreboard.collect(args, "fib", args.output, None)
            rows = json.loads((args.output / "results.json").read_text())
            self.assertEqual(archive.call_count, 2)
            self.assertEqual(execute.call_count, 6)
            self.assertEqual(rows["egcl"]["t2"], ["new"])
            self.assertEqual(rows["egcl"]["discarded_pairs"], 1)
            for lang in run.LISPS:
                self.assertEqual(rows[lang]["time"], [1])
                self.assertEqual(rows[lang]["stat"], [{}])

    def test_speed_export_distinguishes_warm_trials(self):
        import csv
        import json
        from pathlib import Path
        import tempfile
        from xml.etree import ElementTree

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            name = "floats"
            (root / name).mkdir()
            raw = {lang: dict(time=[0.125, 0.25, 0.375],
                              stat=[dict.fromkeys(scoreboard.EVENTS, 42)])
                   for lang in run.LISPS}
            (root / name / "results.json").write_text(json.dumps(raw))
            rows = {name: {lang: dict(seconds=0.25) for lang in run.LISPS}}
            meta = dict(egcl="EGCL", sbcl="SBCL", revision="abc", platform="Linux-x86_64",
                        warmups={name: 12}, cpu=4)
            scoreboard.export_trials(root, rows, meta)
            with (root / "trials.csv").open() as data:
                trials = list(csv.DictReader(data))
            self.assertEqual(len(trials), 8)
            self.assertEqual(trials[0]["instructions"], "")
            self.assertEqual(trials[3]["instructions"], "42")
            self.assertEqual(trials[3]["seconds"], "")
            svg = "".join(ElementTree.parse(root / "speed.svg").getroot().itertext())
            self.assertIn("median of 3 trials", svg)
            self.assertIn("250 ms", svg)
            self.assertNotIn("median of 3 fresh processes", svg)
            self.assertNotIn("allocated", svg)

    def test_workload_tiers_require_the_hot_function(self):
        from pathlib import Path
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            job = score_events.Session(None, None, path, "egcl")
            for name, needed in score_events.HOT_FUNCTIONS.items():
                with self.subTest(name=name):
                    code = path / "jit.map"
                    code.write_text("1000 10 T2:UNRELATED\n")
                    with self.assertRaises(run.Failed):
                        job.tiers(name)
                    code.write_text("".join(f"{i:x} 10 {fn}\n" for i, fn in enumerate(needed)))
                    self.assertEqual(len(job.tiers(name)), len(needed))
