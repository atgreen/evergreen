"""Run with python3 -m unittest discover -s bench/apps."""
import unittest
from unittest.mock import Mock, patch

import run


class Throughput(unittest.TestCase):
    def test_map_requires_distinct_t2_converters(self):
        path = Mock()
        lines = [f"{i:x} f T2:BABEL::*STRING-VECTOR-MAPPINGS*/LOCAL-{i}" for i in range(8)]
        path.read_text.return_value = "\n".join(lines)
        self.assertEqual(run.babel_converters(path), frozenset(lines))
        for last in (lines[-1].replace("T2:", "T1:"), lines[-1].replace("LOCAL-7", "LOCAL-6")):
            path.read_text.return_value = "\n".join(lines[:-1] + [last])
            with self.assertRaises(run.Failed):
                run.babel_converters(path)

    def test_compression_needs_both_libraries(self):
        path = Mock()
        path.read_text.return_value = "1 f T2:SALZA2::COMPRESS"
        with self.assertRaises(run.Failed):
            run.hot_code("compression", path)
        path.read_text.return_value += "\n2 f T2:CHIPZ::%INFLATE-STATE-MACHINE"
        original = run.hot_code("compression", path)
        path.read_text.return_value += "\n3 f T2:CHIPZ::%INFLATE-STATE-MACHINE/LOCAL-1"
        self.assertNotEqual(original, run.hot_code("compression", path))

    def test_only_final_request_counts(self):
        for name, count in (("babel", run.WARMUPS), ("json", run.WARMUPS), ("compression", 100), ("compile-ppcre", 0)):
            child = Mock()
            child.communicate.return_value = (b"", None)
            with self.subTest(name=name), patch.object(run.subprocess, "Popen", return_value=child), \
                    patch.object(run, "prelude", return_value=b""), patch.object(run, "cpu_ticks", return_value=0), \
                    patch.object(run.time, "sleep"), patch.object(run.time, "monotonic", return_value=0), \
                    patch.object(run, "receive") as receive:
                ready = [(0, b"BENCH-READY")]
                receive.side_effect = ready + [(42, b"BENCH-DONE")] * count + (ready if count else []) + [(1, b"BENCH-DONE")]
                self.assertEqual(run.measure("sbcl", [], name, None, None, Mock(), 100, None), (1, 0))
                self.assertEqual([c.args[0] for c in child.stdin.write.call_args_list],
                                 [run.READY] + [run.GO] * count + ([run.READY] if count else []) + [run.GO])
