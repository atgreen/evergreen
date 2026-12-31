#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Disassemble the same local predicate in two separate diagnostic builds."""
import argparse
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile

from dispatch import once
from run import ROOT, checkout, payload, program


def run(cmd, **kwargs):
    return subprocess.run(cmd, check=True, stdout=subprocess.PIPE, timeout=120, **kwargs).stdout


def line_number(source):
    marker = "(define (ok? row dist placed)"
    if source.count(marker) != 1:
        raise ValueError("cannot identify the safety predicate")
    return 1 + source[:source.index(marker)].count("\n")


def racket_code(work):
    racket = os.environ.get("RACKET", "racket")
    source = program("racket", "nqueens")
    script = work / "nqueens.rkt"
    script.write_text(source)
    # Compile an inspection copy only. The benchmark uses a fresh source path.
    raco = [racket, "-l", "raco", "--"]
    run([*raco, "make", script])
    dump = run([*raco, "decompile", "--no-disassemble", script]).decode()
    marker = f"nqueens.rkt:{line_number(source)}:3"
    if dump.count(marker) != 1:
        raise ValueError("unexpected Racket source annotations")
    code = dump.split(marker)[1].split("(#%machine-code", 1)[1]
    return run([racket, "-e", "(void (write-bytes (read)))"], input=code.encode())


def evergreen_code(work):
    def read(name):
        return (ROOT / "languages" / (name + ".lisp")).read_text()

    # Log the emitted EGC1 object for each three-parameter loop. Print its
    # source location immediately after compilation, before closing it.
    core = once(read("core"), "    ;; The Wasm emitter", """    (when (and (= 3 (egcl.xc::core-function-arity core))
               (find :poll (egcl.xc::core-function-operations core) :key #'second))
      (format t "OBJECT ")
      (loop for byte across bytes do (format t "~D " byte))
      (terpri))
    ;; The Wasm emitter""")
    loops = once(read("scheme/loops"), "(record-loop body fn)", """(record-loop body fn)
      (format t "BODY ~A~%" (syntax-location body))""")
    build = read("scheme/build")
    for name, data in [("core", core), ("scheme/loops", loops)]:
        path = work / (Path(name).name + ".lisp")
        path.write_text(data)
        build = once(build, f'"languages/{name}.lisp"', json.dumps(str(path)))
    build_path = work / "build.lisp"
    build_path.write_text(build)
    binary = work / "egscm"
    run([ROOT / "target/release/egcl", "--no-init", "--load", build_path], cwd=ROOT,
        env=dict(os.environ, EGSCM_OUTPUT=str(binary), EGCL_SAVE_LANGUAGE="1"))
    source = program("t2", "nqueens")
    script = work / "nqueens.scm"
    script.write_text(source)
    result = run([binary, "--tier", "t2", script], input=payload("nqueens").encode()).decode()
    line = line_number(source) + 1
    found = re.findall(rf"^OBJECT ([0-9 ]+)\nBODY .*nqueens.scm:{line}:\d+$", result, re.M)
    if len(found) != 1 or not re.search(r"^verified \d+ \d+ \d+\n$", result, re.M):
        raise ValueError("missing Evergreen object or incorrect result")
    blob = bytes(map(int, found[0].split()))
    # docs/developer/fasl.md, Linux x86-64 EGC1 records. Text comes last.
    magic, target = struct.unpack_from("<4sI", blob)
    frame, layout, size, fixups, calls, states = struct.unpack_from("<6I", blob, 36)
    width = 5 if fixups >> 31 else 12
    # Each return PC can have a 32- or 64-bit root mask. Inline poll
    # records follow the states and extend up to the start of text.
    flags = calls >> 30
    stride = {0: 4, 2: 8, 3: 12}[flags]
    records = (fixups & 0x7fffffff) + (states & 0x7fffffff)
    end = 60 + width * records + stride * (calls & 0x3fffffff)
    offset = len(blob) - size
    extra = offset - end
    if (magic != b"EGC1" or target != 1 or extra < 0 or extra % 12
            or bool(extra) != bool(states >> 31)):
        raise ValueError("unexpected object layout")
    print(f"Evergreen T2 frame {frame} bytes, {layout & 0xffff} homes")
    return blob[offset:]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    checkout()
    args.out.mkdir()
    with tempfile.TemporaryDirectory() as tmp:
        for name, extract in (("racket", racket_code), ("t2", evergreen_code)):
            binary = Path(tmp) / (name + ".bin")
            code = extract(Path(tmp))
            binary.write_bytes(code)
            disassembly = run(["objdump", "-D", "-b", "binary", "-m", "i386:x86-64", binary])
            (args.out / (name + ".asm")).write_bytes(disassembly)
            print(name, len(code), "bytes")


if __name__ == "__main__":
    main()
