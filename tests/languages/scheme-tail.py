# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare peak pending work, stack mapping growth and post-GC live data."""
import os
from pathlib import Path
import resource
import subprocess

binary = Path(__file__).resolve().parents[2] / os.environ.get("EGSCM", "target/release/egscm")
source = """
(import (scheme base) (scheme write) (evergreen diagnostics))
(define ping #f)
(define pong #f)
(define (make-ping tag)
  (lambda (n)
    (if (= n 0)
        (begin (collect-garbage) (list tag (stack-depth) (continuation-depth) (live-bytes)))
        (begin
          (if (= n 100) (collect-garbage))
          (pong (- n 1) tag 2 3 4 5 6)))))
(set! ping (make-ping 42))
(set! pong
  (lambda (n tag a b c d e)
    (if (= (+ tag a b c d e) 62)
        (apply ping (list (- n 1)))
        #f)))
(define (grow n)
  (if (= n 0) (continuation-depth) (+ 0 (grow (- n 1)))))
(start-depth-measurement)
(grow 1)
(finish-depth-measurement)
(start-depth-measurement)
(grow 64)
(finish-depth-measurement)
(procedure-tier ping)
(start-depth-measurement)
(ping 10000)
(finish-depth-measurement)
(stack-mapping-kib)
(start-depth-measurement)
(ping 10000000)
(finish-depth-measurement)
(stack-mapping-kib)
(procedure-tier ping)
"""


def small_stack():
    _, hard = resource.getrlimit(resource.RLIMIT_STACK)
    resource.setrlimit(resource.RLIMIT_STACK, (2 * 1024 * 1024, hard))


for tier in ("t1", "t2", "auto"):
    result = subprocess.run([binary, "--tier", tier], input=source,
                            capture_output=True, text=True,
                            timeout=180, preexec_fn=small_stack)
    assert result.returncode == 0 and not result.stderr, result
    (low, low_peak, high, high_peak, before, short, short_peak, short_stack,
     long, long_peak, long_stack, after) = result.stdout.splitlines()
    assert int(high_peak) >= int(low_peak) + 63, (low_peak, high_peak)
    assert 0 < int(short_peak) == int(long_peak) < 10, (short_peak, long_peak)
    assert 0 < int(long_stack) <= int(short_stack) + 64, (short_stack, long_stack)
    assert int(high) >= int(low) + 63, (low, high)
    a, b = [list(map(int, row.strip("()").split())) for row in (short, long)]
    assert a[0] == b[0] == 42, (a, b)
    assert a[1] == b[1] and a[1] < 64, (a, b)
    assert a[2] == b[2] and a[2] < 8, (a, b)
    assert 0 < b[3] <= a[3] + 1024 * 1024, (a, b)
    # The runtime tracks promotion from the initial installation. Forced
    # assigned code bypasses the automatic publication path.
    if tier == "auto":
        assert (before, after) == ("1", "2"), (before, after)
    if tier == "t1":
        assert (before, after) == ("1", "1"), (before, after)
    print(f"{tier}: non-tail peak {low_peak} -> {high_peak}, "
          f"tail peak {short_peak} -> {long_peak}, stack mapping KiB {short_stack} -> {long_stack}")
    print(f"{tier}: non-tail continuation depth {low} -> {high}, "
          f"tail [answer, frames, continuations, live bytes] {a} -> {b}")
