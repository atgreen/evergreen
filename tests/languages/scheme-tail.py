# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare the live stack and heap at the bottom of two tail chains."""
from pathlib import Path
import resource
import subprocess

binary = Path(__file__).resolve().parents[2] / "target/release/egs"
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
(grow 1)
(grow 64)
(procedure-tier ping)
(ping 10000)
(ping 10000000)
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
    low, high, before, short, long, after = result.stdout.splitlines()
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
    print(f"{tier}: non-tail continuation depth {low} -> {high}, "
          f"tail [answer, frames, continuations, live bytes] {a} -> {b}")
