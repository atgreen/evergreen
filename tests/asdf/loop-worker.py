# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the installed loop in a --profile --preload tests/asdf/loop-worker.lisp bundle."""
from pathlib import Path
import re
import select
import struct
import subprocess
import tempfile
import time

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
name = "LOOP-WORKER::ACCUMULATE-STEP"


def installed(dump, target):
    pos = 40
    while pos < len(dump):
        op, size = struct.unpack_from("<II", dump, pos)
        assert op == 0 and size > 56 and pos + size <= len(dump)
        end = dump.index(b"\0", pos + 56, pos + size)
        if dump[pos + 56:end].decode() == "T2:" + target:
            yield dump[end + 1:pos + size]
        pos += size


def decode(body, work):
    path = work / "body"
    path.write_bytes(body)
    asm = subprocess.check_output(["objdump", "-b", "binary", "-mi386:x86-64",
                                   "-D", path], text=True)
    rows = [(int(pc, 16), text) for pc, text in
            re.findall(r"^\s*([0-9a-f]+):\t[^\t\n]*\t(.+)$", asm, re.M)]
    return rows


def check_leaf(body, work):
    # The UIOP leaf adds 128 to its sole argument. Keep the incoming
    # register until the add. Stack reconstruction belongs on cold exits.
    ops = [op for _, op in decode(body, work)]
    hot = ops[:ops.index("ret")]
    assert [op.split()[0] for op in hot] == [
        "cmp", "jne", "test", "jne", "mov", "add", "jo", "clc"
    ], hot
    assert hot[4].endswith("%rdi,%rax") and hot[5].endswith("$0x100,%rax"), hot
    assert ops[len(hot) + 1].startswith("push"), ops


def check_loop(body, work):
    rows = decode(body, work)
    # Select the backwards edge that includes both the accumulation and
    # the signed exit test. Cold stubs may also jump backwards.
    loops = []
    for pc, text in rows:
        jump = re.fullmatch(r"jmp\s+0x([0-9a-f]+)", text)
        if jump and (header := int(jump[1], 16)) < pc:
            loop = [op for addr, op in rows if header <= addr <= pc]
            if (loop and re.fullmatch(r"cmpb\s+\$0x0,0x157\(%r15\)", loop[0])
                    and any(op.startswith("jge ") for op in loop)
                    and any(op.startswith("jo ") for op in loop)):
                loops.append(loop)
    [loop] = loops
    assert not any("test" in op and "$0x1," in op for op in loop), loop
    assert any(op.startswith("add ") for op in loop), loop
    # Only the poll's cold save/restore sequence needs moves. Once the
    # signed loop test succeeds the accumulator should stay in place.
    test = next(i for i, op in enumerate(loop) if op.startswith("jge "))
    assert not any(op.startswith("mov") for op in loop[test:]), loop
    print(len(body), "bytes, checked overflow, poll and register reuse")


def exercise(work, miss, expected, leaf_input, leaf_result, local_result):
    directory = str(work)
    env = dict(PATH="/nonexistent", HOME=directory, EGCL_AUTO_T2="background",
               EGCL_PERF_JITDUMP="profile.dump")
    with subprocess.Popen([binary], cwd=work, env=env, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as proc:
        def call(form):
            print(form, file=proc.stdin, flush=True)
            assert select.select([proc.stdout], [], [], 15)[0], form
            result = proc.stdout.readline().strip()
            assert result, form
            return result

        try:
            assert call(f"({name} 20000 1 2)") == "40001"
            deadline = time.monotonic() + 30
            while call(f"(egcl-ext:function-tier '{name})") == "1":
                assert time.monotonic() < deadline
                time.sleep(0.01)
            assert call(f"({name} 10 1 2)") == "21"
            assert call(f"(egcl-ext:function-tier '{name})") == "2"
            assert call(f"({name} {miss})") == expected
            assert call("loop-worker::*calls*") == "3"
            assert call("(let ((loop-worker::*calls* 40)) "
                        "(loop-worker::accumulate-step 0 7 9) loop-worker::*calls*)") == "41"
            assert call("loop-worker::*calls*") == "3"
            assert call(f"(egcl-ext:function-tier '{name})") == "1"
            # The caller and its separately compiled UIOP callee must
            # both become eligible without a forced compilation request.
            caller = "loop-worker::signal-loop"
            target = "uiop/launch-program::%signal-to-exit-code"
            assert call(f"({caller} 20000 7)") == "2560007"
            deadline = time.monotonic() + 30
            while call(f"(list (egcl-ext:function-tier '{caller}) "
                       f"(egcl-ext:function-tier '{target}))") != "(2 2)":
                assert time.monotonic() < deadline
                time.sleep(0.01)
            assert call(f"({caller} 10000 7)") == "1280007"
            # Recover the input from its register on either kind of miss.
            assert call(f"({target} {leaf_input})") == leaf_result
            assert call(f"(egcl-ext:function-tier '{target})") == "1"
            # A tail-only local function must heat the enclosing
            # definition by backedges, with no recursive call frames.
            assert call("(defun local-sum (n start) "
                        "(labels ((walk (i acc) (if (zerop i) acc "
                        "(walk (1- i) (+ acc i))))) (walk n start)))") == "LOCAL-SUM"
            assert call("(local-sum 100000 0)") == "5000050000"
            deadline = time.monotonic() + 30
            while call("(egcl-ext:function-tier 'local-sum)") != "2":
                assert time.monotonic() < deadline
                time.sleep(.01)
            assert call("(local-sum 100000 0)") == "5000050000"
            assert call("(local-sum 3d0 0)") == "6.0d0"
            assert call("(local-sum -0d0 10)") == "10"
            assert call(f"(local-sum 3 {leaf_input})") == local_result
            # Both arithmetic operations are safe. The next iteration's
            # accumulator declaration can still fail without overflowing.
            assert call("(defun checked-sum (n start) "
                        "(labels ((walk (i acc) (declare (type (integer 0 100) i) "
                        "(type (integer 0 5050) acc)) (if (zerop i) acc "
                        "(walk (1- i) (+ acc i))))) (walk n start)))") == "CHECKED-SUM"
            deadline = time.monotonic() + 30
            while call("(egcl-ext:function-tier 'checked-sum)") != "2":
                assert time.monotonic() < deadline
                assert call("(dotimes (i 1000) (checked-sum 100 0))") == "NIL"
                time.sleep(.01)
            assert call("(checked-sum 100 0)") == "5050"
            assert call("(handler-case (checked-sum 100 1) "
                        "(type-error (c) (type-error-datum c)))") == "5051"
            assert call("(egcl-ext:function-tier 'checked-sum)") == "2"
            # Cover signed imm8, imm32 and scratch-register comparisons.
            for lo, hi in ((0, 63), (0, 100), (0, 1073741823), (-7, 1073741824)):
                spec = f"(integer {lo} {hi})"
                assert call("(defun pass-small (n) (declare (optimize (speed 3) (safety 1)) "
                            f"(type {spec} n)) n)") == "PASS-SMALL"
                for tier in ("1", "2"):
                    assert call("(egcl-ext:function-tier 'pass-small)") == tier
                    assert call(f"(list (pass-small {lo}) (pass-small {hi}))") == f"({lo} {hi})"
                    for bad in (lo - 1, hi + 1, "3d0", 4611686018427387904):
                        assert call(f"(handler-case (pass-small {bad}) "
                                    "(type-error (c) (type-error-expected-type c)))") == spec.upper()
                    assert call("(egcl-ext:function-tier 'pass-small)") == tier
                    if tier == "1":
                        deadline = time.monotonic() + 30
                        while call("(egcl-ext:function-tier 'pass-small)") != "2":
                            assert time.monotonic() < deadline
                            assert call("(dotimes (i 5000) (pass-small 42))") == "NIL"
                            time.sleep(.01)
            _, err = proc.communicate(":quit\n", timeout=15)
            assert proc.returncode == 0
            assert sum(row.startswith("T2-backoff\t") and name in row
                       for row in err.splitlines()) == 1, err[:500]
        finally:
            if proc.poll() is None:
                proc.kill()
    dump = (work / "profile.dump").read_bytes()
    [body] = installed(dump, name)
    [leaf] = installed(dump, target.upper())
    [checked] = installed(dump, "COMMON-LISP-USER::CHECKED-SUM")
    checked_ops = [op.split()[0] for _, op in decode(checked, work)]
    assert "add" in checked_ops and "jo" not in checked_ops, checked_ops
    [local] = installed(dump, "COMMON-LISP-USER::LOCAL-SUM")
    rows = decode(local, work)
    # Follow a positive fixnum iteration. The poll takes its clear
    # branch, type misses, zero and overflow branches fall through.
    positions = {pc: i for i, (pc, _) in enumerate(rows)}
    header = next(i for i, (_, op) in enumerate(rows) if op.startswith("cmpb") and "0x157(%r15)" in op)
    hot = []
    i = header
    for _ in rows:
        op = rows[i][1]
        hot.append(op)
        jump = re.fullmatch(r"(jmp|je)\s+0x([0-9a-f]+)", op)
        if jump and (jump[1] == "jmp" or len(hot) == 2):
            i = positions[int(jump[2], 16)]
        else:
            i += 1
        if i == header:
            break
    assert i == header and not any(op.startswith("call") for op in hot), hot
    # A full-width FIXNUM test branches on its tag. A materialized
    # predicate would compare against the NIL slot in the execution.
    assert not any("0x20(%r15)" in op for op in hot), hot
    assert any(op.startswith("sub ") for op in hot), hot
    assert any(op.startswith("add ") for op in hot), hot
    check_leaf(leaf, work)
    check_loop(body, work)


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    # Compile the alternate entry independently after restoring the image.
    # The paired emitter supplies the byte-level reference and T1 maps.
    probe = subprocess.run([binary], cwd=work, env=dict(PATH="/nonexistent", HOME=directory),
                           input=Path(__file__).with_name("linked-osr.lisp").read_text(),
                           text=True, capture_output=True, timeout=60, check=True)
    assert probe.stdout.splitlines() == ["CHECK-OSR", "(1 T T T)", "(1 T T T)"], (
        probe.stdout, probe.stderr[:500])
    exercise(work, "10 1 1.5", "16.0", "1.5", "129.5", "7.5")
    # The second add wraps in the accumulator register. T1 must resume
    # with the original sum, finish the third add and avoid replaying INCF.
    overflow = work / "overflow"
    overflow.mkdir()
    exercise(overflow, f"3 {(1 << 62) - 3} 2", str((1 << 62) + 3),
             str((1 << 62) - 1), str((1 << 62) + 127), str((1 << 62) + 5))
