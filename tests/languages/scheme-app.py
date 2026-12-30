# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""A build compiles dependencies without performing their runtime effects."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[2]
wasm = "--wasm" in sys.argv
runner = [shutil.which("node"), root / "runtime/wasm/egcl.mjs"] if wasm else []
compiler = (Path(os.environ.get("CARGO_TARGET_DIR", "target")).resolve()
            / ("wasm64-unknown-unknown" if wasm else "") / "release/egscm")


def invoke(executable, *args, code=0, data="", env=None):
    p = subprocess.run([*runner, executable, *args], cwd=work, input=data, text=True,
                       env={"HOME": str(work), "PATH": "", **(env or {})},
                       capture_output=True, timeout=150)
    assert p.returncode == code, p
    if code != 1 and code != 2:
        assert not p.stderr, p
    return p


with TemporaryDirectory() as tmp:
    work = Path(tmp)
    assert "--build OUTPUT" in invoke(compiler, "--help").stdout
    assert invoke(compiler, "--version").stdout.startswith("Evergreen Scheme ")
    src = work / "sources"
    lib = src / "external" / "tool"
    lib.mkdir(parents=True)
    (lib / "calc.sld").write_text("""
        (define-library (tool calc)
          (import (scheme base) (scheme write) (srfi 1))
          (export total)
          (include "body.scm"))
    """)
    (lib / "body.scm").write_text("""
        (display "initialized ") (define (total) (fold + 0 (iota 4)))""")
    script = src / "entry.scm"
    script.write_text("""
        (import (scheme base) (scheme process-context) (scheme write) (scheme eval)
                (scheme repl) (tool calc))
        (define (answer) (call/cc (lambda (k) (k (+ 36 (total))))))
        (write (list (answer) (cdr (command-line)) (read-line)
                     (cdr (assoc "RUN" (get-environment-variables))) (eval '(total) (interaction-environment))))
        (when (get-environment-variable "PLUGIN")
          (write (eval 'value (environment '(tool extension)))))
        (exit 17)""")
    invoke(compiler, "--build", "sources/entry.scm", script, code=2)
    output = work / "my program"
    assert invoke(compiler, "-I", lib.parent, "--build", output, script).stdout == ""
    assert output.stat().st_size > 0
    shutil.rmtree(src)
    for token in ["yes", "again"]:
        p = invoke(output, "--tier", "arg", code=17, data="hello\n", env={"RUN": token})
        assert p.stdout == f'initialized (42 ("--tier" "arg") "hello" "{token}" 6)', p

    # This library did not exist at build time. Resolve it from each
    # launcher's package environment, even after deleting the build tree.
    plugins = work / "plugins"
    (plugins / "tool").mkdir(parents=True)
    (plugins / "tool/extension.sld").write_text("""
        (define-library (tool extension) (import (scheme base))
          (export value) (begin (define value 'loaded)))""")
    for variable in ["EGSCM_LIBRARY_PATH", "CHIBI_MODULE_PATH"]:
        p = invoke(output, code=17, data="hello\n",
                   env={"RUN": "test", "PLUGIN": "1", variable: str(plugins)})
        assert p.stdout == 'initialized (42 () "hello" "test" 6)loaded', p

    bad = work / "bad"
    p = invoke(compiler, "--build", bad, "-", code=1, data="(undefined 9)")
    assert not bad.exists() and "unbound variable" in p.stderr, p
    invoke(compiler, "--build", bad, code=2)
    assert not bad.exists()
    print(f"{'Wasm' if wasm else 'Native'} application passed without sources or tools on PATH")
