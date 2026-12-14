# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check T1 entry accounting, CLOS receiver identity and Linux perf metadata."""
import os
from pathlib import Path
import struct
import subprocess
import tempfile

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
with tempfile.TemporaryDirectory() as tmp:
    cwd = Path(tmp)
    (cwd / "cached.lisp").write_text("(defun cached (x) (+ 2 x))\n")
    probe = """(defun sq (x) (* x x))
(sq 3)
(sq 4)
(egcl-ext:explain-optimization 'sq)
(list (egcl-ext:function-tier #'sq) (egcl-ext:function-invoke-count 'sq))
(defparameter *old* #'sq)
(defun sq (x) (+ x x))
(sq 3)
(list (egcl-ext:function-invoke-count *old*) (egcl-ext:function-invoke-count 'sq))
(load (compile-file "cached.lisp"))
(cached 40)
(egcl-ext:function-invoke-count 'cached)
(defclass plum () ())
(defclass pear () ())
(defgeneric fruit (x))
(defmethod fruit ((x plum)) 4)
(defmethod fruit ((x pear)) 7)
(list (fruit (make-instance 'pear)) (fruit (make-instance 'plum)) (fruit (make-instance 'plum)))
(egcl-ext:generic-receiver-profile 'fruit)
(egcl-ext:generic-receiver-profile-count 'fruit)
(egcl-ext:generic-receiver-profile-distinct-count 'fruit)
"""
    p = subprocess.Popen([binary], cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True,
                         env=dict(HOME=tmp, PATH="/nonexistent", EGCL_PERF_MAP="profile.map",
                                  EGCL_PERF_JITDUMP="1"))
    stdout, stderr = p.communicate(probe, timeout=60)
    assert not p.returncode and not stderr, (p.returncode, stderr)
    lines = stdout.splitlines()
    assert lines[:3] == ["SQ", "9", "16"], lines
    assert lines[4:11] == ["(1 2)", "*OLD*", "SQ", "6", "(2 1)", "T", "42"], lines
    assert lines[11] == "1", lines
    assert lines[-4:] == ["(7 4 4)", "((PEAR 1) (PLUM 2))", "3", "2"], lines
    dump = (cwd / f"jit-{p.pid}.dump").read_bytes()
    magic, version, header, arch, _, pid, stamp, flags = struct.unpack_from("<6I2Q", dump)
    assert (magic, version, header, arch, pid, flags) == (0x4A695444, 1, 40, 62, p.pid, 0)
    start = header
    sizes = []
    for i, line in enumerate((cwd / "profile.map").read_text().splitlines(), 1):
        addr, size, name = line.split()
        op, length, ns, owner, tid, vma, address, n, index = struct.unpack_from("<IIQII4Q", dump, start)
        assert op == 0 and owner == pid and tid > 0 and ns >= stamp and index == i
        assert vma == address == int(addr, 16) and n == int(size, 16)
        label = name.encode() + b"\0"
        assert length == 56 + len(label) + n and dump.startswith(label, start + 56)
        if name == "T1:COMMON-LISP-USER::SQ":
            sizes.append(n)
        start += length
        stamp = ns
    assert start == len(dump) and len(sizes) == 2
    assert lines[3] == f"(:TIER 1 :INVOCATIONS 2 :CODE-BYTES {sizes[0]} :REASON :RESIDENT-BASELINE)"
    print(f"Matched {i} perf code records, redefinition, FASL counters and CLOS profiles")
