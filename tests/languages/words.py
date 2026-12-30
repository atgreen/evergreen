# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare four independent UTF-8 counters against CPython's Counter."""
from collections import Counter
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[2]
examples = root / "examples/words"
cases = {
    "sample": (examples / "input.txt").read_bytes(),
    "empty": b"",
    "separators": b" \r\n\t \n",
    "unterminated": "Aa\tBB\r\n  Aa\rcafé cafe\u0301 雪\t雪".encode(),
}


def check(command, directory, env):
    for name, data in cases.items():
        counts = Counter(re.findall(r"[^ \r\t\n]+", data.decode()))
        expected = "".join(f"{word} {counts[word]}\n" for word in sorted(counts)).encode()
        p = subprocess.run(command, cwd=directory, env=env, input=data,
                           capture_output=True, timeout=45)
        assert (p.returncode, p.stdout, p.stderr) == (0, expected, b""), (name, expected, p)
    print(f"{Path(command[0]).name} {' '.join(command[1:-1]) if env else 'reference'}"
          f" matched Python on {len(cases)} inputs")


for name, file in [("egcl", "count.lisp"), ("egscm", "count.scm"), ("egclj", "count.clj"),
                   ("egpy", "count.py")]:
    with TemporaryDirectory() as tmp:
        exe = shutil.copy(root / "target/release" / name, tmp)
        shutil.copy(examples / file, tmp)
        home = Path(tmp) / "home"
        home.mkdir()
        env = {"HOME": str(home), "PATH": ""}
        if name == "egcl":
            check([exe, "--no-init", "--load", file], tmp, env)
        else:
            for tier in ("t1", "t2", "auto"):
                check([exe, "--tier", tier, file], tmp, env)

if "CLOJURE_REFERENCE" in os.environ:
    check(["java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main", "count.clj"],
          examples, None)
