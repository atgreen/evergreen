"""Exercise the saved ASDF executable in a different directory with no tools."""
import os
from pathlib import Path
import pty
import shutil
import subprocess
import tempfile

here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl-asdf"

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    env = dict(PATH="/nonexistent", HOME=directory)
    for name in ["egcl-asdf-probe.asd", "package.lisp", "consumer.lisp"]:
        shutil.copyfile(here / name, work / name)

    def run(forms):
        p = subprocess.run([binary], cwd=work, env=env, text=True, input=forms,
                           capture_output=True, timeout=90)
        assert p.returncode == 0 and not p.stderr, p
        return p.stdout.splitlines()

    output = run('''(asdf:asdf-version)
(values (+ 2
  3) 42) (namestring *default-pathname-defaults*)
:quit
(error "unreachable")
''')
    assert output == ['"3.3.7"', '5', '42', f'"{directory}/"'], output
    output = run('''(defun bump (x) (+ x 1))
(progn (bump 1) (bump 41))
(list * ** (typep (random 5) 'fixnum))
''')
    assert output == ["BUMP", "42", "(42 BUMP T)"], output
    for phase in ["cold", "warm"]:
        if phase == "warm":
            env["CL_SOURCE_REGISTRY"] = "(:source-registry :ignore-inherited-configuration)"
        output = run('''(asdf:load-asd (truename "egcl-asdf-probe.asd"))
(asdf:load-system "egcl-asdf-probe")
(uiop:symbol-call :egcl-asdf-probe :answer)
''')
        assert output[-1:] == ["42"], output
        assert (work / "compiled.log").read_text() == "package\nconsumer\n", phase

    master, slave = pty.openpty()
    try:
        os.write(master, b"(in-package :cl)\n:quit\n")
        p = subprocess.run([binary], cwd=work, env=env, stdin=slave, text=True,
                           capture_output=True, timeout=30)
        assert p.returncode == 0 and p.stderr == "CL-USER> CL> ", p
    finally:
        os.close(slave)
        os.close(master)
print("Saved ASDF REPL passed terminal, pipe and cold/warm system loading.")
