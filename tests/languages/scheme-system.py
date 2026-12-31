# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check a copied egscm with only a test environment and private scratch files."""
from pathlib import Path
import shutil
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egscm"
script = """
(import (scheme base) (scheme write) (scheme process-context) (scheme time) (scheme file)
        (only (evergreen diagnostics) collect-garbage))
(write (command-line))
(newline)
(write (list (get-environment-variable "NO_SUCH_KEY")
             (get-environment-variable "EMPTY")
             (cdr (assoc "TEST_VALUE" (get-environment-variables)))))
(newline)
(write (file-exists? "scratch"))
(delete-file "scratch")
(write (file-exists? "scratch"))
(write (guard (e (else (file-error? e))) (delete-file "scratch")))
(newline)
(define tick (current-jiffy))
(collect-garbage)
(write (and (>= (current-jiffy) tick) (= (jiffies-per-second) 1000000)))
(newline)
(dynamic-wind
  (lambda () (display "A"))
  (lambda ()
    (dynamic-wind (lambda () (display "B"))
                  (lambda () (exit 7))
                  (lambda () (display "C"))))
  (lambda () (display "D")))
(display "unreachable")
"""

with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp)
    shutil.copy(binary, home / "egscm")
    (home / "test.scm").write_text(script)
    env = {"PATH": "/no-tools", "HOME": tmp, "EMPTY": "", "TEST_VALUE": "λ=a=b"}
    for tier in ("t1", "t2", "auto"):
        def run(*args, source=""):
            return subprocess.run([home / "egscm", "--tier", tier, *args], cwd=tmp, env=env,
                                  input=source, capture_output=True, text=True, timeout=30)

        scratch = home / "scratch"
        scratch.touch()
        p = run("--", "test.scm", "one two", "", "--tier", "λ")
        assert (p.returncode, p.stderr, p.stdout.splitlines()) == (7, "", [
            '("test.scm" "one two" "" "--tier" "λ")', '(#f "" "λ=a=b")',
            "#t#f#t", "#t", "ABCD"]), p
        assert not scratch.exists()
        p = run("-", "--tier", "", "雪", source='(write (command-line))\n(+ 1 2)\n')
        assert (p.returncode, p.stdout, p.stderr) == (0, '("-" "--tier" "" "雪")', ""), p
        p = run("-", source="(unknown-procedure)\n")
        assert p.returncode == 1 and "<stdin>:1:" in p.stderr, p
        for args in [("--bad",), ("--tier",), ("--tier", "other")]:
            p = run(*args)
            assert (p.returncode, p.stdout) == (2, ""), p
            assert "Usage: egscm" in p.stderr and args[0] in p.stderr and "egcl:" not in p.stderr, p
        p = run(source="""(dynamic-wind (lambda () (display "A"))
                            (lambda () (emergency-exit #f))
                            (lambda () (display "B")))""")
        assert (p.returncode, p.stdout, p.stderr) == (1, "A", ""), p
        print(f"{tier}: standalone arguments, environment, clocks, files and exit cleanup passed")
