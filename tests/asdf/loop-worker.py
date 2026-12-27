# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the installed loop in a --profile --preload tests/asdf/loop-worker.lisp bundle."""
from pathlib import Path
import json
import re
import select
import struct
import subprocess
import tempfile
import time

from worker_diagnostics import Diagnostics

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
name = "LOOP-WORKER::ACCUMULATE-STEP"


# LEA RSP,[RBP]; POP RBP; JMP [RAX+5]
TAIL_JUMP = bytes.fromhex("488d65005dff6005")


def installed(dump, target, tier="T2", *, addresses=False):
    pos = 40
    while pos < len(dump):
        op, size = struct.unpack_from("<II", dump, pos)
        assert op == 0 and size > 56 and pos + size <= len(dump)
        end = dump.index(b"\0", pos + 56, pos + size)
        if dump[pos + 56:end].decode() == tier + ":" + target:
            code = dump[end + 1:pos + size]
            yield (struct.unpack_from("<Q", dump, pos + 32)[0], code) if addresses else code
        pos += size


def decode(body, work):
    path = work / "body"
    path.write_bytes(body)
    asm = subprocess.check_output(["objdump", "-b", "binary", "-mi386:x86-64",
                                   "-D", path], text=True)
    rows = [(int(pc, 16), text) for pc, text in
            re.findall(r"^\s*([0-9a-f]+):\t[^\t\n]*\t(.+)$", asm, re.M)]
    return rows


def hot_iteration(rows, *, short_backedge=False):
    # Follow a positive fixnum iteration. The ordinary poll, type
    # checks, zero and overflow branches must all fall through.
    positions = {pc: i for i, (pc, _) in enumerate(rows)}
    header = next(i for i, (_, op) in enumerate(rows) if op.startswith("cmpb") and "0x157(%r15)" in op)
    assert rows[header + 1][1].startswith("jne "), rows[header:header+2]
    hot = []
    i = header
    for _ in rows:
        op = rows[i][1]
        hot.append(op)
        jump = re.fullmatch(r"(jmp|jne|jl)\s+0x([0-9a-f]+)", op)
        if jump and (jump[1] == "jmp" or int(jump[2], 16) < rows[i][0]):
            if short_backedge:
                assert jump[1] in ("jne", "jl") and rows[i+1][0] - rows[i][0] == 2, op
            i = positions[int(jump[2], 16)]
        else:
            i += 1
        if i == header:
            break
    assert i == header and not any(op.startswith("call") for op in hot), hot
    return hot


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
    diagnostics = Diagnostics(binary, "overflow" if work.name == "overflow" else "loop", env)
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
            # COPY-STRUCTURE of a structure compiled into the image, whose
            # layout the resident session never saw.
            assert call("(let* ((r (loop-worker::make-reader-record :pad 1 :item (list 2))) "
                        "(c (copy-structure r))) (setf (loop-worker::reader-record-pad c) 3) "
                        "(list (eq r c) (loop-worker::reader-record-pad r) "
                        "(loop-worker::reader-record-pad c) "
                        "(eq (loop-worker::reader-record-item r) "
                        "(loop-worker::reader-record-item c))))") == "(NIL 1 3 T)"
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
            # Discarded IFs still run their test once and only the selected
            # arm. A last IF must preserve all the values of that arm.
            assert call("(defun effect-check (yes) (let ((n 0)) "
                        "(if (progn (incf n) yes) (incf n 10) (incf n 20)) "
                        "(tagbody (if yes (go done)) (incf n 100) done) "
                        "(if yes (values n 1) (values n 2))))") == "EFFECT-CHECK"
            assert call("(list (multiple-value-list (effect-check t)) "
                        "(multiple-value-list (effect-check nil)))") == "((11 1) (121 2))"
            # EQ must snapshot the left value if the right operand writes it.
            assert call("(let ((n 1)) (if (eq n (setq n 2)) :wrong n))") == "2"
            assert call("(let ((n 1)) (symbol-macrolet ((rhs (setq n 2))) "
                        "(if (eq n rhs) :wrong n)))") == "2"
            # A checked limit can vary between calls. The counter starts
            # below it and reaches it exactly by unit steps.
            assert call("(defun walk-limit (n) (declare (type (integer 0 100) n)) "
                        "(let ((i 0)) (tagbody again (if (eq i n) (return-from walk-limit i)) "
                        "(setq i (+ i 1)) (go again))))") == "WALK-LIMIT"
            deadline = time.monotonic() + 30
            while call("(egcl-ext:function-tier 'walk-limit)") != "2":
                assert time.monotonic() < deadline
                assert call("(dotimes (k 1000) (walk-limit 100))") == "NIL"
                time.sleep(.01)
            assert call("(list (walk-limit 0) (walk-limit 71) (walk-limit 100))") == "(0 71 100)"
            assert call("(handler-case (walk-limit 101) "
                        "(type-error (c) (type-error-datum c)))") == "101"
            assert call("(let ((sum 0)) (dotimes (i -1) (incf sum)) "
                        "(dotimes (i 5 sum) (incf sum i)))") == "10"
            for fn in ("walk-array", "walk-index", "walk-count", "walk-sum"):
                decl = "(declare (type fixnum i))" if fn == "walk-index" else ""
                body = ("(dotimes (i (length a) i))" if fn == "walk-count" else
                        f"(let ((i 0) (n (length a))) {decl} (tagbody again "
                        f"(if (eq i n) (return-from {fn} i)) (setq i (+ i 1)) (go again)))")
                if fn == "walk-sum":
                    body = "(let ((s 0)) (dotimes (i (length a) s) (incf s i)))"
                assert call(f"(defun {fn} (a) (declare (type (simple-array double-float (*)) a)) "
                            f"{body})") == fn.upper()
                deadline = time.monotonic() + 30
                while call(f"(egcl-ext:function-tier '{fn})") != "2":
                    assert time.monotonic() < deadline
                    assert call("(let ((a (make-array 100 :element-type 'double-float :initial-element 0d0))) "
                                f"(dotimes (k 1000) ({fn} a)))") == "NIL"
                    time.sleep(.01)
                for size in (0, 1, 513):
                    answer = size * (size - 1) // 2 if fn == "walk-sum" else size
                    assert call(f"({fn} (make-array {size} :element-type 'double-float "
                                ":initial-element 0d0))") == str(answer)
            assert call("(defun sum-vector (a) (let ((s 0)) (dotimes (i (length a) s) "
                        "(incf s (svref a i)))))") == "SUM-VECTOR"
            assert call("(defun sum-mixed (a) (let ((s 0)) (dotimes (i (length a) s) "
                        "(incf s (svref a i)))))") == "SUM-MIXED"
            assert call("(defun sum-once (a) (incf loop-worker::*calls*) "
                        "(let ((s 0)) (dotimes (i (length a) s) (incf s (svref a i)))))") == "SUM-ONCE"
            assert call("(defun fetch-vector (a i) (svref a i))") == "FETCH-VECTOR"
            assert call("(defun negative-vector (a) (svref a -1))") == "NEGATIVE-VECTOR"
            assert call("(defun sum-other (a b) (let ((s 0)) (dotimes (i (length a) s) "
                        "(incf s (svref b i)))))") == "SUM-OTHER"
            assert call("(defun sum-rebound (a b) (let ((s 0)) (dotimes (i (length a) s) "
                        "(setq a b) (incf s (svref a i)))))") == "SUM-REBOUND"
            for fn, args in (("sum-other", "#(1 2) #(3 4)"), ("sum-rebound", "#(1 2) #(3 4)"),
                             ("sum-vector", "#(2 -3 7)"), ("sum-mixed", "#(1 2.5 4)"),
                             ("sum-once", "#(1 2)"), ("fetch-vector", "#(2 -3 7) 1"),
                             ("negative-vector", "#()")):
                deadline = time.monotonic() + 30
                while call(f"(egcl-ext:function-tier '{fn})") != "2":
                    assert time.monotonic() < deadline
                    form = f"({fn} {args})"
                    if fn == "negative-vector":
                        form = f"(handler-case {form} (type-error () nil))"
                    trips = 6000 if fn in ("sum-vector", "sum-mixed", "sum-once") else 1000
                    assert call(f"(dotimes (i {trips}) {form})") == "NIL"
                    time.sleep(.01)
            for fn in ("sum-other", "sum-rebound"):
                assert call(f"({fn} #(1 2) #(3 4))") == "7"
                assert call(f"(handler-case ({fn} #(1 2) #(3)) "
                            "(type-error (c) (type-error-datum c)))") == "1"
            assert call("(sum-mixed #(1 2.5 4))") == "7.5"
            assert call("(sum-mixed #(2 -3 7))") == "6"
            # Miss after a prefix, then finish the suffix. Never replay
            # the effect before the loop or feed a wrapped sum to T1.
            for data, expected in (("#(1 2.5 4)", "7.5"),
                                   ("#(4611686018427387903 1 5)", "4611686018427387909"),
                                   ("#(-4611686018427387904 -1 -5)", "-4611686018427387910")):
                assert call("(let ((loop-worker::*calls* 40)) "
                            f"(list (sum-once {data}) loop-worker::*calls*))") == f"({expected} 41)"
            assert call("(let ((loop-worker::*calls* 40)) "
                        "(list (sum-once nil) loop-worker::*calls*))") == "(0 41)"
            assert call("(sum-vector #())") == "0"
            assert call("(sum-vector nil)") == "0"
            assert call("(sum-vector (make-array 5 :fill-pointer 0))") == "0"
            for seq in ("'(1 2)", "(make-array 3 :fill-pointer 2)",
                        "(make-array 2 :displaced-to (vector 1 2 3))"):
                assert call(f"(handler-case (sum-vector {seq}) "
                            "(type-error (c) (type-error-expected-type c)))") == "SIMPLE-VECTOR"
            assert call("(sum-vector #(2 -3 7))") == "6"
            assert call("(sum-vector #(1 2.5 4))") == "7.5"
            assert call("(fetch-vector #(2 -3 7) 1)") == "-3"
            for form, datum in (("(fetch-vector :wrong 0)", ":WRONG"),
                                ("(fetch-vector #(2) 1)", "1"),
                                ("(fetch-vector #(2) :bad)", ":BAD"),
                                ("(negative-vector #(2))", "-1")):
                assert call(f"(handler-case {form} (type-error (c) (type-error-datum c)))") == datum
            # Force a real checked counter overflow after one successful
            # iteration. Resuming before ADD must preserve the advanced cursor.
            assert call("(defun near-limit (a) (let ((n 4611686018427387902)) "
                        "(tagbody again (if a (progn (setq a (cdr a)) (incf n) (go again)))) n))") == "NEAR-LIMIT"
            assert call("(defun count-sequence (a) (dotimes (i (length a) i)))") == "COUNT-SEQUENCE"
            malformed = "(handler-case (count-sequence '(a . b)) (type-error (c) (type-error-datum c)))"
            assert call(malformed) == "B"
            for fn in ("near-limit", "count-sequence"):
                deadline = time.monotonic() + 30
                while call(f"(egcl-ext:function-tier '{fn})") != "2":
                    assert time.monotonic() < deadline
                    assert call(f"(dotimes (i 5000) ({fn} '(1)))") == "NIL"
                    time.sleep(.01)
            assert call("(near-limit '(a b c))") == "4611686018427387905"
            assert call("(near-limit '(a))") == "4611686018427387903"
            assert call("(count-sequence nil)") == "0"
            assert call("(count-sequence '(a b c))") == "3"
            assert call("(count-sequence (make-array 10 :fill-pointer 4))") == "4"
            assert call(malformed) == "B"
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
            for bad in ("-1", "101", "3.5d0"):
                assert call(f"(handler-case (checked-sum {bad} 0) "
                            "(type-error (c) (type-error-datum c)))") == bad
            assert call("(checked-sum 0 5050)") == "5050"
            assert call("(checked-sum 100 0)") == "5050"
            assert call("(handler-case (checked-sum 100 1) "
                        "(type-error (c) (type-error-datum c)))") == "5051"
            assert call("(egcl-ext:function-tier 'checked-sum)") == "2"
            # Cover signed imm8, imm32 and scratch-register comparisons.
            for lo, hi in ((0, 62), (0, 63), (0, 100), (42, 42), (11, 74),
                           (-536870912, 536870911), (0, 1073741823), (-7, 1073741824)):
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
            check_integer_assertions(call)
            check_backoff(call)
            check_phase_sites(call)
            check_arithmetic_phases(call)
            check_access_increment(call, work)
            check_counted_limit(call, work)
            check_inline_sum(call, work)
            check_inline_product(call, work)
            check_inline_retry(call, work)
            check_scale_retry(call, work)
            check_loop_literals(call, work)
            check_literal_chunks(call, work)
            check_double_reductions(call)
            check_scalar_chunks(call)
            check_double_join(call)
            check_double_prefix(call)
            check_double_inline(call)
            check_helper_reduction(call)
            check_affine_loop(call, work)
            check_masked_aref(call, work)
            check_octet_sum(call, work)
            check_double_map(call, work)
            check_product_reductions(call, work)
            check_self_reductions(call)
            check_shared_pair(call, work)
            check_pair_boundaries(call, work)
            check_pair_stores(call, work)
            check_pair_identity(call, work)
            check_character_copy(call)
            check_unary_precedence(call)
            check_primary_chain(call)
            diagnostics.checkpoint(proc, "01-primary")
            check_float_format(call)
            check_rassoc(call)
            check_indirect_order(call, work)
            check_masked_arithmetic(call)
            check_linkage(call)
            check_generic_entry(call)
            check_optional_rest(call)
            check_rest_forwarding(call)
            check_repeated_reads(call)
            check_primary_cache(call, work)
            check_reader_loads(call, work)
            check_structure_read(call)
            check_designators(call)
            check_order(call)
            check_closure_code(call, work)
            check_inline_closures(call, work)
            diagnostics.checkpoint(proc, "02-closures")
            check_inline_globals(call, work)
            diagnostics.checkpoint(proc, "03-globals")
            check_inline_values(call, work)
            diagnostics.checkpoint(proc, "04-values")
            check_inline_wrappers(call, work)
            check_forward_values(call, work)
            check_packet_type_assertion(call, work)
            check_declared_leaf(call, work)
            check_argument_guards(call, work)
            diagnostics.checkpoint(proc, "05-arguments")
            check_repeated_sum(call, work)
            check_repeated_vector(call, work)
            diagnostics.checkpoint(proc, "06-vector")
            check_discarded_results(call, work)
            check_store_results(call)
            diagnostics.checkpoint(proc, "07-stores")
            check_strided_reads(call, work)
            check_image_link(call, target)
            diagnostics.capture(proc, "shutdown")
            _, err = proc.communicate(":quit\n", timeout=15)
            assert proc.returncode == 0
            assert sum(row.startswith("T2-backoff\t") and name in row
                       for row in err.splitlines()) == 1, err[:500]
        except BaseException:
            diagnostics.capture(proc, "failure")
            raise
        finally:
            if proc.poll() is None:
                proc.kill()
    dump = (work / "profile.dump").read_bytes()
    # Redefining the parent creates another T1 body with the same
    # printable name. Only the original code reached T2.
    for source in ("REPL", "FILE"):
        local = "COMMON-LISP-USER::" + source + "-FACTORY/LOCAL-0"
        assert len(list(installed(dump, local, "T1"))) == 2
        assert len(list(installed(dump, local))) == 1
    # The ranged closure used to clear a 176-byte frame. Both tiers
    # must see the compact layout saved in the retained Core.
    for tier in ("T1", "T2"):
        [body] = installed(dump, "COMMON-LISP-USER::MAKE-FORWARDER/LOCAL-0", tier)
        rows = decode(body, work)
        frame = next(int(op.split("$")[1].split(",")[0], 16) for _, op in rows
                     if op.startswith("sub ") and op.endswith(",%rsp") and "$" in op)
        assert frame <= 128, (tier, frame)
    [greater] = installed(dump, "COMMON-LISP-USER::ORDER-GREATER")
    # A fixnum tag test falls through to a signed register comparison.
    # Only a tag miss reaches the out-of-line arithmetic helper. No
    # ordinary call to the variadic > remains.
    rows = decode(greater, work)
    ops = [op for _, op in rows]
    assert any(ops[i].startswith("test ") and "$0x1," in ops[i]
               and ops[i + 1].startswith("jne ")
               and re.fullmatch(r"cmp +%r\w+,%r\w+", ops[i + 2])
               and ops[i + 3].startswith("jge ")
               for i in range(len(ops) - 3)), rows
    # The resolver probe must actually reach the promoted caller. Look
    # for the closure environment and direct and indexed keys before the
    # first call, not the separate symbol fallback at the end of the body.
    [indirect] = installed(dump, "COMMON-LISP-USER::INDIRECT")
    ops = [op for _, op in decode(indirect, work)]
    probe = ops[:next(i for i, op in enumerate(ops) if op.startswith("call"))]
    assert any(op.endswith("0xd(%rax),%rax") for op in probe), probe
    assert sum(op.endswith("-0x1(%rax),%rax") for op in probe) == 3, probe
    for i in range(2):
        assert any(op.startswith("cmp") and op.endswith(f"{9 + 8*i:#x}(%r11),%rax")
                   for op in probe), probe
        assert any(op.startswith("mov") and op.endswith(f"{105 + 8*i:#x}(%r11),%r11")
                   for op in probe), probe
    assert any("0x9(%r11,%rcx,8),%rax" in op for op in probe), probe
    assert any("0x11(%r11,%rcx,8),%rax" in op for op in probe), probe
    assert any("0x69(%r11,%rcx,8),%r11" in op for op in probe), probe
    for helper in ("%LOOKUP-CLASS-ENTRY", "%DISPATCH-ONE"):
        [body] = installed(dump, "EGCL-CLOS::" + helper)
        assert body
        if helper == "%LOOKUP-CLASS-ENTRY":
            # The first key dominates all remaining key and payload reads.
            ops = [op for _, op in decode(body, work)]
            assert sum(op.startswith("jae ") for op in ops) == 1
            # No local root survives the terminal SVREF error handler.
            assert not any(op.startswith("movups") for op in ops)
    # Wide hits should not initialize the roots for method selection.
    for helper, limit in (("%DISPATCH-ONE", 40), ("%SECONDARY-MISS", 10)):
        [body] = installed(dump, "EGCL-CLOS::" + helper)
        clears = sum(op.startswith("movups") for _, op in decode(body, work))
        assert clears <= limit, (helper, clears)
    [baseline] = installed(dump, "COMMON-LISP-USER::CHECKED-READ-SUM", "T1")
    assert sum("$0xfffffffffffffe01," in op for _, op in decode(baseline, work)) == 4
    [body] = installed(dump, "COMMON-LISP-USER::CHECKED-READ-SUM")
    instructions = [op for _, op in decode(body, work)]
    path = instructions[:instructions.index("ret")]
    frame = next(int(m[1], 16) for op in path
                 if (m := re.fullmatch(r"sub +\$0x([0-9a-f]+),%rsp", op)))
    assert frame <= 112, frame
    # Only bits 1..8 may be set in the biased tagged byte.
    assert sum("$0xfffffffffffffe01," in op for op in path) == 4, path
    fast = [op.split()[0] for op in path]
    assert fast.count("add") == 4 and "jo" not in fast, fast
    # Every part of the initial empty rest packet is bypassed. An
    # unrelated outer packet must never be popped by a generic entry.
    for tier in ("T1", "T2"):
        [dispatch] = installed(dump, "COMMON-LISP-USER::DISPATCH-IT", tier)
        calls = [op for _, op in decode(dispatch, work) if op.startswith("call")]
        # The empty rest packet has a separate drain. Method returns
        # need neither PREPARE nor CAPTURE on the way to the epilogue.
        assert not any("0x80(%r15)" in op or "0x88(%r15)" in op for op in calls), calls
        [reader] = installed(dump, "COMMON-LISP-USER::READ-FIELD", tier)
        # The generated dispatchers used to reserve about 1 KiB each.
        # Check both installed frames, allowing room for alignment and spills.
        for body in (dispatch, reader):
            frame = next(int(m[1], 16) for _, op in decode(body, work)
                         if (m := re.fullmatch(r"sub +\$0x([0-9a-f]+),%rsp", op)))
            assert frame <= 320, (tier, frame)
        # The private instance has two tagged fields after its header.
        # The instance tag is 5, so their displacements are 8-5 and 16-5.
        reads = [op for _, op in decode(reader, work)]
        for offset in (3, 11):
            assert any(re.fullmatch(rf"mov +0x{offset:x}\(%r\w+\),%r\w+", op)
                       for op in reads), (tier, offset)
        if tier == "T2":
            # The first cached reader hit returns before initializing
            # the slow path's roots or calling into the runtime.
            hit = reads[:reads.index("ret")]
            assert hit[-2:] == ["clc", "leave"], hit
            assert not any(op.startswith(("call", "movups")) for op in hit), hit
            [binary_entry] = installed(dump, "COMMON-LISP-USER::CACHE-ADD", tier)
            # This binary generic only needs the receiver's class.
            # There must be exactly one layout comparison before the load.
            ops = [op.split() for _, op in decode(binary_entry, work)]
            field = next(i for i, op in enumerate(ops)
                         if op[0] == "mov" and op[-1].startswith("0x3(%r"))
            assert sum(op[0] == "cmpl" and ",-0x5(%r" in op[-1]
                       for op in ops[:field]) == 1, ops[:field]
            # No round trip through canonical homes between the class
            # load and the first line of the receiver profile.
            line = next(i for i in range(field + 1, len(ops))
                        if ops[i][0] == "mov" and ops[i][-1].startswith("0x61(%r"))
            assert not any("(%rbp)" in op[-1] for op in ops[field:line]), ops[field:line]
            # Both increments must branch to the same miss before either
            # store. No helper calls or barriers between the two writes.
            assert any([op[0] for op in ops[i:i + 6]] ==
                       ["add", "jo", "add", "jo", "mov", "mov"]
                       and ops[i + 1][1] == ops[i + 3][1]
                       and all("),%" not in op[-1] and "(%" in op[-1]
                               for op in ops[i + 4:i + 6])
                       for i in range(field, len(ops) - 5)), ops[field:]
        # One required argument plus one forwarded argument bypass
        # save_rest. A larger tail still needs the helper.
        for forwarder in ("FORWARD-FIRST", "FORWARD-ALL"):
            [body] = installed(dump, "COMMON-LISP-USER::" + forwarder, tier)
            rows = decode(body, work)
            save = next(pc for pc, op in rows if op.startswith("call") and "0xf8(%r15)" in op)
            assert any(pc < save < int(op.split()[-1], 16)
                       and "$0x2,%rcx" in prev and prev.startswith("cmp")
                       for (_, prev), (pc, op) in zip(rows, rows[1:])
                       if op.startswith("jbe ")), (tier, forwarder)
            if forwarder == "FORWARD-ALL":
                # Following the carry check, T1 skips a verified restore
                # for recovery. T2 can return the live registers directly.
                call_and_check = rb"\xff\x50\x05\x0f\x82.{4}"
                recovery = rb"\xeb\x19.{25}" if tier == "T1" else b""
                epilogue = rb"\xf8\x48\x8d\x65\x00\x5d\xc3"
                tail = bytes.fromhex("48 83 3c 24 06 77 08 48 8d 65 00 5d ff 60 05")
                assert (tail in body) == (tier == "T2")
                prefix = re.escape(tail) if tier == "T2" else b""
                assert re.search(prefix + call_and_check + recovery + epilogue, body, re.S), tier
        [body] = installed(dump, "COMMON-LISP-USER::FLEXIBLE", tier)
        rows = decode(body, work)
        for offset, jump in (("0xf8", "jbe"), ("0xe0", "ja"), ("0x90", "jbe")):
            site = next(pc for pc, op in rows if op.startswith("call") and offset + "(%r15)" in op)
            branches = [(pc, int(op.split()[-1], 16)) for pc, op in rows
                        if pc < site and op.startswith(jump + " ")]
            assert branches and site - branches[-1][0] < 64, (tier, offset)
            destination = branches[-1][1]
            assert (destination > site if jump == "jbe" else site - 7 <= destination <= site), (tier, offset)
    [walk] = installed(dump, "COMMON-LISP-USER::LIST-SUM")
    hot = hot_iteration(decode(walk, work), short_backedge=True)
    assert not any(op.startswith("jmp ") for op in hot), hot
    for kind in ("LIST", "VECTOR"):
        [typed] = installed(dump, f"COMMON-LISP-USER::TYPED-{kind}-SUM")
        rows = decode(typed, work)
        if kind == "VECTOR":
            # Skip the separate LENGTH fallback loop before the indexed read.
            rows = rows[next(i for i, (_, op) in enumerate(rows) if ",4)" in op and op.startswith("mov ")):]
        path = hot_iteration(rows, short_backedge=True)
        # Check the element once. Overflow must still deliver the boxed sum
        # to the declaration failure, without a second test on normal hits.
        elements = 2 if kind == "VECTOR" else 1
        assert sum("test " in op and "$0x1," in op for op in path) == elements, path
        assert sum(op.startswith("jo ") for op in path) == elements, path
        if kind == "VECTOR":
            assert sum(",4)" in op and op.startswith("mov ") for op in path) == 2, path
            assert sum("0x157(%r15)" in op for op in path) == 1, path
    # A copied list retains its tag across field loads. A replacement
    # value and a join whose first access can be skipped need fresh tests.
    for suffix, count in (("PAIR", 1), ("REPLACED", 2), ("JOIN", 2)):
        [body] = installed(dump, "COMMON-LISP-USER::LIST-" + suffix)
        rows = decode(body, work)
        assert sum(op.startswith("test ") and op.endswith("$0xf,%r11b")
                   for _, op in rows) == count, (suffix, rows)
    [reads] = installed(dump, "COMMON-LISP-USER::READ-AGAIN")
    ops = [op for _, op in decode(reads, work)]
    # Index 2 proves 0, but neither 3 nor a dynamic index.
    assert sum("cmpl" in op and "$0x3,-0x7(%rax)" in op for op in ops) == 1
    assert sum(op.startswith("cmp ") and "0x1(%rax),%r11" in op for op in ops) == 3
    [update] = installed(dump, "COMMON-LISP-USER::READ-UPDATE")
    ops = [op for _, op in decode(update, work)]
    # One guard covers the read, replacement and reread. Both GC barriers
    # address the same physical slot as the final store.
    assert sum("0x1(%rax),%r11" in op and op.startswith("cmp ") for op in ops) == 1
    for pattern in (r"mov +0x11\(%rax\),%rcx", r"lea +0x11\(%rax\),%rcx",
                    r"mov +%rdx,0x11\(%rax\)"):
        assert any(re.fullmatch(pattern, op) for op in ops), pattern
    [edges] = installed(dump, "COMMON-LISP-USER::READ-EDGES")
    # The first read checks slot 15. Both dominated reads use a direct
    # load, one on each side of the signed disp8 boundary.
    loads = [op for _, op in decode(edges, work)]
    for offset in ("0x79", "0x81"):
        assert any(re.match(rf"mov +{offset}\(%r\w+\),", op) for op in loads)
    # Exact arity branches past the optional defaults and entire packet loop.
    for entry_name in ("FLEXIBLE", "OPTIONAL-REST"):
        [body] = installed(dump, "COMMON-LISP-USER::" + entry_name)
        rows = decode(body, work)
        restore = next(pc for pc, op in rows if op.startswith("call") and "0x90(%r15)" in op)
        guard = next(i for i, (_, op) in enumerate(rows)
                     if op.startswith("cmp ") and ",%rcx" in op
                     and rows[i + 1][1].startswith("jne "))
        slow = int(rows[guard + 1][1].split()[-1], 16)
        if entry_name == "FLEXIBLE":
            # Both arguments are optional in the dispatch entry. Its
            # exact-count guard fits imm8 and there is no lower bound.
            assert not any(op.startswith("jb ") for _, op in rows[:guard]), rows[:guard]
            assert body[rows[guard][0]:rows[guard + 1][0]] == bytes.fromhex("48 83 f9 02")
        fast = [op for pc, op in rows[guard + 2:] if pc < slow]
        assert all(op.startswith(("mov", "xor", "lea")) for op in fast[:-1]), fast
        assert fast[-1].startswith("jmp ") and int(fast[-1].split()[-1], 16) > restore, fast
    # Both promoted callers must load the same RW slot, even though
    # their machine code and retained pools are independent.
    def slot(caller, tier="T2"):
        [(pc, body)] = installed(dump, "COMMON-LISP-USER::" + caller, tier, addresses=True)
        if tier == "T1":
            # The bounded sample runs between the binding load and CALL.
            [load] = [i for i, _ in decode(body, work) if body[i:i+3] == b"\x48\x8b\x05"]
            # Each caller ends in this call, so its tail jump comes first.
            assert body[load+28:load+39] == TAIL_JUMP + b"\xff\x50\x05"
            return pc + load + 7 + struct.unpack_from("<i", body, load + 3)[0]
        # Inlined T2 guards load the live cell by absolute address.
        [load] = [i for i, _ in decode(body, work) if body[i:i+2] == b"\x48\xa1"]
        assert b"\xff\x50\x05" not in body
        return struct.unpack_from("<Q", body, load + 2)[0]

    assert slot("READ-LINK", "T1") == slot("OTHER-LINK", "T1") == slot("READ-LINK") == slot("OTHER-LINK")
    # The resident caller reads the same mutable cell as the preloaded
    # SIGNAL-LOOP, even when the two code windows are over 2 GiB apart.
    [(pc, saved)] = installed(dump, "LOOP-WORKER::SIGNAL-LOOP", addresses=True)
    [load] = [i for i, _ in decode(saved, work)
              if saved[i:i+3] == b"\x48\x8b\x05" and saved[i+7:i+10] == b"\xff\x50\x05"]
    cell = pc + load + 7 + struct.unpack_from("<i", saved, load + 3)[0]
    [live] = installed(dump, "COMMON-LISP-USER::IMAGE-LINK")
    assert b"\x48\xa1" + struct.pack("<Q", cell) + TAIL_JUMP + b"\xff\x50\x05" in live
    [subtract] = installed(dump, "COMMON-LISP-USER::PAIR-SUBTRACT")
    assert sum("0x9(%" in op and ",4)" in op for _, op in decode(subtract, work)) == 2
    for suffix, expected in (("SUM", ["addsd"]), ("SUB", ["subsd"]), ("DOT", ["mulsd", "addsd"])):
        [body] = installed(dump, "COMMON-LISP-USER::CHUNK-" + suffix)
        assert [op.split()[0] for _, op in decode(body, work)
                if op.startswith(("addsd", "subsd", "mulsd"))] == expected
    for suffix, opcode in (("ADD", "addsd"), ("SUB", "subsd")):
        [body] = installed(dump, "COMMON-LISP-USER::REPEAT-" + suffix)
        ops = [op for _, op in decode(body, work)]
        start, = [i for i, op in enumerate(ops) if op.startswith(opcode)]
        assert [op.split()[0] for op in ops[start:start + 4]] == [opcode, "add", "cmp", "jb"]
        assert "%xmm1,%xmm0" in ops[start]
        [body] = installed(dump, "COMMON-LISP-USER::RIGHT-" + suffix)
        ops = [op for _, op in decode(body, work)]
        start, = [i for i, op in enumerate(ops) if op.startswith(opcode)]
        assert [op.split()[0] for op in ops[start - 1:start + 5]] == [
            "movapd", opcode, "movapd", "add", "cmp", "jb"]
        assert "%xmm0,%xmm2" in ops[start]
    [masked] = installed(dump, "COMMON-LISP-USER::MIX-WORD")
    ops = [op.split()[0] for _, op in decode(masked, work)]
    hot = ops[:ops.index("ret")]
    mul = hot.index("imul")
    assert hot[mul - 1:mul + 3] == ["sar", "imul", "add", "and"]
    assert not any(op.startswith("call") for op in hot)
    [loop] = installed(dump, "COMMON-LISP-USER::MIX-LOOP")
    [pick] = installed(dump, "COMMON-LISP-USER::PICK-WORD")
    ops = [op.split()[0] for _, op in decode(pick, work)]
    assert ops.count("imul") == 2 and "call" not in ops[:ops.index("ret")]
    for driver in ("MANY-PICK-WORD", "CHECK-PICK-WORD", "OPAQUE-PICK-WORD"):
        [body] = installed(dump, "COMMON-LISP-USER::" + driver)
        rows = [op for _, op in decode(body, work)]
        hot = rows[:next(i for i, op in enumerate(rows) if op.startswith("ret"))]
        products = [op for op in hot if op.startswith("imul")]
        if driver == "OPAQUE-PICK-WORD":
            assert not products and any(op.startswith("call") for op in hot)
        else:
            assert len(products) == 2 and not any(op.startswith("call") for op in hot)
            if driver == "MANY-PICK-WORD":
                assert all("$" in op for op in products)
                first = hot.index(products[0])
                end = next(i for i in range(first, len(hot)) if hot[i].startswith("cmpb"))
                assert not any("(%rbp)" in op for op in hot[first:end])
    for word, immediate in (("MIX-CONSTANT", True), ("MIX-HOLES", True),
                            ("MIX-WIDE", False), ("MIX-LEFT", True)):
        [body] = installed(dump, "COMMON-LISP-USER::" + word)
        [product] = [op for _, op in decode(body, work) if op.startswith("imul")]
        assert ("$" in product) == immediate, (word, product)
    for mix_name in ("MANY-MIX-WORD", "CHECKED-MIX-WORD", "NO-MIX-WORD"):
        [code] = installed(dump, "COMMON-LISP-USER::" + mix_name)
        hot = [op.split()[0] for _, op in decode(code, work)]
        hot = hot[:hot.index("ret")]
        if mix_name == "NO-MIX-WORD":
            assert "imul" not in hot
        else:
            assert "imul" in hot and "call" not in hot
            assert "sar" not in hot
            assert any(op.startswith("imul") and "$" in op for _, op in decode(code, work))
    ops = [op.split()[0] for _, op in decode(loop, work)]
    mul = ops.index("imul")
    assert ops[mul - 1:mul + 4] == ["sar", "imul", "add", "and", "add"]
    [signed] = installed(dump, "COMMON-LISP-USER::SIGNED-WORD")
    signed_ops = [op.split()[0] for _, op in decode(signed, work)]
    assert "imul" in signed_ops[:signed_ops.index("ret")]
    [opaque] = installed(dump, "COMMON-LISP-USER::OPAQUE-WORD")
    assert not any(op.startswith("imul") for _, op in decode(opaque, work))
    [body] = installed(dump, "COMMON-LISP-USER::SUM-LOOP")
    rows = decode(body, work)
    add, = [i for i, (_, op) in enumerate(rows) if op.startswith("addsd")]
    assert [op.split()[0] for _, op in rows[add - 4:add + 4]] == [
        "movabs", "movabs", "cmp", "jne", "addsd", "add", "cmp", "jb"]
    assert int(rows[add + 3][1].split()[1], 16) == rows[add - 4][0]
    for fn, opcode in (("SCALE-LEFT", "mulsd"), ("SCALE-RIGHT", "mulsd"),
                       ("DIVIDE-LEFT", "divsd"), ("DIVIDE-RIGHT", "divsd")):
        [body] = installed(dump, "COMMON-LISP-USER::" + fn)
        rows = decode(body, work)
        step, = [i for i, (_, op) in enumerate(rows) if op.startswith(opcode)]
        branch = next(op for _, op in rows[step:] if op.startswith("jb "))
        start = int(branch.split()[1], 16)
        hot = [op.split()[0] for pc, op in rows[:step] if pc >= start]
        # Binary multiplication lowers directly. Division still calls a
        # replaceable binding and must guard it on every iteration.
        guard = ["movabs", "movabs", "cmp", "jne"] if opcode == "divsd" else []
        assert hot == guard + (
            ["movapd"] if fn.endswith("RIGHT") else []), (fn, hot)
    for fn in ("LEND-LIVE", "LEND-FILE"):
        [body] = installed(dump, "COMMON-LISP-USER::" + fn)
        ops = [op for _, op in decode(body, work)]
        pair = next(i for i, op in enumerate(ops) if op.endswith("0x1(%rsp),%rdi"))
        assert ops[pair + 1].endswith("%rdi,%rsi")
        assert ops[pair + 2].endswith("$0x2,%ecx")
    for wrapper in ("UPDATE-CAR", "UPDATE-CDR"):
        [body] = installed(dump, "COMMON-LISP-USER::" + wrapper)
        ops = [op for _, op in decode(body, work)]
        assert not any(op.startswith("call") and "*0x5(%rax)" in op for op in ops)
        assert not any("0x1(%rsp)" in op for op in ops)
    [body] = installed(dump, "COMMON-LISP-USER::MIXED-LEND")
    pair_regs = [op.split(",")[-1] for _, op in decode(body, work)
                 if op.startswith("lea ") and "0x1(%rsp)" in op]
    assert pair_regs == ["%rdi", "%rdx"], pair_regs
    for fn, opcode in (("REPEATED-SQUARE", "mulsd"), ("REPEATED-DOUBLE", "addsd"),
                       ("SELF-DIVIDE", "divsd"), ("SELF-SUBTRACT", "subsd")):
        [body] = installed(dump, "COMMON-LISP-USER::" + fn)
        steps = [op for _, op in decode(body, work) if op.startswith(opcode)]
        assert len(steps) == 1 and steps[0].endswith("%xmm0,%xmm0"), steps
    [joined] = installed(dump, "COMMON-LISP-USER::EITHER-ADD")
    ops = [op.split()[0] for _, op in decode(joined, work)]
    assert ops.count("movsd") == 2 and ops.count("addsd") == 2 and ops.count("subsd") == 1
    assert "movapd" not in ops
    [inline] = installed(dump, "COMMON-LISP-USER::USE-HELPER")
    ops = [op.split()[0] for _, op in decode(inline, work)]
    assert ops.count("stmxcsr") == 1 and ops.count("movsd") == 2
    first, last = [i for i, op in enumerate(ops) if op == "addsd"]
    assert last == first + 1
    assert not any(op.startswith("call") for op in ops[first:last])
    for body in installed(dump, "COMMON-LISP-USER::OPAQUE-HELPER"):
        assert not any("addsd" in op for _, op in decode(body, work))
    [integer] = installed(dump, "COMMON-LISP-USER::INTEGER-CHOICE")
    assert not any("addsd" in op for _, op in decode(integer, work))
    assert len(list(installed(dump, "COMMON-LISP-USER::PHASE-SITES"))) == 3
    for suffix, index in (("FIXNUM", 1), ("DOUBLE", 0)):
        bodies = list(installed(dump, "COMMON-LISP-USER::SWITCH-" + suffix))
        assert len(bodies) == 3
        ops = [op for _, op in decode(bodies[index], work)]
        assert [op.split()[0] for op in ops if op.startswith(("subsd", "addsd"))] == [
            "subsd", "addsd"]
        assert not any(op.startswith("call") and "*0x5(%rax)" in op for op in ops)
    [first, retry] = installed(dump, "COMMON-LISP-USER::STABLE-INPUT")
    for candidate, checks in ((first, 1), (retry, 2)):
        ops = [op for _, op in decode(candidate, work)]
        reads = [i for i, op in enumerate(ops) if "0x9(%" in op and ",4)" in op]
        assert len(reads) == (2 if checks == 1 else 1), (checks, reads)
        read = reads[0]
        overflow = next(i for i in range(read, len(ops)) if ops[i].startswith("jo "))
        assert sum("test" in op and "$0x1," in op for op in ops[read:overflow]) == checks
    assert not any(op.startswith("addss") for _, op in decode(first, work))
    retry_ops = [op for _, op in decode(retry, work)]
    assert sum(op.startswith("addss") for op in retry_ops) == 1
    assert not any("mxcsr" in op for op in retry_ops)
    [body] = installed(dump, name)
    [leaf] = installed(dump, target.upper())
    for suffix in ("WALK-LIMIT", "WALK-ARRAY", "WALK-INDEX"):
        [limit] = installed(dump, "COMMON-LISP-USER::" + suffix)
        hot = hot_iteration(decode(limit, work), short_backedge=True)
        # Neither the discarded NIL nor its stack home should survive.
        assert not any("0x20(%r15)" in op or "(%rbp)" in op for op in hot), (suffix, hot)
        limit_ops = [op.split()[0] for op in hot]
        assert "add" in limit_ops and "jo" not in limit_ops, (suffix, limit_ops)
        # The continuing edge goes directly to the increment, which
        # falls through into the poll without a second branch.
        assert limit_ops == ["cmpb", "jne", "cmp", "jne", "add"], (suffix, hot)
    [count] = installed(dump, "COMMON-LISP-USER::WALK-COUNT")
    path = hot_iteration(decode(count, work), short_backedge=True)
    assert [op.split()[0] for op in path] == ["cmpb", "jne", "cmp", "jl", "add"], path
    [summed] = installed(dump, "COMMON-LISP-USER::WALK-SUM")
    ops = [op.split()[0] for op in hot_iteration(decode(summed, work), short_backedge=True)]
    assert ops[:4] == ["cmpb", "jne", "cmp", "jl"], ops
    assert ops.count("add") == 2 and "jo" in ops and "jmp" not in ops, ops
    for fn, tagged in (("SUM-VECTOR", False), ("SUM-MIXED", False), ("SUM-ONCE", False), ("FETCH-VECTOR", True), ("NEGATIVE-VECTOR", False),
                       ("SUM-OTHER", False), ("SUM-REBOUND", False)):
        [vector] = installed(dump, "COMMON-LISP-USER::" + fn)
        ops = [op for _, op in decode(vector, work)]
        assert any("$0x1,%r11b" in op for op in ops) == tagged, ops
        # LENGTH also contains an unsigned layout branch. Inspect only
        # the instruction immediately before the indexed payload load.
        reads = [i for i, op in enumerate(ops) if "0x9(%" in op and ",4)" in op]
        paired = fn in ("SUM-VECTOR", "SUM-ONCE")
        assert len(reads) == (2 if paired else 1), (fn, reads)
        read = reads[0]
        if paired:
            path = hot_iteration(decode(vector, work)[read:], short_backedge=True)
            assert sum(op.startswith("jo ") for op in path) == 2, path
            assert sum("0x157(%r15)" in op for op in path) == 1, path
        if fn in ("SUM-VECTOR", "SUM-ONCE", "SUM-MIXED"):
            guards = [i for i, op in enumerate(ops) if "$0x3,-0x7(%rax)" in op]
            assert guards and guards[0] < next(i for i, op in enumerate(ops) if "0x157(%r15)" in op)
            assert not ops[read - 1].startswith(("jae ", "jne ")), ops
            base = ops[read].split("0x9(")[1].split(",")[0]
            assert not (ops[read - 1].startswith("mov ") and
                        ops[read - 1].endswith("," + base)), (fn, ops)
            overflow = next(i for i in range(read, len(ops)) if ops[i].startswith("jo "))
            arithmetic = ops[read:overflow]
            assert sum("test" in op and "$0x1," in op for op in arithmetic) == (
                2 if fn == "SUM-MIXED" else 1), (fn, arithmetic)
        else:
            assert ops[read - 1].startswith("jae "), (fn, ops)
    [near] = installed(dump, "COMMON-LISP-USER::NEAR-LIMIT")
    near_ops = [op for _, op in decode(near, work)]
    assert any(op.startswith("jo ") for op in near_ops), near_ops
    assert any("incq" in op and "0x68(%r15)" in op for op in near_ops), near_ops
    [seq] = installed(dump, "COMMON-LISP-USER::COUNT-SEQUENCE")
    rows = decode(seq, work)
    [walk, count] = [i for i, (_, op) in enumerate(rows) if op.startswith("cmpb") and "0x157(%r15)" in op]
    assert any(op.startswith("jo ") for _, op in rows[walk:count])
    assert [op.split()[0] for _, op in rows[count:count+4]] == ["cmpb", "jne", "cmp", "jl"]
    [checked] = installed(dump, "COMMON-LISP-USER::CHECKED-SUM")
    checked_rows = decode(checked, work)
    # The loop tests the full tagged word against zero. A tag-bit
    # test or the 32-bit safepoint poll cannot substitute for this.
    assert any(re.fullmatch(r"test\s+(%r(?:[abcd]x|[sd]i|[sb]p|[89]|1[0-5])),\1", op) for _, op in checked_rows), checked_rows
    checked_ops = [op.split()[0] for _, op in checked_rows]
    assert "add" in checked_ops and "jo" not in checked_ops, checked_ops
    # Bounds failures transfer out of line. Success must no longer
    # jump over the error call after each unsigned comparison.
    # The entry checks the upper bound of 100 (tagged as 200).
    # The decreasing index needs no second check on the backedge.
    assert sum("$0xc8," in op for _, op in checked_rows) == 1, checked_rows
    bounds = [i for i, op in enumerate(checked_ops) if op == "ja"]
    assert len(bounds) >= 2 and all(checked_ops[i + 1] != "jmp" for i in bounds), checked_ops
    [local] = installed(dump, "COMMON-LISP-USER::LOCAL-SUM")
    hot = hot_iteration(decode(local, work))
    # A full-width FIXNUM test branches on its tag. A materialized
    # predicate would compare against the NIL slot in the execution.
    assert not any("0x20(%r15)" in op for op in hot), hot
    assert any(op.startswith("sub ") for op in hot), hot
    assert any(op.startswith("add ") for op in hot), hot
    check_leaf(leaf, work)
    check_loop(body, work)


def check_order(call):
    call("(defun order-greater (x) (> x 1))")
    call("(defun order-tests (x y) (list (< x y) (<= x y) (> x y) (>= x y) "
         "(if (< x y) 1 0) (if (<= x y) 1 0) (if (> x y) 1 0) (if (>= x y) 1 0)))")
    for args, expected in [
            ("-4611686018427387904 4611686018427387903", "(T T NIL NIL 1 1 0 0)"),
            ("4611686018427387904 1", "(NIL NIL T T 0 0 1 1)"),
            ("1.5d0 3/2", "(NIL T NIL T 0 1 0 1)")]:
        assert call(f"(order-tests {args})") == expected
    assert call("(let ((x 4)) (list (> x (setq x (1- x))) x))") == "(T 3)"
    # A local function named > violates the COMMON-LISP package lock.
    assert call("(handler-case (flet ((> (x y) (list x y))) (> 1 2)) "
                "(package-error () :locked))") == ":LOCKED"
    assert call("(list (< 1 2 3) (> 3 2 2) (>= 1))") == "(T NIL T)"
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'order-greater)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 5000) (order-greater i))") == "NIL"
        time.sleep(.02)
    for arg, expected in [("1", "NIL"), ("2", "T"), ("0.5d0", "NIL"), ("3/2", "T"),
                          ("4611686018427387904", "T")]:
        assert call(f"(multiple-value-list (order-greater {arg}))") == f"({expected})"
    assert call("(handler-case (order-greater :bad) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"


def check_designators(call):
    # Change the target after training. Function objects retain identity,
    # whereas a symbol must see the replacement and builtins need lookup.
    call("(defun many-results (x) (values (+ x 1) :saved))")
    call("(defparameter *old-results* #'many-results)")
    call("(defparameter *adder* (let ((n 5)) (lambda (x) (+ n x))))")
    modes = {"indirect": "(funcall fn x)", "spread": "(apply fn (list x))",
             "through-values": "(multiple-value-call fn (values x))"}
    for name, body in modes.items():
        call(f"(defun {name} (fn x) {body})")
        assert call(f"(multiple-value-list ({name} *old-results* 4))") == "(5 :SAVED)"
        deadline = time.monotonic() + 20
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 5000) ({name} *old-results* i))") == "NIL"
            time.sleep(.02)
    call("(defun many-results (x) (values (+ x 2) :new))")
    for name in modes:
        for target, expected in [("*old-results*", "(5 :SAVED)"), ("'many-results", "(6 :NEW)"),
                                 ("'1+", "(5)"), ("*adder*", "(9)")]:
            assert call(f"(multiple-value-list ({name} {target} 4))") == expected, (name, target)

    # A missing helper leaves the symbol late-bound. Override the same
    # name after a warm miss, then replace and remove that override.
    call("(defparameter *helpers* (egcl.xc::session-helpers (egcl.xc::resident-session)))")
    call("(defpackage :other-designators (:use :cl))")
    call("(defun other-designators::many-results (x) (+ x 20))")
    # Each site resolves its own designator at the point of the call.
    call("(defun paired-lookup (left right x) (funcall right (funcall left x)))")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'paired-lookup)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 5000) (paired-lookup *adder* *old-results* i))") == "NIL"
        time.sleep(.02)
    pair = "(multiple-value-list (paired-lookup 'other-designators::many-results 'many-results 4))"
    assert call(pair) == "(26 :NEW)"
    call("(setf (gethash 'many-results *helpers*) (lambda (x) (values x :override)))")
    assert call(pair) == "(24 :OVERRIDE)"
    assert call("(remhash 'many-results *helpers*)") == "T"
    assert call(pair) == "(26 :NEW)"
    assert call("(multiple-value-list (paired-lookup 'many-results *old-results* 4))") == "(7 :SAVED)"
    # Keep allocating between probes. The closure and its ticket are
    # traced Lisp objects and no raw cache address can survive a poll.
    call("(defparameter *designator-sink* nil)")
    call("(defun probe-many (fn) (let ((total 0)) (dotimes (i 1000000 total) "
         "(setq *designator-sink* (cons i nil)) (setq total (indirect fn total)))))")
    assert call("(probe-many 'many-results)") == "2000000"
    assert call("(multiple-value-list (indirect 'many-results 3))") == "(5 :NEW)"
    for name in modes:
        assert call(f"(dotimes (i 10000) ({name} 'many-results i))") == "NIL"
        # Inserting an override must also invalidate older cached misses.
        assert call(f"({name} 'other-designators::many-results 4)") == "24"
        assert call(f"(multiple-value-list ({name} 'many-results 4))") == "(6 :NEW)"
        call("(setf (gethash 'many-results *helpers*) (lambda (x) (values x :override)))")
        assert call(f"(multiple-value-list ({name} 'many-results 4))") == "(4 :OVERRIDE)"
        assert call(f"({name} 'other-designators::many-results 4)") == "24"
        call("(setf (gethash 'many-results *helpers*) #'1-)")
        assert call(f"({name} 'many-results 4)") == "3"
        assert call("(remhash 'many-results *helpers*)") == "T"
        assert call(f"(multiple-value-list ({name} 'many-results 4))") == "(6 :NEW)"
    # Fill every slot and wrap the cursor. Each key has a distinct
    # helper, so a bad jump or stale payload selects the wrong result.
    for i in range(14):
        call(f"(setf (gethash 'callback-{i} *helpers*) (lambda (x) (+ x {i})))")
    for i in [*range(12), *range(12), 12, 13, 0, 1, 12, 13]:
        assert call(f"(indirect 'callback-{i} 10)") == str(10 + i)
    for i in range(14):
        assert call(f"(remhash 'callback-{i} *helpers*)") == "T"
    # Clear a private table without disturbing the live session.
    call("(defparameter *private-helpers* (make-hash-table :test 'equal))")
    call("(defparameter *private-session* (egcl.xc::copy-session (egcl.xc::resident-session)))")
    call("(setf (egcl.xc::session-helpers *private-session*) *private-helpers*)")
    call("(defparameter *resolve* (egcl.xc::fasl-link *private-session* :resolve nil))")
    call("(setf (gethash 'many-results *private-helpers*) #'1-)")
    assert call("(funcall (funcall *resolve* 'many-results) 10)") == "9"
    call("(clrhash *private-helpers*)")
    assert call("(multiple-value-list (funcall (funcall *resolve* 'many-results) 10))") == "(12 :NEW)"
    assert call("(fmakunbound 'many-results)") == "MANY-RESULTS"
    assert call("(fboundp 'many-results)") == "NIL"
    for name in modes:
        for symbol in ("many-results", "never-defined-here"):
            assert call(f"(handler-case ({name} '{symbol} 4) "
                        "(undefined-function (e) (cell-error-name e)))") == symbol.upper()
    # Evaluate arguments exactly once before reporting a missing function.
    call("(defparameter *effects* 0)")
    call("(defun test-missing (fn) (funcall fn (incf *effects*)))")
    for count, symbol in enumerate(("NIL", ":ABSENT"), 1):
        assert call(f"(handler-case (test-missing {symbol}) "
                    "(undefined-function (e) (list (cell-error-name e) *effects*)))") == (
                        f"({symbol} {count})")
    call("(defun missing-apply (fn) (apply fn (list (incf *effects*))))")
    call("(defun missing-values (fn) (multiple-value-call fn (values (incf *effects*)) "
         "(values (incf *effects*))))")
    for name, count in (("missing-apply", 3), ("missing-values", 5)):
        assert call(f"(handler-case ({name} 'many-results) "
                    "(undefined-function (e) (list (cell-error-name e) *effects*)))") == (
                        f"(MANY-RESULTS {count})")
    assert call("(missing-values 'list)") == "(6 7)"
    call("(defun many-results (x) (values x :back))")
    for name in modes:
        assert call(f"(multiple-value-list ({name} 'many-results 4))") == "(4 :BACK)"
        assert call(f"(multiple-value-list ({name} *old-results* 4))") == "(5 :SAVED)"


def check_repeated_reads(call):
    call("(defun list-sum (xs) (let ((total 0)) (tagbody next "
         "(unless xs (return-from list-sum total)) (incf total (car xs)) "
         "(setq xs (cdr xs)) (go next))))")
    call("(defun typed-list-sum (xs) (declare (type list xs)) "
         "(let ((total 0)) (declare (fixnum total)) (tagbody next "
         "(unless xs (return-from typed-list-sum total)) "
         "(incf total (the fixnum (car xs))) (setq xs (cdr xs)) (go next))))")
    call("(defun typed-vector-sum (a) (declare (type simple-vector a)) "
         "(let ((s 0)) (declare (fixnum s)) "
         "(dotimes (i (length a) s) (incf s (the fixnum (svref a i))))))")
    call("(defun checked-difference (a b) (the fixnum (- (the fixnum a) (the fixnum b))))")
    call("(defun small-sum (a b) (the (signed-byte 8) (+ (the fixnum a) (the fixnum b))))")
    call("(defun generic-sum (a b) (the fixnum (+ a b)))")
    call("(defun list-pair (x) (let ((y x)) (values (car x) (cdr y))))")
    call("(defun list-replaced (x y) (let ((a (car x))) (setq x y) (values a (cdr x))))")
    call("(defun list-join (x flag) (values (if flag (car x) 0) (cdr x)))")
    call("(defun list-update (x v) (let ((a (car x))) (rplaca x v) (values a (car x))))")
    call("(defun read-again (v i) (values (svref v 2) (svref v 0) (svref v 3) (svref v i)))")
    call("(defun read-choice (v flag) (if flag (svref v 3) (svref v 1)))")
    call("(defun read-join (v flag) (values (if flag (svref v 3) 0) (svref v 1)))")
    call("(defun read-edges (v) (values (svref v 15) (svref v 14) (svref v 15)))")
    call("(defun read-update (v x) (let ((old (svref v 1))) "
         "(setf (svref v 1) x) (values old (svref v 1))))")
    call("(defun bump-slot (v) (incf (svref v 0)))")
    call("(defun write-choice (v w x) (let ((old (svref v 1))) "
         "(values old (setf (svref w 1) x) x)))")
    call("(defun read-new (v b) (let ((a (svref v 2))) (setq v b) (values a (svref v 1))))")
    for name, args in (("list-sum", "'(1 2 3)"),
                       ("typed-list-sum", "'(1 2 3)"),
                       ("typed-vector-sum", "#(1 2 3)"),
                       ("checked-difference", "41 1"), ("small-sum", "41 1"),
                       ("generic-sum", "41 1"),
                       ("list-pair", "'(1 . 2)"), ("list-replaced", "'(1) '(2 . 3)"),
                       ("list-join", "'(1 . 2) t"), ("list-update", "(cons 3 4) i"),
                       ("read-again", "#(2 4 6 8) 1"), ("read-choice", "#(2 4 6 8) t"),
                       ("read-join", "#(2 4 6 8) t"), ("read-update", "(vector 1 2) i"),
                       ("bump-slot", "(vector i)"),
                       ("write-choice", "#(1 2) (vector 3 4) i"),
                       ("read-edges", "#(0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15)"),
                       ("read-new", "#(2 4 6 8) #(0 1)")):
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 5000) ({name} {args}))") == "NIL"
            time.sleep(.01)
    assert call("(multiple-value-list (list-pair nil))") == "(NIL NIL)"
    assert call("(multiple-value-list (list-pair '(1 . 2)))") == "(1 2)"
    assert call("(multiple-value-list (list-update (cons 1 2) 9))") == "(1 9)"
    assert call("(list (list-sum nil) (list-sum '(42)) (list-sum '(2 -5 4)))") == "(0 42 1)"
    assert call("(list (typed-vector-sum #()) (typed-vector-sum #(3)) "
                "(typed-vector-sum #(1 -3 5 7 9)))") == "(0 3 19)"
    assert call("(let* ((a (vector 1 2 3 4)) (old (typed-vector-sum a))) "
                "(egcl-ext:gc) (setf (svref a 2) -3) (list old (typed-vector-sum a)))") == "(10 4)"
    for form, bad in (("(typed-list-sum '(1 :bad))", ":BAD"),
                      ("(typed-vector-sum #(4611686018427387903 1))", "4611686018427387904"),
                      ("(typed-vector-sum #(1 :bad))", ":BAD"),
                      ("(typed-vector-sum #(:first :second))", ":FIRST"),
                      ("(typed-vector-sum #(1 2 :last))", ":LAST"),
                      ("(typed-vector-sum #(4611686018427387903 0 1 :later))", "4611686018427387904"),
                      ("(typed-vector-sum #(-4611686018427387904 -1 :later))", "-4611686018427387905"),
                      ("(typed-list-sum '(4611686018427387903 1))", "4611686018427387904"),
                      ("(typed-list-sum '(-4611686018427387904 -1))", "-4611686018427387905"),
                      ("(checked-difference -4611686018427387904 1)", "-4611686018427387905"),
                      ("(small-sum 127 1)", "128")):
        assert call(f"(handler-case {form} (type-error (c) (type-error-datum c)))") == bad, form
    # An unproved operand can miss the fixnum path and still return a fixnum.
    assert call("(generic-sum 4611686018427387904 -1)") == "4611686018427387903"
    assert call("(checked-difference 9 12)") == "-3"
    assert call("(typed-list-sum '(3 -2 4))") == "5"
    for form in ("(list-sum '(1 . :bad))", "(list-pair :bad)", "(list-replaced '(1) :bad)", "(list-join :bad nil)"):
        assert call(f"(handler-case {form} (type-error (c) (type-error-datum c)))") == ":BAD", form
    assert call("(multiple-value-list (read-again #(2 4 6 8) 1))") == "(6 2 8 4)"
    assert call("(read-choice #(2 4) nil)") == "4"
    assert call("(multiple-value-list (read-join #(2 4) nil))") == "(0 4)"
    assert call("(multiple-value-list (read-update (vector 1 2) (list 9)))") == "(2 (9))"
    assert call("(multiple-value-list (read-edges #(0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15)))") == "(15 14 15)"
    # A promoted counter can overflow. The arithmetic helper returns a
    # heap object which must be stored and returned exactly once.
    limit = 1 << 62
    assert call(f"(let ((v (vector {limit - 1}))) "
                "(list (bump-slot v) (svref v 0)))") == f"({limit} {limit})"
    assert call("(multiple-value-list (write-choice #(1 2) (vector 3 4) 9))") == "(2 9 9)"
    for form, datum in (("(write-choice #(1 2) #() 9)", "1"),
                        ("(read-again :bad 0)", ":BAD"), ("(read-again #(1 2) 0)", "2"),
                        ("(read-again #(1 2 3) 0)", "3"), ("(read-again #(1 2 3 4) -1)", "-1"),
                        ("(read-again #(1 2 3 4) :bad)", ":BAD"), ("(read-choice #() nil)", "1"),
                        ("(read-join :wrong nil)", ":WRONG"), ("(read-join #(1) nil)", "1"),
                        ("(read-new #(1 2 3) :other)", ":OTHER"), ("(read-new #(1 2 3) #())", "1")):
        assert call(f"(handler-case {form} (type-error (c) (type-error-datum c)))") == datum, form


def check_inline_globals(call, work):
    for source in ("repl", "file", "opaque"):
        step, walk = source + "-step-global", source + "-walk-global"
        decl = f"(declare (notinline {step}))" if source == "opaque" else ""
        forms = [f"(defun {step} (x) (if (eq x 3) (- x 1) (+ x 3)))",
                 f"(defun {walk} (n x) {decl} (dotimes (i n x) (setf x ({step} x))))"]
        if source == "file":
            (work / "global.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "global.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{walk})") != "2":
            assert time.monotonic() < deadline, walk
            assert call(f"({walk} 20000 0)") == "59996"
            time.sleep(.02)
        # A promoted callee can stop updating its entry counter. Check the
        # installed caller itself for a binding guard and nested T1 exits.
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + walk.upper()))[-1]
        direct = bytes.fromhex("ff5005") in code
        nested = bytes.fromhex("4d899f18010000") in code
        assert direct == (source == "opaque"), walk
        assert nested == (source != "opaque"), walk
        assert call(f"({walk} 4 0)") == "8"
        call("(egcl-ext:gc :full t)")
        assert call(f"({walk} 4 0.5d0)") == "12.5d0"
        # Overflow after two successful iterations resumes inside the
        # selected child and returns to the original mapped parent call.
        assert call(f"({walk} 5 (- most-positive-fixnum 6))") == str(2**62 + 8)
        call("(defparameter *global-effects* 0)")
        call(f"(defun {step} (x) (incf *global-effects*) (values (+ x 4) :second))")
        assert call(f"(list ({walk} 7 1) *global-effects*)") == "(29 7)"
        if source != "opaque":
            assert call(f"(dotimes (i 8) ({walk} 1 0))") == "NIL"
            assert call(f"(egcl-ext:function-tier '{walk})") == "1"
            assert call("*global-effects*") == "15"
        call(f"(fmakunbound '{step})")
        assert call(f"(handler-case ({walk} 1 10) (undefined-function () :gone))") == ":GONE"


def check_inline_values(call, work):
    for source in ("live", "file"):
        step, walk = source + "-values-step", source + "-values-walk"
        forms = [f"(defun {step} (x i) (values (+ i 1) (+ x i)))",
                 f"(defun {walk} (n x) (dotimes (i n x) "
                 f"(multiple-value-bind (a b) ({step} x i) (setf x (+ a b)))))"]
        if source == "file":
            (work / "results.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "results.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{walk})") != "2":
            assert time.monotonic() < deadline, walk
            assert call(f"({walk} 20000 0)") == "400000000"
            time.sleep(.02)
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + walk.upper()))[-1]
        assert bytes.fromhex("4d899f18010000") in code, walk
        assert bytes.fromhex("ff5005") not in code, walk
        # A known result list needs no packet reservation, push or pop.
        for offset in (128, 136, 144):
            assert b"\x41\xff\x97" + struct.pack("<I", offset) not in code, walk
        call("(egcl-ext:gc :full t)")
        assert call(f"({walk} 4 0.5d0)") == "16.5d0"
        # The first result is ready when the second operation overflows.
        assert call(f"({walk} 4 (- most-positive-fixnum 1))") == str(2**62 + 14)
        call("(defparameter *result-effects* 0)")
        call(f"(defun {step} (x i) (incf *result-effects*) (values 1 (+ x i) 99))")
        assert call(f"(list ({walk} 4 0) *result-effects*)") == "(10 4)"

    # Different return paths bind different numbers of results. The
    # fourth iteration must clear B, and other iterations discard I.
    call("(defun choose-pair (x i) (if (eq i 3) (values 5) (values i (+ x i) i)))")
    call("(defun fold-pair (n x) (dotimes (i n x) (multiple-value-bind (a b) "
         "(choose-pair x i) (setf x (if b (+ a b) a)))))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'fold-pair)") != "2":
        assert time.monotonic() < deadline
        assert call("(fold-pair 20000 0)") == str(20000 * 19999 - 7)
        time.sleep(.02)
    code = list(installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::FOLD-PAIR"))[-1]
    assert bytes.fromhex("4d899f18010000") in code and bytes.fromhex("ff5005") not in code
    assert call("(list (fold-pair 3 0) (fold-pair 4 0) (fold-pair 5 0))") == "(6 5 13)"


def check_packet_type_assertion(call, work):
    # A dynamic result count forces THE to inspect the saved packet.
    # Keep both the register prefix and the overflow tail intact.
    call("(defun packet-source (x) (values x :b x :d x))")
    call("(defun checked-packet (x) (declare (notinline packet-source)) "
         "(the fixnum (packet-source x)))")
    measure = ("(let ((n (egcl-prim:clock 5))) (dotimes (i 1024) (checked-packet i)) "
               "(- (egcl-prim:clock 5) n))")
    assert call(measure) == "0"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'checked-packet)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 20000) (checked-packet i))") == "NIL"
        time.sleep(.02)
    assert call(measure) == "0"
    assert call("(multiple-value-list (checked-packet 7))") == "(7 :B 7 :D 7)"
    assert call("(handler-case (checked-packet :bad) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    code = list(installed((work / "profile.dump").read_bytes(),
                          "COMMON-LISP-USER::CHECKED-PACKET"))[-1]
    calls = [op for _, op in decode(code, work) if op.startswith("call")]
    assert any("0x1b8(%r15)" in op for op in calls), calls  # PEEK-PRIMARY
    assert not any("0xe0(%r15)" in op for op in calls), calls  # POP-VALUE


def check_forward_values(call, work):
    for source, spec in (("live", None), ("file", None), ("opaque", None),
                         ("typed", "fixnum"), ("typed-file", "(integer 0 100000)")):
        leaf, wrap, walk = (source + "-forward-" + name for name in ("leaf", "wrap", "walk"))
        decl = f"(declare (notinline {leaf}))" if source == "opaque" else ""
        bound = f"(declare (type {spec} n))" if spec else ""
        forms = [f"(defun {leaf} (x i) (values (+ i 1) (+ x i)))",
                 f"(defun {wrap} (x i) {decl} ({leaf} x i))",
                 f"(defun {walk} (n x) {bound} (dotimes (i n x) "
                 f"(multiple-value-bind (a b) ({wrap} x i) (setf x (+ a b)))))"]
        if source in ("file", "typed-file"):
            (work / "forward.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "forward.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)

        def reject(value):
            assert call(f"(handler-case ({walk} {value} 0) (type-error (c) "
                        "(list (type-error-datum c) (type-error-expected-type c))))") == (
                            f"({value} {spec.upper()})")

        if spec:
            reject(":BAD")
        for name, warm, expected in ((wrap, f"(dotimes (i 20000) ({wrap} i i))", "NIL"),
                                     (walk, f"({walk} 20000 0)", "400000000")):
            deadline = time.monotonic() + 30
            while call(f"(egcl-ext:function-tier '{name})") != "2":
                assert time.monotonic() < deadline, name
                assert call(warm) == expected
                time.sleep(.02)
            code = list(installed((work / "profile.dump").read_bytes(),
                                  "COMMON-LISP-USER::" + name.upper()))[-1]
            # Typed callers retain exactly the type-error call.
            calls = sum(code[i:i+3] == b"\xff\x50\x05" for i, _ in decode(code, work))
            if source == "opaque":
                assert calls, name
            else:
                assert calls == int(bool(spec) and name == walk), name
                assert code.count(bytes.fromhex("4d899f18010000")) >= (2 if name == walk else 1), name
        call("(egcl-ext:gc :full t)")
        if spec:
            reject(":BAD")
            reject("4611686018427387904" if spec == "fixnum" else "100001")
            assert call(f"(egcl-ext:function-tier '{walk})") == "2"
        # Leaf overflow preserves both results through the forwarding frame.
        assert call(f"(multiple-value-list ({wrap} most-positive-fixnum 1))") == f"(2 {2**62})"
        assert call(f"({walk} 4 (- most-positive-fixnum 1))") == str(2**62 + 14)
        assert call(f"({walk} 4 0.5d0)") == "16.5d0"
        call("(defparameter *forward-effects* 0)")
        call(f"(defun {leaf} (x i) (incf *forward-effects*) (values x i :extra))")
        assert call(f"(multiple-value-list ({wrap} 7 2))") == "(7 2 :EXTRA)"
        if spec:
            reject(":BAD")
        assert call(f"(list ({walk} 4 0) *forward-effects*)") == "(6 5)"


def check_declared_leaf(call, work):
    for source, spec in (("live", "fixnum"), ("file", "(integer 0 50000)")):
        leaf, wrap, walk = (source + "-checked-" + name for name in ("leaf", "wrap", "walk"))
        forms = [f"(defun {leaf} (i) (declare (type {spec} i)) (values (+ i 1) i))",
                 f"(defun {wrap} (i) ({leaf} i))",
                 f"(defun {walk} (n start) (let ((s 0)) (dotimes (i n s) "
                 f"(multiple-value-bind (a b) ({wrap} (+ start i)) (incf s (+ a b))))))"]
        if source == "file":
            (work / "leaf.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "leaf.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        for name, warm, answer in ((wrap, f"(dotimes (i 20000) ({wrap} i))", "NIL"),
                                   (walk, f"({walk} 20000 0)", "400000000")):
            deadline = time.monotonic() + 30
            while call(f"(egcl-ext:function-tier '{name})") != "2":
                assert time.monotonic() < deadline, name
                assert call(warm) == answer
                time.sleep(.02)
            code = list(installed((work / "profile.dump").read_bytes(),
                                  "COMMON-LISP-USER::" + name.upper()))[-1]
            assert not any(code[i:i+3] == b"\xff\x50\x05" for i, _ in decode(code, work)), name
        call("(egcl-ext:gc :full t)")
        # Cross the upper bound after two iterations. Only the callee
        # owns the expected type and error handler.
        limit = 2**62 - 1 if source == "live" else 50000
        assert call(f"({walk} 2 {limit-1})") == str(4 * limit)
        for form, bad in ((f"({wrap} :BAD)", ":BAD"), (f"({walk} 3 {limit-1})", limit+1)):
            assert call(f"(handler-case {form} (type-error (c) "
                        "(list (type-error-datum c) (type-error-expected-type c))))") == (
                            f"({bad} {spec.upper()})")
        call("(defparameter *checked-effects* 0)")
        call(f"(defun {leaf} (i) (incf *checked-effects*) (values i i))")
        assert call(f"(list ({walk} 3 -1) *checked-effects*)") == "(0 3)"


def check_argument_guards(call, work):
    def has_call(name, warm, answer):
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(warm) == answer
            time.sleep(.02)
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + name.upper()))[-1]
        return any(code[i:i+3] == b"\xff\x50\x05" for i, _ in decode(code, work))

    # The two declarations have different ranges and error objects.
    # The wrapper swaps its inputs, so each guard must use its own home.
    call("(defun checked-add (x y) (declare (type fixnum x) (type (integer -5 50000) y)) "
         "(values (+ x y) x))")
    call("(defun checked-swap (a b) (checked-add b a))")
    call("(defun guarded-argument-sum (n k) (let ((s 0)) (dotimes (i n s) "
         "(multiple-value-bind (a b) (checked-swap i k) (incf s (+ a b))))))")
    assert not has_call("checked-swap", "(dotimes (i 20000) (checked-swap i 1))", "NIL")
    assert not has_call("guarded-argument-sum", "(guarded-argument-sum 20000 1)", "200030000")
    call("(egcl-ext:gc :full t)")
    assert call("(multiple-value-list (checked-swap 1 most-positive-fixnum))") == (
        f"({2**62} {2**62-1})")
    for form, error in (("(checked-swap :second :first)", "(:FIRST FIXNUM)"),
                        ("(checked-swap -6 1)", "(-6 (INTEGER -5 50000))"),
                        ("(guarded-argument-sum 50002 1)", "(50001 (INTEGER -5 50000))"),
                        ("(guarded-argument-sum 1 1/2)", "(1/2 FIXNUM)")):
        assert call(f"(handler-case {form} (type-error (c) "
                    "(list (type-error-datum c) (type-error-expected-type c))))") == error
    call("(defparameter *guard-effects* 0)")
    call("(defun checked-add (x y) (incf *guard-effects*) (values x y))")
    assert call("(list (guarded-argument-sum 4 2) *guard-effects*)") == "(14 4)"

    # All six arguments need guards, including unused parameters.
    call("(defun checked-six (a b c d e f) (declare (type fixnum a b c d e f)) (values a c f))")
    call("(defun reverse-six (a b c d e f) (checked-six f e d c b a))")
    assert not has_call("reverse-six", "(dotimes (i 20000) (reverse-six i 2 3 4 5 6))", "NIL")
    assert call("(multiple-value-list (reverse-six 1 2 3 4 5 6))") == "(6 4 1)"
    for index in range(6):
        args = list("123456")
        args[index] = f":BAD{index}"
        assert call(f"(handler-case (reverse-six {' '.join(args)}) "
                    "(type-error (c) (type-error-datum c)))") == args[index]

    # Two general intervals plus ADD and RETURN fill the 16-unit budget.
    # The enclosing loop must also charge the forwarding wrapper.
    call("(defun budget-add (x y) (declare (type (integer -5 50000) x y)) (+ x y))")
    call("(defun budget-wrap (x y) (budget-add x y))")
    call("(defun budget-loop (n) (let ((s 0)) (dotimes (i n s) (incf s (budget-wrap i 1)))))")
    assert not has_call("budget-wrap", "(dotimes (i 20000) (budget-wrap i 1))", "NIL")
    assert has_call("budget-loop", "(budget-loop 20000)", "200010000")
    assert call("(budget-loop 4)") == "10"


def check_inline_wrappers(call, work):
    for source in ("live", "file", "opaque"):
        leaf, wrap, walk = (source + "-nested-" + name for name in ("leaf", "wrap", "walk"))
        decl = f"(declare (notinline {leaf}))" if source == "opaque" else ""
        forms = [f"(defun {leaf} (x i) (+ x i))",
                 f"(defun {wrap} (x i) {decl} (+ 1 ({leaf} x i)))",
                 f"(defun {walk} (n x) (dotimes (i n x) (setf x ({wrap} x i))))"]
        if source == "file":
            (work / "nested.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "nested.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{walk})") != "2":
            assert time.monotonic() < deadline, walk
            assert call(f"({walk} 20000 0)") == "200010000"
            time.sleep(.02)
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + walk.upper()))[-1]
        if source == "opaque":
            assert bytes.fromhex("ff5005") in code
            continue
        assert code.count(bytes.fromhex("48a1")) >= 2 and bytes.fromhex("ff5005") not in code
        call("(egcl-ext:gc :full t)")
        assert call(f"({walk} 4 0.5d0)") == "10.5d0"
        # Overflow in the leaf after two full iterations. Recovery needs
        # the wrapper's pending increment and the outer induction variable.
        assert call(f"({walk} 4 (- most-positive-fixnum 3))") == str(2**62 + 6)
        call("(defparameter *nested-effects* 0)")
        call(f"(defun {leaf} (x i) (incf *nested-effects*) (- x i))")
        assert call(f"(list ({walk} 4 0) *nested-effects*)") == "(-2 4)"
        call(f"(defun {wrap} (x i) (+ 2 x))")
        assert call(f"(list ({walk} 4 0) *nested-effects*)") == "(8 4)"

    # Both suspended callers bind multiple values. Resuming a leaf must
    # not consume the other caller's packet or leave an extra one behind.
    call("(defun pair-leaf (x i) (values i (+ x i)))")
    call("(defun pair-wrap (x i) (multiple-value-bind (a b) (pair-leaf x i) (values a b)))")
    call("(defun pair-walk (n x) (dotimes (i n x) (multiple-value-bind (a b) "
         "(pair-wrap x i) (setf x (+ a b)))))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'pair-walk)") != "2":
        assert time.monotonic() < deadline
        assert call("(pair-walk 20000 0)") == "399980000"
        time.sleep(.02)
    code = list(installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::PAIR-WALK"))[-1]
    assert code.count(bytes.fromhex("48a1")) >= 2 and bytes.fromhex("ff5005") not in code
    assert call("(pair-walk 4 most-positive-fixnum)") == str(2**62 + 11)
    call("(defun pair-leaf (x i) (values 1 (- x i)))")
    assert call("(pair-walk 4 0)") == "-2"


def check_repeated_sum(call, work):
    call("(defun combine-sums (n i) (let ((a (+ n i))) (+ a (+ i n))))")
    call("(defun sum-walk (n x) (dotimes (i n x) (setf x (+ x (combine-sums n i)))))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'sum-walk)") != "2":
        assert time.monotonic() < deadline
        assert call("(sum-walk 20000 0)") == "1199980000"
        time.sleep(.02)
    code = list(installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::SUM-WALK"))[-1]
    assert bytes.fromhex("4d899f18010000") in code and bytes.fromhex("ff5005") not in code
    assert call("(sum-walk 4 0.5d0)") == "44.5d0"
    assert call("(sum-walk 4 most-positive-fixnum)") == str(2**62 + 43)
    call("(defun combine-sums (n i) (- n i))")
    assert call("(sum-walk 4 0)") == "10"


def check_repeated_vector(call, work):
    call("(defparameter *twice* (make-array 20000 :initial-element 2))")
    for name, write in (("read-twice", ""), ("maybe-write", "(when other (setf (svref other i) (+ a 1)))")):
        call(f"(defun {name} (v n other) (let ((x 0)) (dotimes (i n x) "
             f"(let ((a (svref v i))) {write} (incf x (+ a (svref v i)))))))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"({name} *twice* 20000 nil)") == "80000"
            time.sleep(.02)
        call("(egcl-ext:gc :full t)")
        assert call(f"({name} #(1 2 3 4) 4 nil)") == "20"
        assert call(f"(handler-case ({name} #(1 2) 3 nil) (type-error () :bounds))") == ":BOUNDS"
    # Both parameters can denote the same object even though warming
    # never took the write path. Each second read must see the new value.
    assert call("(let ((v (vector 1 2 3 4))) (maybe-write v 4 v))") == "24"
    assert call("(let ((v (vector 1 2 3 4))) (maybe-write v 4 (copy-seq v)))") == "20"


def check_strided_reads(call, work):
    for name, op, kind in (("stride-simple", "aref", "t"),
                           ("repeat-simple", "aref", "t"),
                           ("stride-typed", "svref", "t"),
                           ("repeat-typed", "svref", "t"),
                           ("repeat-vector", "svref", "t"),
                           ("repeat-octets", "aref", "'(unsigned-byte 8)"),
                           ("stride-vector", "svref", "t"),
                           ("stride-octets", "aref", "'(unsigned-byte 8)")):
        call(f"(defparameter *steps* (make-array 20001 :element-type {kind} :initial-element 2))")
        decl = "(declare (fixnum i))" if name.endswith("-typed") else ""
        binding, bound = ("", "(length v)") if name.startswith("repeat-") else ("(n (length v))", "n")
        call(f"(defun {name} (v) (let ({binding} (i 1) (sum 0)) {decl} "
             f"(tagbody again (if (< i {bound}) (progn (incf sum ({op} v i)) "
             "(incf i 2) (go again)) nil)) sum))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"({name} *steps*)") == "20000"
            time.sleep(.02)
        body = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + name.upper()))[-1]
        rows = decode(body, work)
        ops = [text for _, text in rows]
        read = next(i for i, text in enumerate(ops) if "0x9(%" in text and ",%" in text
                    and (",4)" in text if kind == "t" else "movzbl" in text))
        poll = next(i for i in range(read, len(ops)) if "0x157(%r15)" in ops[i])
        back = poll + 3
        assert ops[poll + 1].startswith("jne ") and ops[poll + 2].startswith("cmp "), ops[poll:back]
        assert ops[back].startswith("jl ") and body[rows[back][0]] == 0x7c, ops[back]
        start = next(i for i, (pc, _) in enumerate(rows) if pc == int(ops[back].split()[1], 16))
        assert start <= read and ops[start-1].startswith("jmp "), ops[start-1:read+1]
        assert int(ops[start-1].split()[1], 16) == rows[poll][0]
        loop = ops[start:back]
        assert not any(text.startswith("jmp") for text in loop), loop
        assert not any(text.startswith("call") or "(%rbp)" in text for text in loop), loop
        assert sum(text.startswith("jo ") for text in loop) == 1, loop
        step = next(i for i, text in enumerate(loop) if text.startswith("add") and "$0x4," in text)
        assert not any("test" in text for text in loop[step + 1:]), loop
        for n, result in ((0, 0), (1, 0), (2, 2), (7, 6), (8, 8)):
            assert call(f"({name} (make-array {n} :element-type {kind} :initial-element 2))") == str(result)
        assert call(f"(progn (setf (aref *steps* 3) 7) (egcl-ext:gc :full t) ({name} *steps*))") == "20005"
        # An entry miss must preserve zero trips and the original access semantics.
        assert call(f"({name} nil)") == "0"
        if op == "aref":
            assert call(f"({name} #*0101)") == "2"
            assert call(f"({name} #(0 10 0 20))") == "30"
            assert call(f"({name} (make-array 8 :element-type '(unsigned-byte 8) "
                        ":initial-element 2 :adjustable t :fill-pointer 3))") == "2"
        if kind == "t":
            assert call(f"({name} #(0 4611686018427387903 0 1))") == "4611686018427387904"

    # A reloaded DOTIMES must use the same proof and resume a mixed
    # addition after the prefix without replaying its side effect.
    (work / "sum-simple.lisp").write_text(
        "(defvar *sum-calls* 0)\n"
        "(defun sum-simple (v) (incf *sum-calls*) "
        "(let ((s 0)) (dotimes (i (length v) s) (incf s (aref v i)))))")
    assert call('(load (compile-file "sum-simple.lisp" :verbose nil))') == "T"
    call("(defparameter *steps* (make-array 20001 :initial-element 2))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'sum-simple)") != "2":
        assert time.monotonic() < deadline
        assert call("(sum-simple *steps*)") == "40002"
        time.sleep(.02)
    body = list(installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::SUM-SIMPLE"))[-1]
    assert any("0x9(%" in op and ",4)" in op for _, op in decode(body, work))
    assert call("(let ((*sum-calls* 0)) (list (sum-simple #(2 3 0.5 4)) *sum-calls*))") == "(9.5 1)"

    # An adjustable vector must miss at entry before the first effect.
    # The new fill pointer stops the loop immediately after that trip.
    call("(defparameter *shrink-input* (make-array 20001 :element-type '(unsigned-byte 8) "
         ":initial-element 2))")
    call("(defun repeat-shrink (v shrink) (let ((i 1) (sum 0)) "
         "(tagbody again (if (< i (length v)) "
         "(progn (incf sum (aref v i)) (when shrink (setf (fill-pointer v) 2)) "
         "(incf i 2) (go again)) nil)) sum))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'repeat-shrink)") != "2":
        assert time.monotonic() < deadline
        assert call("(repeat-shrink *shrink-input* nil)") == "20000"
        time.sleep(.02)
    body = list(installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::REPEAT-SHRINK"))[-1]
    assert any("movzbl" in op and "0x9(%" in op for _, op in decode(body, work))
    assert call("(let ((v (make-array 8 :element-type '(unsigned-byte 8) :initial-element 2 "
                ":adjustable t :fill-pointer 8))) (list (repeat-shrink v t) (length v)))") == "(2 2)"


def check_discarded_results(call, work):
    for kind, form, good, bad in (("car", "(car v)", "'(1)", "42"),
                                  ("cdr", "(cdr v)", "'(1)", "42"),
                                  ("svref", "(svref v 1)", "#(5 6)", "#(5)"),
                                  ("add", "(+ v i)", "11", ":bad")):
        name = "discard-" + kind
        call(f"(defun {name} (n v) (dotimes (i n 37) {form}))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"({name} 20000 {good})") == "37"
            time.sleep(.02)
        assert call(f"({name} 0 {bad})") == "37"
        assert call(f"({name} 4 {good})") == "37"
        assert call(f"(handler-case ({name} 1 {bad}) (type-error () :caught))") == ":CAUGHT"


def check_store_results(call):
    call("(defparameter *store-out* (make-array 20000))")
    call("(defun store-walk (v n value) (dotimes (i n v) (setf (svref v i) value)))")
    call("(defun store-sum (v n) (let ((x 0)) (dotimes (i n x) (incf x (setf (svref v i) i)))))")
    for name, probe, expected in (("store-walk", "(svref (store-walk *store-out* 20000 42) 19999)", "42"),
                                  ("store-sum", "(store-sum *store-out* 20000)", "199990000")):
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(probe) == expected
            time.sleep(.02)
        assert call(probe) == expected
    # The result home is dead, but the old vector must still retain its
    # new contents. The following collection must trace the young list.
    call("(egcl-ext:gc :full t)")
    assert call("(eq *store-out* (store-walk *store-out* 3 (list 8 9)))") == "T"
    call("(egcl-ext:gc)")
    assert call("(list (svref *store-out* 0) (svref *store-out* 2) (svref *store-out* 3))") == "((8 9) (8 9) 3)"
    assert call("(handler-case (store-walk (vector 1 2) 3 9) (type-error () :bounds))") == ":BOUNDS"
    # Both checks must deliver the original operands even after the
    # store has loaded the owner and subscript into scratch registers.
    assert call("(handler-case (store-walk :bad 1 9) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    assert call("(handler-case (store-walk (vector 1 2) 3 9) "
                "(type-error (c) (type-error-datum c)))") == "2"
    # A nonlocal exit must leave the successful prefix visible to cleanup.
    assert call("(let ((v (vector 1 2)) (seen nil)) "
                "(handler-case (unwind-protect (store-walk v 3 9) "
                "(setf seen (list (svref v 0) (svref v 1)))) (type-error () seen)))") == "(9 9)"


def check_inline_closures(call, work):
    for source in ("repl", "file"):
        factory = source + "-make-offset"
        walk = source + "-apply-offset"
        forms = [f"(defun {factory} (x) (lambda (i) (+ i x)))",
                 f"(defun {walk} (fn n) (let ((s 0)) (dotimes (i n s) (incf s (funcall fn i)))))"]
        if source == "file":
            (work / "offset.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "offset.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        call(f"(defparameter *offset* ({factory} 7))")
        call(f"(defparameter *float-offset* ({factory} 0.5))")
        call(f"(defparameter *overflow-offset* ({factory} most-positive-fixnum))")
        assert call(f"({walk} *offset* 20000)") == "200130000"
        deadline = time.monotonic() + 20
        while call(f"(egcl-ext:function-tier '{walk})") != "2":
            assert time.monotonic() < deadline, walk
            assert call(f"({walk} *offset* 20000)") == "200130000"
            time.sleep(.02)
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + walk.upper()))[-1]
        assert bytes.fromhex("83780105") in code and bytes.fromhex("817819") in code, walk
        assert call(f"({walk} ({factory} 10) 3)") == "33"
        call("(egcl-ext:gc :full t)")
        assert call(f"({walk} *offset* 3)") == "24"
        call(f"(defun {factory} (x) (lambda (i) (- x i)))")
        assert call(f"({walk} ({factory} 10) 3)") == "27"
        assert call(f"({walk} *offset* 3)") == "24"
        assert call(f"({walk} '1+ 3)") == "6"
        assert call(f"(let ((k 0)) (list ({walk} (lambda (i) (incf k) (values i 99)) 5) k))") == "(10 5)"
        assert call(f"({walk} *overflow-offset* 2)") == str(2**63 - 1)
        assert call(f"({walk} *float-offset* 3)") == "4.5"

    call("(defun getter-pair (x) (values (lambda () x) (lambda (y) (setf x y))))")
    call("(defparameter *getters* (multiple-value-list (getter-pair 7)))")
    call("(defparameter *getter* (first *getters*))")
    call("(defparameter *another* (getter-pair 13))")
    for name, decl in (("get-sum", ""), ("get-opaque", "(declare (notinline funcall))")):
        call(f"(defun {name} (fn n) {decl} (let ((s 0)) (dotimes (i n s) (incf s (funcall fn)))))")
        deadline = time.monotonic() + 20
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"({name} *getter* 20000)") == "140000"
            time.sleep(.02)
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + name.upper()))[-1]
        assert (bytes.fromhex("817819") in code) == (not decl), name
        assert call(f"({name} *another* 10)") == "130"
    assert call("(funcall (second *getters*) 42)") == "42"
    assert call("(get-sum *getter* 10)") == "420"


def check_closure_code(call, work):
    for source in ("repl", "file"):
        factory = source + "-factory"
        form = f"(defun {factory} (a) (lambda (b) (+ a b)))"
        if source == "file":
            (work / "nested.lisp").write_text(form)
            assert call('(load (compile-file "nested.lisp" :verbose nil))') == "T"
        else:
            call(form)
        call(f"(defparameter *left* ({factory} 10))")
        call(f"(defparameter *right* ({factory} 20))")
        values = "(list (funcall *left* 2) (funcall *right* 3))"
        assert call(values) == "(12 23)"
        assert call("(egcl-ext:function-invoke-count *left*)") == "2"
        call(f"(defun {factory} (a) (lambda (b) (- a b)))")
        call(f"(defparameter *replacement* ({factory} 30))")
        assert call("(egcl-ext:function-invoke-count *replacement*)") == "0"
        deadline = time.monotonic() + 20
        while call("(egcl-ext:function-tier *left*)") != "2":
            assert time.monotonic() < deadline, factory
            assert call("(dotimes (i 10000) (funcall *left* i))") == "NIL"
            time.sleep(.02)
        assert call("(egcl-ext:function-tier *right*)") == "2"
        assert call("(egcl-ext:function-tier *replacement*)") == "1"
        assert call(values) == "(12 23)"
        assert call("(funcall *replacement* 4)") == "26"


def check_rest_forwarding(call):
    call("(defun forward-all (fn &rest xs) (apply fn xs))")
    call("(defun forward-first (fn &rest xs) (list (apply fn xs) (apply fn xs)))")
    call("(defun many (x) (values x (+ x 1) 3 4 5 6))")
    call("(defun leave-now (x) (throw 'done (values x :left)))")
    for tier in ("1", "2"):
        for name in ("forward-all", "forward-first"):
            deadline = time.monotonic() + 20
            while call(f"(egcl-ext:function-tier '{name})") != tier:
                assert time.monotonic() < deadline, name
                assert call(f"(dotimes (i 5000) ({name} #'1+ i))") == "NIL"
                time.sleep(.02)
        for fn in ("#'many", "'many"):
            assert call(f"(multiple-value-list (forward-all {fn} 7))") == "(7 8 3 4 5 6)"
            assert call(f"(forward-first {fn} 7)") == "(7 7)"
        assert call("(multiple-value-list (forward-all (lambda (x) (values)) 7))") == "NIL"
        assert call("(multiple-value-list (catch 'done (forward-all #'leave-now 5)))") == "(5 :LEFT)"
        assert call("(forward-first #'list nil)") == "((NIL) (NIL))"
        assert call("(forward-first #'list 1 2)") == "((1 2) (1 2))"
        assert call("(forward-first (lambda (x) (forward-all #'list x)) '(a b))") == (
            "(((A B)) ((A B)))")
        assert call("(multiple-value-list (forward-all #'values))") == "NIL"
        assert call("(multiple-value-list (forward-all #'values nil))") == "(NIL)"
        assert call("(forward-first #'values)") == "(NIL NIL)"
        assert call("(forward-all #'list 1 2 3 4 5 6 7 8)") == "(1 2 3 4 5 6 7 8)"
        assert call("(multiple-value-list (catch 'done (forward-first #'leave-now 5)))") == "(5 :LEFT)"
        assert call("(multiple-value-list (multiple-value-prog1 (values 1 2 3 4 5) "
                    "(forward-all #'many 9)))") == "(1 2 3 4 5)"
        assert call("(handler-case (forward-all 'missing-rest-target 3) "
                    "(undefined-function (e) (cell-error-name e)))") == "MISSING-REST-TARGET"
    # An ordinary recursive CALL would overflow the native stack.
    call("(defun bounce (fn n) (if (> n 0) (funcall fn fn (- n 1)) (values 7 8 9 10 11)))")
    call("(defun send-one (fn x &rest xs) (funcall fn x))")
    for name, form in (("bounce", "(bounce #'bounce 30)"), ("send-one", "(send-one #'1+ i)")):
        deadline = time.monotonic() + 20
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 2000) {form})") == "NIL"
            time.sleep(.02)
    assert call("(multiple-value-list (bounce #'bounce 250000))") == "(7 8 9 10 11)"
    # Stack arguments require a mapped fallback even with just one outgoing value.
    assert call("(multiple-value-list (send-one 'many 7 1 2 3 4 5 6))") == "(7 8 3 4 5 6)"
    assert call("(multiple-value-list (catch 'done (send-one #'leave-now 5 1 2 3 4 5)))") == "(5 :LEFT)"
    # A pending cleanup must still run before the caller receives results.
    call("(defparameter *cleaned* nil)")
    call("(defun protected-relay (fn &rest xs) "
         "(unwind-protect (apply fn xs) (setq *cleaned* t)))")
    assert call("(multiple-value-list (protected-relay #'many 7))") == "(7 8 3 4 5 6)"
    assert call("*cleaned*") == "T"
    # Capture the callee across the lifted closure's ranged entry.
    call("(defun make-forwarder (fn) (lambda (&rest xs) (apply fn xs)))")
    call("(defparameter *forwarder* (make-forwarder #'list))")
    for tier in ("1", "2"):
        deadline = time.monotonic() + 20
        while call("(egcl-ext:function-tier *forwarder*)") != tier:
            assert time.monotonic() < deadline, tier
            assert call("(dotimes (i 10000) (funcall *forwarder* i))") == "NIL"
            time.sleep(.02)
        for args, result in (("", "NIL"), (" nil", "(NIL)"), (" 1 2 3", "(1 2 3)")):
            assert call("(funcall *forwarder*" + args + ")") == result
    call("(defun escape-tail (fn &rest xs) (list (apply fn xs) (lambda () xs)))")
    assert call("(funcall (second (escape-tail #'list 42)))") == "(42)"
    # Preserve escaping lists and reread both fields after mutation.
    call("(defun change-tail (fn &rest xs) (list (apply fn xs) "
         "(progn (setf (car xs) 9) (apply fn xs)) "
         "(progn (setf (cdr xs) '(2 3)) (apply fn xs)) xs "
         "(progn (setq xs nil) (apply fn xs))))")
    assert call("(change-tail #'list 1)") == "((1) (9) (9 2 3) (9 2 3) NIL)"


def check_optional_rest(call):
    # The last bounded optional can jump directly over its initializer.
    # A missing earlier argument must still run both defaults in order.
    call("(defvar *default-runs* 0)")
    call("(defun bounded-defaults (&optional (a 17) (b (progn (incf *default-runs*) a))) "
         "(list a b))")
    for tier in ("1", "2"):
        deadline = time.monotonic() + 30
        while call("(egcl-ext:function-tier 'bounded-defaults)") != tier:
            assert time.monotonic() < deadline
            assert call("(dotimes (i 5000) (bounded-defaults i nil))") == "NIL"
            time.sleep(.02)
        call("(setq *default-runs* 0)")
        assert call("(bounded-defaults 1 nil)") == "(1 NIL)"
        assert call("*default-runs*") == "0"
        assert call("(bounded-defaults)") == "(17 17)"
        assert call("(bounded-defaults 3)") == "(3 3)"
        assert call("*default-runs*") == "2"

    call("(defun optional-rest (x &optional (a 17 ap) (b 23 bp) &rest more) "
         "(list x a ap b bp more))")
    deadline = time.monotonic() + 30
    for tier in ("1", "2"):
        while call("(egcl-ext:function-tier 'optional-rest)") != tier:
            assert time.monotonic() < deadline
            assert call("(dotimes (i 5000) (optional-rest i nil 0))") == "NIL"
            time.sleep(.02)
        assert call("(optional-rest 1)") == "(1 17 NIL 23 NIL NIL)"
        assert call("(optional-rest 1 nil)") == "(1 NIL T 23 NIL NIL)"
        assert call("(optional-rest 1 nil nil)") == "(1 NIL T NIL T NIL)"
        assert call("(optional-rest 1 2 3 4 5 6 7 8)") == "(1 2 T 3 T (4 5 6 7 8))"
        assert call("(multiple-value-list (multiple-value-prog1 (values 1 2 3 4) "
                    "(optional-rest 1 2 3)))") == "(1 2 3 4)"


def check_generic_entry(call):
    # The generated dispatcher needs retained Core just like a DEFUN.
    # Method replacement must still update the original live plan.
    call("(defgeneric dispatch-it (x))")
    call("(defmethod sibling-dispatch ((x integer)) (- x 1))")
    assert call("(eq #'dispatch-it #'sibling-dispatch)") == "NIL"
    def check_results():
        assert call("(multiple-value-list (dispatch-it -1))") == "NIL"
        assert call("(multiple-value-list (dispatch-it -2))") == "(1 2 3 4 5 6 7 8 9)"
        assert call("(multiple-value-list (catch 'done (dispatch-it -3)))") == "(1 2 3 4 5)"
        assert call("(multiple-value-list (multiple-value-prog1 (values 7 8 9 10 11) "
                    "(dispatch-it -2)))") == "(7 8 9 10 11)"

    call("(defmethod dispatch-it ((x integer)) "
         "(case x (-1 (values)) (-2 (values 1 2 3 4 5 6 7 8 9)) "
         "(-3 (throw 'done (values 1 2 3 4 5))) (otherwise (values (+ x 1) :old))))")
    call("(defmethod dispatch-it ((x string)) (length x))")
    assert call("(defparameter *saved-dispatch* #'dispatch-it)") == "*SAVED-DISPATCH*"
    check_results()
    assert call("(multiple-value-list (dispatch-it 41))") == "(42 :OLD)"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'dispatch-it)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 5000) (dispatch-it i))") == "NIL"
        time.sleep(.02)
    check_results()
    assert call("(multiple-value-list (dispatch-it 41))") == "(42 :OLD)"
    assert call('(dispatch-it "XYZ")') == "3"
    call("(defmethod dispatch-it ((x integer)) (values (+ x 2) :new))")
    assert call("(progn (egcl-ext:gc) nil)") == "NIL"
    assert call("(multiple-value-list (funcall *saved-dispatch* 41))") == "(43 :NEW)"
    assert call("(egcl-ext:function-tier 'dispatch-it)") == "2"
    assert call("(sibling-dispatch 41)") == "40"
    assert call("(egcl-ext:function-tier 'sibling-dispatch)") == "1"
    assert call("(egcl-ext:generic-receiver-profile-count 'sibling-dispatch)") == "1"

    # A generic with no methods can change its optional tail without
    # replacing the callable. NIL is a supplied argument in either slot.
    call("(defgeneric flexible (x y))")
    call("(defparameter *flex* #'flexible)")
    call("(defgeneric flexible (x y &optional z))")
    call("(defmethod flexible (x y &optional z) (list x y z))")
    deadline = time.monotonic() + 30
    for tier in ("1", "2"):
        while call("(egcl-ext:function-tier 'flexible)") != tier:
            assert time.monotonic() < deadline
            assert call("(dotimes (i 5000) (flexible i nil))") == "NIL"
            time.sleep(.02)
        assert call("(funcall *flex* nil nil)") == "(NIL NIL NIL)"
        assert call("(flexible 1 2 3)") == "(1 2 3)"
        assert call("(handler-case (flexible 1) (error () :short))") == ":SHORT"
        assert call("(handler-case (flexible 1 2 3 4) (error () :long))") == ":LONG"
        assert call("(multiple-value-list (multiple-value-prog1 (values 7 8 9 10 11) "
                    "(flexible 1 2)))") == "(7 8 9 10 11)"



def check_structure_read(call):
    call("(defstruct live-box x)")
    call("(defparameter *box* (make-live-box :x 33))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'live-box-x)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 20000) (live-box-x *box*))") == "NIL"
        time.sleep(.01)
    assert call("(handler-case (live-box-x 42) "
                "(type-error (c) (list (type-error-datum c) (type-error-expected-type c))))") == "(42 LIVE-BOX)"
    assert call("(progn (egcl-ext:gc) nil)") == "NIL"
    assert call("(live-box-x *box*)") == "33"


def warm_helpers(call, work, form, *helpers):
    # The saved helpers have no user-visible package. Wait for their
    # actual installed entries before checking the cache miss paths.
    deadline = time.monotonic() + 30
    pending = {f"T2:EGCL-CLOS::{name}\0".encode() for name in helpers}
    overlap = max(map(len, pending)) - 1
    with (work / "profile.dump").open("rb") as stream:
        tail = b""
        while pending:
            assert time.monotonic() < deadline, pending
            assert call(f"(dotimes (i 20000) {form})") == "NIL"
            time.sleep(.01)
            data = tail + stream.read()
            pending = {name for name in pending if name not in data}
            tail = data[-overlap:]


def check_reader_loads(call, work):
    call("(defclass field-base () ((x :initarg :x :accessor read-field)))")
    call("(defclass field-child (field-base) ((extra :initform 99)))")
    call("(defparameter *base* (make-instance 'field-base :x 3))")
    call("(defparameter *derived* (make-instance 'field-child :x 4))")
    call("(defmethod slot-unbound (class (obj field-base) name) "
         "(declare (ignore class obj)) (list :missing name))")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'read-field)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 5000) (read-field *base*) (read-field *derived*))") == "NIL"
        time.sleep(.02)
    count = "(egcl-ext:generic-receiver-profile-count 'read-field)"
    before = int(call(count))
    assert call("(progn (egcl-ext:gc :full t) nil)") == "NIL"
    assert call("(list (read-field *base*) (read-field *derived*))") == "(3 4)"
    assert call("(setf (slot-value *base* 'x) nil)") == "NIL"
    assert call("(multiple-value-list (read-field *base*))") == "(NIL)"
    assert call("(setf (slot-value *base* 'x) 3)") == "3"
    assert int(call(count)) == before + 3
    assert call("(progn (change-class *base* 'field-child) (read-field *base*))") == "3"
    assert call("(setf (read-field *base*) 42)") == "42"
    assert call("(list (read-field *base*) (slot-value *base* 'extra))") == "(42 99)"
    assert call("(progn (change-class *base* 'field-base) (read-field *base*))") == "42"
    before = int(call(count))
    assert call("(progn (slot-makunbound *base* 'x) (read-field *base*))") == "(:MISSING X)"
    assert int(call(count)) == before + 1
    # Use distinct layouts beyond the two direct class checks. The
    # diagnostic API counts all hits but names only the first four keys.
    call("(defparameter *reader-ref* #'read-field)")
    total = int(call("(egcl-ext:generic-receiver-profile-count 'read-field)"))
    for i in range(3, 18):
        slots = " ".join(f"(pad-{j} :initform -1)" for j in range(i % 4))
        call(f"(defclass layout-{i} (field-base) ({slots}))")
        call(f"(defparameter *layout-{i}* (make-instance 'layout-{i} :x {i}))")
        assert call(f"(read-field *layout-{i}*)") == str(i)
    assert call("(progn (egcl-ext:gc) nil)") == "NIL"
    for i in reversed(range(3, 18)):
        assert call(f"(read-field *layout-{i}*)") == str(i)
    assert call("(egcl-ext:generic-receiver-profile-count 'read-field)") == str(total + 30)
    assert call("(cddr (egcl-ext:generic-receiver-profile 'read-field))") == "((LAYOUT-3 2) (LAYOUT-4 2))"
    history = ("(loop for v across (aref (nth-value 1 (egcl.xc::loaded-core #'read-field)) 3) "
               "when (and (simple-vector-p v) (= (length v) 16)) return (svref v 15))")
    assert call(f"(svref {history} 28)") == "28"
    warm_helpers(call, work, "(read-field *layout-16*)", "%LOOKUP-CLASS-ENTRY", "%DISPATCH-ONE")
    assert call("(read-field *layout-16*)") == "16"
    assert call("(handler-case (read-field #(4)) (error () :miss))") == ":MISS"
    assert call("(handler-case (read-field nil) (error () :miss))") == ":MISS"
    assert call("(read-field *layout-16*)") == "16"
    assert call("(setf (read-field *layout-16*) 77)") == "77"
    assert call("(funcall *reader-ref* *layout-16*)") == "77"
    assert call("(progn (change-class *layout-16* 'layout-3) (read-field *layout-16*))") == "77"
    assert call("(progn (slot-makunbound *layout-16* 'x) (read-field *layout-16*))") == "(:MISSING X)"
    call("(defmethod read-field ((obj field-base)) (values 7 :new))")
    assert call("(multiple-value-list (funcall *reader-ref* *layout-4*))") == "(7 :NEW)"
    assert call(history) == "NIL"
    assert call("(multiple-value-list (read-field *base*))") == "(7 :NEW)"


def check_primary_cache(call, work):
    # Inspect the live profile so a dispatcher that always misses fails too.
    def cached(name, secondary=False):
        # Dispatch publishes #(class function offset methods) as one unit.
        check = (f"(let ((line (svref v {12 if secondary else 11}))) "
                 "(and line (functionp (svref line 1)) (eq (svref line 3) (svref v 0))))")
        return call(f"(loop for v across (aref (nth-value 1 (egcl.xc::loaded-core #'{name})) 3) "
                    "when (and (simple-vector-p v) (= (length v) 16)) "
                    f"return (if {check} :hot :cold))")

    call("(defclass cache-base () ())")
    call("(defclass cache-child (cache-base) ())")
    call("(defparameter *obj* (make-instance 'cache-base))")
    call("(defparameter *child* (make-instance 'cache-child))")
    call("(defgeneric cache-add (x y))")
    call("(defmethod cache-add ((x cache-base) y) (values (+ 1 y) :old))")
    call("(defparameter *add* #'cache-add)")
    assert call("(dotimes (i 31) (cache-add *obj* i))") == "NIL"
    assert cached("cache-add") == ":COLD"
    profile = "(egcl-ext:generic-method-profile 'cache-add)"
    assert call(profile) == "NIL"
    assert call("(values (cache-add *obj* 31))") == "32"
    assert call(profile) == "((CACHE-BASE 1 0 0 32))"
    assert cached("cache-add") == ":HOT"
    count = 32
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'cache-add)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 5000) (cache-add *obj* i))") == "NIL"
        count += 5000
        time.sleep(.02)
    assert call("(progn (egcl-ext:gc) nil)") == "NIL"
    assert call("(multiple-value-list (cache-add *obj* 41))") == "(42 :OLD)"
    assert call("(egcl-ext:generic-receiver-profile 'cache-add)") == f"((CACHE-BASE {count + 1}))"
    assert call("(egcl-ext:generic-receiver-profile-count 'cache-add)") == str(count + 1)
    # Force overflow in each addition separately. A partially committed
    # hit would count the other slot twice when normal dispatch retries.
    for total, first in ((2**62 - 1, 40), (40, 2**62 - 1)):
        assert call("(loop for v across (aref (nth-value 1 (egcl.xc::loaded-core #'cache-add)) 3) "
                    "when (and (simple-vector-p v) (= (length v) 16)) "
                    f"return (progn (setf (svref v 1) {total} (svref v 7) {first}) :ready))") == ":READY"
        for step in (1, 2):
            assert call("(multiple-value-list (cache-add *obj* 41))") == "(42 :OLD)"
            assert call("(egcl-ext:generic-receiver-profile-count 'cache-add)") == str(total + step)
            assert call("(egcl-ext:generic-receiver-profile 'cache-add)") == f"((CACHE-BASE {first + step}))"
    call("(defmethod cache-add ((x cache-base) y) (values (+ 2 y) :new))")
    # The old line still exists until the next call. Reject it immediately.
    assert call(profile) == "NIL"
    assert call("(multiple-value-list (funcall *add* *obj* 41))") == "(43 :NEW)"
    assert cached("cache-add") == ":COLD"
    assert call("(dotimes (i 31) (cache-add *obj* i))") == "NIL"
    assert cached("cache-add") == ":HOT"
    assert call("(values (cache-add *child* 3))") == "5"
    assert cached("cache-add") == ":HOT"
    assert cached("cache-add", secondary=True) == ":COLD"
    assert call("(dotimes (i 40) (cache-add *child* i))") == "NIL"
    assert cached("cache-add", secondary=True) == ":HOT"
    assert call("(egcl-ext:generic-receiver-profile 'cache-add)") == "((CACHE-BASE 32) (CACHE-CHILD 41))"
    assert call(profile) == "((CACHE-BASE 2 0 0 32) (CACHE-CHILD 2 1 0 41))"
    # An unrelated structure can present the cached class in the same
    # physical slot. Only the private wrapper layout authorizes a hit.
    call("(defstruct mimic class)")
    call("(defparameter *mimic* (make-mimic :class (class-of *obj*)))")
    for value in ("*mimic*", "42"):
        assert call(f"(handler-case (cache-add {value} 5) (error () :miss))") == ":MISS"
    assert call("(handler-case (cache-add nil 5) (error () :miss))") == ":MISS"
    call("(defmethod cache-add ((x cache-child) y) (+ y 10))")
    assert call("(funcall *add* *child* 3)") == "13"
    assert cached("cache-add") == ":COLD"
    assert cached("cache-add", secondary=True) == ":COLD"

    # A non-instance cannot match an empty secondary slot.
    call("(defmethod cache-one ((x cache-base)) :hit)")
    assert call("(dotimes (i 40) (cache-one *obj*))") == "NIL"
    assert cached("cache-one") == ":HOT"
    assert call("(handler-case (cache-one nil) (error () :miss))") == ":MISS"

    # Distinct effective methods for sibling classes. Keep an old reference
    # across replacement and make sure both results follow the live plan.
    call("(defclass cache-peer () ())")
    call("(defparameter *peer* (make-instance 'cache-peer))")
    call("(defmethod split-add ((x cache-base) y) (values (+ y 1) :base))")
    call("(defmethod split-add ((x cache-peer) y) (values (+ y 2) :peer))")
    call("(defparameter *split* #'split-add)")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'split-add)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 5000) (split-add *obj* i) (split-add *peer* i))") == "NIL"
        time.sleep(.01)
    assert cached("split-add") == cached("split-add", secondary=True) == ":HOT"
    assert call("(let ((rows (egcl-ext:generic-method-profile 'split-add))) "
                "(and (= 2 (length rows)) (/= (fourth (first rows)) "
                "(fourth (second rows)))))") == "T"
    assert call("(progn (egcl-ext:gc) nil)") == "NIL"
    assert call("(multiple-value-list (split-add *obj* 10))") == "(11 :BASE)"
    assert call("(multiple-value-list (split-add *peer* 10))") == "(12 :PEER)"
    call("(defmethod split-add ((x cache-peer) y) (values (+ y 3) :new))")
    assert call("(multiple-value-list (funcall *split* *peer* 10))") == "(13 :NEW)"
    assert cached("split-add") == cached("split-add", secondary=True) == ":COLD"

    call("(defparameter *seen-peer* 0)")
    call("(defmethod split-add :before ((x cache-peer) y) (incf *seen-peer*))")
    assert call("(dotimes (i 40) (split-add *peer* i))") == "NIL"
    assert call("*seen-peer*") == "40"
    assert call("(egcl-ext:generic-method-profile 'split-add)") == "NIL"
    # The line now calls the prebuilt chain of the :BEFORE and primary
    # methods, not one method, so it exports no inlinable target.
    assert cached("split-add") == ":HOT"
    assert call("(multiple-value-list (split-add *peer* 10))") == "(13 :NEW)"
    assert call("*seen-peer*") == "41"
    call("(defparameter *same-base* (make-instance 'cache-base))")

    # Even an inapplicable competitor can prevent receiver-only dispatch.
    for name, spec, arg in [
        ("peer-eql", "(x (eql *same-base*)) y", "*same-base* 2"),
        ("peer-key", "(x cache-base) (y cache-peer)", "*obj* *peer*"),
    ]:
        call(f"(defmethod {name} ((x cache-base) y) :base)")
        call(f"(defmethod {name} ({spec}) :special)")
        assert call(f"(dotimes (i 40) ({name} *obj* 2))") == "NIL"
        assert cached(name) == ":COLD"
        assert call(f"({name} {arg})") == ":SPECIAL"

    # An EQL competitor for an object with the same class as the hot
    # second argument invalidates a class-pair proof.
    call("(defmethod pair-id ((x cache-peer) (y cache-base)) :ordinary)")
    call("(defmethod pair-id ((x cache-peer) (y (eql *same-base*))) :special)")
    assert call("(dotimes (i 40) (pair-id *peer* *obj*))") == "NIL"
    assert cached("pair-id") == ":COLD"
    assert call("(pair-id *peer* *same-base*)") == ":SPECIAL"

    # Keep the first argument fixed and vary only the second. Two exact
    # classes fit, while a third has a next-method chain and must miss.
    call("(defmethod pair-pick ((x cache-base) (y cache-base)) (values :base 1))")
    call("(defmethod pair-pick ((x cache-base) (y cache-peer)) (values :peer 2))")
    call("(defmethod pair-pick ((x cache-base) (y cache-child)) (list :child (call-next-method)))")
    call("(defmethod pair-pick ((x cache-peer) (y cache-base)) :reverse)")
    call("(defparameter *pick* #'pair-pick)")
    assert call("(dotimes (i 32) (pair-pick *obj* *obj*))") == "NIL"
    assert cached("pair-pick") == ":HOT"
    assert call("(egcl-ext:generic-method-profile 'pair-pick)") == "NIL"

    call("(defmethod chain-target ((x cache-base)) 6)")
    call("(defmethod chain-target ((x cache-child)) (1+ (call-next-method)))")
    assert call("(dotimes (i 40) (chain-target *child*))") == "NIL"
    assert call("(chain-target *child*)") == "7"
    assert call("(egcl-ext:generic-method-profile 'chain-target)") == "NIL"

    call("(defclass old-layout () ())")
    call("(defmethod layout-target ((x old-layout)) 42)")
    call("(let ((x (make-instance 'old-layout))) (dotimes (i 32) (layout-target x)))")
    layout = "(egcl-ext:generic-method-profile 'layout-target)"
    assert call(layout) == "((OLD-LAYOUT 1 0 0 32))"
    call("(setf (find-class 'old-layout) (find-class 'cache-peer))")
    assert call(layout) == "NIL"
    assert call("(multiple-value-list (pair-pick *obj* *peer*))") == "(:PEER 2)"
    assert call("(egcl-ext:generic-receiver-profile 'pair-pick)") == "((CACHE-BASE 33))"
    for tier in ("1", "2"):
        deadline = time.monotonic() + 30
        while call("(egcl-ext:function-tier 'pair-pick)") != tier:
            assert tier == "2" and time.monotonic() < deadline
            assert call("(dotimes (i 5000) (pair-pick *obj* *obj*) (pair-pick *obj* *peer*))") == "NIL"
            time.sleep(.01)
        assert call("(progn (egcl-ext:gc) nil)") == "NIL"
        assert call("(multiple-value-list (pair-pick *obj* *obj*))") == "(:BASE 1)"
        assert call("(multiple-value-list (pair-pick *obj* *peer*))") == "(:PEER 2)"
        assert call("(pair-pick *obj* *child*)") == "(:CHILD :BASE)"
        assert call("(handler-case (pair-pick *obj* 1) (error () :missing))") == ":MISSING"
        assert call("(dotimes (i 40) (pair-pick *peer* *obj*))") == "NIL"
        assert call("(pair-pick *peer* *obj*)") == ":REVERSE"
        assert cached("pair-pick", secondary=True) == ":HOT"
    call("(defmethod pair-pick ((x cache-base) (y cache-peer)) (values :new 3))")
    assert call("(multiple-value-list (funcall *pick* *obj* *peer*))") == "(:NEW 3)"
    assert cached("pair-pick") == cached("pair-pick", secondary=True) == ":COLD"

    # A single method specialized on both arguments bypasses general
    # selection. Its cache still has to check both exact classes.
    call("(defmethod lone-pair ((x cache-base) (y cache-peer)) (values :hit 7))")
    call("(defparameter *lone* #'lone-pair)")
    assert call("(dotimes (i 31) (lone-pair *obj* *peer*))") == "NIL"
    assert cached("lone-pair") == ":COLD"
    assert call("(multiple-value-list (lone-pair *obj* *peer*))") == "(:HIT 7)"
    assert cached("lone-pair") == ":HOT"
    for tier in ("1", "2"):
        deadline = time.monotonic() + 30
        while call("(egcl-ext:function-tier 'lone-pair)") != tier:
            assert tier == "2" and time.monotonic() < deadline
            assert call("(dotimes (i 5000) (lone-pair *obj* *peer*))") == "NIL"
            time.sleep(.01)
        for args in ("*obj* *obj*", "*peer* *peer*", "*obj* nil"):
            assert call(f"(handler-case (lone-pair {args}) (error () :miss))") == ":MISS"
        assert call("(multiple-value-list (funcall *lone* *obj* *peer*))") == "(:HIT 7)"
    call("(defmethod lone-pair ((x cache-base) (y cache-peer)) :changed)")
    assert call("(funcall *lone* *obj* *peer*)") == ":CHANGED"
    assert cached("lone-pair") == ":COLD"

    # Fill two direct entries and the remaining fourteen keys. Check
    # an uncached seventeenth and the last cached key after replacement.
    for i in range(17):
        call(f"(defclass wide-{i} () ())")
        call(f"(defparameter *wide-{i}* (make-instance 'wide-{i}))")
        call(f"(defmethod wide-pick ((x cache-base) (y wide-{i})) (values {i} :old))")
    call("(defparameter *wide-pick* #'wide-pick)")
    assert call("(dotimes (i 32) (wide-pick *obj* *wide-0*))") == "NIL"
    assert cached("wide-pick") == ":HOT"
    for i in range(17):
        assert call(f"(values (wide-pick *obj* *wide-{i}*))") == str(i)
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'wide-pick)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 5000) (wide-pick *obj* *wide-15*))") == "NIL"
        time.sleep(.01)
    warm_helpers(call, work, "(wide-pick *obj* *wide-15*)", "%SECONDARY-MISS")
    assert call("(progn (egcl-ext:gc) nil)") == "NIL"
    for i in reversed(range(17)):
        assert call(f"(multiple-value-list (wide-pick *obj* *wide-{i}*))") == f"({i} :OLD)"
    assert call("(handler-case (wide-pick *obj* nil) (error () :missing))") == ":MISSING"
    call("(defmethod wide-pick ((x cache-base) (y wide-15)) :new)")
    assert call("(funcall *wide-pick* *obj* *wide-15*)") == ":NEW"
    assert cached("wide-pick") == ":COLD"

    # Matching one argument by class cannot prove either EQL constraint.
    for name, args, good, bad in [
        ("cache-id", "((x (eql *obj*)))", "*obj*", "(make-instance 'cache-base)"),
        ("cache-key", "((x cache-base) (y (eql 2)))", "*obj* 2", "*obj* 3"),
    ]:
        call(f"(defmethod {name} {args} :hit)")
        assert call(f"(dotimes (i 40) ({name} {good}))") == "NIL"
        assert cached(name) == ":COLD"
        assert call(f"(handler-case ({name} {bad}) (error () :miss))") == ":MISS"


def check_image_link(call, target):
    assert call(f"(defun image-link (x) ({target} (progn (incf loop-worker::*calls*) x)))") == "IMAGE-LINK"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'image-link)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 20000) (image-link 4))") == "NIL"
        time.sleep(.01)
    assert call("(image-link 4)") == "132"
    assert call(f"(defparameter *saved-image-function* #'{target})") == "*SAVED-IMAGE-FUNCTION*"
    assert call(f"(let ((tail (list :new))) (setf (fdefinition '{target}) "
                "(lambda (x) (values nil x tail))) :ok)") == ":OK"
    assert call("(progn (egcl-ext:gc) :ok)") == ":OK"
    assert call("(multiple-value-list (image-link 5))") == "(NIL 5 (:NEW))"
    assert call(f"(progn (fmakunbound '{target}) :ok)") == ":OK"
    assert call("(let ((loop-worker::*calls* 0)) (handler-case (image-link 6) "
                "(undefined-function () loop-worker::*calls*)))") == "1"
    assert call(f"(progn (setf (fdefinition '{target}) *saved-image-function*) :ok)") == ":OK"
    assert call("(image-link 7)") == "135"
    assert call("(egcl-ext:function-tier 'image-link)") == "2"


def check_linkage(call):
    # The first reader and writer precede both definitions. Reserving
    # linkage must neither bind them nor make them visible to FBOUNDP.
    assert call("(defun read-link (x) (linked x))") == "READ-LINK"
    assert call("(defun write-link (v x) (setf (linked x) v))") == "WRITE-LINK"
    assert call("(list (fboundp 'linked) (fboundp '(setf linked)))") == "(NIL NIL)"
    assert call("(handler-case (read-link 4) (undefined-function () :ok))") == ":OK"
    assert call("(progn (egcl-ext:gc) nil)") == "NIL"
    assert call("(defun linked (x) (+ x 1))") == "LINKED"
    assert call("(handler-case (write-link 10 4) (undefined-function () :ok))") == ":OK"
    assert call("(defun (setf linked) (y x) (+ y x))") == "(SETF LINKED)"
    assert call("(defparameter *old-link* #'linked)") == "*OLD-LINK*"
    assert call("(defun other-link (x) (linked x))") == "OTHER-LINK"
    for caller in ("read-link", "other-link"):
        assert call(f"({caller} 4)") == "5"
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{caller})") != "2":
            assert time.monotonic() < deadline
            assert call(f"(dotimes (i 20000) ({caller} 1))") == "NIL"
            time.sleep(.01)
    assert call("(write-link 10 4)") == "14"
    assert call("(defun linked (x) (+ x 2))") == "LINKED"
    assert call("(defun (setf linked) (y x) (- y x))") == "(SETF LINKED)"
    assert call("(list (read-link 4) (other-link 5) (write-link 10 4))") == "(6 7 6)"
    assert call("(progn (egcl-ext:gc) nil)") == "NIL"
    assert call("(fmakunbound 'linked)") == "LINKED"
    assert call("(handler-case (read-link 4) (undefined-function () :ok))") == ":OK"
    assert call("(write-link 10 4)") == "6"
    assert call("(defun linked (x) (+ x 3))") == "LINKED"
    assert call("(list (other-link 4) (funcall *old-link* 4))") == "(7 5)"


def check_integer_assertions(call):
    definitions = {
        "typed-return": ("(x) (the (signed-byte 8) (values x :tail))", "127"),
        "typed-forward": ("(f) (the (signed-byte 8) (funcall f))", "#'good-nine"),
        "typed-save": ("(f) (multiple-value-list (the (signed-byte 8) (funcall f)))", "#'good-nine"),
        "checked-read-sum": (
            "(v x) (declare (type simple-vector v) (type (signed-byte 40) x)) "
            "(+ x " + " ".join(f"(the (signed-byte 8) (svref v {i}))" for i in (3, 0, 1, 2)) + ")",
            "#(1 -2 3 1) 42"),
    }
    assert call("(defun good-nine () (values 127 2 3 4 5 6 7 8 9))") == "GOOD-NINE"
    for fn, (definition, _) in definitions.items():
        assert call(f"(defun {fn} {definition})") == fn.upper()

    def rejected(form, datum):
        result = call(f"(handler-case {form} (type-error (c) "
                      "(list :bad (type-error-datum c) (type-error-expected-type c))))")
        assert result == f"(:BAD {datum} (SIGNED-BYTE 8))", (form, result)

    for tier in ("1", "2"):
        for fn, (_, args) in definitions.items():
            deadline = time.monotonic() + 30
            while call(f"(egcl-ext:function-tier '{fn})") != tier:
                assert tier == "2" and time.monotonic() < deadline, fn
                assert call(f"(dotimes (i 5000) ({fn} {args}))") == "NIL"
                time.sleep(.01)
        assert call("(multiple-value-list (typed-return -128))") == "(-128 :TAIL)"
        nine = "(127 2 3 4 5 6 7 8 9)"
        assert call("(multiple-value-list (typed-forward #'good-nine))") == nine
        assert call("(typed-save #'good-nine)") == nine
        assert call("(checked-read-sum #(-128 127 1 0) 42)") == "42"
        rejected("(typed-return -129)", -129)
        rejected("(typed-forward (lambda () (values)))", "NIL")
        rejected("(typed-save (lambda () (values 128 2)))", 128)
        for value in (-129, 128, ":bad", 4611686018427387904):
            rejected(f"(checked-read-sum #(1 2 {value} 4) 0)", str(value).upper())
    assert call("(catch 'done (the fixnum (throw 'done :ok)))") == ":OK"
    assert call("(let ((x 0)) (multiple-value-list "
                "(the fixnum (values (incf x) (incf x)))))") == "(1 2)"


def check_unary_precedence(call):
    # A string stream needs a fresh precedence list. Adding inapplicable
    # specializers must not allocate that list again for each method.
    call("(defgeneric stream-cost (x &optional y))")
    call("(defmethod stream-cost (x &optional y) 1)")
    call("(defmethod stream-cost ((x stream) &optional y) 2)")
    call("(defvar *probe-stream* (make-string-output-stream))")
    call("(defun stream-test () (let ((n (egcl-prim:clock 5))) "
         "(dotimes (i 100) (stream-cost *probe-stream* 2)) (- (egcl-prim:clock 5) n)))")
    assert call("(stream-cost *probe-stream* 2)") == "2"
    before = call("(stream-test)")
    for spec in ("string", "character", "integer"):
        call(f"(defmethod stream-cost ((x {spec}) &optional y) 3)")
    assert call("(stream-cost *probe-stream* 2)") == "2"
    after = call("(stream-test)")
    assert before == after, (before, after)


def check_primary_chain(call):
    call("(defgeneric chain-cost (x &optional y))")
    call("(defmethod chain-cost (x &optional y) (values y x))")
    call("(defmethod chain-cost ((x number) &optional y) (values x y))")
    call("(defmethod chain-cost ((x integer) &optional y) (call-next-method))")
    assert call("(multiple-value-list (chain-cost 1 2))") == "(1 2)"
    # Reusing the order drops the three conses from sorting (720 to
    # 624 bytes per call). The next-method closure is still per call.
    size = call("(let ((start (egcl-prim:clock 5))) (dotimes (i 100) (chain-cost 1 2)) "
                "(- (egcl-prim:clock 5) start))")
    assert int(size) < 100 * 700, size
    # History starts with the method list, EQL exclusions and primitive table.
    history = ("(loop for v across (aref (nth-value 1 (egcl.xc::loaded-core #'chain-cost)) 3) "
               "when (and (simple-vector-p v) (= (length v) 16)) "
               "return (length (cdddr (svref v 14))))")
    assert call(history) == "1"
    call("(dolist (x '(nil a (1) 1.5 2d0 #() #*10 \"abc\" #\\a)) (chain-cost x 3))")
    assert call(history) == "8"
    call("(egcl-ext:gc :full t)")
    assert call("(multiple-value-list (chain-cost 9 4))") == "(9 4)"
    call("(defmethod chain-cost ((x (eql 5)) &optional y) :five)")
    # Replacement clears the history. An EQL hit cannot seed a class
    # entry. A later miss can cache the class while excluding 5.
    assert call("(chain-cost 5 4)") == ":FIVE"
    assert call(history) == "0"
    assert call("(multiple-value-list (chain-cost 9 4))") == "(9 4)"
    assert call(history) == "1"
    assert call("(chain-cost 5 4)") == ":FIVE"
    assert call(history) == "1"


def check_float_format(call):
    # Zero skips significand conversion. The extra cost for a nonzero
    # score must stay below the three former 100-word scratch vectors.
    call('(defun print-score (x) (format nil "~F" x))')
    assert call("(print-score 15.3d0)") == '"15.3"'

    def allocated(value):
        return int(call(f"(let ((x {value}) (start (egcl-prim:clock 5))) "
                        "(dotimes (i 100) (print-score x)) (- (egcl-prim:clock 5) start))"))

    assert allocated("15.3d0") - allocated("0d0") < 100 * 2400


def check_rassoc(call):
    # A character escape lookup must not allocate a predicate per character.
    call(r"(defun escape-lookup (ch) (rassoc ch '((:a . #\a) nil (:b . #\b))))")
    assert call(r"(car (escape-lookup #\b))") == ":B"
    assert call(r"(let ((start (egcl-prim:clock 5))) (dotimes (i 1000) (escape-lookup #\z)) "
                "(- (egcl-prim:clock 5) start))") == "0"


def check_indirect_order(call, work):
    # Take a callable as SORT does, bypassing direct comparison lowering.
    call("(defun count-order (predicate n) (let ((count 0)) (dotimes (i n count) "
         "(when (funcall predicate i n) (incf count)))))")
    for op in ("<", ">", "<=", ">="):
        expected = 1024 if op.startswith("<") else 0
        assert call(f"(let* ((start (egcl-prim:clock 5)) (count (count-order #'{op} 1024))) "
                    f"(list count (- (egcl-prim:clock 5) start)))") == f"({expected} 0)"

    code = list(installed((work / "profile.dump").read_bytes(), "EGCL-NUMBERS::%<", "T1"))[-1]
    ops = decode(code, work)
    # The combined tag test must jump past the arithmetic helper to a
    # signed comparison, even when subtracting the two values would overflow.
    compare = next(pc for pc, op in ops if re.fullmatch(r"cmp\s+%rdx,%rsi", op))
    guard = next(pc for pc, op in ops if re.fullmatch(rf"je\s+{compare:#x}", op))
    assert any(guard < pc < compare and "call" in op and "*0x60(%r15)" in op
               for pc, op in ops)


def check_masked_arithmetic(call):
    call("(defun pick-word (flag x y z) (declare (type (unsigned-byte 32) x y z)) "
         "(logand #xffffffff (+ (if flag (* x y) (* x z)) z)))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'pick-word)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 3000) (pick-word t #xffffffff #xfffffffd #xfffffffb))")
        time.sleep(.02)
    for flag, answer in (("t", "4294967294"), ("nil", "0")):
        expr = f"(pick-word {flag} #xffffffff #xfffffffd #xfffffffb)"
        assert call(expr) == answer
        assert call(f"(let ((n (egcl-prim:clock 5))) (dotimes (i 1000) {expr}) "
                    "(- (egcl-prim:clock 5) n))") == "0"
    assert call("(handler-case (pick-word nil 1 :bad 2) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    for driver, decl in (("many-pick-word", ""), ("opaque-pick-word", "(declare (notinline pick-word))")):
        call(f"(defun {driver} (n) {decl} (let ((x #xffffffff) (flag t)) "
             "(dotimes (i n x) (setq x (pick-word flag x #xfffffffd #xfffffffb) flag (not flag)))))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{driver})") != "2":
            assert time.monotonic() < deadline, driver
            assert call(f"({driver} 30001)") == "2444333694"
            time.sleep(.02)
        assert call(f"({driver} 30001)") == "2444333694"
    call("(defun check-pick-word (n flag y z) (let ((x #xffffffff)) "
         "(dotimes (i n x) (setq x (pick-word flag x y z)))))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'check-pick-word)") != "2":
        assert time.monotonic() < deadline
        assert call("(check-pick-word 30000 t #xfffffffd #xfffffffb)") == "3972836975"
        time.sleep(.02)
    assert call("(check-pick-word 1 :true 3 4)") == "1"
    assert call("(check-pick-word 1 nil 3 4)") == "0"
    # A declaration on the unselected operand must still be enforced.
    assert call("(handler-case (check-pick-word 1 nil :bad 4) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    call("(defvar *pick-log* nil)")
    call("(defun pick-word (flag x y z) (push (list flag x y z) *pick-log*) (values (1+ x) 17))")
    assert call("(many-pick-word 2)") == "4294967297"
    assert call("*pick-log*") == ("((NIL 4294967296 4294967293 4294967291) "
                                 "(T 4294967295 4294967293 4294967291))")

    # A 33rd output bit distinguishes 2^32 - 3 from -3. A sparse
    # mask still observes carries across all the intervening bits.
    for word, mask, k in (("mix-constant", 0xffffffff, 4294967293),
                          ("mix-wide", 0x1ffffffff, 4294967293),
                          ("mix-holes", 0x80001001, -1234567),
                          ("mix-left", 0xffffffff, -128)):
        product = f"(* {k} x)" if word == "mix-left" else f"(* x {k})"
        call(f"(defun {word} (n x y) (declare (type fixnum x y n)) "
             f"(dotimes (i n x) (setf x (logand {mask} (+ {product} y)))))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{word})") != "2":
            assert time.monotonic() < deadline, word
            call(f"({word} 30000 1 2)")
            time.sleep(.02)
        for x in (-(1 << 62), 1, 0, (1 << 62) - 1):
            expected = x
            for _ in range(7):
                expected = (expected * k - 3) & mask
            assert int(call(f"({word} 7 {x} -3)")) == expected

    call("(defun mix-loop (n x y z) (declare (type (unsigned-byte 32) x y z) (type fixnum n)) "
         "(dotimes (i n x) (setf x (logand #xffffffff (+ (* x y) z)))))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'mix-loop)") != "2":
        assert time.monotonic() < deadline
        assert call("(mix-loop 30000 #xffffffff #xfffffffd #xfffffffb)") == "3972836975"
        time.sleep(.02)
    for n in (-1, 0, 1, 2, 257, 30001):
        x = 0xffffffff
        for _ in range(n):
            x = (x * 0xfffffffd + 0xfffffffb) & 0xffffffff
        assert int(call(f"(mix-loop {n} #xffffffff #xfffffffd #xfffffffb)")) == x
    assert call("(let ((n (egcl-prim:clock 5))) (mix-loop 1000 #xffffffff #xfffffffd #xfffffffb) "
                "(- (egcl-prim:clock 5) n))") == "0"
    assert call("(handler-case (mix-loop 1 23 -1 0) (type-error (c) (type-error-datum c)))") == "-1"

    def promote(name, decl, body):
        assert call(f"(defun {name} (x y z) (declare {decl}) {body})") == name.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 3000) ({name} 3 5 7))") == "NIL"
            time.sleep(.02)

    typed = "(type (unsigned-byte 32) x y z)"
    mix = "(logand #xffffffff (+ (* x y) z))"
    promote("mix-word", typed, mix)
    promote("opaque-word", typed + " (notinline *)", mix)
    promote("signed-word", "(fixnum x y z)", "(logand (- (+ z (* x y)) 17) #x55555555)")
    promote("keep-product", typed, "(let ((p (* x y))) (values (logand 255 (+ p z)) p))")
    m = (1 << 32) - 1
    for x, y, z in ((m, m, 5), (m, m - 2, m - 4), (0, m, m), (1 << 31, 1 << 31, 0)):
        for name in ("mix-word", "opaque-word"):
            assert int(call(f"({name} {x} {y} {z})")) == (x * y + z) & m
        assert call(f"(multiple-value-list (keep-product {x} {y} {z}))") == (
            f"({(x * y + z) & 255} {x * y})")
    for x in (-1, -(1 << 62), (1 << 62) - 1):
        assert int(call(f"(signed-word {x} -37 9)")) == (x * -37 + 9 - 17) & 0x55555555
    for args, bad in (("-1 2 3", "-1"), ("1 4294967296 3", "4294967296"), ("1 2 :bad", ":BAD")):
        assert call(f"(handler-case (mix-word {args}) (type-error (c) (type-error-datum c)))") == bad
    assert call("(let ((n (egcl-prim:clock 5))) "
                "(dotimes (i 100) (mix-word #xffffffff #xfffffffd #xfffffffb)) "
                "(- (egcl-prim:clock 5) n))") == "0"


    for name, decl, z in (("many-mix-word", "", "#xfffffffb"),
                          ("checked-mix-word", "", "arg"),
                          ("no-mix-word", "(declare (notinline mix-word))", "#xfffffffb")):
        variable = z == "arg"
        args = "n arg" if variable else "n"
        call(f"(defun {name} ({args}) {decl} (let ((x #xffffffff) (y #xfffffffd) (z {z})) "
             "(dotimes (i n x) (setq x (mix-word x y z)))))")
        deadline = time.monotonic() + 30
        extra = " #xfffffffb" if variable else ""
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"({name} 30000{extra})") == "3972836975"
            time.sleep(.02)
        assert call(f"({name} 0{extra})") == "4294967295"
        assert call(f"({name} 30000{extra})") == "3972836975"
    assert call("(handler-case (checked-mix-word 2 :bad) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    call("(defvar *mix-count* 0)")
    call("(defun mix-word (x y z) (incf *mix-count*) (values (+ x (- y z)) 42))")
    assert call("(many-mix-word 4)") == "4294967303"
    assert call("*mix-count*") == "4"


def check_double_inline(call):
    call("(defun helper-sum (x y) (+ x y))")
    for fn, decl in (("use-helper", ""), ("opaque-helper", "(declare (notinline helper-sum))")):
        call(f"(defun {fn} (x y) {decl} (+ (helper-sum x y) y))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            assert call(f"(dotimes (i 3000) ({fn} 1.5d0 2d0))") == "NIL"
            time.sleep(.02)
    assert call("(let ((x 1.5d0) (y 2d0) (n (egcl-prim:clock 5))) "
                "(dotimes (i 10) (use-helper x y)) (- (egcl-prim:clock 5) n))") == "160"
    assert call("(use-helper 1 2)") == "5"
    assert call("(use-helper 1 2d0)") == "5.0d0"
    for x in ("1d308", "0d0"):
        assert call(f"(handler-case (use-helper {x} 1d308) "
                    "(floating-point-overflow (c) (arithmetic-error-operation c)))") == "+"
    assert call("(use-helper 1.5d0 2d0)") == "5.5d0"
    assert call("(egcl-ext:function-tier 'use-helper)") == "2"
    call("(defvar *helper-count* 0)")
    call("(defun helper-sum (x y) (incf *helper-count*) (- x y))")
    assert call("(use-helper 1.5d0 2d0)") == "1.5d0"
    assert call("*helper-count*") == "1"


def check_helper_reduction(call):
    call("(defun sum-step (x y) (+ x y))")
    for fn, decl in (("sum-loop", ""), ("opaque-sum-loop", "(declare (notinline sum-step))")):
        call(f"(defun {fn} (n x y) {decl} (dotimes (i n x) (setq x (sum-step x y))))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            call(f"(dotimes (i 60) ({fn} 513 1.5d0 2d0))")
            time.sleep(.02)
        assert call(f"({fn} 513 1.5d0 2d0)") == "1027.5d0"
        allocated = call(f"(let ((x 1.5d0) (y 2d0) (start (egcl-prim:clock 5))) "
                         f"({fn} 513 x y) (- (egcl-prim:clock 5) start))")
        assert allocated == ("16" if not decl else "8208"), (fn, allocated)
    assert call("(sum-loop 0 :keep :unused)") == ":KEEP"
    assert call("(sum-loop 3 15 2)") == "21"
    assert call("(handler-case (sum-loop 300 0d0 6.25d305) "
                "(floating-point-overflow (c) "
                "(> (first (arithmetic-error-operands c)) 1.79d308)))") == "T"
    assert call("(egcl-ext:function-tier 'sum-loop)") == "2"
    call("(defvar *step-count* 0)")
    call("(defun sum-step (x y) (incf *step-count*) (- x y))")
    assert call("(sum-loop 513 1.5d0 2d0)") == "-1024.5d0"
    assert call("*step-count*") == "513"


def check_double_map(call, work):
    def array(x, n=514):
        return f"(make-array {n} :element-type 'double-float :initial-element {x})"

    for name, x in (("a", "1.5d0"), ("b", "2d0"), ("out", "0d0")):
        call(f"(defparameter *map-{name}* {array(x)})")
    for fn, form, args, opcode in (
            ("map-add", "(out a b n) (dotimes (i n out) (setf (aref out i) (+ (aref a i) (aref b i))))",
             "*map-out* *map-a* *map-b*", "addpd"),
            ("map-typed", "(out a b n) (declare (optimize (speed 3) (safety 1)) "
             "(type (simple-array double-float (*)) out a b) (type fixnum n)) "
             "(dotimes (i n out) (setf (aref out i) (+ (aref a i) (aref b i))))",
             "*map-out* *map-a* *map-b*", "addpd"),
            ("map-sub", "(a b n) (dotimes (i n a) (decf (aref a i) (aref b i)))",
             "*map-out* *map-b*", "subpd")):
        assert call(f"(defun {fn} {form})") == fn.upper()
        # A direct call must use the guarded loop before any hot samples.
        for tier in ("T1", "T2"):
            if tier == "T2":
                deadline = time.monotonic() + 30
                while call(f"(egcl-ext:function-tier '{fn})") != "2":
                    assert time.monotonic() < deadline, fn
                    assert call(f"(dotimes (k 60) ({fn} {args} 512))") == "NIL"
                    time.sleep(.02)
            else:
                assert call(f"(egcl-ext:function-tier '{fn})") == "1"
            body = list(installed((work / "profile.dump").read_bytes(),
                                  "COMMON-LISP-USER::" + fn.upper(), tier))[-1]
            rows = decode(body, work)
            i = next(i for i, (_, op) in enumerate(rows) if op.startswith(opcode))
            assert [op.split()[0] for _, op in rows[i-2:i+5]] == [
                "movupd", "movupd", opcode, "movupd", "add", "cmp", "jb"]
            assert int(rows[i+4][1].split()[1], 16) == rows[i-2][0]
            assert call(f"(let ((start (egcl-prim:clock 5))) ({fn} {args} 512) "
                        "(- (egcl-prim:clock 5) start))") == "0"
    for n in (0, 1, 2, 3, 255, 256, 257, 512, 513):
        result = call(f"(let ((v {array('1d0')})) (and (eq v (map-add v v *map-b* {n})) "
                      f"(loop for i below 514 always (= (aref v i) (if (< i {n}) 3d0 1d0))) "
                      f"(eq v (map-sub v *map-b* {n})) (every (lambda (x) (= x 1d0)) v)))")
        assert result == "T", (n, result)
    # The declaration still checks N before a single store can occur.
    assert call("(let ((v *map-out*)) (setf (aref v 0) 17d0) "
                "(handler-case (map-typed v *map-a* *map-b* 2.5d0) "
                "(type-error (c) (list (type-error-datum c) (aref v 0)))))") == "(2.5d0 17.0d0)"
    assert call("(let ((v (map-typed *map-out* *map-a* *map-b* 513))) "
                "(list (eq v *map-out*) (aref v 0) (aref v 512)))") == "(T 3.5d0 3.5d0)"
    assert call("(map-add :keep nil nil -1)") == ":KEEP"
    assert call("(map-add (vector nil nil nil) #(1 2 3) #(2 4 6) 3)") == "#(3 6 9)"
    # A displaced write feeds the next read and must execute in order.
    assert call(f"(let* ((a {array('1d0')}) (v (make-array 513 :element-type 'double-float "
                ":displaced-to a :displaced-index-offset 1))) (map-add v a *map-b* 513) "
                "(aref a 513))") == "1027.0d0"
    assert call(f"(let ((v {array('0d0')})) (handler-case (map-add v *map-a* {array('2d0', 257)} 512) "
                "(type-error (c) (list (type-error-datum c) (aref v 256) (aref v 257)))))") == "(257 3.5d0 0.0d0)"
    # With an aliased destination, replaying any committed pair would
    # add twice. The faulting lane and all following lanes stay unchanged.
    for k in (256, 257):
        result = call(f"(let ((a {array('1d0')}) (b {array('2d0')})) "
                      f"(setf (aref a {k}) 1d308 (aref b {k}) 1d308) "
                      "(handler-case (map-add a a b 514) (floating-point-overflow (c) "
                      "(and (eq (arithmetic-error-operation c) '+) "
                      "(equal (arithmetic-error-operands c) '(1d308 1d308)) "
                      f"(loop for i below {k} always (= (aref a i) 3d0)) "
                      f"(= (aref a {k}) 1d308) (= (aref a {k+1}) 1d0)))))")
        assert result == "T", (k, result)
    assert call(f"(let ((v {array('-0d0', 2)})) (map-add v v v 2) "
                "(egcl-prim:double-high (aref v 0)))") == str(0x80000000)
    assert call(f"(let ((a {array('1d0', 2)}) (b {array('2d0', 2)})) "
                "(setf (aref b 1) (egcl-prim:words-double 1 #x7ff00000)) "
                "(handler-case (map-add b a b 2) (floating-point-invalid-operation (c) "
                "(list (arithmetic-error-operation c) (aref b 0) "
                "(egcl-prim:double-low (aref b 1))))))") == "(+ 3.0d0 1)"
    assert call("(egcl-ext:function-tier 'map-add)") == "2"
    assert call(f"(let ((old (egcl-ext:float-traps)) (x {array('1d308', 2)})) "
                "(unwind-protect (progn (egcl-ext:set-float-traps nil) (map-add x x x 2) "
                "(egcl-prim:double-high (aref x 1))) (egcl-ext:set-float-traps old)))") == str(0x7ff00000)


def check_masked_aref(call, work):
    for name in ("masked-read", "loaded-masked-read"):
        source = (f"(defun {name} (n v seed) (let ((sum seed)) "
                  "(dotimes (i n sum) (incf sum (aref v (logand i 31))))))")
        if name.startswith("loaded"):
            (work / "masked.lisp").write_text(source)
            assert call('(load (compile-file "masked.lisp" :verbose nil))') == "T"
        else:
            assert call(source) == name.upper()
        call("(defparameter *ring* (make-array 32 :initial-element 2))")
        tier = f"(egcl-ext:function-tier '{name})"
        deadline = time.monotonic() + 30
        while call(tier) != "2":
            assert time.monotonic() < deadline, name
            assert call(f"({name} 32768 *ring* 1)") == "65537"
            time.sleep(.02)
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + name.upper()))[-1]
        ops = [op for _, op in decode(code, work)]
        guard = next(i for i, op in enumerate(ops) if op.startswith("cmpq") and "$0x40," in op)
        poll = next(i for i, op in enumerate(ops) if "0x157(%r15)" in op)
        read = next(i for i, op in enumerate(ops) if "0x9(%" in op and ",4)" in op)
        assert guard < poll < read and not any("0x1(%" in op for op in ops[poll:read])
        assert call("(setf (aref *ring* 0) 7)") == "7"
        assert call(f"({name} 65 *ring* 0)") == "145"
        assert call(f"({name} 1 *ring* most-positive-fixnum)") == str(2**62 + 6)
        assert call(f"({name} 0 nil 7)") == "7"
        assert call(f"({name} 2 #(7 9) 1)") == "17"
        assert call(f"(handler-case ({name} 3 #(7 9) 0) (error () :bounds))") == ":BOUNDS"
        assert call(f"({name} 33 (make-array 32 :element-type '(unsigned-byte 8) "
                    ":initial-element 3) 0)") == "99"


def check_octet_sum(call, work):
    call("(defparameter *bytes-to-sum* (make-array 513 :element-type '(unsigned-byte 8) "
         ":initial-element 255))")
    for fn, args, init, extra in (("byte-sum", "a", "0", ""),
                                  ("byte-prefix", "a n s", "s", " 513 0")):
        limit = "n" if extra else "(length a)"
        call(f"(defun {fn} ({args}) (let ((s {init})) (dotimes (i {limit} s) "
             "(incf s (aref a i)))))")
        for tier in ("T1", "T2"):
            if tier == "T1":
                assert call(f"({fn} *bytes-to-sum*{extra})") == "130815"
            else:
                deadline = time.monotonic() + 30
                while call(f"(egcl-ext:function-tier '{fn})") != "2":
                    assert time.monotonic() < deadline, fn
                    assert call(f"(dotimes (i 60) ({fn} *bytes-to-sum*{extra}))") == "NIL"
                    time.sleep(.02)
            body = list(installed((work / "profile.dump").read_bytes(),
                                  "COMMON-LISP-USER::" + fn.upper(), tier))[-1]
            rows = decode(body, work)
            i = next(i for i, (_, op) in enumerate(rows) if op.startswith("psadbw"))
            assert [op.split()[0] for _, op in rows[i-1:i+5]] == [
                "movdqu", "psadbw", "paddq", "add", "cmp", "jb"]
            assert int(rows[i+4][1].split()[1], 16) == rows[i-1][0]
    for n in (0, 1, 15, 16, 17, 31, 32, 255, 256, 257, 511, 512, 513):
        assert call(f"(byte-prefix *bytes-to-sum* {n} -77)") == str(255*n - 77)
    assert call("(byte-sum *bytes-to-sum*)") == "130815"
    assert call("(byte-prefix *bytes-to-sum* 513 (- most-positive-fixnum 65280))") == str(2**62-1+65535)
    assert call("(byte-prefix *bytes-to-sum* 257 0.5d0)") == "65535.5d0"
    assert call("(handler-case (byte-prefix *bytes-to-sum* 514 0) "
                "(type-error (c) (type-error-datum c)))") == "513"
    assert call("(byte-sum #(1 2 3.5))") == "6.5"
    assert call("(byte-sum (make-array 37 :element-type '(unsigned-byte 8) "
                ":displaced-to *bytes-to-sum* :displaced-index-offset 3))") == "9435"
    assert call("(byte-sum (make-array 50 :element-type '(unsigned-byte 8) "
                ":fill-pointer 19 :initial-element 2))") == "38"
    assert call("(let ((a (make-array 513 :element-type '(unsigned-byte 8)))) "
                "(dotimes (i 513) (setf (aref a i) (mod (* 73 i) 256))) (byte-sum a))") == "65280"
    # An overlapping destination feeds the next iteration. The stores
    # must remain interleaved with reads even after warming on disjoint arrays.
    call("(defun sum-and-shift (a b n) (let ((s 0)) (dotimes (i n s) "
         "(incf s (aref a i)) (setf (aref b (1+ i)) (aref a i)))))")
    call("(defparameter *shift-output* (make-array 513 :element-type '(unsigned-byte 8)))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'sum-and-shift)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 60) (sum-and-shift *bytes-to-sum* *shift-output* 512))") == "NIL"
        time.sleep(.02)
    assert call("(let ((v *shift-output*)) (setf (aref v 0) 7) "
                "(list (sum-and-shift v v 512) (aref v 512)))") == "(3584 7)"
    body = list(installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::SUM-AND-SHIFT"))[-1]
    assert not any(op.startswith("psadbw") for _, op in decode(body, work))


def check_affine_loop(call, work):
    for fn, expr in (("affine", "(+ (* x a) b)"),
                     ("reverse-scale", "(- (* a x) b)"),
                     ("square-shift", "(+ (* x x) b)")):
        assert call(f"(defun {fn} (n x a b) (dotimes (i n x) (setq x {expr})))") == fn.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            call(f"(dotimes (i 60) ({fn} 513 1d0 1d0 0d0))")
            time.sleep(.02)
        allocated = call(f"(let ((x 1d0) (a 1d0) (b 0d0) (start (egcl-prim:clock 5))) "
                         f"({fn} 513 x a b) (- (egcl-prim:clock 5) start))")
        assert allocated == "16", (fn, allocated)
        body = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + fn.upper()))[-1]
        ops = [op.split()[0] for _, op in decode(body, work)]
        i = ops.index("mulsd")
        assert ops[i:i+6] == ["mulsd", "subsd" if fn == "reverse-scale" else "addsd",
                              "movapd", "add", "cmp", "jb"], ops[i:i+6]
    assert call("(affine 0 :keep nil nil)") == ":KEEP"
    assert call("(affine 513 1.5d0 1d0 2d0)") == "1027.5d0"
    assert call("(reverse-scale 3 2d0 3d0 1d0)") == "41.0d0"
    assert call("(square-shift 3 1d0 nil 1d0)") == "26.0d0"
    # The product rounds to one before adding -1. FMA would retain -2^-54.
    assert call("(zerop (affine 1 (+ 1d0 (expt 2d0 -27)) (- 1d0 (expt 2d0 -27)) -1d0))") == "T"
    assert call("(handler-case (affine 400 1d0 8d0 0d0) "
                "(floating-point-overflow (c) (arithmetic-error-operation c)))") == "*"
    assert call("(handler-case (affine 1 5d307 2d0 1d308) "
                "(floating-point-overflow (c) (list (arithmetic-error-operation c) "
                "(= (first (arithmetic-error-operands c)) 1d308))))") == "(+ T)"
    assert call("(affine 3 2 3 1)") == "67"
    assert call("(affine 3 2d0 3d0 1)") == "67.0d0"
    # The second operation must read the previous accumulator even on
    # the first iteration following a poll.
    for fn, expr, opcode, factor in (
            ("changing-offset", "(+ (* x a) x)", "addsd", "-2d0"),
            ("changing-sub", "(- (* a x) x)", "subsd", "0d0")):
        call(f"(defun {fn} (n x a) (dotimes (i n x) (setq x {expr})))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            call(f"(dotimes (i 60) ({fn} 513 1.5d0 {factor}))")
            time.sleep(.02)
        for n in (0, 1, 255, 256, 257, 513):
            result = call(f"(let ((x 1.5d0) (a {factor}) (start (egcl-prim:clock 5))) "
                          f"(let ((v ({fn} {n} x a))) (list v (- (egcl-prim:clock 5) start))))")
            assert result == f"({'-' if n % 2 else ''}1.5d0 {16 if n else 0})", (fn, n, result)
        body = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + fn.upper()))[-1]
        ops = [op for _, op in decode(body, work)]
        i = next(i for i, op in enumerate(ops) if op.startswith("mulsd"))
        assert ops[i+1].split() == [opcode, "%xmm0,%xmm3"], ops[i:i+3]
    assert call("(changing-offset 3 2d0 3d0)") == "128.0d0"
    assert call("(changing-sub 3 2d0 3d0)") == "16.0d0"
    assert call("(let ((e (expt 2d0 -27))) (= e (changing-offset 1 (+ 1d0 e) (+ -1d0 e))))") == "T"
    assert call("(handler-case (changing-offset 1024 1d0 1d0) "
                "(floating-point-overflow (c) (let ((args (arithmetic-error-operands c))) "
                "(list (arithmetic-error-operation c) (= (first args) (second args) (ash 1 1023))))))") == "(+ T)"
    assert call("(handler-case (changing-offset 2 8d307 1.5d0) "
                "(floating-point-overflow (c) (list (arithmetic-error-operation c) "
                "(= (second (arithmetic-error-operands c)) 8d307))))") == "(+ T)"
    assert call("(changing-offset 3 2 3)") == "128"
    assert call("(changing-offset 3 2d0 3)") == "128.0d0"


def check_product_reductions(call, work):
    for fn, op, args in (("scale-left", "*", "x y"), ("scale-right", "*", "y x"),
                         ("divide-left", "/", "x y"), ("divide-right", "/", "y x"),
                         ("opaque-scale", "*", "x y"), ("opaque-divide", "/", "y x")):
        opaque = fn.startswith("opaque")
        decl = f"(declare (notinline {op}))" if opaque else ""
        form = f"(defun {fn} (n x y) {decl} (dotimes (i n x) (setq x ({op} {args}))))"
        if fn == "divide-right":
            (work / "divide.lisp").write_text(form)
            assert call('(load (compile-file "divide.lisp" :verbose nil))') == "T"
        else:
            assert call(form) == fn.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            call(f"(dotimes (i 60) ({fn} 513 2d0 1d0))")
            time.sleep(.02)
        expected = "0.5d0" if op == "/" and args == "y x" else "2.0d0"
        assert call(f"({fn} 513 2d0 1d0)") == expected
        allocated = call(f"(let ((x 2d0) (y 1d0) (start (egcl-prim:clock 5))) "
                         f"({fn} 513 x y) (- (egcl-prim:clock 5) start))")
        assert allocated == ("8208" if opaque else "16"), (fn, allocated)
    assert call("(scale-right 3 2d0 3d0)") == "54.0d0"
    assert call("(divide-left 3 16d0 2d0)") == "2.0d0"
    assert call("(divide-right 256 4d0 2d0)") == "4.0d0"
    assert call("(divide-right 257 4d0 2d0)") == "0.5d0"
    assert call("(divide-left 3 1 2)") == "1/8"
    assert call("(divide-right 0 :keep 0d0)") == ":KEEP"
    assert call("(handler-case (divide-right 1 0d0 1d0) "
                "(division-by-zero (c) (arithmetic-error-operands c)))") == "(1.0d0 0.0d0)"
    assert call("(handler-case (scale-right 400 1d0 8d0) "
                "(floating-point-overflow (c) (let ((args (arithmetic-error-operands c))) "
                "(list (arithmetic-error-operation c) (= (first args) 8d0) "
                "(> (second args) 1d307)))))") == "(* T T)"


def check_shared_pair(call, work):
    for source in ("live", "file"):
        reader = f"observe-{source}"
        fn = f"lend-{source}"
        decl = "(declare (dynamic-extent p))" if source == "file" else ""
        forms = [f"(defun {reader} (p q) (values (eq p q) (car q)))",
                 f"(defun {fn} (x) (declare (notinline {reader})) (let ((p (cons x nil))) "
                 f"{decl} ({reader} p p)))"]
        if source == "file":
            (work / "lend.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "lend.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            call(f"(dotimes (i 10000) ({fn} i))")
            time.sleep(.02)
        assert call(f"(multiple-value-list ({fn} 42))") == "(T 42)"
        allocated = call(f"(let ((n (egcl-prim:clock 5))) ({fn} 42) (- (egcl-prim:clock 5) n))")
        assert allocated == "0", (fn, allocated)
        assert call(f"(let ((x (list 5))) (egcl-ext:gc) (eq x (nth-value 1 ({fn} x))))") == "T"
        if source == "live":
            # Only the undeclared caller may legally return the fresh pair.
            call(f"(defun {reader} (p q) (values p q))")
            assert call(f"(multiple-value-bind (a b) ({fn} 7) (egcl-ext:gc) "
                        "(list (eq a b) a b))") == "(T (7) (7))"
        else:
            call(f"(defun {reader} (p q) (values (car p) (cdr q)))")
            assert call(f"(multiple-value-list ({fn} 7))") == "(7 NIL)"

    call("(defun mixed-reader (p v q) (values (eq p q) v (car q)))")
    call("(defun mixed-lend (x y) (declare (notinline mixed-reader)) "
         "(let ((p (cons x nil))) (mixed-reader p y p)))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'mixed-lend)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 10000) (mixed-lend i 8))")
        time.sleep(.02)
    assert call("(multiple-value-list (mixed-lend 7 8))") == "(T 8 7)"
    assert call("(let ((n (egcl-prim:clock 5))) (mixed-lend 7 8) (- (egcl-prim:clock 5) n))") == "0"
    assert call("(let ((x (list 7)) (y (list 8))) "
                "(multiple-value-bind (same v a) (mixed-lend x y) (egcl-ext:gc) "
                "(and same (eq v y) (eq a x))))") == "T"
    call("(defun mixed-reader (p v q) (values p v q))")
    assert call("(multiple-value-bind (a x b) (mixed-lend 7 8) (egcl-ext:gc) "
                "(list (eq a b) a x b))") == "(T (7) 8 (7))"

    # A nested call may collect or leave the reader without returning.
    # Its arguments must be independent of the borrowed pair.
    call("(defun visit-field (v) (case v (:gc (egcl-ext:gc :full t)) "
         "(:exit (throw 'done :left))) v)")
    call("(defun nested-reader (p v q) (visit-field v) (values (car p) (cdr q) (eq p q)))")
    call("(defun nested-lend (x y v) (declare (notinline nested-reader)) "
         "(let ((p (cons x y))) (nested-reader p v p)))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'nested-lend)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 10000) (nested-lend i i nil))")
        time.sleep(.02)
    assert call("(let ((n (egcl-prim:clock 5))) (nested-lend 1 2 nil) "
                "(- (egcl-prim:clock 5) n))") == "0"
    assert call("(let ((x (list 7)) (y (list 8))) "
                "(multiple-value-bind (a b same) (nested-lend x y :gc) "
                "(and same (eq a x) (eq b y) (= (car a) 7) (= (car b) 8))))") == "T"
    assert call("(catch 'done (nested-lend 1 2 :exit))") == ":LEFT"
    assert call("(multiple-value-list (nested-lend 3 4 nil))") == "(3 4 T)"
    call("(defun nested-reader (p v q) (values p q))")
    assert call("(multiple-value-bind (a b) (nested-lend 5 6 nil) (egcl-ext:gc :full t) "
                "(list (eq a b) a))") == "(T (5 . 6))"

    # A nested callee can retain a copied alias even when the reader
    # itself returns only a field. Keep the constructor on the heap.
    (work / "publish.lisp").write_text(
        "(defvar *published* nil)\n"
        "(defun publish (x) (setq *published* x))\n"
        "(defun publish-reader (p q) (let ((a q)) (publish a) (car p)))\n"
        "(defun publish-lend (x) (let ((p (cons x nil))) (publish-reader p p)))")
    assert call('(load (compile-file "publish.lisp" :verbose nil))') == "T"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'publish-lend)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 10000) (publish-lend i))")
        time.sleep(.02)
    assert call("(let ((n (egcl-prim:clock 5))) (publish-lend 17) "
                "(- (egcl-prim:clock 5) n))") == "16"
    assert call("(progn (egcl-ext:gc :full t) *published*)") == "(17)"

    # The callback may retain a field and collect while the pair is live.
    # Both the direct callable and the symbol resolver must still run.
    call("(defun callback-reader (p f q) (funcall f (car p)) (values (car p) (cdr q) (eq p q)))")
    call("(defun callback-lend (x y f) (declare (notinline callback-reader)) "
         "(let ((p (cons x y))) (callback-reader p f p)))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'callback-lend)") != "2":
        assert time.monotonic() < deadline
        call("(let ((f #'visit-field)) (dotimes (i 10000) (callback-lend i i f)))")
        time.sleep(.02)
    assert call("(let* ((f #'visit-field) (n (egcl-prim:clock 5))) (callback-lend 1 2 f) "
                "(- (egcl-prim:clock 5) n))") == "0"
    assert call("(let ((x (list 7)) (y (list 8)) (seen nil)) "
                "(multiple-value-bind (a b same) (callback-lend x y (lambda (v) "
                "(setq seen v) (egcl-ext:gc :full t))) "
                "(and same (eq a x) (eq b y) (eq seen a))))") == "T"
    assert call("(catch 'done (callback-lend :exit nil 'visit-field))") == ":LEFT"
    assert call("(multiple-value-list (callback-lend 3 4 'visit-field))") == "(3 4 T)"
    call("(defun callback-reader (p f q) (funcall f q) (car p))")
    assert call("(callback-lend 9 10 #'publish)") == "9"
    assert call("(progn (egcl-ext:gc :full t) *published*)") == "(9 . 10)"

    (work / "callback-publish.lisp").write_text(
        "(defun pass-pair (p f q) (let ((a q)) (funcall f a) (car p)))\n"
        "(defun call-publisher (x f) (let ((p (cons x nil))) (pass-pair p f p)))")
    assert call('(load (compile-file "callback-publish.lisp" :verbose nil))') == "T"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'call-publisher)") != "2":
        assert time.monotonic() < deadline
        call("(let ((f #'publish)) (dotimes (i 10000) (call-publisher i f)))")
        time.sleep(.02)
    assert call("(let* ((f #'publish) (n (egcl-prim:clock 5))) (call-publisher 23 f) "
                "(- (egcl-prim:clock 5) n))") == "16"
    assert call("(progn (egcl-ext:gc :full t) *published*)") == "(23)"

    # A single borrowed position in the last argument register, with
    # the other parameters in reverse order, exercises the full shuffle.
    (work / "wide-lend.lisp").write_text(
        "(defun wide-reader (a b c d e p) (values a e (cdr p)))\n"
        "(defun wide-lend (a b c d e x) (let ((p (cons a x))) (wide-reader e d c b a p)))")
    assert call('(load (compile-file "wide-lend.lisp" :verbose nil))') == "T"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'wide-lend)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 10000) (wide-lend 1 2 3 4 5 i))")
        time.sleep(.02)
    assert call("(multiple-value-list (wide-lend 1 2 3 4 5 6))") == "(5 1 6)"
    assert call("(let ((n (egcl-prim:clock 5))) (wide-lend 1 2 3 4 5 6) "
                "(- (egcl-prim:clock 5) n))") == "0"

    # The selected arm reads a field, but the other arm can return the
    # borrowed address. A hot reader with that path must keep heap storage.
    for reader, params, result, args in (("may-leak", "p q", "(cdr p)", "p p"),
                                         ("mixed-leak", "v p q", "v", "y p p")):
        fn = "keep-" + reader
        call(f"(defun {reader} ({params}) (if (eq (car p) :out) q {result}))")
        call(f"(defun {fn} (x y) (let ((p (cons x y))) ({reader} {args})))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline
            call(f"(dotimes (i 10000) ({fn} i 8))")
            time.sleep(.02)
        assert call(f"(let ((n (egcl-prim:clock 5))) ({fn} 1 8) (- (egcl-prim:clock 5) n))") == "16"
        assert call(f"(let ((p ({fn} :out 8))) (egcl-ext:gc) p)") == "(:OUT . 8)"


def check_pair_boundaries(call, work):
    def promote(fn, args):
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            call(f"(dotimes (i 10000) ({fn} {args}))")
            time.sleep(.02)
        body = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + fn.upper()))[-1]
        return [op for _, op in decode(body, work)]

    # A cold arm can expose a pair to identity hashing and mutation even
    # when its lifetime is explicitly limited to the call.
    call("(defvar *pair-keys* (make-hash-table :test #'eq))")
    call("(defun key-reader (p v q) (if v (progn (setf (gethash p *pair-keys*) (car p)) "
         "(rplaca q v) (egcl-ext:gc :full t) (let ((old (gethash q *pair-keys*))) "
         "(remhash p *pair-keys*) (values old (car p) (eq p q)))) (cdr q)))")
    call("(defun key-lend (x y v) (let ((p (cons x y))) (declare (dynamic-extent p)) "
         "(key-reader p v p)))")
    ops = promote("key-lend", "i 1 nil")
    assert not any("0x1(%rsp)" in op for op in ops)
    assert call("(let ((n (egcl-prim:clock 5))) (key-lend 1 2 nil) "
                "(- (egcl-prim:clock 5) n))") == "16"
    assert call("(let ((x (list 7)) (v (list 9))) (multiple-value-bind (old new same) "
                "(key-lend x nil v) (and same (eq old x) (eq new v))))") == "T"
    assert call("(hash-table-count *pair-keys*)") == "0"

    # Only a scalar field crosses into C. The sibling field must remain
    # rooted while the helper calls foreign code and collects.
    call('(defun field-abs (v) (when v (let ((a (egcl-ffi:foreign-call '
         '(egcl-ffi:foreign-symbol-pointer "labs") :long (quote (:long)) (list v)))) '
         '(egcl-ext:gc :full t) a)))')
    call("(defun field-reader (p q) (values (field-abs (car p)) (cdr q) (eq p q)))")
    call("(defun field-lend (x y) (declare (notinline field-reader)) "
         "(let ((p (cons x y))) (declare (dynamic-extent p)) (field-reader p p)))")
    ops = promote("field-lend", "nil i")
    assert any(op.startswith("lea ") and "0x1(%rsp)" in op for op in ops)
    assert call("(let ((n (egcl-prim:clock 5))) (field-lend nil 2) "
                "(- (egcl-prim:clock 5) n))") == "0"
    assert call("(let ((y (list 17))) (multiple-value-bind (a b same) (field-lend -42 y) "
                "(and same (eq b y) (= (car b) 17) a)))") == "42"


def check_character_copy(call):
    call("(defun span-copy (dest to src from n) "
         "(egcl-prim:copy-characters dest to src from n))")
    # Snapshot every lane before copying. Both directions can overlap and
    # the first and last machine words in a single copy can overlap too.
    call("""(defun check-span ()
      (let ((s (make-string 16)) (ref (make-string 16)))
        (dotimes (from 10)
          (dotimes (to 10)
            (dotimes (n (1+ (min 10 (- 16 (max from to)))))
              (dotimes (i 16)
                (setf (char ref i) (code-char (+ 65536 i)))
                (setf (char s i) (char ref i)))
              (unless (eq s (span-copy s to s from n)) (error "copy result"))
              (dotimes (j 16)
                (unless (char= (char s j)
                               (char ref (if (and (<= to j) (< j (+ to n)))
                                             (+ from (- j to)) j)))
                  (error "overlap"))))))
        (and (not (span-copy s -1 s 0 1)) (not (span-copy s 0 s -1 1))
             (not (span-copy s 0 s 0 -1)) (not (span-copy s 15 s 0 2))
             (not (span-copy s 0 s 15 2)) (not (span-copy s 0 nil 0 1))
             (not (span-copy 12 0 s 0 1)) (not (span-copy s 'x s 0 1))
             (not (span-copy s 0 s 0 'x))
             (not (span-copy s most-positive-fixnum s 0 8))
             (not (span-copy s 0 s most-positive-fixnum 8))
             (eq s (span-copy s 0 "abcdefgh" 0 8))
             (string= (subseq s 0 8) "abcdefgh"))))""")
    assert call("(egcl-ext:function-tier 'span-copy)") == "1"
    assert call("(check-span)") == "T"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'span-copy)") != "2":
        assert time.monotonic() < deadline
        call("(let ((s (make-string 16))) (dotimes (i 20000) "
             "(funcall (symbol-function 'span-copy) s 1 s 0 8)))")
        time.sleep(.02)
    assert call("(check-span)") == "T"
    assert call("(egcl-ext:function-tier 'span-copy)") == "2"


def check_pair_identity(call, work):
    def promote(name, params, body, args, file=False, notinline=False):
        reader, wrapper = "inspect-" + name, "construct-" + name
        decl = f"(declare (notinline {reader}))" if notinline else ""
        forms = [f"(defun {reader} ({params}) {body})",
                 f"(defun {wrapper} (x y v) {decl} (let ((p (cons x y))) ({reader} {args})))"]
        if file:
            (work / "identity.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "identity.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{wrapper})") != "2":
            assert time.monotonic() < deadline, wrapper
            call(f"(dotimes (i 10000) ({wrapper} i 2 3))")
            time.sleep(.02)
        return wrapper

    def allocated(fn):
        return call(f"(let ((start (egcl-prim:clock 5))) ({fn} 1 2 3) "
                    "(- (egcl-prim:clock 5) start))")

    def check_conditional_allocation(fn):
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + fn.upper()))[-1]
        ops = [op for _, op in decode(code, work)]
        assert not any("*0x5(%rax)" in op for op in ops)
        assert ops.index("ret") < next(i for i, op in enumerate(ops) if "0x28(%r15)" in op)

    # Only the cons itself has a known tag. A field may be any object.
    for name, body, expected in (
            ("list-guard", "(if (listp p) (if (atom q) p (car p)) q)", "(1)"),
            ("null-guard", "(if (null p) q (values (atom p) (listp q) (null q)))",
             "(NIL T NIL)"),
            ("copied-tag", "(let ((a p)) (if (atom a) q (cdr a)))", "(2)")):
        fn = promote(name, "p v q", body, "p v p", file=name == "null-guard")
        assert allocated(fn) == "0", name
        assert call(f"(multiple-value-list ({fn} 1 2 3))") == expected
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + fn.upper()))[-1]
        assert not any("0x1(%rsp)" in op or "*0x5(%rax)" in op for _, op in decode(code, work))
    fn = promote("unknown-tag", "p v q", "(if (atom (car p)) p (cdr q))", "p v p")
    assert call(f"({fn} 1 2 3)") == "(1 . 2)"
    assert call(f"({fn} '(1) 2 3)") == "2"
    call("(defun inspect-list-guard (p v q) (values p q))")
    assert call("(multiple-value-bind (a b) (construct-list-guard 4 5 nil) "
                "(egcl-ext:gc :full t) (list (eq a b) a))") == "(T (4 . 5))"

    # A self-link can be followed privately or broken before publication.
    for field, other, value in (("cdr", "car", 1), ("car", "cdr", 2)):
        fn = promote("ring-" + field, "p v q",
                     f"(setf ({field} p) q) (if v ({other} ({field} p)) "
                     f"(progn (setf ({field} p) nil) q))", "p v p", file=field == "car")
        assert call(f"({fn} 1 2 t)") == str(value)
        assert allocated(fn) == "0", fn
        assert call(f"(let ((r ({fn} 1 2 nil))) (egcl-ext:gc :full t) "
                    f"(list ({other} r) ({field} r)))") == f"({value} NIL)"
        check_conditional_allocation(fn)
        call(f"(defun inspect-ring-{field} (p v q) (values p q))")
        assert call(f"(multiple-value-bind (a b) ({fn} 4 5 t) (egcl-ext:gc :full t) "
                    "(list (eq a b) a))") == "(T (4 . 5))"

    # Escaping self-links need one cell. The other path reads through
    # the cycle privately and must not pay for that allocation.
    for field, other, value in (("cdr", "car", 1), ("car", "cdr", 2)):
        fn = promote("cycle-" + field, "p v q",
                     f"(setf ({field} p) q) (if v ({other} ({field} p)) (values p q))",
                     "p v p", file=field == "car")
        assert allocated(fn) == "0", fn
        assert call(f"({fn} 1 2 t)") == str(value)
        check_conditional_allocation(fn)
        assert call(f"(let ((n (egcl-prim:clock 5))) ({fn} 1 2 nil) "
                    "(- (egcl-prim:clock 5) n))") == "16"
        assert call(f"(let ((x (list 7))) (multiple-value-bind (p q) ({fn} x x nil) "
                    f"(egcl-ext:gc :full t) (and (eq p q) (eq ({field} p) q) "
                    f"(eq ({other} p) x))))") == "T"

    # A direct tail EQ still compares the live fields when their
    # identities cannot be decided until the call.
    fn = promote("tail-eq", "p v q", "(eq (car p) (cdr q))", "p v p", file=True)
    assert allocated(fn) == "0"
    assert call(f"(let ((x (list 1))) (list (multiple-value-list ({fn} x x nil)) "
                f"(multiple-value-list ({fn} x (list 1) nil))))") == "((T) (NIL))"
    code = list(installed((work / "profile.dump").read_bytes(),
                          "COMMON-LISP-USER::CONSTRUCT-TAIL-EQ"))[-1]
    assert not any("0x1(%rsp)" in op or "*0x5(%rax)" in op for _, op in decode(code, work))

    fn = promote("both-links", "p v q",
                 "(setf (car p) q (cdr q) p) (if v (eq (car p) (cdr q)) (values p q))",
                 "p v p")
    assert allocated(fn) == "0"
    assert call(f"({fn} 1 2 t)") == "T"
    assert call(f"(dotimes (i 100000 :pass) (multiple-value-bind (p q) ({fn} i i nil) "
                "(unless (and (eq p q) (eq (car p) q) (eq (cdr q) p)) "
                '(error "broken self-links"))))') == ":PASS"
    call("(defun inspect-both-links (p v q) (values p q))")
    assert call(f"(multiple-value-bind (a b) ({fn} 4 5 t) (egcl-ext:gc :full t) "
                "(list (eq a b) a))") == "(T (4 . 5))"

    # An unconditional escape still needs one heap cell.
    fn = promote("cycle", "p v q", "(setf (cdr p) q) (values (cdr q) p)", "p v p")
    assert allocated(fn) == "16"
    assert call(f"(multiple-value-bind (a b) ({fn} 1 2 nil) (egcl-ext:gc :full t) "
                "(list (eq a b) (eq (cdr a) b) (car a)))") == "(T T 1)"

    for name, body, expected in (
            ("aliases", "(if (eq p q) (progn (setf (cdr p) v) (values (car q) (cdr q))) "
                        "(values p q))", "(1 3)"),
            ("disjoint", "(let ((a (if (eq v q) p (cdr p)))) (values v a))", "(3 2)"),
            ("copied", "(let ((same (eq p v))) (if same p (car q)))", "(1)"),
            ("clear", "(setf (cdr p) nil) (values (eq p q) (car q) (cdr q))", "(T 1 NIL)"),
            ("literals", "(setf (car q) -77) (values (car p) #\\Z 42)", "(-77 #\\Z 42)"),
            ("limits", "(values -4611686018427387904 4611686018427387903 (eq p v))",
                       "(-4611686018427387904 4611686018427387903 NIL)"),
            ("two-writes", "(if (eq p q) (progn (setf (cdr p) (eq p q)) (setf (car q) (car p)) "
                           "(values (cdr q) (car p) (eq p v))) (values q p v))", "(T 1 NIL)"),
            ("nonnull", "(if p (values (car q) v) p)", "(1 3)")):
        fn = promote(name, "p v q", body, "p v p", file=name in ("disjoint", "clear", "two-writes"))
        assert call(f"(multiple-value-list ({fn} 1 2 3))") == expected
        assert allocated(fn) == "0", name
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + fn.upper()))[-1]
        assert not any("0x1(%rsp)" in op or "*0x5(%rax)" in op for _, op in decode(code, work))
    assert call("(let ((x (list 8))) (egcl-ext:gc :full t) "
                "(multiple-value-list (construct-clear x 2 3)))") == "(T (8) NIL)"
    call("(defun inspect-clear (p v q) (values p v q))")
    assert call("(multiple-value-bind (a v b) (construct-clear 4 5 6) "
                "(list (eq a b) v a))") == "(T 6 (4 . 5))"
    # Four writes exceed the path budget. Keep the dead arm large
    # enough to exceed the scan budget even with compact type errors.
    for name, body in (
            ("long-path", "(setf (car p) (eq p q)) " * 4 + "(car q)"),
            ("large-body", "(if (eq p q) (progn (setf (car p) t) (car q)) (progn "
                           + "(setf (cdr p) v) " * 8 + "p))")):
        fn = promote(name, "p v q", body, "p v p")
        if name == "large-body":
            ops = "(egcl.xc::core-function-operations (egcl.xc::loaded-core #'inspect-large-body))"
            assert int(call(f"(length {ops})")) > 128
        assert call(f"({fn} 1 2 3)") == "T"
        assert allocated(fn) == "16", name
    # Prove both arms, including private stores that differ across paths.
    for name, body, yes, no in (
            ("select", "(if v (values (eq p q) (car q)) (values nil (cdr p)))", "(T 1)", "(NIL 2)"),
            ("mutate", "(if v (setf (car p) 7) (setf (cdr q) 8)) (values (car q) (cdr p))",
             "(7 2)", "(1 8)"),
            ("literal-eq", "(setf (car p) 1) (if (eq v (car q)) (cdr p) v)", "(2)", "(NIL)"),
            ("truth-eq", "(if (eq v t) (cdr p) v)", "(1)", "(NIL)"),
            ("same", "(if (eq v (car p)) (values v (cdr p)) (car q))", "(1 2)", "(1)"),
            ("nested", "(if v (if (eq v (car q)) 42 43) (cdr p))", "(42)", "(2)")):
        fn = promote(name, "p v q", body, "p v p", file=name == "select")
        assert call(f"(multiple-value-list ({fn} 1 2 1))") == yes
        assert call(f"(multiple-value-list ({fn} 1 2 nil))") == no
        assert allocated(fn) == "0", name
        code = list(installed((work / "profile.dump").read_bytes(),
                              "COMMON-LISP-USER::" + fn.upper()))[-1]
        assert not any("0x1(%rsp)" in op or "*0x5(%rax)" in op for _, op in decode(code, work)), name
    assert call("(progn (egcl-ext:gc :full t) (construct-truth-eq 1 2 t))") == "2"
    assert call("(construct-nested 1 2 3)") == "43"
    assert call("(let ((y (list 9))) (egcl-ext:gc :full t) "
                "(eq y (nth-value 1 (construct-select 1 y nil))))") == "T"
    call("(defun inspect-select (p v q) (values p q))")
    assert call("(multiple-value-bind (a b) (construct-select 4 5 nil) (egcl-ext:gc :full t) "
                "(list (eq a b) a))") == "(T (4 . 5))"
    # The third runtime split exceeds the budget. An effect in a cold
    # arm also rules out scalar replacement even after a private store.
    fn = promote("deep", "p v q", "(if v (if (car p) (if (cdr q) (setf (car p) v) 4) 5) 6)",
                 "p v p")
    assert allocated(fn) == "16"
    assert call(f"({fn} 1 nil 3)") == "4"
    call("(defparameter *published-pair* nil)")
    fn = promote("cold-store", "p v q", "(if v (car p) (progn (setf (cdr p) 9) "
                 "(setq *published-pair* q) (car q)))", "p v p")
    assert allocated(fn) == "16"
    assert call(f"(progn ({fn} 1 2 nil) (egcl-ext:gc :full t) *published-pair*)") == "(1 . 9)"
    # NOTINLINE still permits borrowing the pair in both argument slots.
    fn = promote("choose", "p v q", "(if v (values (eq p q) (car q)) (values nil (cdr p)))",
                 "p v p", file=True, notinline=True)
    assert allocated(fn) == "0"
    code = list(installed((work / "profile.dump").read_bytes(),
                          "COMMON-LISP-USER::CONSTRUCT-CHOOSE"))[-1]
    assert [op.split(",")[-1] for _, op in decode(code, work)
            if op.startswith("lea ") and "0x1(%rsp)" in op] == ["%rdi", "%rdx"]
    assert call(f"(multiple-value-list ({fn} 1 2 3))") == "(T 1)"
    assert call(f"(multiple-value-list ({fn} 1 2 nil))") == "(NIL 2)"
    assert call(f"(let ((y (list 9))) (multiple-value-bind (same x) ({fn} 1 y nil) "
                "(egcl-ext:gc :full t) (and (not same) (eq x y))))") == "T"
    call("(defun inspect-choose (p v q) (values p q))")
    assert call(f"(multiple-value-bind (a b) ({fn} 4 5 nil) (egcl-ext:gc :full t) "
                "(list (eq a b) a))") == "(T (4 . 5))"
    # Only the exit that returns a copied alias needs a heap cell.
    for name, flag, body in (
            ("early", "t", "(let ((a q)) (if v (values v a) (values nil (cdr p))))"),
            ("late", "nil", "(let ((a p)) (if v (values v (car q)) (values nil a)))")):
        fn = promote(name, "p v q", body, "p v p")
        for v in ("t", "nil"):
            assert call(f"(let ((n (egcl-prim:clock 5))) ({fn} 4 5 {v}) "
                        "(- (egcl-prim:clock 5) n))") == ("16" if v == flag else "0")
        assert call(f"(let ((p (nth-value 1 ({fn} 4 5 {flag})))) "
                    "(egcl-ext:gc :full t) p)") == "(4 . 5)"
    # When the proven arm itself escapes, the reader needs a heap pair.
    fn = promote("escape", "p v q", "(if (eq p q) q v)", "p v p")
    assert allocated(fn) == "16"
    assert call(f"({fn} 1 2 3)") == "(1 . 2)"
    call("(defparameter *alias-effects* 0)")
    call("(defun inspect-aliases (p v q) (incf *alias-effects*) (values p q))")
    assert call("(multiple-value-bind (a b) (construct-aliases 5 6 7) (egcl-ext:gc :full t) "
                "(list (eq a b) a *alias-effects*))") == "(T (5 . 6) 1)"

    # Distinct caller homes can still hold the same object. The hot
    # branch must not hide the escaping path when the inputs change.
    fn = promote("unknown", "p a b", "(if (eq a b) p (car p))", "p y v")
    assert allocated(fn) == "0"
    assert call(f"(let ((x (list 8))) (let ((p ({fn} 1 x x))) (egcl-ext:gc) "
                "(list (car p) (eq (cdr p) x))))") == "(1 T)"

    # Private writes on the escaping arm must reach one shared object.
    fn = promote("partial", "p v q", "(if v (values (car p) (cdr q)) "
                 "(progn (setf (cdr p) 99) (values p (car q) q)))", "p v p", file=True)
    assert allocated(fn) == "0"
    assert call(f"(multiple-value-list ({fn} 1 2 t))") == "(1 2)"
    assert call(f"(let ((n (egcl-prim:clock 5))) ({fn} 1 2 nil) "
                "(- (egcl-prim:clock 5) n))") == "16"
    check_conditional_allocation(fn)
    assert call(f"(let ((x (list 7))) (dotimes (i 100000 :pass) "
                f"(multiple-value-bind (p v q) ({fn} x i nil) "
                "(unless (and (eq p q) (eq v x) (eq x (car q)) (= (cdr p) 99)) "
                '(error "bad materialization")))))') == ":PASS"
    assert call(f"(egcl-ext:function-tier '{fn})") == "2"
    call("(defun inspect-partial (p v q) (incf *alias-effects*) (values p v q))")
    assert call(f"(multiple-value-bind (a v b) ({fn} 1 2 t) (egcl-ext:gc :full t) "
                "(list (eq a b) a v *alias-effects*))") == "(T (1 . 2) T 2)"


def check_pair_stores(call, work):
    for field in ("car", "cdr"):
        writer = f"change-{field}"
        fn = f"update-{field}"
        forms = [f"(defun {writer} (p v q) (let ((old ({field} p))) "
                 f"(setf ({field} p) v) (values old (car q) (cdr q))))",
                 f"(defun {fn} (x y v) (let ((p (cons x y))) ({writer} p v p)))"]
        if field == "cdr":
            (work / "update.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "update.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline
            call(f"(dotimes (i 10000) ({fn} 1 2 i))")
            time.sleep(.02)
        expected = "(1 3 2)" if field == "car" else "(2 1 3)"
        assert call(f"(multiple-value-list ({fn} 1 2 3))") == expected
        allocated = call(f"(let ((n (egcl-prim:clock 5))) ({fn} 1 2 3) (- (egcl-prim:clock 5) n))")
        assert allocated == "0", (fn, allocated)
        call(f"(defun {writer} (p v q) (values p v q))")
        assert call(f"(multiple-value-bind (a v b) ({fn} 1 2 3) (egcl-ext:gc) "
                    "(list (eq a b) a v))") == "(T (1 . 2) 3)"

    # NOTINLINE, returning an alias and publishing through an external
    # cell all require a heap pair.
    for name, body in (("private", "(setf (car p) v) (car q)"),
                       ("expose", "(setf (car p) v) q"),
                       ("publish", "(setf (car v) p) (car q)")):
        writer = "write-" + name
        fn = "try-" + name
        decl = f"(declare (notinline {writer}))" if name == "private" else ""
        call(f"(defun {writer} (p v q) {body})")
        call(f"(defun {fn} (x y v) {decl} (let ((p (cons x y))) ({writer} p v p)))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline
            call(f"(let ((v (list 7))) (dotimes (i 10000) ({fn} 1 2 v)))")
            time.sleep(.02)
        assert call(f"(let ((v (list 7)) (n (egcl-prim:clock 5))) "
                    f"({fn} 1 2 v) (- (egcl-prim:clock 5) n))") == "16"
    assert call("(try-private 1 2 7)") == "7"
    assert call("(try-expose 1 2 7)") == "(7 . 2)"
    assert call("(let ((v (list 7))) (try-publish 1 2 v) (egcl-ext:gc) (car v))") == "(1 . 2)"


def check_self_reductions(call):
    for fn, op, value in (("repeated-square", "*", "-1d0"), ("repeated-double", "+", "0d0"),
                          ("self-divide", "/", "2d0"), ("self-subtract", "-", "2d0")):
        assert call(f"(defun {fn} (n x) (dotimes (i n x) (setq x ({op} x x))))") == fn.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            call(f"(dotimes (i 60) ({fn} 513 {value}))")
            time.sleep(.02)
        allocated = call(f"(let ((x {value}) (start (egcl-prim:clock 5))) "
                         f"({fn} 513 x) (- (egcl-prim:clock 5) start))")
        assert allocated == "16", (fn, allocated)
    assert call("(self-subtract 513 3d0)") == "0.0d0"
    assert call("(self-divide 513 3d0)") == "1.0d0"
    assert call("(handler-case (self-divide 1 0d0) "
                "(arithmetic-error (c) (arithmetic-error-operands c)))") == "(0.0d0 0.0d0)"
    assert call("(repeated-square 0 :keep)") == ":KEEP"
    assert call("(repeated-square 3 2d0)") == "256.0d0"
    assert call("(repeated-square 3 1/2)") == "1/256"
    assert call("(= (repeated-double 513 1d0) (ash 1 513))") == "T"
    assert call("(handler-case (repeated-double 1024 1d0) "
                "(floating-point-overflow (c) (let ((args (arithmetic-error-operands c))) "
                "(and (= (first args) (second args)) (> (first args) 1d307)))))") == "T"


def check_double_join(call):
    for fn, args, expr, inputs in (
            ("either-add", "flag x y", "(+ (if flag (+ x y) (- x y)) y)", "t 1.5d0 2d0"),
            ("integer-choice", "flag x y", "(+ (if flag (+ x y) (- x y)) y)", "t 1 2"),
            ("distinct-add", "flag x y z", "(+ (if flag (+ x y) (- x z)) y)", "t 1d0 2d0 3d0")):
        assert call(f"(defun {fn} ({args}) {expr})") == fn.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline
            assert call(f"(dotimes (i 3000) ({fn} {inputs}))") == "NIL"
            time.sleep(.02)
    for flag, answer in (("t", "5.5d0"), ("nil", "1.5d0")):
        assert call(f"(either-add {flag} 1.5d0 2d0)") == answer
        assert call(f"(let ((x 1.5d0) (y 2d0) (n (egcl-prim:clock 5))) "
                    f"(dotimes (i 10) (either-add {flag} x y)) (- (egcl-prim:clock 5) n))") == "160"
    assert call("(integer-choice nil 5 3)") == "5"
    assert call("(integer-choice t 1.5d0 2d0)") == "5.5d0"
    assert call("(either-add t 1 2)") == "5"
    assert call("(either-add nil 5 3)") == "5"
    assert call("(distinct-add t 1d0 2d0 :unused)") == "5.0d0"
    assert call("(distinct-add nil 1d0 2d0 3d0)") == "0.0d0"
    # Y is checked in the first arm only and needed after the join.
    assert call("(handler-case (distinct-add nil 1d0 :bad 2d0) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    # The inactive addition would overflow. Only the subtraction may run.
    assert call("(= (either-add nil 1d308 1d308) 1d308)") == "T"
    assert call("(handler-case (either-add t 1d308 1d308) "
                "(floating-point-overflow (c) (arithmetic-error-operation c)))") == "+"
    assert call("(handler-case (either-add nil 1d308 -1d308) "
                "(floating-point-overflow (c) (arithmetic-error-operation c)))") == "-"


def check_double_prefix(call):
    # A straight-line DEFUN keeps its implicit BLOCK landing. With a
    # heap-pair profile at the first ADD, the intermediate stays in XMM.
    for fn, args, expr, inputs in (
            ("square-plus", "x y", "(+ (* x x) y)", "1.5d0 2d0"),
            ("sum-squares", "x y", "(- (* x x) (* y y))", "1.5d0 2d0")):
        assert call(f"(defun {fn} ({args}) {expr})") == fn.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            assert call(f"(dotimes (i 3000) ({fn} {inputs}))") == "NIL"
            time.sleep(.02)
        # Only the returned double is boxed.
        assert call(f"(let ((x 1.5d0) (y 2d0) (n (egcl-prim:clock 5))) "
                    f"(dotimes (i 10) ({fn} x y)) (- (egcl-prim:clock 5) n))") == "160", fn
    assert call("(square-plus 1.5d0 2d0)") == "4.25d0"
    assert call("(sum-squares 1.5d0 2d0)") == "-1.75d0"
    assert call("(square-plus 3 4)") == "13"
    assert call("(square-plus 1/2 1.5d0)") == "1.75d0"
    assert call("(sum-squares 2 1.0)") == "3.0"
    assert call("(handler-case (square-plus 1d200 1d0) "
                "(floating-point-overflow (c) (arithmetic-error-operation c)))") == "*"
    assert call("(handler-case (square-plus 1d0 :bad) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"


def check_loop_literals(call, work):
    # Both literals are heap objects. Neither may be rebuilt on each
    # trip, even after FASL reload, promotion or a moving collection.
    (work / "constants.lisp").write_text(
        "(defun choose-constant (n) (let (x) (dotimes (i n x) "
        "(setq x (if (oddp i) -0d0 1.25d0)))))")
    assert call('(load (compile-file "constants.lisp" :verbose nil))') == "T"
    assert call("(egcl-ext:function-tier 'choose-constant)") == "1"
    for tier in (1, 2):
        if tier == 2:
            deadline = time.monotonic() + 30
            while call("(egcl-ext:function-tier 'choose-constant)") != "2":
                assert time.monotonic() < deadline
                call("(dotimes (i 60) (choose-constant 513))")
                time.sleep(.02)
        call("(progn (egcl-ext:gc) nil)")
        assert call("(choose-constant 0)") == "NIL"
        assert call("(choose-constant 513)") == "1.25d0"
        assert call("(egcl-prim:double-high (choose-constant 512))") == str(0x80000000)
        assert call("(let ((start (egcl-prim:clock 5))) (choose-constant 512) "
                    "(- (egcl-prim:clock 5) start))") == "0"


def check_literal_chunks(call, work):
    # Test both direct compilation and a FASL with an initialized local.
    (work / "chunks.lisp").write_text(
        "(defun local-growth (n) (let ((x 1d0)) (dotimes (i n x) "
        "(setq x (* (+ x 1d0) 2d0)))))")
    assert call('(load (compile-file "chunks.lisp" :verbose nil))') == "T"
    for name, body, args in (
            ("local-growth", None, ""),
            ("attenuate", "(* (+ x 2d0) 0.5d0)", " 2d0"),
            ("reflect", "(- 3d0 x)", " 1d0"),
            ("shift", "(+ (* x 1d0) 0.125d0)", " 1d0")):
        if body:
            assert call(f"(defun {name} (n x) (dotimes (i n x) (setq x {body})))") == name.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline
            call(f"(dotimes (i 60) ({name} 513{args}))")
            time.sleep(.02)
        call("(progn (egcl-ext:gc) nil)")
        for n in (0, 1, 255, 256, 257, 513):
            expected = {"local-growth": f"(float (- (* 3 (ash 1 {n})) 2) 1d0)",
                        "attenuate": "2d0", "reflect": f"{1 + n % 2}d0",
                        "shift": f"{1 + n / 8}d0"}[name]
            assert call(f"(= ({name} {n}{args}) {expected})") == "T", (name, n)
        # Initial local and final result at most. Intermediate values stay unboxed.
        result = call(f"(let* ((x 1d0) (start (egcl-prim:clock 5))) "
                      f"({name} 513{' x' if body else ''}) (- (egcl-prim:clock 5) start))")
        assert int(result) <= (16 if body else 32), (name, result)
    assert call("(attenuate 0 :untouched)") == ":UNTOUCHED"
    assert call("(reflect 3 1/2)") == "2.5d0"
    assert call("(handler-case (shift 3 :bad) (type-error (c) (type-error-datum c)))") == ":BAD"
    # A linked second operation can have effects. It must execute exactly
    # once per iteration, even if its inputs look like a scalar update.
    call("(defvar *scale-calls* 0)")
    call("(defun counted-scale (x k) (incf *scale-calls*) (/ x k))")
    call("(defun linked-scale (n x) (declare (notinline counted-scale)) "
         "(dotimes (i n x) (setq x (counted-scale (+ x 2d0) 2d0))))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'linked-scale)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 60) (linked-scale 257 2d0))")
        time.sleep(.02)
    assert call("(let ((*scale-calls* 0)) (list (linked-scale 513 2d0) *scale-calls*))") == "(2.0d0 513)"
    # The second operation fails after three polls. Replaying the iteration
    # must recover the last completed value and repeat the addition once.
    assert call("(handler-case (local-growth 1100) (floating-point-overflow (c) "
                "(let ((args (arithmetic-error-operands c))) "
                "(list (arithmetic-error-operation c) (= (first args) (* 3 (ash 1 1022))) "
                "(= (second args) 2d0)))))") == "(* T T)"
    code = list(installed((work / "profile.dump").read_bytes(),
                          "COMMON-LISP-USER::LOCAL-GROWTH"))[-1]
    ops = [op.split()[0] for _, op in decode(code, work)]
    i = ops.index("addsd")
    assert ops[i + 1] == "mulsd", ops[i:i + 3]


def check_scalar_chunks(call):
    for fn, decl, update in (
            ("repeat-add", "(declare (type fixnum n) (type double-float x y))", "(incf x y)"),
            ("repeat-sub", "", "(setq x (- x y))"),
            ("right-add", "", "(setq x (+ y x))"),
            ("right-sub", "", "(setq x (- y x))")):
        assert call(f"(defun {fn} (n x y) {decl} (dotimes (i n x) {update}))") == fn.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline
            assert call(f"(dotimes (i 60) ({fn} 513 1.5d0 2d0))") == "NIL"
            time.sleep(.02)
        for n in (-1, 0):
            assert call(f"(let ((x -0d0)) (eq x ({fn} {n} x 2d0)))") == "T"
        for n in (1, 255, 256, 257, 513):
            if fn == "right-sub":
                result = 0.5 if n % 2 else 1.5
            else:
                result = 1.5 + n * (-2 if fn == "repeat-sub" else 2)
            assert call(f"(= ({fn} {n} 1.5d0 2d0) {result}d0)") == "T"
        assert call(f"(let ((x 1.5d0) (y 2d0) (n (egcl-prim:clock 5))) "
                    f"(dotimes (i 10) ({fn} 513 x y)) (- (egcl-prim:clock 5) n))") == "160"

    assert call("(right-sub 3 15 2)") == "-13"
    assert call("(handler-case (right-sub 1 -1d308 1d308) "
                "(floating-point-overflow (c) "
                "(let ((args (arithmetic-error-operands c))) "
                "(list (arithmetic-error-operation c) (plusp (first args)) "
                "(minusp (second args))))))") == "(- T T)"
    assert call("(repeat-sub 3 15 2)") == "9"
    assert call("(repeat-sub 3 15d0 2)") == "9.0d0"
    assert call("(repeat-sub 0 :keep :unused)") == ":KEEP"
    assert call("(handler-case (repeat-sub 1 15d0 :bad) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    assert call("(handler-case (repeat-add :bad 1d0 2d0) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    # The trapped addition must report the accumulated total beyond step 256.
    assert call("(handler-case (repeat-add 300 0d0 6.25d305) "
                "(floating-point-overflow (c) "
                "(let ((args (arithmetic-error-operands c))) "
                "(list (arithmetic-error-operation c) (> (first args) 1.79d308) "
                "(= (second args) 6.25d305)))))") == "(+ T T)"
    assert call("(repeat-add 1 1d0 2d0)") == "3.0d0"


def check_double_reductions(call):
    def array(n):
        return f"(make-array {n} :element-type 'double-float :initial-element 1.5d0)"

    assert call(f"(defparameter *reduce-data* {array(513)})") == "*REDUCE-DATA*"
    for name, args, expr, step, factor in (
            ("dot", "a b", "(* (aref a i) (aref b i))", "incf", 2.25),
            ("sum", "a", "(aref a i)", "incf", 1.5),
            ("sub", "a", "(aref a i)", "decf", -1.5)):
        fn = "chunk-" + name
        assert call(f"(defun {fn} ({args}) "
                    f"(declare (type (simple-array double-float (*)) {args}) "
                    "(optimize (speed 3) (safety 1))) "
                    "(let ((s 0d0)) (declare (type double-float s)) "
                    f"(dotimes (i (length a) s) ({step} s {expr}))))") == fn.upper()
        invoke = f"({fn} v{' v' if name == 'dot' else ''})"
        # T1 must recognize a double accumulator before trying a byte sum.
        # Ten reductions allocate one boxed result each, even across polls.
        allocation = (f"(let ((v *reduce-data*) (n (egcl-prim:clock 5))) "
                      f"(dotimes (i 10) {invoke}) (- (egcl-prim:clock 5) n))")
        assert call(f"(egcl-ext:function-tier '{fn})") == "1", fn
        assert call(allocation) == "160", fn
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline
            assert call(f"(let ((v *reduce-data*)) (dotimes (i 60) {invoke}))") == "NIL"
            time.sleep(.02)
        for n in (0, 1, 255, 256, 257, 513):
            assert call(f"(let ((v {array(n)})) (= {invoke} {n * factor}d0))") == "T"
        assert call(allocation) == "160", fn

    # Recover in the second chunk with the old accumulator and failing index.
    assert call(f"(let ((v {array(300)})) "
                "(setf (aref v 257) 1d308 (aref v 258) 1d308) "
                "(list (handler-case (chunk-sum v) (floating-point-overflow (c) "
                "(list (arithmetic-error-operation c) "
                "(equal (arithmetic-error-operands c) '(1d308 1d308))))) "
                "(handler-case (chunk-dot v v) (floating-point-overflow (c) "
                "(arithmetic-error-operation c)))))") == "((+ T) *)"
    assert call(f"(handler-case (chunk-dot *reduce-data* {array(512)}) "
                "(error () :short))") == ":SHORT"


def check_access_increment(call, work):
    assert call("(defun advance-index (v i x) (setf (aref v i) x) (1+ i))") == "ADVANCE-INDEX"
    call("(defparameter *storage* (make-array 5 :initial-element 0))")
    call("(defparameter *view* (make-array 2 :displaced-to *storage* :displaced-index-offset 2))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'advance-index)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 30000) (advance-index *view* 0 1))") == "NIL"
        time.sleep(.01)
    assert call("(advance-index *view* 1 8)") == "2"
    for bad in ("-1", "2", "1/2", "(ash 1 63)"):
        assert call(f"(handler-case (advance-index *view* {bad} 9) (error () :bad))") == ":BAD"
    assert call("(equalp *storage* #(0 0 1 8 0))") == "T"
    dump = (work / "profile.dump").read_bytes()
    [body] = installed(dump, "COMMON-LISP-USER::ADVANCE-INDEX")
    rows = decode(body, work)
    # Only the increment could overflow. Displacement arithmetic is
    # checked by the array implementation when the view is constructed.
    assert not any(op.startswith("jo ") for _, op in rows), rows


def check_counted_limit(call, work):
    # No declaration or branch profile. A copied argument is still invariant.
    assert call("(defun scale-index (x) (* x 5))") == "SCALE-INDEX"
    assert call("(defun last-scaled (n) (let ((s 0)) "
                "(dotimes (i n s) (setf s (scale-index i)))))") == "LAST-SCALED"
    tier = "(egcl-ext:function-tier 'last-scaled)"
    deadline = time.monotonic() + 30
    while call(tier) != "2":
        assert time.monotonic() < deadline
        assert call("(last-scaled 200000)") == "999995"
        time.sleep(.02)
    call("(egcl-ext:events-reset)")
    assert call("(egcl-ext:events-start)") == "T"
    assert call("(last-scaled 0)") == "0"
    assert call("(last-scaled -4611686018427387905)") == "0"
    for datum in ("1.5", "1.5d0", "3/2", "-1/2"):
        assert call(f"(let ((n {datum})) (handler-case (last-scaled n) "
                    "(type-error (c) (and (eql (type-error-datum c) n) "
                    "(eq (type-error-expected-type c) 'integer)))))") == "T"
    assert call("(last-scaled 9)") == "40"
    assert call("(egcl-ext:events-stop)") == "NIL"
    events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
    assert [e["value"] for e in events if e["kind"] == "deopts-at-return"] == [1] * 5, events
    assert call(tier) == "2"
    # The primitive LOOP syntax also accepts non-integral real bounds.
    assert call("(defun steps-below (n) (let ((s 0)) (loop for i below n "
                "do (incf s) finally (return s))))") == "STEPS-BELOW"
    assert call("(list (steps-below 1.5) (steps-below 3/2) (steps-below -1/2) "
                "(steps-below 2.5d0) (steps-below 0))") == "(2 2 0 3 0)"
    dump = (work / "profile.dump").read_bytes()
    [body] = installed(dump, "COMMON-LISP-USER::LAST-SCALED")
    rows = decode(body, work)
    poll = next(pc for pc, op in rows if op.startswith("cmpb") and "0x157(%r15)" in op)
    # Rotation can put the poll at either end of the loop.
    [(header, end)] = [(int(m[1], 16), pc) for pc, op in rows
                       if (m := re.fullmatch(r"(?:jmp|jl)\s+0x([0-9a-f]+)", op))
                       and int(m[1], 16) <= poll < pc]
    [tag] = [pc for pc, op in rows if pc <= end and "test" in op and "$0x1," in op]
    assert tag < header, rows
    hot = [op for pc, op in rows if header <= pc <= end]
    assert not any(op.startswith("call") for op in hot), hot
    [mul] = [i for i, op in enumerate(hot) if op.startswith("imul") and "$0x5," in op]
    assert hot[mul + 1].startswith("jo "), hot


def check_inline_sum(call, work):
    # An AREF in the caller prevents full flattening. The checked sum
    # must keep its original arguments live until the overflow branch.
    call("(defun add-item (x y) (+ x y))")
    call("(defparameter *items* (make-array 8 :initial-element 3))")
    for fn, decl in (("sum-items", ""), ("opaque-items", "(declare (notinline add-item))")):
        call(f"(defun {fn} (n xs) {decl} (let ((s 0)) (dotimes (i n s) "
             "(setq s (add-item s (aref xs (logand i 7)))))))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{fn})") != "2":
            assert time.monotonic() < deadline, fn
            assert call(f"({fn} 200000 *items*)") == "600000"
            time.sleep(.02)
        [body] = installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::" + fn.upper())
        rows = decode(body, work)
        if decl:
            # The poll's runtime call does not count as a named call.
            assert any(op.startswith("call") and "*0x5(" in op for _, op in rows), rows
        else:
            hot = hot_iteration(rows)
            assert any(a.startswith("add ") and b.startswith("jo ")
                       for a, b in zip(hot, hot[1:])), hot
    assert call("(sum-items 0 nil)") == "0"
    assert call("(setf (aref *items* 1) -4)") == "-4"
    assert call("(sum-items 3 *items*)") == "2"
    for x, y, result in ((2**62 - 1, 1, 2**62 + 3), (-2**62, -1, -2**62 + 2),
                         ("1/2", 2, "11/2"), ("1.25d0", 3, "7.25d0")):
        assert call(f"(sum-items 3 #({x} {y} 3 0 0 0 0 0))") == str(result)
    assert call("(handler-case (sum-items 2 #(3 :bad 0 0 0 0 0 0)) "
                "(type-error (c) (type-error-datum c)))") == ":BAD"
    call("(defvar *add-count* 0)")
    call("(defun add-item (x y) (incf *add-count*) (- x y))")
    assert call("(sum-items 3 *items*)") == "-2"
    assert call("*add-count*") == "3"


def check_inline_product(call, work):
    # Both operands must survive overflow, a type miss
    # or invalidated binding. Recover at CALL using the original inputs.
    assert call("(defun ticket-cost (x y) (* x y))") == "TICKET-COST"
    assert call("(defun last-cost (n x y) (let ((s 0)) (dotimes (i n s) "
                "(setf s (ticket-cost x y)))))") == "LAST-COST"
    tier = "(egcl-ext:function-tier 'last-cost)"
    deadline = time.monotonic() + 30
    while call(tier) != "2":
        assert time.monotonic() < deadline
        assert call("(last-cost 200000 7 -3)") == "-21"
        time.sleep(.02)
    call("(egcl-ext:events-reset)")
    assert call("(egcl-ext:events-start)") == "T"
    for inputs, expected in (("4611686018427387903 2", "9223372036854775806"),
                             ("-4611686018427387904 -1", "4611686018427387904"),
                             ("1/3 27", "9"), ("2.5d0 4", "10.0d0"),
                             ("5000000000 3", "15000000000")):
        assert call(f"(last-cost 1 {inputs})") == expected
    assert call("(restart-case (handler-bind ((type-error (lambda (e) "
                "(invoke-restart 'recover (type-error-datum e))))) "
                "(last-cost 1 :bad 3)) (recover (v) v))") == ":BAD"
    assert call(tier) == "2"
    assert call("(defun ticket-cost (x y) (- x y))") == "TICKET-COST"
    assert call("(last-cost 1 7 2)") == "5"
    assert call("(egcl-ext:events-stop)") == "NIL"
    events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
    assert [e["value"] for e in events if e["kind"] == "deopts-at-return"] == [1] * 6, events
    [body] = installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::LAST-COST")
    ops = [op for _, op in decode(body, work)]
    [mul] = [i for i, op in enumerate(ops) if op.startswith("imul")]
    assert ops[mul + 1].startswith("jo "), ops
    assert not any(op.startswith("call") for op in ops[:ops.index("ret")]), ops

    # The array read belongs to the caller. Preserve its profile and
    # count each effect exactly once, even when the product overflows.
    assert call("(defun square-value (v) (* v v))") == "SQUARE-VALUE"
    assert call("(defun sum-squares (data) (let ((sum 0)) "
                "(dotimes (i (length data) sum) "
                "(incf sum (square-value (aref data i))))))") == "SUM-SQUARES"
    tier = "(egcl-ext:function-tier 'sum-squares)"
    deadline = time.monotonic() + 30
    while call(tier) != "2":
        assert time.monotonic() < deadline
        assert call("(sum-squares (make-array 30000 :initial-element 3))") == "270000"
        time.sleep(.02)
    assert call("(sum-squares #(1 2 4294967296 3))") == str(2**64 + 14)
    assert call("(sum-squares #(5 -6 7))") == "110"
    [body] = installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::SUM-SQUARES")
    assert any(op.startswith("imul") for _, op in decode(body, work))


def promote_product(call, function, args, expected):
    deadline = time.monotonic() + 30
    while call(f"(egcl-ext:function-tier '{function})") != "2":
        assert time.monotonic() < deadline
        assert call(f"({function} 100001 {args})") == expected
        time.sleep(.02)


def check_inline_retry(call, work):
    # A stable named target says nothing about the next operands. Once
    # doubles disprove the integer inline, the next T2 must accept them.
    assert call("(defun amount (x y) (* x y))") == "AMOUNT"
    assert call("(defun price-series (n x y) (let ((s 0)) (dotimes (i n s) "
                "(setf s (amount x y)))))") == "PRICE-SERIES"
    tier = "(egcl-ext:function-tier 'price-series)"

    promote_product(call, "price-series", "3 5", "15")
    call("(egcl-ext:events-reset)")
    assert call("(egcl-ext:events-start)") == "T"
    for i in range(8):
        assert call("(price-series 1 2.0d0 3.0d0)") == "6.0d0"
        assert call(tier) == ("2" if i < 7 else "1")
    promote_product(call, "price-series", "2.0d0 3.0d0", "6.0d0")
    for _ in range(12):
        assert call("(price-series 20 2.0d0 3.0d0)") == "6.0d0"
        assert call("(price-series 20 3 -5)") == "-15"
    assert call(tier) == "2"
    assert call("(egcl-ext:events-stop)") == "NIL"
    events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
    assert [e["value"] for e in events if e["kind"] == "deopts-at-return"] == [1] * 8, events
    first, retry = installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::PRICE-SERIES")
    assert any(op.startswith("imul") for _, op in decode(first, work))
    assert not any(op.startswith("imul") for _, op in decode(retry, work))
    assert call("(defun amount (x y) (- x y))") == "AMOUNT"
    assert call("(price-series 20 3 5)") == "-2"


def check_scale_retry(call, work):
    # A true recurrence can keep doubles in registers across iterations.
    assert call("(defun scale-by (x y) (* x y))") == "SCALE-BY"
    assert call("(defun rescale (n x y) (dotimes (i n x) (setf x (scale-by x y))))") == "RESCALE"
    tier = "(egcl-ext:function-tier 'rescale)"

    promote_product(call, "rescale", "3 -1", "-3")
    call("(egcl-ext:events-reset)")
    assert call("(egcl-ext:events-start)") == "T"
    for _ in range(8):
        assert call("(rescale 3 2d0 1.5d0)") == "6.75d0"
    assert call(tier) == "1"
    promote_product(call, "rescale", "2d0 -1d0", "-2.0d0")
    assert call("(rescale 100001 2d0 -1d0)") == "-2.0d0"
    assert call("(rescale 3 2d0 1.5d0)") == "6.75d0"
    assert call("(rescale 0 :zero 2d0)") == ":ZERO"
    assert call("(rescale 5 3 2)") == "96"
    assert call("(rescale 4 1/3 2)") == "16/3"
    assert call("(egcl-ext:events-stop)") == "NIL"
    events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
    assert [e["value"] for e in events if e["kind"] == "deopts-at-return"] == [1] * 8, events
    first, retry = installed((work / "profile.dump").read_bytes(), "COMMON-LISP-USER::RESCALE")
    assert any(op.startswith("imul") for _, op in decode(first, work))
    ops = [op for _, op in decode(retry, work)]
    assert any(op.startswith("mulsd") for op in ops), ops
    assert call("(defun scale-by (x y) (- x y))") == "SCALE-BY"
    assert call("(rescale 3 2d0 1.5d0)") == "-2.5d0"


def check_arithmetic_phases(call):
    # Warm a pure leaf, switch operand types twice, then mix both kinds.
    # A single miss exits this invocation. Only a sustained change should
    # retire the old entry and allow the next specialization.
    def events():
        assert call("(egcl-ext:events-stop)") == "NIL"
        return json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]

    integer = ("11 3", "19")
    double = ("11d0 3d0", "19.0d0")
    for name, first, second in (("switch-fixnum", integer, double),
                                ("switch-double", double, integer)):
        assert call(f"(defun {name} (x y) (+ (- x y) x))") == name.upper()
        tier = f"(egcl-ext:function-tier '{name})"
        phases = ((first, second), (second, first), (first, second))
        for index, ((args, answer), (other, expected)) in enumerate(phases):
            deadline = time.monotonic() + 30
            while call(tier) != "2":
                assert time.monotonic() < deadline, name
                assert call(f"(dotimes (i 24000) ({name} {args}))") == "NIL"
                time.sleep(.02)
            assert call(f"({name} {args})") == answer
            call("(egcl-ext:events-reset)")
            assert call("(egcl-ext:events-start)") == "T"
            assert call(f"({name} {other})") == expected
            assert call(tier) == "2"
            assert call(f"(dotimes (i 32) ({name} {other}))") == "NIL"
            trace = events()
            exits = [e["value"] for e in trace if e["kind"] == "deopts-at-return"]
            demotions = sum(e["kind"] == "demotion" for e in trace)
            if index == 2:
                assert not exits and not demotions and call(tier) == "2"
            else:
                assert exits == [1, 7] and demotions == 1 and call(tier) == "1", trace


def check_phase_sites(call):
    # Only S changes at first. R should keep its fixnum guard until B
    # changes too. Then even alternating types must stay in the last T2.
    assert call("(defun phase-sites (a b) (let ((s 0) (r 0)) "
                "(dotimes (i (length a) (+ s r)) "
                "(incf s (svref a i)) (incf r (svref b i)))))") == "PHASE-SITES"
    tier = "(egcl-ext:function-tier 'phase-sites)"

    def warm(args):
        deadline = time.monotonic() + 30
        while call(tier) != "2":
            assert time.monotonic() < deadline
            assert call(f"(dotimes (i 20000) (phase-sites {args}))") == "NIL"
            time.sleep(.02)

    def events():
        assert call("(egcl-ext:events-stop)") == "NIL"
        return json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]

    warm("#(1 2) #(2 3)")
    for args, result in (("#(1.5 2) #(2 3)", "8.5"), ("#(1.5 2) #(2.5 3)", "9.0")):
        call("(egcl-ext:events-reset)")
        assert call("(egcl-ext:events-start)") == "T"
        assert call(f"(let ((r nil)) (dotimes (i 16 r) "
                    f"(setq r (phase-sites {args}))))") == result
        exits = events()
        assert [e["value"] for e in exits if e["kind"] == "deopts-at-return"] == [8]
        assert sum(e["kind"] == "demotion" for e in exits) == 1
        assert call(tier) == "1"
        warm(args)
        assert call(f"(phase-sites {args})") == result

    call("(egcl-ext:events-reset)")
    assert call("(egcl-ext:events-start)") == "T"
    assert call("(dotimes (i 10000) "
                "(unless (and (= (phase-sites #(1 2) #(2 3)) 8) "
                "(= (phase-sites #(1.5 2) #(2.5 3)) 9.0)) (error \"sum\")))") == "NIL"
    assert call("(dotimes (i 20000) (phase-sites #(1 2) #(2 3)))") == "NIL"
    assert not any(e["kind"] in ("deopts-at-return", "demotion") for e in events())
    assert call(tier) == "2"


def check_backoff(call):
    def promote(name, update="incf"):
        form = (f"(defun {name} (a) (incf loop-worker::*calls*) "
                f"(let ((s 0)) (dotimes (i (length a) s) ({update} s (svref a i)))))")
        assert call(form) == name.upper()
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline
            assert call(f"(dotimes (i 20000) ({name} #(1 2 3)))") == "NIL"
            time.sleep(.01)

    # Give each miss its own fixnum profile. The first addition in a
    # pair must recover without replaying the entry effect or the prefix.
    for i, (data, result) in enumerate((
            ("#(1 2 3.5 4 5)", "15.5"),
            ("#(2 3 4 5.5 6)", "20.5"),
            ("#(4611686018427387903 0 1 5)", "4611686018427387909"),
            ("#(-4611686018427387904 0 -1 -5)", "-4611686018427387910"),
            ("#(1 2 :first :second)", ":FIRST"))):
        name = f"pair-miss-{i}"
        promote(name)
        assert call(f"(let ((loop-worker::*calls* 40) (v (copy-seq {data}))) "
                    "(egcl-ext:gc) "
                    f"(list (handler-case ({name} v) (type-error (c) (type-error-datum c))) "
                    f"loop-worker::*calls*))") == f"({result} 41)", name

    promote("pair-subtract", "decf")
    assert call("(pair-subtract #(1 2 3 4))") == "-10"
    assert call("(pair-subtract #(0 0 -4611686018427387904 3))") == "4611686018427387901"

    promote("change-input")
    promote("stable-input")
    assert call("(defparameter *old-input* #'change-input)") == "*OLD-INPUT*"
    # Replace the binding while keeping the first specialized body alive.
    promote("change-input")
    call("(egcl-ext:events-reset)")
    assert call("(egcl-ext:events-start)") == "T"
    assert call("(funcall *old-input* #(1 2.5 4))") == "7.5"
    assert call("(egcl-ext:function-tier *old-input*)") == "2"
    assert call("(let ((loop-worker::*calls* 0) (s 0)) "
                "(dotimes (i 304) (setq s (funcall *old-input* #(1 2.5 4)))) "
                "(list s loop-worker::*calls*))") == "(7.5 304)"
    assert call("(egcl-ext:events-stop)") == "NIL"
    events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
    assert [e["value"] for e in events if e["kind"] == "deopts-at-return"] == [1, 7]
    assert sum(e["kind"] == "demotion" for e in events) == 1
    assert call("(egcl-ext:function-tier *old-input*)") == "1"
    assert call("(egcl-ext:function-tier 'change-input)") == "2"
    assert call("(egcl-ext:function-tier 'stable-input)") == "2"
    # Entry guard failures have the same budget as arithmetic misses.
    assert call("(dotimes (i 16) (change-input nil))") == "NIL"
    assert call("(egcl-ext:function-tier 'change-input)") == "1"
    assert call("(stable-input #(1 2 3))") == "6"
    assert call("(egcl-ext:function-tier 'stable-input)") == "2"

    # T1 heat restarts at demotion, while lifetime diagnostics survive.
    before = int(call("(egcl-ext:function-invoke-count 'stable-input)"))
    assert call("(dotimes (i 32) (stable-input #(1 2.5 4)))") == "NIL"
    assert int(call("(egcl-ext:function-invoke-count 'stable-input)")) >= before
    assert call("(egcl-ext:function-tier 'stable-input)") == "1"
    # A failed entry guard is not repairable by generic arithmetic.
    assert call("(dotimes (i 20000) (change-input nil))") == "NIL"
    time.sleep(.1)
    assert call("(egcl-ext:function-tier 'change-input)") == "1"
    assert call("(egcl-ext:function-tier 'stable-input)") == "1"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'stable-input)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 20000) (stable-input #(1 2.5 4)))") == "NIL"
        time.sleep(.02)
    call("(egcl-ext:events-reset)")
    assert call("(egcl-ext:events-start)") == "T"
    assert call("(let ((loop-worker::*calls* 0) (s 0)) "
                "(dotimes (i 2000) (setq s (stable-input #(1 2.5 4)))) "
                "(list s loop-worker::*calls*))") == "(7.5 2000)"
    assert call("(stable-input #(4611686018427387903 1))") == "4611686018427387904"
    assert call("(egcl-ext:events-stop)") == "NIL"
    events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
    assert not any(e["kind"] in ("deopts-at-return", "demotion") for e in events)
    assert call("(egcl-ext:function-tier 'stable-input)") == "2"
    assert call("(egcl-ext:function-tier 'change-input)") == "1"
    # Use the generic T1 result as an independent bit-level oracle.
    for n in (0, 1, -1, 16777217, -16777219, (1 << 62) - 1, -(1 << 62)):
        for operands in (f"{n} 0.5", f"-0.5 {n}"):
            assert call(f"(let ((v #({operands}))) "
                        "(= (egcl-prim:single-bits (stable-input v)) "
                        "(egcl-prim:single-bits (change-input v))))") == "T"
    assert call("(stable-input #(1 2.5d0 4))") == "7.5d0"
    assert call("(stable-input #(1 2.5 3.5))") == "7.0"
    assert call("(handler-case (stable-input (vector 1 (egcl-prim:bits-single #x7f800001))) "
                "(floating-point-invalid-operation (c) (arithmetic-error-operation c)))") == "+"
    assert call("(egcl-ext:function-tier 'stable-input)") == "2"
    assert call("(let ((old (egcl-ext:float-traps))) "
                "(unwind-protect (progn (egcl-ext:set-float-traps nil) "
                "(egcl-prim:single-bits (stable-input "
                "(vector 1 (egcl-prim:bits-single #x7f800001))))) "
                "(egcl-ext:set-float-traps old)))") == str(0x7fc00001)
    assert call("(egcl-ext:float-traps)") == "(:INVALID :DIVIDE-BY-ZERO :OVERFLOW)"
    assert call("(egcl-prim:single-bits (stable-input "
                "(vector 0 (egcl-prim:bits-single 1))))") == "1"
    # Even a maximum fixnum cannot push the largest finite single to infinity.
    for bits, n in ((0x7f7fffff, (1 << 62) - 1), (0xff7fffff, -(1 << 62)),
                    (0x7f800000, 1), (0xff800000, -1), (0x7fc00001, 1)):
        single = f"(egcl-prim:bits-single {bits})"
        for pair in (f"{n} {single}", f"{single} {n}"):
            assert call(f"(egcl-prim:single-bits (stable-input (vector {pair})))") == str(bits)
    # The retry still checks layout, but cannot schedule another retry.
    assert call("(dotimes (i 20000) (stable-input nil))") == "NIL"
    time.sleep(.1)
    assert call("(egcl-ext:function-tier 'stable-input)") == "1"


def warm_linked_reader(call, work):
    reader = "loop-worker::reader-record-item"
    assert call("(defparameter *row* (loop-worker::make-reader-record :item 42))") == "*ROW*"
    for fn in ("read-item", "read-item-indirect"):
        caller = "loop-worker::" + fn
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{caller})") != "2":
            assert time.monotonic() < deadline
            assert call(f"(dotimes (i 20000) ({caller} *row*))") == "NIL"
            time.sleep(.01)
        assert call(f"({caller} *row*)") == "(42)"
        [code] = installed((work / "reader.dump").read_bytes(), caller.upper())
        # Only the direct caller may compare the original callable and
        # guard a layout load from the first argument register.
        ops = [op for _, op in decode(code, work)]
        assert any(op.startswith("cmpl") and "-0x5(%rdi)" in op for op in ops) == (fn == "read-item"), ops
        assert any("0xb(%rdi),%rax" in op for op in ops) == (fn == "read-item"), ops
    assert call(f"(setf ({reader} *row*) 71)") == "71"
    assert call("(loop-worker::read-item *row*)") == "(71)"
    assert call(f"(defparameter *old-reader* #'{reader})") == "*OLD-READER*"
    assert call(f"(progn (setf (fdefinition '{reader}) "
                "(lambda (x) (declare (ignore x)) (values 99 3))) :changed)") == ":CHANGED"
    assert call("(loop-worker::read-item *row*)") == "(99)"
    assert call("(egcl-ext:function-tier 'loop-worker::read-item)") == "2"
    assert call(f"(progn (setf (fdefinition '{reader}) *old-reader*) :restored)") == ":RESTORED"
    assert call("(loop-worker::read-item *row*)") == "(71)"


def check_reader_layouts(call, work):
    call("(defparameter *other-row* (loop-worker::make-reader-record :pad 8 :item 9))")
    for fn, args, checks, expected in (("read-both", "*row*", 1, "(NIL 71)"),
                                       ("read-separate", "*row* *row*", 2, "(NIL 71)"),
                                       ("sum-row", "*other-row*", 1, "17")):
        caller = "loop-worker::" + fn
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{caller})") != "2":
            assert time.monotonic() < deadline, fn
            assert call(f"(dotimes (i 20000) ({caller} {args}))") == "NIL"
            time.sleep(.01)
        assert call(f"({caller} {args})") == expected
        [code] = installed((work / "reader.dump").read_bytes(), caller.upper())
        ops = [op for _, op in decode(code, work)]
        assert sum(op.startswith("cmpl") and "-0x5(" in op for op in ops) == checks, ops

    # Check two independent groups, one in an extended argument register
    # and one on the stack. A miss on either must restore all T1 inputs.
    wide = "loop-worker::read-wide"
    args = "11 2 3 4 *row* 6 *other-row*"
    deadline = time.monotonic() + 30
    while call(f"(egcl-ext:function-tier '{wide})") != "2":
        assert time.monotonic() < deadline
        assert call(f"(dotimes (i 20000) ({wide} {args}))") == "NIL"
        time.sleep(.01)
    assert call(f"(multiple-value-list ({wide} {args}))") == "(11 NIL 9 71 8)"
    [code] = installed((work / "reader.dump").read_bytes(), wide.upper())
    ops = [op for _, op in decode(code, work)]
    assert sum(op.startswith("cmpl") and "-0x5(" in op for op in ops) == 2, ops
    for bad in (args.replace("*row*", "42"), args.replace("*other-row*", "42")):
        assert call(f"(handler-case ({wide} {bad}) "
                    "(type-error (c) (eq 42 (type-error-datum c))))") == "T"

    # The first call can still go through the original mapped slow path.
    # Move its argument, mutate the second field and read it afterwards.
    pad = "loop-worker::reader-record-pad"
    item = "loop-worker::reader-record-item"
    call(f"(defparameter *old-pad* #'{pad})")
    call(f"(progn (setf (fdefinition '{pad}) (lambda (x) (egcl-ext:gc :full t) "
         f"(setf ({item} x) 82) 31)) :changed)")
    assert call("(loop-worker::read-both *row*)") == "(31 82)"
    call(f"(progn (setf (fdefinition '{pad}) *old-pad*) :restored)")
    call(f"(progn (setf (fdefinition '{item}) (lambda (x) (declare (ignore x)) 17)) :changed)")
    assert call("(loop-worker::read-both *row*)") == "(NIL 17)"
    call(f"(progn (setf (fdefinition '{item}) *old-reader*) :restored)")
    for args in ("42", "(loop-worker::make-other-record :item 17)"):
        assert call(f"(let ((x {args})) (handler-case (loop-worker::read-both x) "
                    "(type-error (c) (eq x (type-error-datum c)))))") == "T"
    assert call("(loop-worker::read-both *row*)") == "(NIL 82)"


def check_reader_root(call, work):
    reader = "loop-worker::reader-record-item"
    call("(defparameter *reader-values* (vector (list 42)))")
    call(f"(defun retained-arg (x v) (let* ((before (svref v 0)) (item ({reader} x))) "
         "(values before item)))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'retained-arg)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 30000) (retained-arg *row* *reader-values*))") == "NIL"
        time.sleep(.01)
    form = "(multiple-value-list (retained-arg *row* *reader-values*))"
    assert call(form) == "((42) 82)"
    [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::RETAINED-ARG")
    rows = decode(code, work)
    field = next(i for i, (_, op) in enumerate(rows) if "0xb(%rdi),%rax" in op)
    jump = rows[field + 1][1].split()
    assert jump[0] == "jmp", rows
    slow = [op for pc, op in rows[field + 2:] if pc < int(jump[1], 16)]
    # The hit skips both the store and the matching reload around CALL.
    save = re.fullmatch(r"mov\s+(%\w+),(-0x\w+\(%rbp\))", slow[0])
    assert save and any(op.startswith("call") for op in slow), slow
    reg, slot = save.groups()
    assert slow[-1].split() == ["mov", f"{slot},{reg}"], slow
    # Drop the only other reference to a fresh cons before collecting.
    call("(progn (setf (svref *reader-values* 0) (list 123)) :ok)")
    call(f"(progn (setf (fdefinition '{reader}) (lambda (x) (declare (ignore x)) "
         "(setf (svref *reader-values* 0) nil) (egcl-ext:gc :full t) (values 99 100))) :ok)")
    assert call(form) == "((123) 99)"
    assert call("(svref *reader-values* 0)") == "NIL"
    call(f"(progn (setf (fdefinition '{reader}) *old-reader*) :ok)")
    assert call(form) == "(NIL 82)"
    assert call("(egcl-ext:function-tier 'retained-arg)") == "2"


def check_imported_readers(call, work):
    pad = "loop-worker::reader-record-pad"
    item = "loop-worker::reader-record-item"
    body = f"(x) (+ ({pad} x) ({item} x))"
    call(f"(defun repl-sum {body})")
    call(f"(defun indirect-sum (x) (declare (notinline {pad} {item})) (+ ({pad} x) ({item} x)))")
    (work / "imported.lisp").write_text(f"(defun fasl-sum {body})")
    assert call('(progn (load (compile-file "imported.lisp" :verbose nil)) :ready)') == ":READY"
    for name in ("repl-sum", "fasl-sum", "indirect-sum"):
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 50000) ({name} *other-row*))") == "NIL"
            time.sleep(.01)
        assert call(f"({name} *other-row*)") == "17"
        [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::" + name.upper())
        ops = [op for _, op in decode(code, work)]
        direct = name != "indirect-sum"
        assert sum(op.startswith("cmpl") and "-0x5(" in op for op in ops) == int(direct), ops
        assert sum(op.startswith("movabs") and "%r11" in op for op in ops) == 2 * direct, ops

    # An imported reader may be replaced after compilation. The first
    # replacement collects and changes the field read by the second.
    call(f"(progn (setf (fdefinition '{pad}) (lambda (x) (egcl-ext:gc :full t) "
         f"(setf ({item} x) 27) 31)) :changed)")
    for name in ("repl-sum", "fasl-sum"):
        assert call(f"({name} *other-row*)") == "58"
    call(f"(progn (setf (fdefinition '{pad}) *old-pad*) :restored)")
    for name in ("repl-sum", "fasl-sum"):
        assert call(f"({name} *other-row*)") == "35"
    # A rejected receiver must resume before the first call. Redefined
    # readers can accept objects which fail the original layout check.
    call(f"(progn (setf (fdefinition '{pad}) (lambda (x) (+ 1 x)) "
         f"(fdefinition '{item}) (lambda (x) (+ 2 x))) :changed)")
    for name in ("repl-sum", "fasl-sum"):
        assert call(f"({name} 42)") == "87"
    call(f"(progn (setf (fdefinition '{pad}) *old-pad* "
         f"(fdefinition '{item}) *old-reader*) :restored)")
    for name in ("repl-sum", "fasl-sum"):
        for obj in ("42", "(loop-worker::make-other-record :item 9)"):
            assert call(f"(let ((x {obj})) (handler-case ({name} x) "
                        "(type-error (c) (eq x (type-error-datum c)))))") == "T"


def check_dynamic_readers(call, work):
    # Force FASL relocation. The compiler process assigned its first
    # dynamic layout to disk-row, which now belongs to a different type.
    (work / "dynamic.lisp").write_text(
        "(defstruct disk-row a b)\n(defun disk-sum (x) (+ (disk-row-a x) (disk-row-b x)))\n")
    compiled = subprocess.run([binary, "--no-init", "--eval", '(compile-file "dynamic.lisp")'],
                              cwd=work, capture_output=True, text=True, timeout=30,
                              env=dict(PATH="/nonexistent", HOME=str(work)))
    assert compiled.returncode == 0, compiled.stderr[-300:]
    call("(defstruct ram-row a b)")
    call("(defun ram-sum (x) (+ (ram-row-a x) (ram-row-b x)))")
    call("(defun ram-indirect (x) (declare (notinline ram-row-a)) (ram-row-a x))")
    call("(defstruct raw-row (a 0d0 :type double-float))")
    call("(defun raw-read (x) (raw-row-a x))")
    call("(defun extra-effect (x) (print x) (ram-row-a x))")
    call("(defun effect-read (x) (extra-effect x))")
    for name in ("ram-indirect", "raw-read", "effect-read"):
        assert call(f"(multiple-value-bind (core pools) (egcl.xc::loaded-core #'{name}) "
                    "(null (egcl.xc::helper-reader-imports core pools)))") == "T"
    assert call('(load "dynamic.fasl")') == "T"
    for prefix, other in (("ram", "disk"), ("disk", "ram")):
        row, name = prefix + "-row", prefix + "-sum"
        call(f"(defparameter *sample* (make-{row} :a 8 :b 9))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 50000) ({name} *sample*))") == "NIL"
            time.sleep(.01)
        assert call(f"({name} *sample*)") == "17"
        [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::" + name.upper())
        ops = [op for _, op in decode(code, work)]
        assert sum(op.startswith("cmpl") and "-0x5(" in op for op in ops) == 1, ops
        assert sum(op.startswith("movabs") and "%r11" in op for op in ops) == 2, ops
        call(f"(defstruct ({prefix}-child (:include {row})) extra)")
        assert call(f"({name} (make-{prefix}-child :a 3 :b 4))") == "7"
        assert call(f"(let ((x (make-{other}-row :a 6 :b 7))) "
                    f"(handler-case ({name} x) (type-error (c) (eq (type-error-datum c) x))))") == "T"
        call(f"(defparameter *original* #'{row}-a)")
        call(f"(progn (setf (fdefinition '{row}-a) (lambda (x) (egcl-ext:gc :full t) "
             f"(setf ({row}-b x) 19) 30)) :changed)")
        assert call(f"({name} *sample*)") == "49"
        call(f"(progn (setf (fdefinition '{row}-a) *original*) :restored)")
        assert call(f"({name} *sample*)") == "27"


def check_optional_readers(call, work):
    call("(defparameter *default-count* 0)")
    call("(defstruct optional-row x y)")
    call("(defparameter *record* (make-optional-row :x 4 :y 8))")
    for name, prefix, args in (("row-reg", "", ""), ("row-stack", "a b c d e f ", "1 2 3 4 5 6 ")):
        call(f"(defun {name} ({prefix}r &optional (v (progn (egcl-ext:gc :full t) "
             "(incf *default-count*)) supplied)) "
             "(values (optional-row-x r) (optional-row-y r) v supplied))")
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 50000) ({name} {args}*record* nil))") == "NIL"
            time.sleep(.01)
        [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::" + name.upper())
        ops = [op for _, op in decode(code, work)]
        assert sum(op.startswith("cmpl") and "-0x5(" in op for op in ops) == 1, ops
        assert call("*default-count*") == "0"
        assert call(f"(multiple-value-list ({name} {args}*record* nil))") == "(4 8 NIL T)"
        assert call(f"(multiple-value-list ({name} {args}*record*))") == "(4 8 1 NIL)"
        # Entry deoptimization must run an omitted default exactly once
        # and must leave an explicitly supplied NIL alone.
        for suffix, count in (("", "2"), (" nil", "2")):
            assert call(f"(handler-case ({name} {args}42{suffix}) "
                        "(type-error (c) (eq 42 (type-error-datum c))))") == "T"
            assert call("*default-count*") == count
        call("(setf *default-count* 0)")


def check_linked_optionals(call):
    # Both functions come from the saved image. Promote with all arguments
    # present, then change arity without rebuilding or replaying a default.
    step = "loop-worker::optional-step"
    stack = "loop-worker::optional-stack"
    for name, args in ((step, "i 3"), (stack, "1 2 3 4 5 6 i")):
        tier = f"(egcl-ext:function-tier '{name})"
        assert call(tier) == "1"
        deadline = time.monotonic() + 30
        while call(tier) != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 100000) ({name} {args}))") == "NIL"
            time.sleep(.01)
    assert call("loop-worker::*optional-defaults*") == "0"
    assert call(f"(multiple-value-list ({step} 10))") == "(11 NIL)"
    assert call(f"(multiple-value-list ({step} 10 2))") == "(12 T)"
    assert call(f"(multiple-value-list ({step} 1/2 2))") == "(5/2 T)"
    assert call("loop-worker::*optional-defaults*") == "1"
    assert call(f"(multiple-value-list ({stack} 1 2 3 4 5 6))") == "(1 NIL)"
    assert call(f"(multiple-value-list ({stack} 1 2 3 4 5 6 nil))") == "(NIL T)"
    assert call(f"(multiple-value-list ({stack} 1 2 3 4 5 6 7))") == "(7 T)"


def check_forwarders(call, work):
    wrapper = "loop-worker::forward-item"
    reader = "loop-worker::reader-record-item"
    call("(defparameter *dispatch* (loop-worker::make-reader-record :item "
         "(lambda (k row d) (declare (ignore row)) (or d k))))")
    call(f"(defun repl-forward (k row) ({wrapper} k row 55))")
    call(f"(defun saved-forward (k row) (multiple-value-list ({wrapper} k row)))")
    call(f"(defun indirect-forward (k row) (declare (notinline {wrapper})) ({wrapper} k row))")
    (work / "forward.lisp").write_text(f"(defun disk-forward (k row) ({wrapper} k row))")
    assert call('(progn (load (compile-file "forward.lisp" :verbose nil)) :ready)') == ":READY"
    names = ("loop-worker::linked-forward", "repl-forward", "disk-forward", "indirect-forward")
    for name in (*names, "saved-forward"):
        deadline = time.monotonic() + 30
        while call(f"(egcl-ext:function-tier '{name})") != "2":
            assert time.monotonic() < deadline, name
            assert call(f"(dotimes (i 30000) ({name} i *dispatch*))") == "NIL"
            time.sleep(.01)
        expected = {"repl-forward": "55", "saved-forward": "(42)"}.get(name, "42")
        assert call(f"({name} 42 *dispatch*)") == expected
        label = name if "::" in name else "common-lisp-user::" + name
        [code] = installed((work / "reader.dump").read_bytes(), label.upper())
        ops = [op for _, op in decode(code, work)]
        assert any("cmpl" in op and "-0x5(%rsi)" in op for op in ops) == (
            name != "indirect-forward"), (name, ops)

    # Change the field, then the reader, then the entire wrapper.
    call(f"(progn (setf ({reader} *dispatch*) (lambda (k r d) "
         "(declare (ignore r d)) (egcl-ext:gc :full t) (values (1+ k) 8 9 10 11))) :ok)")
    for name in names:
        assert call(f"(multiple-value-list ({name} 42 *dispatch*))") == "(43 8 9 10 11)"
        assert call(f"(handler-case ({name} 42 0) (type-error () :miss))") == ":MISS"
    assert call("(saved-forward 42 *dispatch*)") == "(43 8 9 10 11)"
    # FUNCALL also accepts a symbol. A non-callable tag must miss before
    # replacing the argument count or filling the absent default.
    call("(defun symbol-target (k r d) (declare (ignore r)) (list k d))")
    assert call(f"(setf ({reader} *dispatch*) 'symbol-target)") == "SYMBOL-TARGET"
    for name in names:
        expected = "(42 55)" if name == "repl-forward" else "(42 NIL)"
        assert call(f"({name} 42 *dispatch*)") == expected
    for target, body, expected in [
            (reader, "(lambda (r) (declare (ignore r)) (lambda (a b c) "
                     "(declare (ignore a b c)) 71))", "71"),
            (wrapper, "(lambda (&rest args) (declare (ignore args)) 82)", "82")]:
        call(f"(defparameter *old-target* #'{target})")
        assert call(f"(progn (setf (fdefinition '{target}) {body}) :ok)") == ":OK"
        for name in names:
            assert call(f"({name} 42 *dispatch*)") == expected, (name, target)
        assert call(f"(progn (setf (fdefinition '{target}) *old-target*) :ok)") == ":OK"


def check_immediate_shifts(call, work):
    # Keep exercising the same promoted body after a bignum miss.
    call("(defun shift-literal (x) (ash x -10))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'shift-literal)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 30000) (shift-literal i))") == "NIL"
        time.sleep(.01)
    for x in (-1025, 1 << 91, -(1 << 91), -1, 0, 1024):
        assert call(f"(shift-literal {x})") == str(x >> 10)
    assert call("(egcl-ext:function-tier 'shift-literal)") == "2"
    [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::SHIFT-LITERAL")
    ops = [op for _, op in decode(code, work)]
    assert any(op.startswith("sar") and "$0xa," in op for op in ops), ops
    assert not any(op.startswith("sar") and "%cl," in op for op in ops), ops


def check_immediate_mask(call, work):
    call("(defun mask-literal (x) (logand x 1023))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'mask-literal)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 30000) (mask-literal i))") == "NIL"
        time.sleep(.01)
    for x in (-1, (1 << 91) + 17, -(1 << 91) - 17, 1024):
        assert call(f"(mask-literal {x})") == str(x & 1023)
    assert call("(egcl-ext:function-tier 'mask-literal)") == "2"
    [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::MASK-LITERAL")
    ops = [op for _, op in decode(code, work)]
    assert any(op.startswith("and") and "$0x7fe," in op for op in ops), ops


def check_power_mod(call, work):
    call("(defun power-mod (x) (mod x 1024))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'power-mod)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 30000) (power-mod i))") == "NIL"
        time.sleep(.01)
    [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::POWER-MOD")
    ops = [op for _, op in decode(code, work)]
    assert any(op.startswith("and") and "$0x7fe," in op for op in ops), ops
    for x in (-1025, -1, 0, 1024, -(1 << 62), (1 << 62) - 1, (1 << 90) + 3, -(1 << 90) - 3):
        assert call(f"(power-mod {x})") == str(x % 1024)
    assert call("(power-mod -3/2)") == "2045/2"
    assert call("(= (power-mod -2.5d0) 1021.5d0)") == "T"
    assert call("(handler-case (power-mod :bad) (type-error (c) (type-error-datum c)))") == ":BAD"
    assert call("(power-mod -1)") == "1023"

    # Overflow before MOD must preserve the exact dividend across recovery.
    (work / "wrap.lisp").write_text("(defun wrap-next (x) (mod (1+ x) 1024))")
    assert call('(load (compile-file "wrap.lisp" :verbose nil))') == "T"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'wrap-next)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 30000) (wrap-next i))") == "NIL"
        time.sleep(.01)
    assert call("(wrap-next most-positive-fixnum)") == "0"
    assert call("(wrap-next -2)") == "1023"


def check_masked_index(call, work):
    call("(defun masked-index (v x) (svref v (logand x 7)))")
    call("(defparameter *octet-ids* #(0 1 2 3 4 5 6 7))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'masked-index)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 30000) (masked-index *octet-ids* i))") == "NIL"
        time.sleep(.01)
    for x in (-1, (1 << 91) + 5, -(1 << 91) - 5, 0):
        assert call(f"(masked-index *octet-ids* {x})") == str(x & 7)
    assert call("(handler-case (masked-index #(0) 7) (error () :bounds))") == ":BOUNDS"
    [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::MASKED-INDEX")
    ops = [op for _, op in decode(code, work)]
    mask = next(i for i, op in enumerate(ops) if op.startswith("and") and "$0xe," in op)
    bounds = next(i for i in range(mask, len(ops)) if ops[i].startswith("jae"))
    assert not any("test" in op and "$0x1," in op for op in ops[mask:bounds]), ops


def check_call_prefix(call, work):
    call("(defun prefix-target (a b c) (+ a b c))")
    call("(defun prefix-user (a b) (declare (notinline prefix-target)) "
         "(1+ (prefix-target (1+ a) b -1)))")
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'prefix-user)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 30000) (prefix-user i 3))") == "NIL"
        time.sleep(.01)
    assert call("(prefix-user 4 2)") == "7"
    [code] = installed((work / "reader.dump").read_bytes(), "COMMON-LISP-USER::PREFIX-USER")
    ops = [op for _, op in decode(code, work)]
    end = next(i for i, op in enumerate(ops) if op.startswith("call"))
    # No frame traffic between the checked addition and the call.
    # The last argument materializes directly in RDX.
    start = next(i for i in range(end) if ops[i].startswith("jo"))
    assert any("$0xfffffffffffffffe,%rdx" in op for op in ops[start:end]), ops
    assert not any("(%rbp)" in op for op in ops[start:end]), ops
    # Make argument order observable across redefinition and a moving collection.
    call("(defun prefix-target (a b c) (egcl-ext:gc :full t) (+ (* a 100) (* b 10) c))")
    assert call("(prefix-user 4 2)") == "520"


def check_fasl_recovery(call):
    # PROBE.FASL was built without a worker. Rebind the name after
    # promotion. A miss must resume the saved callable's own T1.
    assert call('(load "probe.fasl")') == "T"
    deadline = time.monotonic() + 30
    while call("(egcl-ext:function-tier 'probe-vector)") != "2":
        assert time.monotonic() < deadline
        assert call("(dotimes (i 20000) (probe-vector #(1 2 3)))") == "NIL"
        time.sleep(.01)
    call("(defparameter *saved-probe* #'probe-vector)")
    assert call("(defun probe-vector (a) (declare (ignore a)) :replacement)") == "PROBE-VECTOR"
    assert call("(progn (egcl-ext:gc :full t) (egcl-ext:function-tier *saved-probe*))") == "2"
    call("(egcl-ext:events-reset)")
    assert call("(egcl-ext:events-start)") == "T"
    for data, expected in [("1 2 3.5 4", "10.5"), ("4611686018427387903 0 1 2", "4611686018427387906")]:
        assert call("(let ((loop-worker::*calls* 0)) "
                    f"(list (funcall *saved-probe* #({data})) loop-worker::*calls*))") == f"({expected} 1)"
    assert call("(egcl-ext:events-stop)") == "NIL"
    events = json.loads(json.loads(call("(egcl-ext:events-json nil)")))["events"]
    assert sum(e["value"] for e in events if e["kind"] == "deopts-at-return") == 2, events
    assert call("(probe-vector #(1 2 3))") == ":REPLACEMENT"


def check_linked_reader(work):
    env = dict(PATH="/nonexistent", HOME=str(work), EGCL_AUTO_T2="background",
               EGCL_PERF_JITDUMP="reader.dump")
    diagnostics = Diagnostics(binary, "reader", env)
    (work / "reader.dump").unlink(missing_ok=True)
    with subprocess.Popen([binary], cwd=work, env=env, stdin=-1, stdout=-1,
                          stderr=-1, text=True) as proc:
        def call(form):
            print(form, file=proc.stdin, flush=True)
            assert select.select([proc.stdout], [], [], 15)[0], form
            return proc.stdout.readline().strip()

        def check_errors(tier):
            # A same-sized foreign layout must miss even at the right offset.
            # A fixnum must miss before any load. Both must reach Lisp.
            for fn in ("read-item", "read-item-indirect"):
                assert call(f"(egcl-ext:function-tier 'loop-worker::{fn})") == tier
                for obj in ("42", "(loop-worker::make-other-record :item 17)"):
                    result = call(f"(let ((x {obj})) "
                                  f"(handler-case (loop-worker::{fn} x) "
                                  "(type-error (c) (and (eq x (type-error-datum c)) "
                                  "(eq 'loop-worker::reader-record (type-error-expected-type c))))))")
                    assert result == "T", (tier, fn, obj, result)

        try:
            check_fasl_recovery(call)
            diagnostics.checkpoint(proc, "01-recovery")
            check_errors("1")
            warm_linked_reader(call, work)
            check_errors("2")
            assert call("(loop-worker::read-item *row*)") == "(71)"
            check_reader_layouts(call, work)
            check_reader_root(call, work)
            check_imported_readers(call, work)
            check_dynamic_readers(call, work)
            diagnostics.checkpoint(proc, "02-readers")
            check_optional_readers(call, work)
            check_linked_optionals(call)
            diagnostics.checkpoint(proc, "03-optionals")
            check_forwarders(call, work)
            check_immediate_shifts(call, work)
            check_immediate_mask(call, work)
            check_power_mod(call, work)
            check_masked_index(call, work)
            check_call_prefix(call, work)
            diagnostics.capture(proc, "shutdown")
            out, err = proc.communicate(":quit\n", timeout=15)
            assert proc.returncode == 0, (out, err[-300:])
        except BaseException:
            diagnostics.capture(proc, "failure")
            raise
        finally:
            if proc.poll() is None:
                proc.kill()


def check_sampling(work):
    source = ("(defun probe-vector (a) (incf loop-worker::*calls*) (let ((s 0)) "
              "(dotimes (i (length a) s) (incf s (svref a i)))))")
    path = work / "probe.lisp"
    path.write_text(source)
    # A file compiled without a worker can be loaded by a different session.
    for mode, form in [("", source + '\n(compile-file "probe.lisp")'),
                       ("background", source), ("adaptive", '(load "probe.fasl")')]:
        dump = work / (mode + "-t1.dump")
        env = dict(PATH="/nonexistent", HOME=str(work), EGCL_PERF_JITDUMP=str(dump))
        if mode:
            env["EGCL_AUTO_T2"] = mode
        result = subprocess.run([binary], cwd=work, env=env, timeout=30, check=True,
                                input=form + "\n(probe-vector #(1 2 3))\n",
                                text=True, capture_output=True)
        assert result.stdout.splitlines()[-1] == "6", result.stdout
        [body] = installed(dump.read_bytes(), "COMMON-LISP-USER::PROBE-VECTOR", "T1")
        gate = bytes.fromhex("41 81 3b 00 40 00 00 73 05 e8")
        assert body.count(gate) == int(bool(mode)), mode
        if not mode:
            path.unlink()


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    check_sampling(work)
    check_linked_reader(work)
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
