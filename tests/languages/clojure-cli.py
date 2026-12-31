# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check argv and exit statuses outside the build tree."""
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
from clojure_reference import binary

program = """
(prn *command-line-args*)
(binding [*command-line-args* (list "inner")] (prn *command-line-args*))
(prn *command-line-args*)
"""
options = ["--tier", "λ fruit", "", "--", "42"]
args_text = '("--tier" "λ fruit" "" "--" "42")'
with TemporaryDirectory() as tmp:
    exe = shutil.copy(binary, tmp)
    script = Path(tmp) / "-args.clj"
    script.write_text(program)
    reference = os.environ.get("CLOJURE_REFERENCE")
    for args, line in [([], "nil"), (options, args_text)]:
        expected = f'{line}\n("inner")\n{line}\n'
        if reference:
            p = subprocess.run(["java", "-cp", reference, "clojure.main", script, *args],
                               text=True, capture_output=True, timeout=60)
            assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
        for tier in ("t1", "t2", "auto"):
            for file, source in [("-args.clj", ""), ("-", program)]:
                p = subprocess.run([exe, "--tier", tier, "--", file, *args],
                                   input=source, cwd=tmp, env={"HOME": tmp, "PATH": ""},
                                   text=True, capture_output=True, timeout=30)
                assert (p.returncode, p.stdout, p.stderr) == (0, expected, ""), p
            print(f"{tier}: file and stdin, {len(args)} arguments, dynamic rebinding passed")

    for args, status, msg in [(["--tier"], 2, "--tier"), (["--tier", "bad"], 2, "--tier"),
                              (["--unknown"], 2, "--unknown"), (["missing.clj"], 1, "missing.clj")]:
        p = subprocess.run([exe, *args], input="", text=True, cwd=tmp,
                           env={"HOME": tmp, "PATH": ""}, capture_output=True, timeout=30)
        assert p.returncode == status and p.stdout == "" and msg in p.stderr, p
        assert "egcl:" not in p.stderr, p
    print("egclj: invalid options and missing script exit statuses passed")
