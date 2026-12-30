# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise one copied Lisp executable at a time with no tools on PATH."""
import os
from pathlib import Path
import pty
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

release = Path(__file__).resolve().parents[2] / "target/release"


def exercise(name, banner, prompt, definition, filename, program, options):
    with TemporaryDirectory() as directory:
        work = Path(directory)
        exe = Path(shutil.copy(release / name, work))
        home = work / "home"
        home.mkdir()
        env = {"HOME": str(home), "PATH": "/nonexistent", "NO_COLOR": "1"}
        # Inspect the executable from the test host, before starting it.
        dynamic = subprocess.check_output(["readelf", "-d", exe], text=True,
                                          env=dict(os.environ, LC_ALL="C"))
        needed = set(re.findall(r"\(NEEDED\).*?\[(.*?)\]", dynamic))
        assert needed <= {"ld-linux-x86-64.so.2", "libgcc_s.so.1", "libc.so.6"}, (name, needed)

        def run(*args, stdin=subprocess.DEVNULL):
            return subprocess.run([exe, *args], cwd=work, env=env, stdin=stdin,
                                  text=True, capture_output=True, timeout=30)

        master, slave = pty.openpty()
        try:
            os.write(master, f"{definition}\n(add2 40)\n:quit\n\x04".encode())
            p = run(*(["--no-init"] if name == "egcl" else []), stdin=slave)
        finally:
            os.close(master)
            os.close(slave)
        assert p.returncode == 0 and p.stdout.startswith(f"Evergreen {banner} "), p
        assert p.stdout.endswith("\n42\n") and p.stderr == prompt * 3, p

        script = work / filename
        script.write_text(program)
        args = [*options, filename]
        if name == "egcl":
            # Complete the real-reader counterparts of the Core truth table.
            # Scheme and Clojure run their cases in scheme.py and clojure.py.
            p = run("--no-init", "--eval", "(defun truth (x) (if x 1 0))",
                    "--eval", "(list (truth nil) (truth 0))")
            assert (p.returncode, p.stdout, p.stderr) == (0, "TRUTH\n(0 1)\n", ""), p
            args.append("--")
        p = run(*args, "λ snow", "", "--eval")
        assert (p.returncode, p.stdout.strip(), p.stderr) == (0, '("λ snow" "" "--eval")', ""), p

        script.write_text("\n  (missing-function 1)\n")
        p = run(*args)
        assert p.returncode == 1 and not p.stdout, p
        # EGCL reports the top-level form, Scheme and Clojure the identifier.
        column = 3 if name == "egcl" else 4
        assert f"{filename}:2:{column}:" in p.stderr, p
        assert "missing-function" in p.stderr.lower(), p
        print(f"{name}: isolated terminal, function, arguments, exit and location passed, "
              f"libraries {sorted(needed)}")


exercise("egscm", "Scheme", "EGSCM> ", "(define (add2 x) (+ x 2))", "probe.scm",
         "(write (cdr (command-line)))", [])
exercise("egclj", "Clojure", "user=> ", "(defn add2 [x] (+ x 2))", "probe.clj",
         "(prn *command-line-args*)", [])
exercise("egcl", "Common Lisp", "CL-USER> ", "(defun add2 (x) (+ x 2))", "probe.lisp",
         "(write (last (egcl-ext:raw-command-line-arguments) 3))", ["--no-init", "--load"])
