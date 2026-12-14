# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare fragment lookups in the same profiled Linux x86-64 image."""
import argparse
import hashlib
from pathlib import Path
import select
import subprocess
import tempfile
import time


def prepare(lab):
    # Keep the experimental switch out of the shipped compiler. Both
    # variants run the same code and read the flag once per function.
    if (lab / ".git").exists() or lab == Path(__file__).resolve().parents[1]:
        raise ValueError("Prepare a fresh disposable archive")
    source = lab / "compiler/assign.lisp"
    text = source.read_text()
    binding = "         (allocation (make-assignment :bank bank :fragments table"
    call = "(index-fragments allocation (live-interval-name range) pieces)"
    assert text.count(binding) == text.count(call) == 1 and "EGCL_LINEAR_FRAGMENTS" not in text
    source.write_text(text.replace(binding,
        '         (indexed #+egcl (not (equal (egcl-ext:getenv "EGCL_LINEAR_FRAGMENTS") "1")) #-egcl t)\n'
        + binding).replace(call, f"(when indexed {call})"))
    subprocess.run(["compiler/bootstrap/build-cold.sh", "--bundle", "--profile",
                    "--preload", "tests/asdf/loop-worker.lisp"], cwd=lab, check=True)


def trial(binary, name, indexed):
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryFile() as log:
        env = dict(HOME=home, PATH="/nonexistent", EGCL_LINEAR_FRAGMENTS="0" if indexed else "1")
        with subprocess.Popen([binary], cwd=home, env=env, stdin=-1, stdout=-1,
                              stderr=log, text=True) as proc:
            def ask(form):
                print(form, file=proc.stdin, flush=True)
                if not select.select([proc.stdout], [], [], 600)[0]:
                    raise TimeoutError(form)
                answer = proc.stdout.readline().strip()
                if not answer:
                    raise RuntimeError("No result", form, proc.poll())
                return answer

            try:
                slot = ask(f"(1+ (position '{name} (aref (symbol-value 'egcl.xc::*linked-core*) 1) :key #'car))")
                assert slot.isdigit(), slot
                clock = (~proc.pid << 3) | 2
                start = time.monotonic()
                cpu = time.clock_gettime(clock)
                result = ask(f"(defparameter *bench-object* (egcl.xc::compile-linked-t2 {slot} 1 nil))")
                cpu = time.clock_gettime(clock) - cpu
                elapsed = time.monotonic() - start
                assert result == "*BENCH-OBJECT*", result
                size = ask("""(progn (assert (egcl-prim:install-code *bench-object* nil))
                  (with-open-file (out "body.bin" :direction :output :element-type '(unsigned-byte 8)
                                       :if-exists :supersede :if-does-not-exist :create)
                    (write-sequence *bench-object* out))
                  (length *bench-object*))""".replace("\n", " "))
                proc.communicate(":quit\n", timeout=60)
                assert not proc.returncode
            finally:
                if proc.poll() is None:
                    proc.kill()
        log.seek(0)
        counts = {}
        for line in log:
            fields = line.decode().strip().split("\t")
            assert fields[0] == "T1", fields
            if fields[4] == "entry":
                counts[fields[6]] = int(fields[5])
        obj = (Path(home) / "body.bin").read_bytes()
        assert int(size) == len(obj) > 0
        queries = counts['"EGCL.XC::FRAGMENT-AT"']
        hits = counts.get('"EGCL.XC::INDEXED-FRAGMENT-AT"', 0)
        assert bool(hits) == indexed, "Expected a split lifetime and a switchable image"
        print(name, slot, "indexed" if indexed else "linear", round(elapsed, 4), round(cpu, 4),
              size, queries, hits, hashlib.sha256(obj).hexdigest(), flush=True)
        return obj, queries


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--prepare", action="store_true")
    parser.add_argument("--name", default="egcl.xc::check-fasl-core")
    args = parser.parse_args()
    lab = args.archive.resolve()
    if args.prepare:
        prepare(lab)
    reference = None
    print("function definition lookup wall_s cpu_s bytes queries indexed sha256")
    for mode in (True, False, False, True):
        row = trial(lab / "target/release/egcl", args.name, mode)
        if reference is not None:
            assert reference == row, "Object bytes or lookup counts differ"
        reference = row
