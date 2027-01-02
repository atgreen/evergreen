# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the plain Linux bundle with selective saved library promotion."""
from pathlib import Path
import argparse
import mmap
import platform
import re
import select
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--saved", "--streams", action="store_true",
                  help="run saved dispatch, stream, arithmetic, symbol binding, alist, radix sort and string layout checks")
mode.add_argument("--bindings", action="store_true", help="run live call and binding guard checks")
mode.add_argument("--primary", action="store_true", help="run primary method inlining and forwarding checks")
mode.add_argument("--guards", action="store_true",
                  help="run the portable worker, arithmetic and array guard checks")
options = parser.parse_args()
binary = Path(__file__).resolve().parents[2] / "target/release/egcl"


def check_arm_primary(code, name):
    # The ARM dispatcher stages all three arguments before the guard.
    # A hit must skip general invocation. All misses reload the callable
    # with the original arguments still in X0-X2.
    tag = bytes.fromhex("e9 0c 40 92 3f 0d 00 f1")  # AND X9,X7,#15 and CMP #3
    version = code.index(bytes.fromhex("e9 90 41 b8"))  # LDUR W9,[X7,#25]
    assert code[version-12:version-4] == tag, name

    def target(pos, condition):
        word = int.from_bytes(code[pos:pos+4], "little")
        assert word & 0xff00001f == 0x54000000 | condition, name
        return pos + 4 * ((word >> 5) & 0x7ffff)

    miss = target(version - 4, 1)  # B.NE on tag
    test = code.index(bytes.fromhex("5f 00 40 f2"), version, miss)  # TST X2,#1
    assert target(test - 4, 1) == miss, name  # wrong definition
    assert target(test + 4, 1) == miss, name  # non-fixnum
    assert code[test+8:test+16] == bytes.fromhex("49 00 80 d2 49 00 09 ab"), name
    assert target(test + 16, 6) == miss, name  # overflow
    assert code[test+20:test+28] == bytes.fromhex("e0 03 09 aa 26 00 80 d2"), name
    jump = int.from_bytes(code[test+28:test+32], "little")
    assert jump >> 26 == 5 and test + 28 + 4 * (jump & 0x3ffffff) > miss, name
    assert code[miss:miss+4] == code[version-16:version-12], name
    assert code.startswith(tag, miss + 4), name


def check_primary_inlining(work, call, promoted, during_input=False):
    count = "(egcl-ext:function-invoke-count *method*)"

    def select_method(target):
        call(f"(defparameter *method* (loop for v across (aref (nth-value 1 "
             f"(egcl.xc::loaded-core #'{target})) 3) when (and (simple-vector-p v) "
             "(= (length v) 16)) return (svref (svref v 11) 1)))")

    call("(defclass sample () ())")
    call("(defclass alternate () ())")
    call("(defparameter *a* (make-instance 'sample))")
    call("(defparameter *b* (make-instance 'alternate))")
    for source in ("live", "file"):
        name = source + "-primary"
        unary = source + "-constant"
        forms = [f"(defmethod {name} ((x sample) y) (+ y 1))",
                 f"(defmethod {name} ((x alternate) y) (- y 1))",
                 f"(defmethod {unary} ((x sample)) 42)"]
        if source == "file":
            (work / "methods.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "methods.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        for target, args in ((name, "*a* 41"), (unary, "*a*")):
            if during_input:
                result = call(f"""(let ((before (egcl-ext:function-tier '{target})))
                  (dotimes (k 500)
                    (unless (= 4200000 (loop repeat 100000 sum ({target} {args})))
                      (error "bad primary dispatch"))
                    (when (= 2 (egcl-ext:function-tier '{target})) (return)))
                  (list before (egcl-ext:function-tier '{target})))""")
                assert result == "(1 2)", (target, result)
            else:
                assert call(f"(dotimes (i 1500) ({target} {args}))") == "NIL"
                promoted(target)
            # A fast cache hit alone still enters the primary. Inlining
            # leaves the selected method's entry counter unchanged.
            select_method(target)
            before = int(call(count))
            assert before >= 32
            call("(egcl-ext:gc :full t)")
            assert call(f"(loop repeat 50 sum ({target} {args}))") == "2100"
            # A hit bypasses the call that normally sets the value count.
            assert call(f"(multiple-value-bind (a b c) ({target} {args}) "
                        "(list a (null b) (null c)))") == "(42 T T)", target
            assert int(call(count)) == before, target
        assert call(f"({name} *a* most-positive-fixnum)") == str(2**62)
        assert call(f"({name} *a* 1.5)") == "2.5"
        assert call(f"(dotimes (i 50) ({name} *b* 41))") == "NIL"
        assert call(f"({name} *b* 41)") == "40"
        call(f"(defmethod {name} ((x sample) y) (values (+ y 2) :changed))")
        assert call(f"(dotimes (i 40) ({name} *a* i))") == "NIL"
        assert call(f"(let ((n 0)) (list (multiple-value-list ({name} *a* (incf n))) n))") == "((3 :CHANGED) 1)"

    check_optional_primaries(work, call, promoted, during_input)

    # Inlined RETURN-SAVED must publish all result registers and their
    # count. A zero-value return also supplies NIL in primary position.
    for target, body, expected in (
            ("empty-primary", "(values)", "nil"),
            ("pair-primary", "(values y nil)", "(list 21 nil)"),
            ("wide-primary", "(values y -2147483649)", "(list 21 -2147483649)"),
            ("triple-primary", "(values y x y)", "(list 21 *a* 21)")):
        form = f"(defmethod {target} ((x sample) y) {body})"
        if target == "triple-primary":
            (work / "triple.lisp").write_text(form)
            assert call('(load (compile-file "triple.lisp" :verbose nil))') == "T"
        else:
            call(form)
        if during_input:
            result = call(f"""(progn
              (dotimes (k 500)
                (dotimes (i 100000) ({target} *a* i))
                (when (= 2 (egcl-ext:function-tier '{target})) (return)))
              (egcl-ext:function-tier '{target}))""")
            assert result == "2", target
        else:
            assert call(f"(dotimes (i 1500) ({target} *a* i))") == "NIL"
            promoted(target)
        select_method(target)
        before = int(call(count))
        call("(egcl-ext:gc :full t)")
        assert call(f"(equal (multiple-value-list ({target} *a* 21)) {expected})") == "T"
        if target == "empty-primary":
            assert call(f"(null ({target} *a* 21))") == "T"
        assert int(call(count)) == before, target
        call(f"(defmethod {target} ((x sample) y) (values y 2 3 4))")
        assert call(f"(let ((n 0)) (list (multiple-value-list ({target} *a* (incf n))) n))") == (
            "((1 2 3 4) 1)")

    if during_input:
        # Two equally hot receiver classes must not authorize a single
        # primary, even when both calls return the same value.
        call("(defmethod mixed-primary ((x sample)) 42)")
        call("(defmethod mixed-primary ((x alternate)) 42)")
        assert call("""(progn
          (unless (= (loop repeat 1000000 sum (+ (mixed-primary *a*) (mixed-primary *b*)))
                     84000000) (error "mixed dispatch"))
          (egcl-ext:function-tier 'mixed-primary))""") == "1"
        return

    # Projected values come from different saved argument homes.
    for target, parameters, body, args in (
            ("return-receiver", "((x sample))", "x", "*a*"),
            ("return-other", "((x sample) y)", "y", "*a* *b*")):
        call(f"(defmethod {target} {parameters} {body})")
        assert call(f"(dotimes (i 1500) ({target} {args}))") == "NIL"
        promoted(target)
        select_method(target)
        before = int(call(count))
        call("(egcl-ext:gc :full t)")
        assert call(f"(equal (multiple-value-list ({target} {args})) "
                    f"(list {args.split()[-1]}))") == "T"
        assert int(call(count)) == before, target

    # A large tagged immediate needs a scratch register. A NOTINLINE
    # arithmetic call must remain an ordinary invocation.
    for target, body, entries in (
            ("wide-sub", "(- y 2147483648)", 0),
            ("opaque-add", "(declare (notinline +)) (+ y 1)", 50)):
        call(f"(defmethod {target} ((x sample) y) {body})")
        assert call(f"(dotimes (i 1500) ({target} *a* i))") == "NIL"
        promoted(target)
        select_method(target)
        before = int(call(count))
        expected = -2147483647 if target == "wide-sub" else 2
        assert call(f"(loop repeat 50 sum ({target} *a* 1))") == str(50 * expected)
        assert int(call(count)) - before == entries, target


def check_optional_primaries(work, call, promoted, during_input):
    if not during_input:
        # A forwarding primary with a supplied argument can jump straight
        # to the current target. Keep the numeric method cold so its entry
        # counter records any visits, including an uncached fifth class.
        call("(defun send-pair (x y) (values x y))")
        (work / "forward-pair.lisp").write_text(
            "(defmethod opt-route ((x t) &optional (y 77)) (send-pair x y))\n"
            "(defmethod opt-route ((x number) &optional (y 77)) (send-pair x y))\n")
        assert call('(load (compile-file "forward-pair.lisp" :verbose nil))') == "T"
        assert call('(dotimes (i 10000) (opt-route "test" 3))') == "NIL"
        promoted("opt-route")
        assert call(r"""(dolist (x '(2 "s" sym #\c 3.5d0)) (opt-route x 1))""") == "NIL"
        call("(egcl-ext:gc :full t)")
        call("""(defparameter *numeric-body*
                 (let* ((record (cdr (gethash #'opt-route egcl.xc::*loaded-core*)))
                        (roots (aref (aref record 0) 3))
                        (profile (find-if (lambda (v) (and (simple-vector-p v) (= (length v) 16))) roots)))
                   (svref (svref (third (svref profile 14)) 5) 0)))""")
        assert call("(egcl-ext:function-tier *numeric-body*)") == "1"
        counter = "(egcl-ext:function-invoke-count *numeric-body*)"
        profile = "(egcl-ext:generic-receiver-profile-count 'opt-route)"
        entries, calls = call(counter), int(call(profile))
        assert call(r"""(dolist (x '(2 "s" sym #\c 3.5d0))
                      (dotimes (i 100) (assert (equal (multiple-value-list (opt-route x i))
                                                     (list x i)))))""") == "NIL"
        assert int(call(profile)) == calls + 500
        assert call(counter) == entries
        assert call("(multiple-value-list (opt-route 3))") == "(3 77)"
        call("(defun send-pair (x y) (values y x :new))")
        assert call("(multiple-value-list (opt-route 3 2))") == "(2 3 :NEW)"
        call("(fmakunbound 'send-pair)")
        assert call("(handler-case (opt-route 3 2) (undefined-function () :missing))") == ":MISSING"
        call("(defun send-pair (x y) (values :later x y))")
        assert call("(multiple-value-list (opt-route 3 2))") == "(:LATER 3 2)"
        call("(defmethod opt-route ((x (eql 3)) &optional y) (list :new x y))")
        assert call("(opt-route 3 2)") == "(:NEW 3 2)"

    # A live optional entry may dispatch directly to a primitive primary.
    # Replacing the method or adding an EQL specializer invalidates it.
    call("(defmethod optional-fast ((x integer) &optional (arg 5)) (+ x arg))")
    call("(defmethod optional-fast ((x string) &optional (arg 4)) (list x arg))")
    assert call("(dotimes (i 5000) (optional-fast i 3))") == "NIL"
    promoted("optional-fast")
    assert call("(list (optional-fast 3) (optional-fast 3 7))") == "(8 10)"
    call("(egcl-ext:gc :full t)")
    assert call('(optional-fast "a" 6)') == '("a" 6)'
    # Through FUNCALL: the compiler warns about a direct call it can see.
    assert call("(handler-case (funcall 'optional-fast 1 2 3) (error () :arity))") == ":ARITY"
    call("(defmethod optional-fast ((x integer) &optional (arg 4)) (- x arg))")
    assert call("(list (optional-fast 3) (optional-fast 3 7))") == "(-1 -4)"
    call("(defmethod optional-fast ((x (eql 3)) &optional arg) (list x arg))")
    assert call("(list (optional-fast 3 7) (optional-fast 4 7))") == "((3 7) -3)"


def installed(dump, marker):
    with dump.open("rb") as records, mmap.mmap(records.fileno(), 0, access=mmap.ACCESS_READ) as data:
        return data.find(marker) >= 0


def check_frame(dump, marker):
    # The jitdump load record puts code immediately after the terminated
    # name. Bound the frame without fixing its exact spill count.
    with dump.open("rb") as records, mmap.mmap(records.fileno(), 0, access=mmap.ACCESS_READ) as data:
        start = data.find(marker)
        assert start >= 0, marker
        entry = data[start + len(marker):start + len(marker) + 16]
    if platform.machine() == "aarch64":
        # STP FP,LR; MOV FP,SP; MOVZ X16,#units; SUB SP,SP,X16,UXTX #4
        assert entry.startswith(bytes.fromhex("fd 7b bf a9 fd 03 00 91")), entry.hex()
        units = int.from_bytes(entry[8:12], "little")
        assert units & 0xffe0001f == 0xd2800010 and entry[12:] == bytes.fromhex("ff 73 30 cb"), entry.hex()
        size = ((units >> 5) & 0xffff) * 16
        assert size <= 320, (marker, size)
        return
    assert entry.startswith(bytes.fromhex("55 48 89 e5 48")), entry.hex()
    if entry[5:7] == bytes.fromhex("81 ec"):
        size = int.from_bytes(entry[7:11], "little")
    else:
        assert entry[5:7] == bytes.fromhex("83 ec"), entry.hex()
        size = entry[7]
    assert size <= 320, (marker, size)


def check_saved_streams(call, dump, disabled):
    markers = [b"T2:EGCL-STREAMS::%WRITE-CHAR-TO\0",
               b"T2:EGCL-STREAMS::%GET-OUTPUT-STREAM-STRING\0"]

    def output(n):
        assert call(f"(let ((s (make-string-output-stream))) (loop repeat {n} sum "
                    r"(progn (dotimes (i 256) (write-char #\x s)) "
                    "(length (get-output-stream-string s)))))") == str(256 * n)

    output(256)
    assert not any(installed(dump, m) for m in markers)
    # WRITE-CHAR reaches the entry threshold during a single input.
    # Bulk extraction loops over chunks, so it no longer executes a
    # backedge per character. Heat that entry independently below.
    output(32768)
    assert installed(dump, markers[0]) != disabled
    assert call("(let ((s (make-string-output-stream))) (loop repeat 1100000 sum "
                "(length (get-output-stream-string s))))") == "0"
    if not disabled:
        deadline = time.monotonic() + 15
        while not installed(dump, markers[1]):
            assert time.monotonic() < deadline, markers[1]
            output(64)
            time.sleep(.02)
    assert installed(dump, markers[1]) != disabled
    for marker in markers:
        check_frame(dump, marker.replace(b"T2:", b"T1:"))
        if not disabled:
            check_frame(dump, marker)
    if platform.machine() == "aarch64":
        # MOVZ X4,#7 (slice), MOV X0,X28, LDR X16,[X28,#648], BLR X16.
        for tier in (["T1"] if disabled else ["T1", "T2"]):
            code = installed_body(dump, "%GET-OUTPUT-STREAM-STRING", "EGCL-STREAMS", tier)
            assert code.count(bytes.fromhex("e4 00 80 d2 e0 03 1c aa 90 47 41 f9 00 02 3f d6")) == 1
    elif not disabled:
        # The buffer probe checks the layout independently. On a miss
        # the predicate and linked writer each check it once. The reads
        # reuse the predicate. Keep the writer barrier.
        code = installed_body(dump, "%WRITE-CHAR-TO", "EGCL-STREAMS")
        assert sum(code[i:i+3] == b"\x4c\x8b\x1d" and code[i+7:i+10] == b"\x4c\x3b\x1d"
                   for i in range(len(code) - 9)) == 1
        assert code.count(bytes.fromhex("c6 04 0e 01")) == 1
        # CMP dword [base-5], layout. The predicate can use its assigned
        # base while the linked writer uses RAX. R12 needs a SIB byte.
        guards = re.findall(rb"\x81(?:[\x78-\x7b\x7d-\x7f]|\x7c\x24)\xfb(.{4})(..)",
                            code, re.DOTALL)
        assert len(guards) == 3, guards
        layout = guards[0][0]
        assert guards == [(layout, b"\x0f\x85")] * 3, guards
        assert code.count(bytes.fromhex("89 4c 70 09")) == 1  # direct character store
    assert call(r'(let ((s (make-string-output-stream))) (write-char #\x s) '
                r'(write-string "" s) (egcl-ext:gc :full t) '
                r'(list (fresh-line s) (fresh-line s) (length (get-output-stream-string s)) '
                r'(fresh-line s)))') == "(T NIL 2 NIL)"
    # With no second argument, resume with the actual count and default.
    assert call(r'(let ((*standard-output* (make-string-output-stream))) '
                r'(write-char #\λ) (get-output-stream-string *standard-output*))') == '"λ"'
    # A predicate miss must pass the original stream to the ordinary call.
    assert call(r'(let* ((s (make-string-output-stream)) (b (make-broadcast-stream s))) '
                r'(write-char #\x b) (get-output-stream-string s))') == '"x"'
    # A young chunk must stay reachable through an older stream after
    # the last temporary reference has disappeared.
    assert call(r'(let ((s (make-string-output-stream))) (egcl-ext:gc :full t) '
                r'(write-char #\λ s) (egcl-ext:gc) (write-char #\x s) '
                r'(string= "λx" (get-output-stream-string s)))') == "T"
    # Survive buffer growth and a collection with earlier chunks live.
    assert call(r'(let ((s (make-string-output-stream)) (expected (make-string 4097))) '
                r'(dotimes (i 4097) (let ((c (if (evenp i) #\λ #\x))) '
                r'(setf (char expected i) c) (write-char c s)) '
                r'(when (= i 2048) (egcl-ext:gc :full t))) '
                r'(string= expected (get-output-stream-string s)))') == "T"
    assert call(r'(let ((s (make-string-output-stream))) (write-char #\λ s) '
                r'(write-string "ab" s) (egcl-ext:gc :full t) (write-char #\😀 s) '
                r'(list (get-output-stream-string s) (get-output-stream-string s) '
                r'(progn (close s) (handler-case (write-char #\a s) '
                r'(stream-error () :closed)))))') == '("λab😀" "" :CLOSED)'


def check_initializer(work, call, dump, disabled):
    marker = b"T2:COMMON-LISP-USER::*INITIAL-SUM*/LOCAL-0\0"
    (work / "initial.lisp").write_text(
        "(defparameter *initial-sum* (let ((base 7)) "
        "(lambda (n) (let ((x base)) (dotimes (i n x) (incf x))))))")
    assert call('(load (compile-file "initial.lisp" :verbose nil))') == "T"
    assert installed(dump, marker.replace(b"T2:", b"T1:"))
    assert not installed(dump, marker)
    assert call("(funcall *initial-sum* 1200000)") == "1200007"
    if not disabled:
        deadline = time.monotonic() + 15
        while not installed(dump, marker):
            assert time.monotonic() < deadline, marker
            assert call("(funcall *initial-sum* 256)") == "263"
            time.sleep(.02)
    assert installed(dump, marker) != disabled
    assert call("(let ((old *initial-sum*)) (setq *initial-sum* #'1+) "
                "(egcl-ext:gc :full t) (list (funcall old 3) (funcall *initial-sum* 3)))") == "(10 4)"


def check_saved_numbers(call, dump, disabled):
    marker = b"T2:EGCL-NUMBERS::%ASH\0"

    # Fixnum shifts are open-coded; a bignum operand still calls %ASH.
    # Setting K keeps the compiler from reusing the first shift.
    def shifts(n):
        assert call(f"(let ((k -1) (v (expt 2 70))) (loop repeat {n} sum (ash v k) do (setq k -1)))") == str(n * 2**69)

    shifts(256)
    assert not installed(dump, marker)
    shifts(1200000)
    if not disabled:
        deadline = time.monotonic() + 15
        while not installed(dump, marker):
            assert time.monotonic() < deadline, marker
            shifts(256)
            time.sleep(.02)
        check_frame(dump, marker)
    assert installed(dump, marker) != disabled
    check_frame(dump, marker.replace(b"T2:", b"T1:"))
    assert call("(loop for k in '(-100 -2 0 3 65) collect (ash -7 k))") == (
        "(-1 -2 -7 -56 -258254417031933722624)")


def check_saved_arithmetic(call, dump, disabled):
    # #'+ and #'- are n-ary adapters over a rest list. Calls through the
    # function object count their entries and promote after sustained use.
    markers = [b"T2:+\0", b"T2:-\0"]

    def fold(n):
        assert call(f"(let ((l (list 1 2 3))) (loop for i below {n} sum (logand (apply #'+ i l) 1)))") == (
            str(sum((i + 6) & 1 for i in range(n))))
        assert call(f"(let ((f #'-)) (loop for i below {n} sum (funcall f i 1 2)))") == (
            str(sum(i - 3 for i in range(n))))

    fold(256)
    assert not any(installed(dump, m) for m in markers)
    fold(70000)
    if not disabled:
        deadline = time.monotonic() + 15
        while not all(installed(dump, m) for m in markers):
            assert time.monotonic() < deadline, markers
            fold(256)
            time.sleep(.02)
        for m in markers:
            check_frame(dump, m)
    assert all(installed(dump, m) for m in markers) != disabled
    if not disabled:
        # T2 keeps a list of register arguments in its frame: four
        # arguments through APPLY allocate no pairs.
        allocated = int(call("(let ((l (list 1 2 3)) (start (egcl-prim:clock 5))) "
                             "(dotimes (i 10000) (apply #'+ i l)) (- (egcl-prim:clock 5) start))"))
        assert allocated < 16 * 10000, allocated
        if options.saved:
            print(f"10,000 four-argument APPLY calls allocated {allocated} bytes.")
    # Bignum sums allocate inside the fold, so collections move the
    # bignums the frame cells refer to. Cover register, packet and heap
    # list lengths, including both sides of the 12-pair stack limit.
    b = 2**70
    assert call(f"(let ((b (expt 2 70))) (loop for i below 20000 sum (apply #'+ (* b i) b (list b i))))") == (
        str(sum(b * i + 2 * b + i for i in range(20000))))
    assert call(f"(let ((b (expt 2 70))) (loop for i below 20000 sum (apply #'- (* b i) b (list b i))))") == (
        str(sum(b * i - 2 * b - i for i in range(20000))))
    for n in (7, 12, 13, 20):
        assert call(f"(loop for i below 5000 sum (apply #'+ i (loop for k below {n - 1} collect (expt 2 (+ 64 k)))))") == (
            str(sum(i + sum(2**(64 + k) for k in range(n - 1)) for i in range(5000))))
    # Leave the fixnum path: no arguments, one argument, overflow, ratios,
    # floats and a non-number, through the promoted entries.
    assert call("(list (funcall #'+) (apply #'+ '(5)) (apply #'- '(5)) (apply #'- 10 '(1 2)))") == "(0 5 -5 7)"
    assert call("(apply #'+ most-positive-fixnum '(1 1))") == str(2**62 + 1)
    assert call("(apply #'- most-negative-fixnum '(1))") == str(-2**62 - 1)
    assert call("(apply #'+ 1/2 '(1/3 0.5))") == "1.3333333"
    assert call("(handler-case (apply #'+ 1 '(a)) (type-error (e) (type-error-datum e)))") == "A"
    assert call("(handler-case (funcall #'- 'b) (type-error (e) (type-error-datum e)))") == "B"


def check_saved_input(call, dump, disabled):
    markers = [b"T2:EGCL-INPUT::%READ-CHAR-FROM\0", b"T2:EGCL-INPUT::%PEEK-CHAR-FROM\0"]

    def scan(n):
        # A dynamic peek kind exercises the general entry, even when
        # literal T has a separate guarded nonspace probe.
        assert call(f"(let ((kind t) (s (make-string-input-stream (make-string {n} "
                    r":initial-element #\λ)))) (loop repeat " + str(n) +
                    r" count (char= (peek-char kind s) (read-char s))))") == str(n)

    scan(256)
    assert not any(installed(dump, m) for m in markers)
    scan(1200000)
    if not disabled:
        deadline = time.monotonic() + 15
        while not all(installed(dump, m) for m in markers):
            assert time.monotonic() < deadline, [m for m in markers if not installed(dump, m)]
            scan(256)
            time.sleep(.02)
    for marker in markers:
        assert installed(dump, marker) != disabled
        check_frame(dump, marker.replace(b"T2:", b"T1:"))
        if not disabled:
            check_frame(dump, marker)
    assert call(r'(let ((s (make-string-input-stream "x λ😀z" 1 4))) '
                r'(list (char-code (peek-char t s)) (file-position s) '
                r'(char-code (peek-char #\😀 s)) (char-code (read-char s)) '
                r'(peek-char nil s nil :end) (read-char s nil :end) '
                r'(progn (close s) (handler-case (read-char s) '
                r'(stream-error () :closed)))))') == "(955 1 128512 128512 :END :END :CLOSED)"


def check_saved_list_scan(call, dump, disabled):
    marker = b"T2:EGCL-SEQUENCE::%RASSOC-EQ\0"
    call(r"(defparameter *pairs* (list nil (cons :first #\x) (cons :last #\a)))")
    call(r"(defun pair-hits (n) (loop repeat n count (rassoc #\a *pairs*)))")
    assert call("(pair-hits 1024)") == "1024"
    assert not installed(dump, marker)
    assert call("(pair-hits 4000000)") == "4000000"
    if not disabled:
        deadline = time.monotonic() + 15
        while not installed(dump, marker):
            assert time.monotonic() < deadline, marker
            assert call("(pair-hits 100000)") == "100000"
            time.sleep(.02)
    assert installed(dump, marker) != disabled
    if not disabled:
        code = installed_body(dump, "%RASSOC-EQ", "EGCL-SEQUENCE")
        if platform.machine() == "aarch64":
            # X1 is the spine cursor, X0 the entry, X4 NIL. Each NIL
            # check must branch before the corresponding dereference.
            for compare in ("3f 00 04 eb", "1f 00 04 eb"):
                i = code.index(bytes.fromhex(compare))
                branch = int.from_bytes(code[i+4:i+8], "little")
                assert branch & 0xff00001f == 0x54000000, hex(branch)
            # LDUR X9,[X0,#7] (tagged CDR), CMP X9,X2 (key).
            assert bytes.fromhex("09 70 40 f8 3f 01 02 eb") in code
        else:
            # The cursor branches on NIL in its own register (any but RAX; with
            # copy coalescing it can stay in the argument register). CONSP checks
            # the entry in RAX.
            assert re.search(rb"\x49\x3b[\x4f\x57\x5f\x77\x7f]\x20\x0f\x84", code), code.hex()
            assert bytes.fromhex("49 3b 47 20 0f 84") in code
    # Match the last entry inside the bounded probe and the first
    # entry requiring the Lisp fallback. Return the original pair.
    for n in (63, 64):
        assert call("(let* ((hit (cons :key :value)) "
                    f"(xs (append (make-list {n} :initial-element '(:a . :b)) (list hit)))) "
                    "(and (eq hit (assoc :key xs)) (eq hit (rassoc :value xs))))") == "T"
    # A match precedes a dotted tail. On a miss the Lisp scan still
    # reports the original type error for the tail or an invalid entry.
    assert call("""(let* ((hit (cons :key :value)) (xs (cons hit 42)))
                 (list (eq hit (assoc :key xs)) (eq hit (rassoc :value xs))
                       (handler-case (rassoc :missing xs) (type-error () :bad-tail))
                       (handler-case (assoc :key (list 42 hit)) (type-error () :bad-entry))))""") == (
        "(T T :BAD-TAIL :BAD-ENTRY)")
    # Mutating a field changes the first match even after a moving GC.
    call(r"(setf (cdr (second *pairs*)) #\a)")
    call("(egcl-ext:gc :full t)")
    assert call(r"(eq (second *pairs*) (rassoc #\a *pairs*))") == "T"
    assert call(r"(rassoc #\x *pairs*)") == "NIL"
    assert call("(eq (second *pairs*) (rassoc 97 *pairs*))") == "NIL"
    assert call("(eq (second *pairs*) (rassoc 97 *pairs* :key #'char-code))") == "T"
    # A user's comparison must see every visited non-NIL entry.
    assert call(r"(let ((n 0)) (list (rassoc #\a *pairs* :test "
                "(lambda (x y) (incf n) (not (eql x y)))) n))") == "(NIL 2)"
    call("(defun pair-test (x y) (eql x y))")
    call(r"(defun custom-pair () (rassoc #\a *pairs* :test #'pair-test))")
    assert call("(eq (second *pairs*) (custom-pair))") == "T"
    call("(defun pair-test (x y) (not (eql x y)))")
    assert call("(custom-pair)") == "NIL"
    # A tenured alist can cache a negative ASCII lookup. Change both an
    # entry and the spine, then check that a young replacement survives.
    call(r"(setq *pairs* (list (cons 1 #\a) (cons 2 #\λ)))")
    call("(egcl-ext:gc :full t)")
    call("(egcl-ext:gc :full t)")
    assert call(r"(loop for i below 128 for c = (code-char i) always "
                r"(let ((p (first *pairs*))) (setf (cdr p) #\λ) "
                r"(and (null (rassoc c *pairs*)) (eq p (rassoc #\λ *pairs*)) "
                r"(eq c (setf (cdr p) c)) (eq p (rassoc c *pairs*)))))") == "T"
    assert call(r"(rassoc #\Z *pairs*)") == "NIL"
    call(r"(setf (cdr *pairs*) (list (cons 3 #\Z)))")
    assert call(r"(eq (second *pairs*) (rassoc #\Z *pairs*))") == "T"
    call("(egcl-ext:gc :full t)")
    assert call(r"(eq (second *pairs*) (rassoc #\Z *pairs*))") == "T"


def check_saved_radix_sort(call, dump, disabled):
    markers = [b"T2:EGCL-SEQUENCE::%RADIX-SORT\0", b"T2:EGCL-SEQUENCE::%RADIX-PASS\0"]
    call("(defparameter *digits* (make-array 65536))")
    work = ("(progn (dotimes (i 65536) (setf (svref *digits* i) (- 65535 i))) "
            "(sort *digits* #'<) (loop for i below 65536 always (= i (svref *digits* i))))")
    assert call(work) == "T"
    if not disabled:
        deadline = time.monotonic() + 15
        while not all(installed(dump, marker) for marker in markers):
            assert time.monotonic() < deadline, markers
            assert call(work) == "T"
            time.sleep(.02)
    for marker in markers:
        assert installed(dump, marker) != disabled
    # Exercise the sign byte and then miss the fixnum guard after warmup.
    call("(egcl-ext:gc :full t)")
    assert call("(progn (setf (svref *digits* 0) most-negative-fixnum) "
                "(stable-sort *digits* #'>) (list (svref *digits* 0) "
                "(eq (svref *digits* 65535) most-negative-fixnum)))") == "(65535 T)"
    assert call("(progn (setf (svref *digits* 65535) 1/2) (sort *digits* #'<) "
                "(list (svref *digits* 0) (svref *digits* 65535)))") == "(1/2 65535)"


def check_saved_hash(call, dump, disabled):
    markers = [b"T2:EGCL-HASH::%EQUAL-HASH\0", b"T2:EGCL-HASH::%GETHASH-UNLOCKED\0"]
    call("(defparameter *table* (make-hash-table :test 'equal))")
    call('(setf (gethash (copy-seq "name") *table*) 7)')
    assert call('(loop repeat 10000 sum (gethash "name" *table*))') == "70000"
    assert not any(installed(dump, m) for m in markers)
    # The previous input submits a REPL job. Its reply needs a boundary,
    # but a long input must still admit saved entries in the meantime.
    call("(defun pending-add (x) (+ x 1))")
    call("(dotimes (i 1024) (pending-add i))")
    assert call('(loop repeat 4000000 sum (gethash "name" *table*))') == "28000000"
    for marker in markers:
        assert installed(dump, marker) != disabled, marker
    assert call("(egcl-ext:function-tier 'pending-add)") == ("1" if disabled else "2")
    assert call("(pending-add 41)") == "42"
    # Compare both tiers against the same 32-bit string recurrence.
    # Include wraparound, narrow literals, mutable strings and the largest scalar.
    for size, scalar in [(0, 0), (63, 255), (64, 955), (65, 0x10FFFF),
                         (4096, 65), (4097, 65)]:
        expected = size
        for _ in range(size):
            expected = (137 * expected + scalar) & 0xFFFFFFFF
        form = f"(sxhash (make-string {size} :initial-element (code-char {scalar})))"
        assert call(form) == str(expected), form
        assert call(f'(sxhash "{chr(scalar) * size}")') == str(expected), scalar
    assert call('(= (sxhash "key-19") (sxhash "key-20"))') == "NIL"
    # Retain the two return values on hits, misses and stored NIL. Exercise
    # recursive hashing and table growth after the string path is hot.
    call("(setf (gethash (list 1 2) *table*) nil)")
    call("(dotimes (i 256) (setf (gethash i *table*) i))")
    call("(egcl-ext:gc :full t)")
    for key, result in [('(copy-seq "name")', "(7 T)"), ("255", "(255 T)"),
                        ("(list 1 2)", "(NIL T)"), ('"missing"', "(:ABSENT NIL)")]:
        assert call(f"(multiple-value-list (gethash {key} *table* :absent))") == result


def check_saved_dispatch(call, dump, disabled):
    # The private MOP package isn't exposed to a REPL. Check the installed
    # code record while driving its secondary cache through ordinary Lisp.
    call("(defclass owner () ())")
    call("(defparameter *owner* (make-instance 'owner))")
    for i in range(3):
        call(f"(defclass item-{i} () ())")
        call(f"(defmethod pick ((a owner) (b item-{i})) {i})")
        call(f"(defparameter *item-{i}* (make-instance 'item-{i}))")
    for i in range(3):
        assert call(f"(dotimes (i 40) (pick *owner* *item-{i}*))") == "NIL"
    marker = b"T2:EGCL-CLOS::%SECONDARY-MISS\0"

    assert not installed(dump, marker)
    # Cancel a worker with an unpublished ticket inside this input.
    # A replacement must be able to start before the next boundary.
    call("(defun interrupted-add (x) (+ x 1))")
    call("(dotimes (i 1024) (interrupted-add i))")
    # Keep the same input active until the replacement worker publishes.
    # A fixed call count can finish before the worker gets CPU time. The
    # six million checked calls still run even if publication is immediate.
    wait = "" if disabled else (
        '(loop until (probe-file "dispatch-ready") do '
        '  (dotimes (i 100000) (pick *owner* *item-2*)))')
    assert call('(progn (dotimes (i 80000) (pick *owner* *item-2*)) '
                '(egcl-ext:setenv "EGCL_TEST" "ok") '
                '(let ((sum (loop repeat 6000000 sum (pick *owner* *item-2*)))) '
                f'{wait} sum))', watch=None if disabled else marker) == "12000000"
    assert installed(dump, marker) != disabled
    call("(egcl-ext:gc :full t)")
    assert call("(pick *owner* *item-2*)") == "2"
    call("(defmethod pick ((a owner) (b item-2)) 42)")
    assert call("(pick *owner* *item-2*)") == "42"
    assert installed(dump, marker) != disabled


def check_string_layout(call, dump, promoted):
    # The store must happen exactly once even when the load resumes in T1.
    call("(defparameter *seen-string* (vector 0))")
    call('(defparameter *flat-string* (copy-seq "aλ😀"))')
    call("""(defun last-item (v index steps)
              (let (item)
                (dotimes (i 2 item)
                  (incf (svref steps 0))
                  (setf item (aref v index)))))""")
    call("(dotimes (i 12000) (last-item *flat-string* 1 *seen-string*))")
    promoted("last-item")
    # High half of the miss site identifies the full-width string guard.
    code = installed_body(dump, "LAST-ITEM")
    if platform.machine() == "aarch64":
        # MOVK X3,#5,LSL #32 followed by the call to INSTALL_HELPER_MISS.
        assert bytes.fromhex("a3 00 c0 f2 90 a3 40 f9 00 02 3f d6") in code
    else:
        assert bytes.fromhex("05 00 00 00 41 ff 57 78") in code
    call("(egcl-ext:gc :full t)")
    assert call("(char-code (last-item *flat-string* 2 *seen-string*))") == "128512"
    call("(setf (svref *seen-string* 0) 0)")
    assert call("(last-item #(42 53) 1 *seen-string*)") == "53"
    assert call("(svref *seen-string* 0)") == "2"
    assert call("(let ((view (make-array 2 :element-type 'character :displaced-to "
                "*flat-string* :displaced-index-offset 1))) "
                "(char-code (last-item view 0 *seen-string*)))") == "955"
    assert call("(handler-case (last-item *flat-string* 3 *seen-string*) "
                "(type-error (e) (type-error-datum e)))") == "3"
    assert call("(svref *seen-string* 0)") == "5"
    call("(dotimes (i 5) (last-item #(17) 0 *seen-string*))")
    assert call("(egcl-ext:function-tier 'last-item)") == "1"
    call("(dotimes (i 12000) (last-item *flat-string* 1 *seen-string*))")
    promoted("last-item")
    assert call("(loop repeat 10 always (= 17 (last-item #(17) 0 *seen-string*)))") == "T"
    assert call("(egcl-ext:function-tier 'last-item)") == "2"


def check_declared_sum(call, dump, promoted):
    # The packed loop can discharge FIXNUM for a whole chunk. A smaller
    # declared interval can fail in the middle, even on an octet array.
    call("(defparameter *octets* (make-array 513 :element-type '(unsigned-byte 8) "
         ":initial-element 255))")
    for name, spec in (("sum-fix", "fixnum"), ("sum-small", "(integer 0 255)")):
        call(f"(defun {name} (a n start) (let ((s start)) (declare (type {spec} s)) "
             "(dotimes (i n s) (incf s (aref a i)))))")
        for tier in ("T1", "T2"):
            if tier == "T2":
                call(f"(dotimes (i 3000) ({name} *octets* 1 0))")
                promoted(name)
            code = installed_body(dump, name.upper(), tier=tier)
            if platform.machine() == "aarch64":
                # LDR Q1,[X0],#16 and UADALP V0.8H,V1.16B.
                packed = bytes.fromhex("01 04 c1 3c 20 68 20 6e") in code
            else:
                packed = bytes.fromhex("660ff6d1660fd4c2") in code
            assert packed == (spec == "fixnum"), (name, tier)
            if spec == "fixnum":
                assert call("(sum-fix *octets* 513 -77)") == "130738"
                # Distinct lanes expose a skipped or repeated vector.
                # Cross both the 16-byte load and 256-byte poll boundaries.
                limits = (0, 1, 15, 16, 17, 31, 255, 256, 257, 511, 512, 513)
                expected = [sum((37 * i + 11) % 256 for i in range(n)) - 77 for n in limits]
                assert call("(let ((v (make-array 513 :element-type '(unsigned-byte 8)))) "
                            "(dotimes (i 513) (setf (aref v i) (mod (+ (* 37 i) 11) 256))) "
                            f"(loop for n in '({' '.join(map(str, limits))}) collect (sum-fix v n -77)))") == (
                    "(" + " ".join(map(str, expected)) + ")")
                # The first chunk exactly fits. Its successor must report
                # the first bad partial sum through the original scalar arm.
                assert call("(handler-case (sum-fix *octets* 513 (- most-positive-fixnum 65280)) "
                            "(type-error (e) (type-error-datum e)))") == str(2**62 - 1 + 255)
            else:
                assert call("(handler-case (sum-small *octets* 513 0) "
                            "(type-error (e) (type-error-datum e)))") == "510"


def check_inline_cell(dump, name, tier="T2"):
    # A warm cache hit chooses the local or global word inline.
    # The mapped call still handles misses and unbinding.
    body = installed_body(dump, name, tier=tier)
    if platform.machine() == "aarch64":
        # Acquire keyword adoption and the global cell. Check for an
        # unbound marker after joining the local and global paths.
        assert bytes.fromhex("10 fe df c8") in body, name
        assert bytes.fromhex("10 64 00 91 09 fe df c8 3f 35 00 f1") in body, name
    else:
        assert bytes.fromhex("48 83 f8 0f 48 0f 44 47 19 48 83 f8 0d") in body, name


def check_saved_cells(work, call, dump, disabled, promoted):
    # A fresh name is hidden until this world registers it. A later
    # lookup must return the same symbol and the external status.
    assert call(r"""(let ((pkg (find-package :keyword)) (name (copy-seq "FRESH-KEY-λ-290")))
      (multiple-value-bind (key status) (intern name pkg)
        (setf (char name 0) #\X)
        (egcl-ext:gc)
        (list status (eq key (find-symbol "FRESH-KEY-λ-290" pkg))
              (nth-value 1 (intern "FRESH-KEY-λ-290" pkg))
              (multiple-value-list (find-symbol name pkg)))))""") == "(NIL T :EXTERNAL (NIL NIL))"
    marker = b"T2:EGCL-PACKAGES::%RESIDENT-VALUE\0"
    assert call("(defvar *sample-cell* 7)") == "*SAMPLE-CELL*"
    assert call("(loop repeat 4000000 sum *sample-cell*)") == "28000000"
    # A warm movable read bypasses the helper even in T1. Exercise
    # its promotion with a pinned symbol that misses the movable cache.
    assert call("(loop repeat 4000000 sum *print-base*)") == "40000000"
    assert installed(dump, marker) != disabled
    # Explicit SYMBOL-VALUE still uses the checked general reader.
    assert call("(loop repeat 4000000 sum (symbol-value '*sample-cell*))") == "28000000"
    assert installed(dump, b"T2:EGCL-PACKAGES::%CURRENT-VALUE\0") != disabled
    # Promote during one request, before the REPL can export the full
    # import metadata. The worker must recognize this reader too.
    if not disabled:
        assert call("(defun live-cell (x) (+ x *sample-cell*))") == "LIVE-CELL"
        assert call("""(progn
          (dotimes (k 1000)
            (unless (= (loop repeat 100000 sum (live-cell 1)) 800000)
              (error "wrong special during promotion"))
            (when (= 2 (egcl-ext:function-tier 'live-cell)) (return)))
          (egcl-ext:function-tier 'live-cell))""") == "2"
        check_inline_cell(dump, "LIVE-CELL")
        assert call("(let ((*sample-cell* 12)) (live-cell 1))") == "13"
    # A single LET can bind an image symbol and a relocated symbol.
    # Cross a moving collection before both normal and nonlocal exit.
    assert call("(defun bind-sample (x f) (let ((*sample-cell* x) (*print-base* 8)) "
                "(funcall f)))") == "BIND-SAMPLE"
    assert call("(defun read-sample () *sample-cell*)") == "READ-SAMPLE"
    assert call("(dotimes (i 12000) (bind-sample i #'read-sample))") == "NIL"
    if not disabled:
        promoted("bind-sample")
    # Inspect the active binding frame below a fresh callback.
    tier = call("(bind-sample 15 (lambda () (egcl-ext:frame-tier "
                "(find 'bind-sample (egcl-ext:compute-backtrace 0 nil) :key #'egcl-ext:frame-name))))")
    assert tier == ("1" if disabled else "2"), tier
    assert call("(bind-sample (list 42) (lambda () (egcl-ext:gc :full t) "
                "(list *sample-cell* *print-base*)))") == "((42) 8)"
    assert call("(catch 'out (bind-sample (list 43) (lambda () (egcl-ext:gc :full t) "
                "(throw 'out (read-sample)))))") == "(43)"
    assert call("(list *print-base* *sample-cell*)") == "(10 7)"
    # LET* can bind consecutive current values in one helper. Check the
    # saved and promoted code across relocation and a nonlocal transfer.
    assert call("(defvar *second-cell* 13)") == "*SECOND-CELL*"
    (work / "current-scope.lisp").write_text(
        "(declaim (special *sample-cell* *second-cell*))\n"
        "(defun current-scope (fn) (let* ((*sample-cell* *sample-cell*) "
        "(*second-cell* *second-cell*)) (funcall fn)))\n")
    assert call('(load (compile-file "current-scope.lisp" :verbose nil))') == "T"
    assert call("(dotimes (i 12000) (current-scope #'read-sample))") == "NIL"
    if not disabled:
        promoted("current-scope")
    assert call("(let ((*sample-cell* (list 19))) (list (catch 'out (current-scope "
                "(lambda () (incf *second-cell*) (egcl-ext:gc :full t) "
                "(throw 'out (list *sample-cell* *second-cell*))))) "
                "*sample-cell* *second-cell*))") == "(((19) 14) (19) 13)"
    assert call("(progv '(*second-cell*) nil (handler-case (current-scope #'read-sample) "
                "(unbound-variable (c) (cell-error-name c))))") == "*SECOND-CELL*"
    # A closure needs the target even when the usual exit is local. Keep
    # both the returned values and outer bindings intact across a full GC.
    (work / "binding-exit.lisp").write_text(
        "(declaim (special *sample-cell* *second-cell*))\n"
        "(defun binding-exit (x base y fn) (block done "
        "(let* ((*sample-cell* x) (*print-base* base) (*second-cell* y)) "
        "(funcall fn (lambda () (return-from done (values *second-cell* *sample-cell*)))) "
        "(return-from done (values *sample-cell* *print-base* *second-cell*)))))\n"
        "(defun ignore-exit (fn) (declare (ignore fn)) nil)\n")
    assert call('(load (compile-file "binding-exit.lisp" :verbose nil))') == "T"
    assert call("(dotimes (i 12000) (binding-exit i 8 i #'ignore-exit))") == "NIL"
    if not disabled:
        promoted("binding-exit")
    for action, expected in (("nil", "((41) 8 (42))"), ("(funcall exit)", "((42) (41))")):
        assert call("(multiple-value-list (binding-exit (list 41) 8 (list 42) "
                    "(lambda (exit) (declare (ignorable exit)) (egcl-ext:gc :full t) "
                    + action + ")))") == expected
        assert call("(list *sample-cell* *print-base* *second-cell*)") == "(7 10 13)"
    # Saved imports and live references both observe changes after
    # compilation, including unbound slots in an enclosing PROGV.
    (work / "saved-cell.lisp").write_text(
        "(declaim (special *sample-cell*))\n(defun saved-cell () *sample-cell*)\n")
    assert call('(load (compile-file "saved-cell.lisp" :verbose nil))') == "T"
    for reader in ("read-sample", "saved-cell"):
        check_inline_cell(dump, reader.upper(), "T1")
        assert call(f"(dotimes (i 12000) ({reader}))") == "NIL"
        if not disabled:
            promoted(reader)
            check_inline_cell(dump, reader.upper())
        assert call(f"(progv '(*sample-cell*) nil (handler-case ({reader}) "
                    "(unbound-variable (c) (eq (cell-error-name c) '*sample-cell*))))") == "T"
        assert call(f"(let ((*sample-cell* nil)) (list ({reader}) "
                    f"(progn (setq *sample-cell* 9) (egcl-ext:gc :full t) ({reader}))))") == "(NIL 9)"
        assert call(f"({reader})") == "7"
    # Rebind a movable symbol through the same list across a full
    # collection. Both normal return and THROW must undo the store.
    (work / "rebind.lisp").write_text(
        "(defun saved-rebind (names source fn) "
        "(progv names (mapcar #'symbol-value source) (funcall fn)))\n")
    assert call('(load (compile-file "rebind.lisp" :verbose nil))') == "T"
    assert call("(defvar *scope-names* (list '*sample-cell*))") == "*SCOPE-NAMES*"
    assert call("(dotimes (i 12000) (saved-rebind *scope-names* *scope-names* #'read-sample))") == "NIL"
    if not disabled:
        promoted("saved-rebind")
    assert call("(list (saved-rebind *scope-names* *scope-names* (lambda () "
                "(setq *sample-cell* (list 8)) (egcl-ext:gc :full t) (read-sample))) "
                "(read-sample) (catch 'exit (saved-rebind *scope-names* *scope-names* "
                "(lambda () (setq *sample-cell* (list 9)) (egcl-ext:gc :full t) "
                "(throw 'exit (read-sample))))) (read-sample))") == "((8) 7 (9) 7)"
    # The callback may return zero values or spill beyond the register
    # prefix. Neither conditional restore may disturb the count or tail.
    call("(defparameter *two-names* (list '*sample-cell* '*second-cell*))")
    for names in ("nil", "*scope-names*", "*two-names*"):
        assert call(f"(multiple-value-list (saved-rebind {names} {names} "
                    "(lambda () (values))))") == "NIL"
        assert call(f"(multiple-value-list (saved-rebind {names} {names} "
                    "(lambda () (values 1 2 3 4 (list 5)))))") == "(1 2 3 4 (5))"
    # A non-list tail must miss the pair probe before reading the next
    # cons. An invalid second name must not publish the first binding.
    for malformed in ("(cons '*sample-cell* 42)", "(list '*sample-cell* 42)"):
        assert call(f"(let ((*sample-cell* 11) (names {malformed})) "
                    "(list (handler-case (saved-rebind names names (lambda () :entered)) "
                    "(error () :invalid)) (incf *sample-cell*)))") == "(:INVALID 12)"
    # The short PROGV path must read both bindings before rebinding either.
    for names in ("*two-names*", "(list '*sample-cell* '*sample-cell*)"):
        assert call(f"(let ((*sample-cell* 11) (*second-cell* 22) (names {names})) "
                    "(list (catch 'out (saved-rebind names names (lambda () "
                    "(incf *sample-cell*) (egcl-ext:gc :full t) "
                    "(throw 'out (list *sample-cell* *second-cell*))))) "
                    "*sample-cell* *second-cell*))") == "((12 22) 11 22)"
    assert call("(let ((*sample-cell* 11) (*second-cell* 22)) "
                "(list (saved-rebind *two-names* *two-names* (lambda () "
                "(incf *sample-cell*) (incf *second-cell*) (egcl-ext:gc :full t) "
                "(list *sample-cell* *second-cell*))) "
                "*sample-cell* *second-cell*))") == "((12 23) 11 22)"

    # A scalar return remains a GC root during cleanup. On a transfer the
    # landing owns the original packet, unless cleanup supersedes it.
    (work / "cleanup-call.lisp").write_text(
        "(defvar *cleanup-count* 0)\n"
        "(defun finish-call (replace) (incf *cleanup-count*) "
        "(when replace (throw 'leave :replacement)) (egcl-ext:gc :full t))\n"
        "(defun maybe-leave (x) (if x (list x) (throw 'leave (values 1 2 3 4 5))))\n"
        "(defun protect-one (x replace) (unwind-protect (values (maybe-leave x)) "
        "(finish-call replace)))\n")
    assert call('(load (compile-file "cleanup-call.lisp" :verbose nil))') == "T"
    assert call("(protect-one 42 nil)") == "(42)"
    assert call("(multiple-value-list (catch 'leave (protect-one nil nil)))") == "(1 2 3 4 5)"
    assert call("(catch 'leave (protect-one 42 t))") == ":REPLACEMENT"
    assert call("(catch 'leave (protect-one nil t))") == ":REPLACEMENT"
    assert call("*cleanup-count*") == "4"
    # Both an image symbol and a movable symbol can have local bindings.
    for name in ("*print-base*", "*sample-cell*"):
        assert call(f"(progv '({name}) '(11) (egcl-ext:gc :full t) "
                    f"(eql (symbol-value '{name}) 11))") == "T"
        assert call(f"(progv '({name}) nil (handler-case (symbol-value '{name}) "
                    f"(unbound-variable (c) (eq (cell-error-name c) '{name}))))") == "T"
    assert call("(list *print-base* *sample-cell*)") == "(10 7)"
    assert call('(let ((s (make-symbol "MOVABLE-CELL"))) (set s (list 42)) '
                '(egcl-ext:gc :full t) (list (symbol-value s) '
                '(progv (list s) (list nil) (list (boundp s) (symbol-value s))) '
                '(symbol-value s) (progn (makunbound s) (boundp s))))') == "((42) (T NIL) (42) NIL)"
    # BOUNDP and SYMBOL-VALUE must agree on a shadowed unbound slot.
    # A cached local value must survive neither a write nor a stack exit.
    assert call('(let ((s (make-symbol "SHADOW"))) (set s 4) '
                '(list (symbol-value s) (progn (set s 5) (symbol-value s)) '
                '(progv (list s) nil (list (boundp s) '
                '(handler-case (symbol-value s) (unbound-variable () :missing)) '
                '(progn (set s (list 6)) (symbol-value s)) '
                '(progn (egcl-ext:gc :full t) (symbol-value s)) '
                '(progn (makunbound s) (boundp s)))) (symbol-value s)))') == (
                    "(4 5 (NIL :MISSING (6) (6) NIL) 5)")
    # Repeated reads must follow rebinding, writes and non-local exits
    # even with intervening control records and a moving collection.
    assert call('(let* ((s (make-symbol "DEEP")) '
                '(names (loop repeat 256 collect (make-symbol "OTHER")))) '
                '(set s 7) (list (symbol-value s) (progv (list s) (list 8) '
                '(progv names nil (list (symbol-value s) '
                '(progn (egcl-ext:gc :full t) (symbol-value s)) '
                "(catch 'out (progv (list s) '(9) (set s 10) (throw 'out (symbol-value s)))) "
                '(symbol-value s) (set s 11) (symbol-value s)))) '
                '(symbol-value s)))') == "(7 (8 8 10 8 11 11) 7)"
    assert call("(list (symbol-value nil) (symbol-value t) (symbol-value :key))") == "(NIL T :KEY)"

    # A hot global cache entry must reload the shared word after a
    # worker writes it. A worker-local binding must remain private.
    assert call("""(list (read-sample) (saved-cell)
                 (egcl-thread:join-thread
                   (egcl-thread:make-thread
                     (lambda ()
                       (setq *sample-cell* (list 31))
                       (let ((*sample-cell* 42))
                         (list (read-sample) (saved-cell))))))
                 (read-sample) (saved-cell)
                 (progn (setq *sample-cell* 7) (read-sample)))""") == "(7 7 (42 42) (31) (31) 7)"

    # Exercise both promoted readers after detaching and importing the
    # bound symbol. The resident compiler protects the KEYWORD package,
    # so adoption into KEYWORD is covered in tests/preview/packages.lisp.
    assert call("(let ((s '*sample-cell*) (p (make-package :cell-target :use nil))) "
                "(unintern s) (import s p) (set s 23) "
                "(list (read-sample) (saved-cell) "
                "(progn (unintern s p) (set s 7) (read-sample)) (saved-cell)))") == "(23 23 7 7)"


def check_character_reads(call, promoted):
    assert call("(defvar *view* (make-array 2 :element-type 'character :displaced-to "
                "(make-array 3 :element-type 'character :displaced-to \"abλ😀\" "
                ":displaced-index-offset 1) :displaced-index-offset 1))") == "*VIEW*"
    for op in ("char", "schar"):
        name = f"read-{op}-code"
        assert call(f"(defun {name} (s i) (char-code ({op} s i)))") == name.upper()
        assert call(f'(dotimes (i 12000) ({name} "abc" 1))') == "NIL"
        promoted(name)
        assert call(f'(list ({name} "a" 0) ({name} "λ" 0) ({name} "😀" 0))') == "(97 955 128512)"
        assert call(f"(let* ((s (copy-seq \"a\")) (old ({name} s 0))) "
                    "(setf (schar s 0) (code-char 128512)) (egcl-ext:gc :full t) "
                    f"(list old ({name} s 0)))") == "(97 128512)"
        # The handler must see the logical index, even after displacement.
        for owner, index, datum in [('"a"', '-1', '-1'), ('42', '1', '42'),
                                    ('*view*', '2', '2'), ('*view*', '1/2', '1/2')]:
            if op == "schar" and owner == "*view*":
                datum = owner
            assert call(f"(handler-case ({name} {owner} {index}) "
                        f"(type-error (e) (eql (type-error-datum e) {datum})))") == "T"
        if op == "char":
            assert call(f"({name} *view* 1)") == "128512"


def check_branch_tests(work, call, promoted):
    # No boolean join should survive in the input to either native tier.
    for name in ("live-decision", "file-decision"):
        # Falling back from a predicate to a primary value must still
        # respect NOTINLINE, including the named FUNCALL path.
        opaque = name + "-opaque"
        forms = [
            f"(defun {name} (a b c) (if (or (and (eq a b) (eq b c)) (eq a c)) 11 22))",
            f"(defun {opaque} (a b) (declare (notinline eq)) "
            "(list (if (and a (eq a b)) 11 22) (funcall #'eq a b)))",
        ]
        if name.startswith("file"):
            (work / "decision.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "decision.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        ops = f"(egcl.xc::core-function-operations (egcl.xc::loaded-core #'{name}))"
        assert call(f"(let ((ops {ops})) (list (count :branch-eq ops :key #'second) "
                    "(count :branch-nil ops :key #'second) "
                    "(count :symbol ops :key #'second)))") == "(3 0 0)"
        for tier in (1, 2):
            if tier == 2:
                assert call(f"(loop repeat 3000 sum ({name} nil t nil))") == "33000"
                promoted(name)
            assert call(f"(egcl-ext:function-tier '{name})") == str(tier)
            assert call(f"(list ({name} nil nil nil) ({name} t nil t) "
                        f"({name} nil nil t) ({name} nil t t))") == "(11 11 22 22)"

        assert call(f"(let* ((core (egcl.xc::loaded-core #'{opaque})) "
                    "(ops (egcl.xc::core-function-operations core)) "
                    "(sites (egcl.xc::core-function-notinline core))) "
                    "(list (count :branch-eq ops :key #'second) (length sites) "
                    "(loop for op in ops count (and (eq (second op) :call) "
                    "(member (first op) sites)))))") == "(0 2 2)"
        for tier in (1, 2):
            if tier == 2:
                call(f"(dotimes (i 3000) ({opaque} :a :a))")
                promoted(opaque)
            assert call(f"(egcl-ext:function-tier '{opaque})") == str(tier)
            assert call(f"(list ({opaque} :a :a) ({opaque} :a :b) ({opaque} nil nil))") == (
                "((11 T) (22 NIL) (22 T))")

    # Side effects occur in source order. The right EQ operand changes
    # the binding, so the left operand must already have been saved.
    call("""(defun decide-once (x)
      (let ((n 0))
        (values (if (or (and (eq x (progn (incf n) (setq x :b)))
                             (progn (incf n) (values t nil)))
                        (progn (incf n 10) (values))) 1 2)
                n x)))""")
    for tier in (1, 2):
        if tier == 2:
            call("(dotimes (i 3000) (decide-once :b))")
            promoted("decide-once")
        assert call("(multiple-value-list (decide-once :a))") == "(2 11 :B)"
        assert call("(multiple-value-list (decide-once :b))") == "(1 2 :B)"
    assert call("(multiple-value-list (or nil (and t (values 3 4))))") == "(3 4)"
    assert call('(or (values 7 8) (error "unexpected"))') == "7"


def check_application_frames(work, call, dump, disabled, promoted):
    # The 24 updates used to require 52 distinct homes in both tiers.
    # Force overflow after the first few updates to exercise recovery.
    updates = " ".join(["(incf x y)"] * 24)
    for name in ("repl-updates", "file-updates"):
        form = f"(defun {name} (x y) {updates} (values x y))"
        if name.startswith("file"):
            (work / "updates.lisp").write_text(form)
            assert call('(load (compile-file "updates.lisp" :verbose nil))') == "T"
        else:
            call(form)
        marker = b"COMMON-LISP-USER::" + name.upper().encode() + b"\0"
        check_frame(dump, b"T1:" + marker)
        assert call(f"(loop repeat 5000 sum ({name} 1 2))") == "245000"
        if not disabled:
            promoted(name)
            check_frame(dump, b"T2:" + marker)
        assert call(f"(multiple-value-list ({name} (- most-positive-fixnum 9) 2))") == (
            f"({2**62 + 38} 2)")
        assert call(f"(multiple-value-list ({name} 1 0.5))") == "(13.0 0.5)"

    # Anonymous helpers retain the closure environment in addition to
    # their arguments. Pack the same temporary chain before either tier.
    for name in ("live-adder", "file-adder"):
        body = f"(defun {name} (y) (lambda (x) {updates} {updates} (values x y)))"
        if name.startswith("file"):
            (work / "adder.lisp").write_text(body)
            assert call('(load (compile-file "adder.lisp" :verbose nil))') == "T"
        else:
            call(body)
        marker = f"COMMON-LISP-USER::{name.upper()}/LOCAL-0\0".encode()
        check_frame(dump, b"T1:" + marker)
        call(f"(defparameter *adder* ({name} 2))")
        assert call("(loop repeat 5000 sum (funcall *adder* 1))") == "485000"
        if not disabled:
            deadline = time.monotonic() + 15
            while not installed(dump, b"T2:" + marker):
                assert time.monotonic() < deadline, marker
                call("(dotimes (i 500) (funcall *adder* i))")
                time.sleep(.02)
            check_frame(dump, b"T2:" + marker)
        call("(egcl-ext:gc :full t)")
        assert call("(multiple-value-list (funcall *adder* (- most-positive-fixnum 9)))") == (
            f"({2**62 + 86} 2)")

    # Recovery must resume at the guarded addition without repeating
    # earlier updates. Eight misses retire the specialized body.
    call(f"""(defun update-sum (v x y)
      {updates}
      (dotimes (i (length v) x) (incf x (svref v i))))""")
    assert call("(loop repeat 20000 sum (update-sum #(1 2 3) 1 2))") == "1100000"
    if not disabled:
        promoted("update-sum")
    for _ in range(8):
        assert call("(update-sum #(1 2.5 3) 1 2)") == "55.5"
    assert call("(egcl-ext:function-tier 'update-sum)") == "1"

    # A later typed local and a captured value span the temporary chain.
    call(f"""(defun retain-update (x y)
      (let ((remember (lambda () x)))
        {updates}
        (let ((z (the fixnum (+ y 7))))
          (declare (type fixnum z))
          (values remember z))))""")
    assert call("(multiple-value-bind (fn z) (retain-update 1 2) "
                "(egcl-ext:gc :full t) (list (funcall fn) z))") == "(49 9)"


def installed_body(dump, name, package="COMMON-LISP-USER", tier="T2"):
    marker = f"{tier}:{package}::{name}\0".encode()
    with dump.open("rb") as records, mmap.mmap(records.fileno(), 0, access=mmap.ACCESS_READ) as data:
        start = data.find(marker)
        assert start >= 56, marker
        size = int.from_bytes(data[start - 16:start - 8], "little")
        return data[start + len(marker):start + len(marker) + size]


def binding_guard_count(dump, name, *, arithmetic=True):
    # Promoted callees no longer increment T1 counters. Inspect the
    # actual T2 load record for the guard against the pinned identity.
    code = installed_body(dump, name)
    guards = 0
    if platform.machine() == "aarch64":
        # LDAR X9,[X9] followed by MOVZ/MOVK into X16, CMP X9,X16 and B.NE.
        words = [int.from_bytes(code[i:i+4], "little") for i in range(0, len(code), 4)]
        for i, word in enumerate(words):
            if word == 0xc8dffd29:
                assert [w & 0xffe0001f for w in words[i+1:i+5]] == [
                    0xd2800010, 0xf2a00010, 0xf2c00010, 0xf2e00010], name
                assert words[i+5] == 0xeb10013f and words[i+6] & 0xff00001f == 0x54000001, name
                guards += 1
        return guards
    for i in range(len(code) - 22):
        if (code[i:i + 2] == b"\x48\xa1" and code[i + 10:i + 12] == b"\x49\xbb"
                and code[i + 20:i + 23] == b"\x4c\x39\xd8"):
            # The successful arithmetic path needs no frame clear.
            if arithmetic:
                assert b"\x0f\x57\xc0" not in code[:i], name
            guards += 1
    return guards


def check_stream_calls(call, dump):
    # Keep these promotions inside a single input. The boundary compiler
    # already resolves image imports when the REPL regains control.
    call("(defun emit-one (ch stream) (values (write-char ch stream)))")
    call("(defun take-one (stream eofp fallback) (read-char stream eofp fallback))")
    call("(defun peek-one (stream eofp fallback) (peek-char t stream eofp fallback))")
    result = call("""(let ((text (make-string 100000 :initial-element #\\x)))
      (dotimes (k 1000)
        (let ((out (make-string-output-stream)) (in (make-string-input-stream text)))
          (dotimes (i 100000)
            (unless (eql (peek-one in t nil) #\\x) (error "bad peek"))
            (emit-one (take-one in t nil) out))
          (unless (string= text (get-output-stream-string out)) (error "stream copy failed")))
        (when (and (= 2 (egcl-ext:function-tier 'emit-one))
                   (= 2 (egcl-ext:function-tier 'peek-one))
                   (= 2 (egcl-ext:function-tier 'take-one))) (return :ready))))""")
    assert result == ":READY", result
    for name in ("EMIT-ONE", "TAKE-ONE"):
        assert binding_guard_count(dump, name, arithmetic=False) == 1, name
    # PEEK-CHAR T consults the current readtable even for characters
    # above space. A binding guard alone cannot justify returning one.
    assert installed_body(dump, "PEEK-ONE")
    assert call(r'(let ((*readtable* (copy-readtable nil)) '
                r'      (s (make-string-input-stream (copy-seq "xxa")))) '
                r'(set-syntax-from-char #\x #\Space) '
                r'(list (peek-one s t nil) (read-char s) (peek-one s nil :end)))'
                ) == r"(#\a #\a :END)"
    assert call(r'(peek-one (make-string-input-stream (copy-seq "xxa")) t nil)') == r"#\x"
    call("(egcl-ext:gc :full t)")
    # Codes below space need the full whitespace test. Preserve the
    # original arguments on every miss, including the EOF default.
    assert call(r'(let ((s (make-string-input-stream (copy-seq "  λ")))) '
                r'(list (char-code (peek-one s t nil)) (char-code (read-char s)) '
                r'(peek-one s nil :end) (handler-case (peek-one s t nil) (end-of-file () :eof)) '
                r'(progn (close s) (handler-case (peek-one s nil :x) (stream-error () :closed)))))'
                ) == "(955 955 :END :EOF :CLOSED)"
    assert call(r'(let ((s (make-string-input-stream (string (code-char 0))))) '
                r'(list (char-code (peek-one s t nil)) (char-code (read-char s))))') == "(0 0)"
    assert call(r'(multiple-value-list (take-one (make-string-input-stream "x") t nil))') == r"(#\x)"
    assert call("(let ((s (make-string-input-stream (copy-seq \"aλ\") 1))) "
                "(list (char-code (take-one s t nil)) (take-one s nil :done) "
                "(handler-case (take-one s t nil) (end-of-file () :eof))))") == "(955 :DONE :EOF)"
    assert call("(let ((s (make-string-output-stream))) "
                "(dotimes (i 17) (emit-one #\\y s)) (get-output-stream-string s))") == '"yyyyyyyyyyyyyyyyy"'
    # Exercise full-width lanes and the stream limit before the end of
    # the backing string. A missed EOF guard must preserve the fallback.
    assert call("""(let* ((ch (code-char 128512)) (text (make-string 20 :initial-element ch))
                          (in (make-string-input-stream text 1 18))
                          (out (make-string-output-stream)))
                     (dotimes (i 17)
                       (unless (eql ch (emit-one (take-one in t nil) out)) (error "bad lane")))
                     (list (take-one in nil :done) (string= text (get-output-stream-string out)
                                                             :start1 1 :end1 18)))""") == "(:DONE T)"
    assert call("(let ((s (make-string-output-stream))) (close s) "
                "(handler-case (emit-one #\\x s) (stream-error () :closed)))") == ":CLOSED"


def check_large_application(call):
    # More than 1,024 Core words, with a hot first arm and cold exits.
    arms = " ".join(f"((= x {i}) {i + 1})" for i in range(30))
    call(f"(defun many-branches (x) (cond {arms} (t 0)))")
    assert call("""(progn
      (dotimes (k 1000)
        (unless (= 100000 (loop repeat 100000 sum (many-branches 0)))
          (error "wrong first arm"))
        (when (= 2 (egcl-ext:function-tier 'many-branches)) (return)))
      (list (egcl-ext:function-tier 'many-branches)
            (many-branches 28) (many-branches -1)))""") == "(2 29 0)"


def check_literal_callers(call, dump):
    # Both wrappers refer to a symbol in their own pool. The callee
    # must still be guarded and the fallback must see the original args.
    call("(defun inc-leaf (x) (+ x 1))")
    call("(defun tag-check (x) (if (characterp x) 0 (inc-leaf x)))")
    call("(defun pick-leaf (x tag) (declare (ignore tag)) (+ x 1))")
    call("(defun send-tag (x) (pick-leaf x :item))")
    for name in ("tag-check", "send-tag"):
        assert call(f"""(progn
          (dotimes (k 1000)
            (unless (= 4200000 (loop repeat 100000 sum ({name} 41)))
              (error "incorrect inline result"))
            (when (= 2 (egcl-ext:function-tier '{name})) (return)))
          (egcl-ext:function-tier '{name}))""") == "2"
        assert binding_guard_count(dump, name.upper(), arithmetic=False) == 1, name
    assert call("(send-tag 1/2)") == "3/2"
    assert call("(send-tag most-positive-fixnum)") == str(2**62)
    call("(defun inc-leaf (x) (- x 1))")
    call("(defun pick-leaf (x tag) (list tag x))")
    call("(egcl-ext:gc :full t)")
    assert call(r"(list (tag-check #\x) (tag-check 41) (send-tag 41))") == "(0 40 (:ITEM 41))"


def check_variable_shift(call, dump, promoted):
    call("""(defun reverse-bits (bits)
               (do ((i 0 (1+ i)) (code 0))
                   ((>= i 16) code)
                 (setf code (logior (ash code 1) (logand bits 1))
                       bits (ash bits -1))))""")
    call("(dotimes (i 10000) (reverse-bits i))")
    promoted("reverse-bits")
    for x in (0, -1, 0x1234, -0x4321, 2**62 - 1, 2**90 + 7, -(2**85) - 13):
        expected = int(f"{x & 0xffff:016b}"[::-1], 2)
        assert call(f"(reverse-bits {x})") == str(expected), x
    assert call("(handler-case (reverse-bits 1/2) (type-error () :invalid))") == ":INVALID"

    # A checked table load bounds each update, even without a
    # declaration on the accumulator. A boxed table can exceed it.
    call("""(defun shifted-sum (v)
              (let ((s 0))
                (dotimes (i 15 s)
                  (setf s (ash (+ s (aref v i)) 1)))))""")
    call("""(defparameter *counts* (make-array 15 :element-type '(unsigned-byte 16)
                                                  :initial-element 65535))""")
    assert call("(dotimes (i 12000) (shifted-sum *counts*))") == "NIL"
    promoted("shifted-sum")
    largest = 65535 * (2**16 - 2)
    assert call("(shifted-sum *counts*)") == str(largest)
    call("(setf (aref *counts* 14) 0)")
    assert call("(shifted-sum *counts*)") == str(largest - 2 * 65535)
    assert call("(shifted-sum (make-array 15 :initial-element (ash 1 80)))") == str((2**16 - 2) << 80)
    assert call("(handler-case (shifted-sum #(1 2)) (type-error () :short))") == ":SHORT"

    # Every shifted value fits. The count crosses zero, so the compiler
    # can bias it to a right shift only after proving both endpoints.
    call("""(defun bit-window (word offset index)
             (declare (type (signed-byte 33) word)
                      (type (integer 0 7) offset) (type (integer 0 4) index))
             (ash word (+ offset (* index -8))))""")
    call("(dotimes (i 12000) (bit-window -12345 3 2))")
    promoted("bit-window")
    code = installed_body(dump, "BIT-WINDOW")
    if platform.machine() == "aarch64":
        # LSL #7, add the tagged bias, untag the distance and ASRV.
        assert bytes.fromhex("00 e0 79 d3 29 39 00 91 29 fd 41 d3 00 28 c9 9a") in code
        assert bytes.fromhex("10 20 c9 9a 11 2a c9 9a") not in code
    else:
        assert bytes.fromhex("48 c1 e0 07") in code and bytes.fromhex("48 d3 f8") in code
        assert bytes.fromhex("49 d3 e3 49 d3 fb") not in code
    for word in (-2**32, -55, -1, 0, 123, 2**32 - 1):
        for offset, index in ((0, 4), (7, 4), (7, 1), (0, 0), (7, 0)):
            n = offset - 8 * index
            expected = word << n if n >= 0 else word >> -n
            assert call(f"(bit-window {word} {offset} {index})") == str(expected)
    for args in ("1 -1 0", "1 8 0", "1 1 5", "4294967296 7 0"):
        assert call(f"(handler-case (bit-window {args}) (type-error () :invalid))") == ":INVALID"

    # The final right shift may reach 63. One more would wrap to zero.
    # One more input bit can also overflow the intermediate left shift.
    for name, width, low in (("window-edge", 56, -56),
                             ("window-wrap", 56, -57),
                             ("window-wide", 57, -56)):
        call(f"""(defun {name} (x n)
                   (declare (type (signed-byte {width}) x) (type (integer {low} 7) n))
                   (ash x n))""")
        call(f"(dotimes (i 12000) ({name} i 1))")
        promoted(name)
        code = installed_body(dump, name.upper())
        bias = "00 e0 79 d3 29 39 00 91" if platform.machine() == "aarch64" else "48 c1 e0 07"
        assert (bytes.fromhex(bias) in code) == (name == "window-edge"), name
        bound = 1 << (width - 1)
        for x in (-bound, -1, 0, bound - 1):
            for n in (low, -1, 0, 7):
                expected = x << n if n >= 0 else x >> -n
                assert call(f"({name} {x} {n})") == str(expected), (name, x, n)

    call("(defun shift-by (x n) (ash x n))")
    for tier in ("T1", "T2"):
        if tier == "T2":
            call("(dotimes (i 10000) (shift-by i 3))")
            promoted("shift-by")
        code = installed_body(dump, "SHIFT-BY", tier=tier)
        if platform.machine() == "aarch64":
            assert bytes.fromhex("10 20 c9 9a 11 2a c9 9a") in code
            assert bytes.fromhex("00 28 c9 9a") in code
        else:
            assert b"\x48\xd3\xe0" in code and b"\x48\xd3\xf8" in code
        for x in (-2**62, -9, -1, 0, 1, 7, 2**62 - 1, 2**75):
            for n in (-2**62, -64, -62, -3, 0, 1, 60, 61, 62, 63, 64):
                expected = x << n if n >= 0 else x >> -n
                assert call(f"(shift-by {x} {n})") == str(expected), (tier, x, n)
        for args in ("nil 1", "1 nil", "1/2 2", "1 1/2"):
            assert call(f"(handler-case (shift-by {args}) (error () :invalid))") == ":INVALID"


def check_product_retry(call, dump):
    # The first overflow must resume at the product, after the side effect.
    body = """(x counts)
               (dotimes (i 4 x)
                 (incf (svref counts 0))
                 (setf x (* x 3)))"""
    call(f"(defun make-scaler () (flet ((scale {body})) #'scale))")
    call(f"(defun named-scale {body})")
    call(f"(defun shift-scale {body.replace('(* x 3)', '(ash x 1)')})")
    call("(defparameter *scaler* nil)")
    call("(defparameter *steps* (vector 0))")
    tier = "(egcl-ext:function-tier *scaler*)"

    def heat():
        deadline = time.monotonic() + 20
        while call(tier) != "2":
            assert time.monotonic() < deadline
            assert call("(loop repeat 10000 sum (funcall *scaler* 1 *steps*))") == str(10000 * scale)
            time.sleep(.03)

    def overflow(n, value="most-positive-fixnum"):
        assert call("(setf (svref *steps* 0) 0)") == "0"
        assert call(f"""(loop repeat {n} always
                         (= (funcall *scaler* {value} *steps*)
                            (* {value} {scale})))""") == "T"
        assert call("(svref *steps* 0)") == str(4 * n)

    # Named and lifted loops use different T1 sampling policies.
    for source, scale in (("(make-scaler)", 81), ("#'named-scale", 81), ("#'shift-scale", 16)):
        call(f"(progn (setf *scaler* {source}) nil)")
        heat()
        if platform.machine() == "aarch64" and source.startswith("#'"):
            code = installed_body(dump, source[2:].upper())
            # The tagged product fits when SMULH sign-extends MUL.
            assert bytes.fromhex("10 7c 09 9b 11 7c 49 9b 3f fe 90 eb") in code, source
        overflow(6)
        overflow(1, "most-negative-fixnum")
        assert call(tier) == "2"
        overflow(1)
        assert call(tier) == "1"
        heat()
        overflow(9)
        assert call(tier) == "2"
        if source == "#'shift-scale":
            # The widened version must still reject a non-integer.
            assert call("""(handler-case (funcall *scaler* 1/3 *steps*)
                             (type-error (c) (list (type-error-datum c)
                                                  (type-error-expected-type c))))""") == "(1/3 INTEGER)"
        else:
            assert call("(funcall *scaler* 1/3 *steps*)") == "27"

    # Only the successful guarded product is known to fit. Overflow
    # must still execute TYPEP on the actual bignum in T1.
    call("(defun doubled-fixnum-p (x) (typep (* x -2) 'fixnum))")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'doubled-fixnum-p)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (doubled-fixnum-p i))")
        time.sleep(.03)
    assert call("(doubled-fixnum-p (ash 1 61))") == "T"
    assert call("(doubled-fixnum-p (- (ash 1 61)))") == "NIL"
    assert call("(doubled-fixnum-p most-negative-fixnum)") == "NIL"
    assert call("(doubled-fixnum-p 1/3)") == "NIL"


def check_scaled_words(call, dump, promoted):
    call("""(defun table-sum (box n)
              (let ((v (car box)) (s 0))
                (dotimes (i n s)
                  (let* ((j (logand i 3))
                         (a (ash j 1))
                         (b (1+ (ash j 1))))
                    (declare (type (integer 0 7) a b))
                    (incf s (+ (aref v a) (aref v b)))))))""")
    call("""(defparameter *pairs*
              (list (make-array 8 :element-type '(unsigned-byte 16)
                                  :initial-contents '(0 1 10 100 255 256 32768 65535))))""")
    assert call("(dotimes (i 12000) (table-sum *pairs* 8))") == "NIL"
    promoted("table-sum")
    code = installed_body(dump, "TABLE-SUM")
    if platform.machine() == "aarch64":
        # The tagged index already scales by two. Both guarded lanes
        # must load directly with LDRH W0,[X16,X9] and retag the result.
        assert code.count(bytes.fromhex("00 6a 69 78 00 f8 7f d3")) == 2
    else:
        # MOVZX r32,word [base + index*2 + disp8] for both lanes.
        offsets = {code[i+4] for i in range(len(code)-4)
                   if code[i:i+2] == b"\x0f\xb7" and code[i+2] & 0xc7 == 0x44
                   and code[i+3] >> 6 == 1}
        assert {9, 11} <= offsets, offsets
    call("(egcl-ext:gc :full t)")
    assert call("(table-sum *pairs* 8)") == str(2 * sum([0, 1, 10, 100, 255, 256, 32768, 65535]))
    # Guard misses must run the original loop, even for a short table
    # where only the first pair is actually used.
    call("""(defparameter *short-pair* (list (make-array 2 :element-type '(unsigned-byte 16)
                                                          :initial-contents '(17 25))))""")
    assert call("(table-sum *short-pair* 1)") == "42"
    assert call("(handler-case (table-sum *short-pair* 2) (type-error () :range))") == ":RANGE"
    assert call("(table-sum (list #(1 2 3 4 5 6 7 8)) 4)") == "36"


def check_xor_loop(call, dump, promoted):
    # An arbitrary linear map from bytes to pairs of words. Its eight
    # basis vectors define every entry, independently of any polynomial.
    basis = [0x27431989, 0x70008621, 0x9876abc0, 5, 0x2bc4,
             0xf94be72a, 0x80808080, 0x80008001]
    table = []
    for i in range(256):
        word = 0
        for k, mask in enumerate(basis):
            if i & (1 << k):
                word ^= mask
        table.append(word)
    pairs = " ".join(f"{x >> 16} {x & 65535}" for x in table)
    call(f"""(defparameter *pairs* (make-array 512 :element-type '(unsigned-byte 16)
                                      :initial-contents '({pairs})))""")
    call("""(defparameter *input-bytes*
              (let ((v (make-array 71000 :element-type '(unsigned-byte 8))))
                (dotimes (i (length v) v) (setf (aref v i) (mod (* 17 i) 251)))))""")
    for name, shift in [("fold-bytes", 8), ("other-fold", 9)]:
        call(f"""(defun {name} (h l v start count)
           (declare (type (unsigned-byte 16) h l)
                    (type (integer 0 100000) start count))
           (let ((i start) (a *pairs*))
             (declare (type (integer 0 100000) i))
             (dotimes (j count (values h l))
               (let* ((b (logxor (logand l 255) (aref v i)))
                      (u (aref a (* b 2))) (w (aref a (1+ (* b 2)))))
                 (incf i)
                 (setq l (logxor (ash (logand h 255) 8) (ash l -8) w)
                       h (logxor (ash h -{shift}) u))))))""")
        call(f"(dotimes (k 3000) ({name} 13 29 *input-bytes* 3 9))")
        promoted(name)
        code = installed_body(dump, name.upper())
        # Only the eight-bit recurrence permits the checked block helper.
        marker = ("01 01 80 d2 e2 03 00 91 e3 00 80 d2 90 a3 40 f9 00 02 3f d6"
                  if platform.machine() == "aarch64"
                  else "be 08 00 00 00 48 89 e2 b9 07 00 00 00 41 ff 97")
        assert (bytes.fromhex(marker) in code) == (shift == 8), name

    def verify(n):
        value = (13 << 16) | 29
        for i in range(3, n + 3):
            value = (value >> 8) ^ table[(value & 255) ^ (17 * i % 251)]
        got = call(f"(multiple-value-list (fold-bytes 13 29 *input-bytes* 3 {n}))")
        assert got == f"({value >> 16} {value & 65535})", (n, got, value)

    call("(egcl-ext:gc :full t)")
    for n in (0, 1, 1023, 1024, 1025, 1027, 2047, 4095, 8191, 32767, 32768,
              32769, 33791, 33792, 65535, 65536, 65537, 70003):
        verify(n)
    # The final increment exceeds the declared index range even when
    # every input byte exists. The original assertion must still run.
    assert call("""(handler-case
                     (fold-bytes 13 29 (make-array 100001 :element-type '(unsigned-byte 8)
                                                          :initial-element 0)
                                 98000 2001)
                     (type-error () :range))""") == ":RANGE"
    # Mutate the first selected pair in place. The scalar loop must see it.
    index = 29 ^ 51
    table[index] ^= 1
    call(f"(setf (aref *pairs* {2 * index + 1}) {table[index] & 65535})")
    verify(6501)
    assert call("""(handler-case (fold-bytes 13 29 *input-bytes* 70000 1001)
                    (type-error () :range))""") == ":RANGE"


def check_word_loop(call, dump, promoted):
    call("""(defun bump-words (a n)
              (dotimes (i n a)
                (let ((j (logand 7 i)))
                  (setf (aref a j) (logand 65535 (1+ (aref a j)))))))""")
    call("""(defparameter *words* (make-array 8 :element-type '(unsigned-byte 16)
                                                :initial-element 65535))""")
    assert call("(dotimes (i 12000) (bump-words *words* 8))") == "NIL"
    promoted("bump-words")
    code = installed_body(dump, "BUMP-WORDS")
    if platform.machine() == "aarch64":
        assert bytes.fromhex("00 6a 69 78") in code  # LDRH
        assert bytes.fromhex("10 68 29 78") in code  # STRH
    else:
        assert b"\x0f\xb7" in code
    call("(egcl-ext:gc :full t)")
    assert call("(coerce (bump-words *words* 8) 'list)") == "(" + " ".join(["12000"] * 8) + ")"
    # Entry length and layout misses resume in T1. Each successful
    # store before a bounds error must take effect exactly once.
    assert call("""(let ((a (make-array 2 :element-type '(unsigned-byte 16)
                                         :initial-element 65535)))
                    (list (handler-case (bump-words a 3) (type-error () :range))
                          (coerce a 'list)))""") == "(:RANGE (0 0))"
    assert call("(bump-words (vector 0 1 2 3 4 5 6 7) 8)") == "#(1 2 3 4 5 6 7 8)"

    # Successful stores do not prove that an arbitrary future value fits.
    call("""(defun set-words (a x)
              (dotimes (i 8 x) (setf (aref a i) x)))""")
    call("(dotimes (i 12000) (set-words *words* 65535))")
    promoted("set-words")
    for bad in ("65536", "-1", ":bad"):
        assert call(f"""(handler-case (set-words *words* {bad})
                         (type-error () :range))""") == ":RANGE"
        assert call("(aref *words* 0)") == "65535"

    if platform.machine() == "aarch64":
        call("""(defun set-octets (a x)
                  (let ((last nil))
                    (dotimes (i 8 last) (setq last (setf (aref a i) x)))))""")
        call("""(defparameter *bytes* (make-array 8 :element-type '(unsigned-byte 8)))""")
        call("(dotimes (i 12000) (set-octets *bytes* 255))")
        promoted("set-octets")
        assert bytes.fromhex("10 68 29 38") in installed_body(dump, "SET-OCTETS")
        assert call("(set-octets *bytes* 254)") == "254"
        assert call("(coerce *bytes* 'list)") == "(254 254 254 254 254 254 254 254)"
        assert call("""(handler-case (set-octets *bytes* 256)
                         (type-error () :range))""") == ":RANGE"
        assert call("(aref *bytes* 0)") == "254"
        assert call("(set-octets (make-array 8) :generic)") == ":GENERIC"


def check_index_loop(call, dump, promoted):
    call("""(defun slot-index (z)
             (declare (type (integer 0 63) z))
             (let ((i (+ (ash z -3) (logand 7 z))))
               (if (< i 7) i (- i 7))))""")
    call("(defparameter *tokens* (vector 0 1 2 3 4 5 6 7))")
    call("(defparameter *target* (make-array 64))")
    call("""(defun fill-indices (src dst n)
             (dotimes (i n dst)
               (let ((j (slot-index i)))
                 (setf (aref dst i) (aref src j)))))""")
    assert call("(dotimes (i 6000) (fill-indices *tokens* *target* 64))") == "NIL"
    promoted("fill-indices")
    code = installed_body(dump, "FILL-INDICES")
    # Select the original sum on unsigned borrow.
    marker = "30 01 10 eb 20 31 90 9a" if platform.machine() == "aarch64" else "49 0f 42 c3"
    assert bytes.fromhex(marker) in code
    assert call("""(loop for x across (fill-indices *tokens* *target* 64)
                    for i from 0 for y = (+ (ash i -3) (logand i 7))
                    always (= x (if (< y 7) y (- y 7))))""") == "T"
    call("(egcl-ext:gc :full t)")
    call("(setf (aref *tokens* 0) (list :heap))")
    call("(fill-indices *tokens* *target* 1)")
    call("(setf (aref *tokens* 0) 0)")
    call("(egcl-ext:gc)")
    assert call("(aref *target* 0)") == "(:HEAP)"
    assert call("""(list (handler-case (fill-indices *tokens* *target* 65)
                           (type-error () :range) (error () :other))
                          (fill-indices *tokens* (make-array 3 :element-type '(unsigned-byte 8)) 3))""") == "(:RANGE #(0 1 2))"
    call("(defun slot-index (i) (declare (ignore i)) 5)")
    assert call("(aref (fill-indices *tokens* *target* 64) 1)") == "5"


def check_bounded_slice(call, dump, promoted):
    def define(name, bound, step=1):
        call(f"""(defun {name} (v start n)
                  (declare (type (integer 0 {bound}) start n))
                  (let ((j start) (s 0))
                    (declare (type (integer 0 {bound}) j))
                    (dotimes (i n s)
                      (incf s (aref v j))
                      (incf j {step}))))""")
        assert call(f"(dotimes (i 12000) ({name} *slice* 1 8))") == "NIL"
        promoted(name)
        return installed_body(dump, name.upper())

    call("""(defparameter *slice* (make-array 80 :element-type '(unsigned-byte 8)
                                                :initial-element 3))""")
    code = define("bounded-slice", 63)
    # The tagged endpoint must satisfy J's declared range as well
    # as the physical length. Check both the ARM guard and UADALP.
    if platform.machine() == "aarch64":
        assert bytes.fromhex("d0 0f 80 d2 df 00 10 eb") in code
        packed = bytes.fromhex("01 04 c1 3c 20 68 20 6e")
        assert packed in code
        assert packed in define("wide-slice", 512)
        assert packed not in define("stride-slice", 63, 2)
        assert call("""(wide-slice (make-array 512 :element-type '(unsigned-byte 8)
                                               :initial-element 255) 0 512)""") == "130560"
        assert call("""(handler-case (stride-slice *slice* 1 32)
                         (type-error () :range))""") == ":RANGE"
    else:
        assert bytes.fromhex("b8 7e 00 00 00 49 39 c3 0f 87") in code
    assert call("""(loop for n from 0 to 63 always
                      (= (* 3 n) (bounded-slice *slice* (- 63 n) n)))""") == "T"
    assert call("(bounded-slice *slice* 55 8)") == "24"
    assert call("(bounded-slice *slice* 63 0)") == "0"
    # Every byte is in bounds. Only the last index update fails.
    assert call("""(handler-case (bounded-slice *slice* 56 8)
                       (type-error () :range))""") == ":RANGE"
    assert call("(bounded-slice #(1 2 3) 1 2)") == "5"
    assert call("(bounded-slice #() 62 0)") == "0"
    call("(dotimes (i 80) (setf (aref *slice* i) i))")
    call("(egcl-ext:gc :full t)")
    assert call("""(loop for n from 0 to 63 always
                      (= (bounded-slice *slice* (- 63 n) n)
                         (/ (* n (- 125 n)) 2)))""") == "T"
    assert call("""(handler-case (bounded-slice *slice* -1 1)
                     (type-error () :range))""") == ":RANGE"
    assert call("""(handler-case (bounded-slice
                       (make-array 31 :element-type '(unsigned-byte 8)) 0 32)
                     (error () :short))""") == ":SHORT"


def check_scan_interior(call, dump, promoted):
    def define(name, expr):
        call(f"""(defun {name} (v end out j)
                  (let ((i 0))
                    (loop (when (>= i end) (return j))
                          (let ((x (aref v i)))
                            (setf (schar out j) (code-char {expr}))
                            (incf j)
                            (incf i)))))""")
        call(f"(dotimes (i 3000) ({name} *lanes* 96 *wide* 2))")
        promoted(name)
        return installed_body(dump, name.upper())

    call("""(defparameter *lanes* (make-array 96 :element-type '(unsigned-byte 8)))""")
    call("""(dotimes (i 96) (setf (aref *lanes* i) (mod (* i 31) 256)))""")
    call("""(defparameter *wide* (make-string 100))""")
    code = define("widen-bytes", "(if (< x 128) x (+ x 256))")
    # NEON widens eight lanes and stores two full vectors. x86 counts
    # down its unrolled interior in groups of sixteen.
    marker = ("01 a4 10 6f 00 a4 10 2f c0 04 81 ac"
              if platform.machine() == "aarch64" else "49 83 eb 10")
    assert bytes.fromhex(marker) in code, code[:100].hex()
    if platform.machine() == "aarch64":
        # The instruction after STP advances a private source cursor.
        # X7 is an allocatable root at this poll.
        pos = code.index(bytes.fromhex(marker)) + len(bytes.fromhex(marker))
        assert code[pos:pos+4] == bytes.fromhex("31 42 00 91")  # ADD X17,X17,#16
    call("(egcl-ext:gc :full t)")
    assert call("""(loop for n from 0 to 96 always
                      (and (fill *wide* (code-char 1024))
                           (= (widen-bytes *lanes* n *wide* 2) (+ n 2))
                           (= 1024 (char-code (schar *wide* 1)))
                           (= 1024 (char-code (schar *wide* (+ n 2))))
                           (loop for i below n for x = (aref *lanes* i)
                                 always (= (char-code (schar *wide* (+ i 2)))
                                           (if (< x 128) x (+ x 256))))))""") == "T"
    assert call("""(let ((out (make-string 41)))
                     (list (handler-case (widen-bytes *lanes* 96 out 0)
                               (error () :short))
                           (string= out (subseq *wide* 2 43))
                           (widen-bytes #(65 66) 2 out 0) (subseq out 0 2)))""") == (
        '(:SHORT T 2 "AB")')

    # Overlong input commits only the valid prefix. A negative output
    # index must fail before the first store, even with a long input.
    assert call(r"""(let ((out (make-string 100 :initial-element #\!)))
                     (list (handler-case (widen-bytes *lanes* 96 out -1)
                               (error () :negative))
                           (char-code (schar out 0))
                           (handler-case (widen-bytes *lanes* 97 out 1)
                               (error () :long))
                           (string= out *wide* :start1 1 :end1 97
                                               :start2 2 :end2 98)
                           (char-code (schar out 97))))""") == "(:NEGATIVE 33 :LONG T 33)"

    if platform.machine() == "aarch64":
        for bias in (0, 1, 32768, 257):
            name = f"widen-{bias}"
            expr = f"(if (< x 128) x (+ x {bias}))" if bias else "x"
            assert (bytes.fromhex(marker) in define(name, expr)) == (bias != 257)
            assert call(f"""(progn (fill *wide* (code-char 1024))
                              ({name} *lanes* 96 *wide* 1)
                              (loop for i below 96 for x = (aref *lanes* i)
                                    always (= (char-code (schar *wide* (1+ i)))
                                              {expr})))""") == "T"


def check_byte_scan(call, dump, promoted):
    call("""(defparameter *scan* (make-array 1024 :element-type '(unsigned-byte 8)
                                             :initial-element 0))""")
    body = """(v y stop x)
      (declare (type (integer 0 1023) x y stop))
      (let ((n 0))
        (loop (when (or (/= (aref v x) (aref v y)) (= n 53) (= x stop)) (return n))
              (setf x (logand (1+ x) 1023) y (logand (1+ y) 1023)
                    n (logand 63 (1+ n)))))"""
    for name, loop in (("scan-bytes", body), ("scan-stride", body.replace("(1+ y)", "(+ y 2)"))):
        call(f"(defun {name} {loop})")
        assert call(f"(loop repeat 12000 sum ({name} *scan* 3 100 2))") == "636000"
        promoted(name)
        code = installed_body(dump, name.upper())
        # Only adjacent octets permit packed comparisons. Look for
        # CMTST/SHRN on ARM or PCMPEQB/PMOVMSKB on x86.
        marker = ("00 8c 20 4e 00 84 0c 0f" if platform.machine() == "aarch64"
                  else "66 0f 74 c1 66 0f d7 d0")
        assert (bytes.fromhex(marker) in code) == (name == "scan-bytes")
    call("(egcl-ext:gc :full t)")
    # Check every position in the packed chunks and the partial tail.
    assert call("""(loop for i from 0 to 55 always
                    (progn (setf (aref *scan* (+ 200 i)) 1)
                           (prog1 (and (= (min i 53) (scan-bytes *scan* 200 6 7))
                                       (= (min i 53) (scan-bytes *scan* 200 (+ 8 i) 8)))
                             (setf (aref *scan* (+ 200 i)) 0))))""") == "T"
    # At the last eligible start, stop before a high-bit mismatch,
    # then find it in either operand. The next start takes the fallback.
    assert call("""(progn (setf (aref *scan* 1010) 128)
                     (prog1 (list (scan-bytes *scan* 0 1008 959)
                                  (scan-bytes *scan* 0 1012 959)
                                  (scan-bytes *scan* 959 100 0)
                                  (scan-bytes *scan* 0 1012 960))
                       (setf (aref *scan* 1010) 0)))""") == "(49 51 51 50)"
    # Wrap, short arrays and non-octets must use the original loop.
    assert call("""(list (scan-bytes *scan* 1023 10 1022)
                        (scan-bytes #(0 0 1) 1 2 0)
                        (handler-case (scan-bytes #(0 0) 1 5 0) (error () :short))
                        (handler-case (scan-bytes *scan* -1 5 0) (type-error () :range)))""") == (
        "(12 1 :SHORT :RANGE)")


def check_slot_writer(call, dump):
    call("(defclass ink () ((x :accessor pigment)))")
    call("(defparameter *ink* (make-instance 'ink))")
    deadline = time.monotonic() + 20
    while not installed(dump, b"T2:SETF-COMMON-LISP-USER::PIGMENT\0"):
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (setf (pigment *ink*) i))")
        time.sleep(.03)
    code = installed_body(dump, "PIGMENT", "SETF-COMMON-LISP-USER")
    if platform.machine() == "aarch64":
        # STR X0,[X13,X14], MOV X6,#1, MOV X8,#0. X0 still holds the value.
        assert bytes.fromhex("a0 69 2e f8 26 00 80 d2 08 00 80 d2") in code
    else:
        assert bytes.fromhex("4a 89 7c 98 09 48 89 f8") in code  # slot store and return value
    call("(egcl-ext:gc :full t)")
    # Both the heap value fallback and the direct fixnum store count once.
    count = "(egcl-ext:generic-receiver-profile-count '(setf pigment))"
    before = int(call(count))
    assert call("(setf (pigment *ink*) (list :old))") == "(:OLD)"
    call("(egcl-ext:gc)")
    assert call("(list (pigment *ink*) (setf (pigment *ink*) -99) (pigment *ink*))") == (
        "((:OLD) -99 -99)")
    assert int(call(count)) == before + 2
    assert call("(egcl-ext:generic-receiver-profile '(setf pigment))") == (
        f"((INTEGER {before + 1}) (CONS 1))")
    # A new slot changes the offset in the same live class. Invalidate
    # the old line before migrating the receiver, even after a full GC.
    call("(defclass ink () ((pad :initform 17) (x :accessor pigment)))")
    call("(egcl-ext:gc :full t)")
    assert call("(list (setf (pigment *ink*) 23) (slot-value *ink* 'pad) "
                "(pigment *ink*))") == "(23 17 23)"
    call("(defmethod (setf pigment) (v (obj ink)) (setf (slot-value obj 'x) (1+ v)))")
    assert call("(list (setf (pigment *ink*) 41) (pigment *ink*))") == "(42 42)"


def check_arm_field_store(code, offset):
    # LDUR X9,[X0,#offset], TST X9,#1, B.NE before STUR at the same field.
    words = [int.from_bytes(code[i:i+4], "little") for i in range(0, len(code), 4)]
    # An unrelated array read can have the same displacement.
    load = next(i for i in range(len(words) - 2)
                if words[i] == (0xf8400009 | (offset << 12)) and words[i+1] == 0xf240013f)
    assert words[load+2] & 0xff00001f == 0x54000001
    assert (0xf8000009 | (offset << 12)) in words[load+3:]


def check_cursor_fields(call, dump):
    call("(defstruct byte-cursor (index 0 :type (and fixnum (integer 0 *))))")
    call("(defparameter *cursor-data* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 3))")
    call("(defparameter *byte-cursor* (make-byte-cursor))")
    call("""(defun sum-from-cursor (c v n)
             (let ((i (byte-cursor-index c)) (sum 0))
               (loop while (< i n) do (incf sum (aref v i)) (incf i))
               (setf (byte-cursor-index c) i)
               sum))""")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'sum-from-cursor)") != "2":
        assert time.monotonic() < deadline
        call("""(dotimes (i 12000)
                 (setf (byte-cursor-index *byte-cursor*) 0)
                 (sum-from-cursor *byte-cursor* *cursor-data* 6))""")
        time.sleep(.03)
    assert binding_guard_count(dump, "SUM-FROM-CURSOR", arithmetic=False) == 2
    assert call("(sum-from-cursor *byte-cursor* *cursor-data* 8)") == "6"
    assert call("(sum-from-cursor *byte-cursor* *cursor-data* 5)") == "0"
    assert call("(byte-cursor-index *byte-cursor*)") == "8"
    assert call("(handler-case (sum-from-cursor *byte-cursor* *cursor-data* 9) (error () :short))") == ":SHORT"
    assert call("(byte-cursor-index *byte-cursor*)") == "8"
    for invalid in ("-1", "(1+ most-positive-fixnum)"):
        assert call(f"""(handler-case (setf (byte-cursor-index *byte-cursor*) {invalid})
                          (type-error () :range))""") == ":RANGE"
    assert call("(byte-cursor-index *byte-cursor*)") == "8"

    # Field 16 is just past the last signed-byte displacement. Reads,
    # the old-value tag guard and the store must address the same slot.
    padding = " ".join(f"pad{i}" for i in range(16))
    call(f"(defstruct wide-cursor {padding} (pos 0 :type (unsigned-byte 16)))")
    call("(defparameter *wide* (make-wide-cursor :pad0 :first :pad15 :last))")
    call("(defun advance-wide (c x) (setf (wide-cursor-pos c) (+ (wide-cursor-pos c) x)))")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'advance-wide)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (advance-wide *wide* 0))")
        time.sleep(.03)
    code = installed_body(dump, "ADVANCE-WIDE")
    if platform.machine() == "aarch64":
        assert binding_guard_count(dump, "ADVANCE-WIDE", arithmetic=False) == 2
        check_arm_field_store(code, 131)
    else:
        assert bytes.fromhex("41 f6 83 83 00 00 00 01") in code
    assert call("(advance-wide *wide* 65535)") == "65535"
    assert call("(handler-case (advance-wide *wide* 1) (type-error () :range))") == ":RANGE"
    assert call("(list (wide-cursor-pad0 *wide*) (wide-cursor-pad15 *wide*) "
                "(wide-cursor-pos *wide*))") == "(:FIRST :LAST 65535)"


def check_field_recovery(call, dump):
    call("(defstruct cursor (pos 0 :type (unsigned-byte 16)) (step 1 :type (integer 1 16)))")
    call("(defparameter *cursor* (make-cursor))")
    call("(defstruct (extended-cursor (:include cursor)) extra)")
    call("(defparameter *extended* (make-extended-cursor :pos 11 :step 2))")
    call("(defun next-pos (c) (+ (cursor-pos c) (cursor-step c)))")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'next-pos)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (next-pos *cursor*))")
        time.sleep(.03)
    assert binding_guard_count(dump, "NEXT-POS", arithmetic=False) == 2
    # A descendant uses the fallback accessor. Recompilation must
    # abandon the shared exact-layout check and stay in T2.
    assert call("(loop repeat 8 sum (next-pos *extended*))") == "104"
    assert call("(egcl-ext:function-tier 'next-pos)") == "1"
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'next-pos)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (next-pos *extended*))")
        time.sleep(.03)
    assert call("(loop repeat 64 sum (next-pos *extended*))") == "832"
    assert call("(egcl-ext:function-tier 'next-pos)") == "2"
    call("""(defun move-cursor (c n)
             (let ((old (cursor-pos c)))
               (setf (cursor-pos c) (+ old (cursor-step c)))
               (list old (setf (cursor-step c) n))))""")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'move-cursor)") != "2":
        assert time.monotonic() < deadline
        call("(setf (cursor-pos *cursor*) 0)")
        call("(dotimes (i 12000) (move-cursor *cursor* 1))")
        time.sleep(.03)
    assert binding_guard_count(dump, "MOVE-CURSOR", arithmetic=False) == 4
    # No fall-through call dispatch on a field hit. The final writer's
    # range check uses a nonzero lower bound and must return the input.
    code = installed_body(dump, "MOVE-CURSOR")
    if platform.machine() == "aarch64":
        check_arm_field_store(code, 3)
        check_arm_field_store(code, 11)
    else:
        # TEST byte [receiver+disp8],1 followed by JNE. The receiver
        # can stay in its assigned register, including R12 with a SIB.
        guards = re.findall(rb"[\x40\x41]\xf6(?:[\x40-\x43\x45-\x47]|\x44\x24)(.)\x01\x0f\x85", code, re.S)
        assert {b"\x03", b"\x0b"} <= set(guards), guards
    call("(egcl-ext:gc :full t)")
    call("(setf (cursor-pos *cursor*) 5)")
    assert call("(move-cursor *cursor* 3)") == "(5 3)"
    assert call("(list (cursor-pos *cursor*) (cursor-step *cursor*))") == "(6 3)"
    # Resume before the second write. The increment must happen once.
    assert call("(handler-case (move-cursor *cursor* 17) (type-error () :range))") == ":RANGE"
    assert call("(list (cursor-pos *cursor*) (cursor-step *cursor*))") == "(9 3)"
    call("(defun (setf cursor-step) (n c) (egcl-ext:gc :full t) (list n (eq c *cursor*)))")
    assert call("(move-cursor *cursor* 4)") == "(9 (4 T))"
    assert call("(cursor-pos *cursor*)") == "12"


def check_shared_writers(call, dump):
    # Copies of the same argument share its signed minimum word count.
    # Each field still has a separate writer binding and value check.
    call("""(defstruct refill (bits 0 :type (unsigned-byte 32))
                             (n 0 :type (integer 0 32)) (pos 0 :type (unsigned-byte 16)))""")
    call("(defparameter *refill* (make-refill))")
    call("""(defun save-refill (c b n p)
              (setf (refill-bits c) b (refill-n c) n (refill-pos c) p))""")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'save-refill)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (save-refill *refill* i 16 3))")
        time.sleep(.03)
    code = installed_body(dump, "SAVE-REFILL")
    if platform.machine() == "aarch64":
        # One layout load, one signed minimum size guard for four words.
        words = [int.from_bytes(code[i:i+4], "little") for i in range(0, len(code), 4)]
        assert words.count(0xb85fb009) == 1  # LDUR W9,[X0,#-5]
        assert words.count(0xb85ff009) == 1  # LDUR W9,[X0,#-1]
        size = words.index(0x7100113f)  # CMP W9,#4
        assert words[size+1] & 0xff00001f == 0x5400000b  # B.LT
        for offset in (3, 11, 19):
            check_arm_field_store(code, offset)
    else:
        assert bytes.fromhex("83 7f ff 04 0f 8c") in code
        assert bytes.fromhex("41 81 7b ff") not in code
    assert binding_guard_count(dump, "SAVE-REFILL", arithmetic=False) == 3
    call("(egcl-ext:gc :full t)")
    assert call("(save-refill *refill* 100 31 44)") == "44"
    assert call("""(handler-case (save-refill *refill* 200 33 55)
                     (type-error () :range))""") == ":RANGE"
    assert call("(list (refill-bits *refill*) (refill-n *refill*) (refill-pos *refill*))") == "(200 31 44)"
    # A second argument may have the same layout but a different identity.
    # Guard it independently before touching any of its fields.
    call("(defparameter *other-refill* (make-refill))")
    call("""(defun split-refill (a b)
              (setf (refill-bits a) 7 (refill-n b) 8 (refill-pos b) 9))""")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'split-refill)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (split-refill *refill* *other-refill*))")
        time.sleep(.03)
    assert binding_guard_count(dump, "SPLIT-REFILL", arithmetic=False) == 3
    assert call("(list (refill-n *refill*) (refill-pos *other-refill*))") == "(31 9)"
    assert call("(handler-case (split-refill *refill* nil) (type-error () :layout))") == ":LAYOUT"
    call("(defun (setf refill-pos) (p c) (declare (ignore c)) (+ p 7))")
    assert call("(save-refill *refill* 1 2 10)") == "17"
    assert call("(refill-pos *refill*)") == "44"


def check_field_shifts(call, dump):
    call("(defun variable-ash (x n) (ash x n))")
    for phase in range(2):
        if phase:
            deadline = time.monotonic() + 20
            while call("(egcl-ext:function-tier 'variable-ash)") != "2":
                assert time.monotonic() < deadline
                call("(dotimes (i 12000) (variable-ash i 2))")
                time.sleep(.03)
        for x in (0, -1, 3, -5, 2**62 - 1, -(2**62), 2**70):
            for count in (-65, -63, -62, -1, 0, 1, 61, 62, 63, 65):
                assert call(f"(variable-ash {x} {count})") == str(x << count if count >= 0 else x >> -count)
        for args in ("1/2 3", "1 1/2"):
            assert call(f"(handler-case (variable-ash {args}) (type-error () :type))") == ":TYPE"

    call("(defstruct shift-state (bits 0 :type (unsigned-byte 32)))")
    call("(defparameter *shift-state* (make-shift-state))")
    call("""(defun consume-state (s n)
              (declare (type (integer 0 32) n))
              (setf (shift-state-bits s) (ash (shift-state-bits s) (- n))))""")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'consume-state)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (consume-state *shift-state* 3))")
        time.sleep(.03)
    code = installed_body(dump, "CONSUME-STATE")
    if platform.machine() == "aarch64":
        # NEG X9,X9, LSR X9,X9,#1, ASRV X0,X0,X9. No overflow probe.
        assert bytes.fromhex("e9 03 09 cb 29 fd 41 d3 00 28 c9 9a") in code
        assert bytes.fromhex("10 20 c9 9a 11 2a c9 9a") not in code
    else:
        assert bytes.fromhex("48 f7 d9 48 d1 f9 48 d3 f8") in code
        assert bytes.fromhex("49 d3 e3 49 d3 fb") not in code
    call("(setf (shift-state-bits *shift-state*) #xffffffff)")
    assert call("(consume-state *shift-state* 0)") == "4294967295"
    assert call("(consume-state *shift-state* 8)") == "16777215"
    assert call("(consume-state *shift-state* 32)") == "0"
    call("(defun shift-state-bits (s) (declare (ignore s)) (ash 1 62))")
    assert call("(consume-state *shift-state* 32)") == str(1 << 30)
    call("(defun shift-state-bits (s) (declare (ignore s)) -1)")
    assert call("(handler-case (consume-state *shift-state* 1) (type-error () :range))") == ":RANGE"

    call("(defstruct bit-cursor (offset 0 :type (integer 0 32)))")
    call("(defparameter *bits* (make-bit-cursor))")
    call("""(defun pack-octets (c n v)
             (declare (type (integer 0 32) n))
             (let ((i (bit-cursor-offset c)) (bits 0))
               (loop while (< i n) do
                 (setq bits (logior bits (ash (logand v 255) i)))
                 (incf i 8))
               (setf (bit-cursor-offset c) i)
               bits))""")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'pack-octets)") != "2":
        assert time.monotonic() < deadline
        call("""(dotimes (i 12000)
                 (setf (bit-cursor-offset *bits*) 0)
                 (pack-octets *bits* 16 i))""")
        time.sleep(.03)
    assert binding_guard_count(dump, "PACK-OCTETS", arithmetic=False) == 2
    code = installed_body(dump, "PACK-OCTETS")
    if platform.machine() == "aarch64":
        assert bytes.fromhex("29 fd 41 d3 00 20 c9 9a") in code  # LSR then LSLV
    else:
        assert bytes.fromhex("48 d1 f9 48 d3 e0") in code  # untag count, shift left
    call("(egcl-ext:gc :full t)")
    assert call("(pack-octets *bits* 32 -1)") == str(0xffff0000)
    assert call("(pack-octets *bits* 32 1)") == "0"
    # The test bounds the current shift but the final increment may
    # exceed the setter's range. Preserve its error and the old field.
    call("(setf (bit-cursor-offset *bits*) 25)")
    assert call("(handler-case (pack-octets *bits* 32 1) (type-error () :range))") == ":RANGE"
    assert call("(bit-cursor-offset *bits*)") == "25"
    # A replacement reader can return a negative count. The binding
    # guard must resume before the call and permit a right shift.
    call("(defun bit-cursor-offset (c) (declare (ignore c)) -1)")
    assert call("(pack-octets *bits* 1 10)") == "5"


def check_structure_writers(call, dump):
    check_cursor_fields(call, dump)
    check_shared_writers(call, dump)
    check_field_shifts(call, dump)
    check_field_recovery(call, dump)
    check_box_writes(call, dump)


def check_box_writes(call, dump):
    call("(defstruct write-box (n 0 :type (unsigned-byte 8)) item)")
    call("(defparameter *box* (make-write-box))")
    # The array loop samples the operands of the addition.
    call("""(defun store-sum (box xs)
             (let ((n (write-box-n box)))
               (dotimes (i (length xs) box)
                 (setf (write-box-item box) (+ n (svref xs i))))))""")
    call("(setf (write-box-item *box*) 0)")
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'store-sum)") != "2":
        assert time.monotonic() < deadline
        call("(dotimes (i 12000) (store-sum *box* #(1 2 3)))")
        time.sleep(.03)
    assert binding_guard_count(dump, "STORE-SUM", arithmetic=False) == 2
    if platform.machine() == "aarch64":
        check_arm_field_store(installed_body(dump, "STORE-SUM"), 11)
    else:
        assert bytes.fromhex("41 f6 43") in installed_body(dump, "STORE-SUM")
    call("(setf (write-box-n *box*) 1)")
    call("(setf (write-box-item *box*) (list :old))")
    call("(egcl-ext:gc :full t)")
    # Both directions across the immediate/pointer boundary need T1.
    assert call("(write-box-item (store-sum *box* #(9)))") == "10"
    call("(store-sum *box* (vector most-positive-fixnum))")
    call("(egcl-ext:gc :full t)")
    assert call("(write-box-item *box*)") == str(2**62)
    assert call("(write-box-item (store-sum *box* #(1/2)))") == "3/2"
    call("""(defun update-box (x n v)
             (setf (write-box-n x) n) (setf (write-box-item x) v) n)""")
    # Give the owner a REPL boundary to resolve and pin each writer.
    # An uninterrupted live promotion only sees the serialized Core.
    deadline = time.monotonic() + 20
    while call("(egcl-ext:function-tier 'update-box)") != "2":
        assert time.monotonic() < deadline
        assert call("(loop repeat 12000 sum (update-box *box* 42 nil))") == "504000"
        time.sleep(.03)
    assert binding_guard_count(dump, "UPDATE-BOX", arithmetic=False) == 2
    call("(egcl-ext:gc :full t)")
    # An untyped field can change between pointers and immediates.
    for value, expected in [("42", "42"), ("-1", "-1"), ("(list 7)", "(7)"), ("0", "0")]:
        assert call(f"(update-box *box* 128 {value})") == "128"
        call("(egcl-ext:gc)")
        assert call("(write-box-item *box*)") == expected
    if platform.machine() == "aarch64":
        code = installed_body(dump, "UPDATE-BOX")
        check_arm_field_store(code, 3)
        check_arm_field_store(code, 11)
    call("(update-box *box* 255 (list 1 2))")
    call("(egcl-ext:gc)")
    assert call("""(list (handler-case (update-box *box* 256 nil) (type-error () :range))
                        (handler-case (update-box nil 1 nil) (type-error () :layout))
                        (write-box-n *box*) (write-box-item *box*))""") == "(:RANGE :LAYOUT 255 (1 2))"
    call("(defparameter *replacement-args* nil)")
    call("(defun (setf write-box-n) (n obj) (setf *replacement-args* (list n (eq obj *box*))))")
    call("(egcl-ext:gc :full t)")
    assert call("""(list (update-box *box* 9 :new)
                        (write-box-n *box*) (write-box-item *box*) *replacement-args*)""") == "(9 255 :NEW (9 T))"


def check_live_chain(work, call, dump, promoted):
    for source in ("repl", "file"):
        name = source + "-chain"
        form = f"(defun {name} (x y) (let ((sum (+ x y))) (- sum y)))"
        if source == "file":
            (work / "chain.lisp").write_text(form)
            assert call('(load (compile-file "chain.lisp" :verbose nil))') == "T"
        else:
            call(form)
        assert call(f"""(let ((before (egcl-ext:function-tier '{name})))
          (dotimes (k 500)
            (unless (= (loop repeat 100000 sum ({name} 3 7)) 300000)
              (error "wrong difference"))
            (when (= 2 (egcl-ext:function-tier '{name})) (return)))
          (list before (egcl-ext:function-tier '{name})))""") == "(1 2)"
        code = installed_body(dump, name.upper())
        # Each incoming fixnum tag is checked once. Both overflow exits remain.
        if platform.machine() == "aarch64":
            hot = code[:code.index(bytes.fromhex("c0 03 5f d6"))]
            words = [int.from_bytes(hot[i:i+4], "little") for i in range(0, len(hot), 4)]
            # TST Xn,#1. The second operation reuses both tag facts.
            assert sum(w & 0xfffffc1f == 0xf240001f for w in words) == 2, hot.hex()
            # ADDS and SUBS each branch to commit on VC.
            assert [w & 0xffe0fc00 for w, branch in zip(words, words[1:])
                    if branch & 0xff00001f == 0x54000007] == [0xab000000, 0xeb000000], hot.hex()
        else:
            hot = code.split(bytes.fromhex("5dc3"), 1)[0]
            assert hot.count(bytes.fromhex("40f6c701")) == 1, hot.hex()
            assert hot.count(bytes.fromhex("40f6c601")) == 1, hot.hex()
            assert hot.count(bytes.fromhex("0f80")) == 2, hot.hex()
        assert call(f"({name} most-positive-fixnum 1)") == str(2**62 - 1)
        assert call(f"({name} most-negative-fixnum -1)") == str(-(2**62))
        assert call(f"({name} 13 5)") == "13"
        assert call(f"(dotimes (i 8) (assert (= ({name} 1.5 2) 1.5)))") == "NIL"
        assert call(f"(egcl-ext:function-tier '{name})") == "1"
        call(f"(dotimes (i 20000) ({name} 1.5 2))")
        promoted(name)
        assert call(f"(dotimes (i 64) (assert (= ({name} 1.5 2) 1.5)))") == "NIL"
        assert call(f"(egcl-ext:function-tier '{name})") == "2"

    # An unrelated third argument still needs its own check. The first
    # promotion uses a sample on ARM and guesses fixnum on x86-64.
    # Repeated misses demote it, and the retry keeps the returning numeric
    # helper, so floats no longer leave T2.
    call("(defun independent-sub (x y z) (- (+ x y) z))")
    assert call("(dotimes (i 20000) (independent-sub 5 7 3))") == "NIL"
    promoted("independent-sub")
    assert call("(dotimes (i 32) (assert (= (independent-sub 5 7 0.5) 11.5)))") == "NIL"
    assert call("(egcl-ext:function-tier 'independent-sub)") == "1"
    call("(dotimes (i 20000) (independent-sub 5 7 0.5))")
    promoted("independent-sub")
    assert call("(dotimes (i 32) (assert (= (independent-sub 5 7 0.5) 11.5)))") == "NIL"
    assert call("(egcl-ext:function-tier 'independent-sub)") == "2"
    assert call("(independent-sub most-positive-fixnum 0 -1)") == str(2**62)


def check_live_arithmetic(call, dump):
    call("(defun live-seven (x) (+ (- 7 x) 7))")
    assert call("""(let ((before (egcl-ext:function-tier 'live-seven)))
      (dotimes (k 500)
        (unless (= (loop repeat 100000 sum (live-seven 3)) 1100000)
          (error "wrong arithmetic result"))
        (when (= 2 (egcl-ext:function-tier 'live-seven)) (return)))
      (list before (egcl-ext:function-tier 'live-seven)))""") == "(1 2)"
    # The first input overflows SUB, the second only ADD. A tag miss
    # must also preserve the original arguments for the numeric helper.
    assert call("""(list (live-seven most-negative-fixnum)
                         (live-seven (+ most-negative-fixnum 8))
                         (= (live-seven 0.5) 13.5) (live-seven 4))""") == (
        f"({2**62 + 14} {2**62 + 6} T 10)")
    def arm_arithmetic(name):
        code = installed_body(dump, name)
        hot = code[:code.index(bytes.fromhex("c0 03 5f d6"))]
        words = [int.from_bytes(hot[i:i+4], "little") for i in range(0, len(hot), 4)]
        return hot, [w for w, branch in zip(words, words[1:]) if branch & 0xff00001f == 0x54000007]

    if platform.machine() == "aarch64":
        hot, ops = arm_arithmetic("LIVE-SEVEN")
        assert len(ops) == 2 and ops[0] & 0xffe0fc00 == 0xeb000000, hot.hex()
        # SUBS followed by ADDS of tagged 7.
        assert ops[1] & 0xfffffc00 == 0xb1003800, hot.hex()
        acc = ops[0] & 31
        assert acc != 0 and acc == (ops[1] >> 5) & 31 == ops[1] & 31, hot.hex()
    else:
        hot = installed_body(dump, "LIVE-SEVEN").split(bytes.fromhex("5dc3"), 1)[0]
        # SUB and ADD share a non-RAX accumulator. The tagged literal 14
        # belongs in the ADD instruction, including when overflow is possible.
        assert any(hot[i] in (0x48, 0x49) and hot[i + 1] == 0x29
                   and hot[i + 2] >= 0xc0 and (hot[i] & 1 or hot[i + 2] & 7)
                   and hot[i + 3:i + 5] == bytes.fromhex("0f80")
                   and bytes((hot[i], 0x83, 0xc0 | (hot[i + 2] & 7), 14, 0x0f, 0x80)) in hot[i + 9:]
                   for i in range(len(hot) - 4)), hot.hex()

    # These subtracts reach the signed limits of imm8 and imm32 after
    # tagging. Negating the latter to undo SUB would overflow imm32.
    call("(defun live-sub (x) (- (- x -64) -1073741824))")
    assert call("""(progn
      (dotimes (k 500)
        (unless (= (loop repeat 100000 sum (live-sub 3)) 107374189100000)
          (error "wrong difference"))
        (when (= 2 (egcl-ext:function-tier 'live-sub)) (return)))
      (list (egcl-ext:function-tier 'live-sub)
            (live-sub most-positive-fixnum)
            (live-sub (- most-positive-fixnum 64))))""") == (
        f"(2 {2**62 - 1 + 64 + 2**30} {2**62 - 1 + 2**30})")
    assert call("(handler-case (live-sub 'bad) (type-error () :caught))") == ":CAUGHT"
    if platform.machine() == "aarch64":
        hot, ops = arm_arithmetic("LIVE-SUB")
        # Subtracting a negative literal becomes adding its magnitude.
        # Tagged 128 fits an immediate. 2**31 takes a register.
        assert len(ops) == 2 and ops[0] & 0xfffffc00 == 0xb1020000, hot.hex()
        assert ops[1] & 0xffe0fc00 == 0xab000000, hot.hex()
        assert bytes.fromhex("09 00 b0 d2") in hot, hot.hex()  # MOVZ X9,#0x8000,LSL #16

        # Exercise both signs of the shifted immediate and a constant
        # outside the signed 32-bit tagged range.
        for name, expr, delta in (("imm-edge", "(- (- x 2048) 1073741824)", -1073743872),
                                  ("imm-negative", "(+ (+ x -1073741824) -2048)", -1073743872),
                                  ("imm-large", "(+ (+ x 1073741824) 2048)", 1073743872)):
            call(f"(defun {name} (x) {expr})")
            deadline = time.monotonic() + 20
            while call(f"(egcl-ext:function-tier '{name})") != "2":
                assert time.monotonic() < deadline, name
                call(f"(dotimes (i 12000) ({name} i))")
                time.sleep(.03)
            for value in (-2**62, -2**62 + 2048, 2**62 - 1, 2**62 - 2049, -5, 0, 7, "1/3", 2**70):
                assert call(f"(= ({name} {value}) (+ {value} {delta}))") == "T", (name, value)
    else:
        hot = installed_body(dump, "LIVE-SUB").split(bytes.fromhex("5dc3"), 1)[0]
        # Both subtract their tagged literal as an immediate, in any register,
        # including -2**31, whose negation would not fit imm32.
        assert re.search(rb"\x83[\xe8-\xef]\x80\x0f\x80", hot), hot.hex()
        assert re.search(rb"\x81[\xe8-\xef]\x00\x00\x00\x80\x0f\x80", hot), hot.hex()


def check_live_pairs(work, call, dump):
    for source in ("repl", "file"):
        reader, caller = source + "-fields", source + "-pair"
        forms = [f"(defun {reader} (p) (values (car p) (cdr p)))",
                 f"(defun {caller} (x y) ({reader} (cons x y)))"]
        if source == "file":
            (work / "pair.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "pair.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        assert call(f"""(let ((before (egcl-ext:function-tier '{caller})))
          (dotimes (k 500)
            (unless (= (loop repeat 100000 sum ({caller} 42 17)) 4200000)
              (error "wrong field"))
            (when (= 2 (egcl-ext:function-tier '{caller})) (return)))
          (list before (egcl-ext:function-tier '{caller})
                (multiple-value-list ({caller} 13 27))))""") == "(1 2 (13 27))"
        assert binding_guard_count(dump, caller.upper()) == 1, caller
        # The hit returns two values directly, without dispatching the reader.
        code = installed_body(dump, caller.upper())
        if platform.machine() == "aarch64":
            allocated = int(call(f"""(let ((start (egcl-prim:clock 5)))
              (dotimes (i 10000) ({caller} i 42)) (- (egcl-prim:clock 5) start))"""))
            assert allocated < 10000, (caller, allocated)
            # The binding hit returns two values before the allocation.
            guard = code.index(bytes.fromhex("3f 01 10 eb"))
            assert code[guard+16:guard+36] == bytes.fromhex(
                "46 00 80 d2 08 00 80 d2 bf 03 00 91 fd 7b c1 a8 c0 03 5f d6"), caller
        else:
            # Keep RDI and RSI across the guard. Either order of the two
            # independent moves into RAX and RDX is valid.
            assert any(bytes.fromhex(moves + " b902000000 f8") in code
                       for moves in ("4889f8 4889f2", "4889f2 4889f8")), caller
        call(f"(defun {reader} (p) (egcl-ext:gc :full t) (values p p))")
        assert call(f"""(let ((i 0))
          (multiple-value-bind (a b) ({caller} (incf i) (incf i))
            (list i (eq a b) (car a) (cdr b))))""") == "(2 T 1 2)"

    if platform.machine() == "aarch64":
        call("(defun swap-fields (p) (values (cdr p) (car p) (cdr p)))")
        call("(defun escape-fields (p) (values p p))")
        call("(defun swap-pair (x y) (swap-fields (cons x y)))")
        call("(defun escape-pair (x y) (escape-fields (cons x y)))")
        call("(defun keep-pair (x y) (declare (notinline swap-fields)) (swap-fields (cons x y)))")
        for name in ("swap-pair", "escape-pair", "keep-pair"):
            deadline = time.monotonic() + 20
            while call(f"(egcl-ext:function-tier '{name})") != "2":
                assert time.monotonic() < deadline, name
                call(f"(dotimes (i 15000) ({name} i 42))")
                time.sleep(.03)
            assert binding_guard_count(dump, name.upper()) == int(name == "swap-pair"), name
        call("(egcl-ext:gc :full t)")
        for name in ("swap-pair", "keep-pair"):
            assert call(f"(multiple-value-list ({name} :x :y))") == "(:Y :X :Y)"
        assert call("""(multiple-value-bind (a b) (escape-pair (list :x) (list :y))
                         (egcl-ext:gc :full t)
                         (list (eq a b) (car a) (cdr b)))""") == "(T (:X) (:Y))"


def arm_capture_guard(code):
    # Check the five-word descriptor before reading the definition.
    return (bytes.fromhex("e9 10 40 b8 3f 15 00 71") in code
            and bytes.fromhex("e9 90 41 b8") in code)


def check_live_closures(work, call, dump):
    for source in ("repl", "file"):
        factory = source + "-offset"
        walk = source + "-walk"
        choose = source + "-choose"
        siblings = source + "-siblings"
        forms = [
            f"(defun {factory} (x) (values (lambda (i) (+ i x)) (lambda (y) (setq x y))))",
            f"(defun {walk} (fn n) (let ((s 0)) (dotimes (i n s) (incf s (funcall fn i)))))",
            f"""(defun {choose} (x y flag)
              (flet ((pick (i) (values (+ x i) y)))
                (if flag (let ((x 10)) (pick x)) (pick -1))))""",
            f"""(defun {siblings} (n)
              (labels ((advance (x) (values (1+ x) x))
                       (twice (x) (advance (advance x))))
                (twice n)))""",
        ]
        if source == "file":
            (work / "offset.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "offset.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        call("(egcl-ext:gc :full t)")
        # A closed sibling links to the same callable from a different
        # import table. Neither a function cell nor a closure is needed.
        assert call(f"(multiple-value-list ({siblings} 5))") == "(7 6)"
        assert int(call(f"""(let ((start (egcl-prim:clock 5)))
          (dotimes (i 10000) ({siblings} i)) (- (egcl-prim:clock 5) start))""")) < 10000
        marker = f"T2:COMMON-LISP-USER::{siblings.upper()}/LOCAL-1\0".encode()
        deadline = time.monotonic() + 15
        while not installed(dump, marker):
            assert time.monotonic() < deadline, marker
            call(f"(dotimes (i 1000) ({siblings} i))")
            time.sleep(.02)
        call("(egcl-ext:gc :full t)")
        assert call(f"(multiple-value-list ({siblings} 1/2))") == "(5/2 3/2)"
        # Reuse both local names and import numbers in a new definition.
        # The previous function object must retain its original links.
        call(f"(defparameter *old-siblings* #'{siblings})")
        call(forms[-1].replace("(1+ x)", "(1- x)"))
        call("(egcl-ext:gc :full t)")
        assert call(f"""(list (multiple-value-list ({siblings} 5))
                            (multiple-value-list (funcall *old-siblings* 5)))""") == "((3 4) (7 6))"
        # The direct calls share two read-only captures. No cell,
        # environment list or closure should be allocated per call.
        assert call(f"(multiple-value-list ({choose} 3 '(4) t))") == "(13 (4))"
        assert call(f"(multiple-value-list ({choose} 3 '(4) nil))") == "(2 (4))"
        assert int(call(f"""(let ((start (egcl-prim:clock 5)))
          (dotimes (i 10000) ({choose} i 4 t)) (- (egcl-prim:clock 5) start))""")) < 10000
        # Overflow in the promoted callee must recover both hidden
        # arguments, including a live pointer returned as a second value.
        marker = f"T2:COMMON-LISP-USER::{choose.upper()}/LOCAL-0\0".encode()
        deadline = time.monotonic() + 15
        while not installed(dump, marker):
            assert time.monotonic() < deadline, marker
            call(f"(dotimes (i 1000) ({choose} i 4 t))")
            time.sleep(.02)
        assert call(f"(multiple-value-list ({choose} most-positive-fixnum (list 5) t))") == (
            f"({2**62 + 9} (5))")
        call(f"(defparameter *pair* (multiple-value-list ({factory} 7)))")
        call("(defparameter *offset* (first *pair*))")
        assert call(f"""(let ((before (egcl-ext:function-tier '{walk})))
          (dotimes (k 1000)
            (unless (= (loop repeat 10000 sum ({walk} *offset* 8)) 840000)
              (error "wrong capture"))
            (when (= 2 (egcl-ext:function-tier '{walk})) (return)))
          (list before (egcl-ext:function-tier '{walk})))""") == "(1 2)"
        code = installed_body(dump, walk.upper())
        if platform.machine() == "aarch64":
            assert arm_capture_guard(code) and bytes.fromhex("30 01 00 ab") in code, walk
        else:
            assert bytes.fromhex("83780105") in code and bytes.fromhex("817819") in code, walk
        assert call(f"({walk} ({factory} 10) 3)") == "33"
        assert call("(funcall (second *pair*) 42)") == "42"
        call("(egcl-ext:gc :full t)")
        assert call(f"({walk} *offset* 3)") == "129"
        assert call(f"({walk} ({factory} most-positive-fixnum) 2)") == str(2**63 - 1)
        assert call(f"({walk} ({factory} 0.5) 3)") == "4.5"
        call(f"(defun {factory} (x) (lambda (i) (- x i)))")
        assert call(f"({walk} ({factory} 10) 3)") == "27"
        assert call(f"({walk} *offset* 3)") == "129"
        assert call(f"(let ((n 0)) (list ({walk} (lambda (i) (incf n) (values i 8)) 5) n))") == "(10 5)"


def check_capture_arithmetic(work, call, dump, promoted):
    for name, body, expected, opcode in (
            ("scale", "(* i x)", 196, "48 0f af c7"),
            ("times", "(* x i)", 196, "48 0f af c7"),
            ("boundary", "(* i x)", 196, "48 0f af c7"),
            ("minus", "(- i x)", -28, "49 29 c3"),
            ("opaque", "(declare (notinline *)) (* i x)", 196, None),
            ("other", "(max i x)", 56, None)):
        factory = f"make-{name}"
        walk = f"sum-{name}"
        forms = [f"(defun {factory} (x) (values (lambda (i) {body}) (lambda (y) (setq x y))))",
                 f"(defun {walk} (fn n) (let ((s 0)) (dotimes (i n s) (incf s (funcall fn i)))))"]
        if name in ("times", "opaque"):
            (work / "scale.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "scale.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        call(f"(defparameter *pair* (multiple-value-list ({factory} 7)))")
        call("(defparameter *op* (first *pair*))")
        if name == "boundary":
            # Stay below the 16K entry poll and promote between inputs.
            assert call(f"(dotimes (i 1500) ({walk} *op* 8))") == "NIL"
            promoted(walk)
        else:
            assert call(f"""(progn
              (dotimes (k 1000)
                (unless (= (loop repeat 10000 sum ({walk} *op* 8)) {expected * 10000})
                  (error "wrong closure arithmetic"))
                (when (= 2 (egcl-ext:function-tier '{walk})) (return)))
              (egcl-ext:function-tier '{walk}))""") == "2", name
        code = installed_body(dump, walk.upper())
        if platform.machine() == "aarch64":
            assert arm_capture_guard(code) == bool(opcode), name
            if opcode:
                opcode = "10 00 09 eb" if name == "minus" else "10 7c 09 9b 11 7c 49 9b"
        else:
            assert (bytes.fromhex("83 78 01 05") in code) == bool(opcode), name
        if opcode:
            assert bytes.fromhex(opcode) in code, name
            call("(funcall (second *pair*) -3)")
            call("(egcl-ext:gc :full t)")
            minus = name == "minus"
            assert call(f"({walk} *op* 3)") == ("12" if minus else "-9")
            assert call(f"({walk} ({factory} 0.5) 2)") == ("0.0" if minus else "0.5")
            assert call(f"({walk} ({factory} most-negative-fixnum) 3)") == str(
                3 + 3 * 2**62 if minus else -3 * 2**62)
            assert call(f"({walk} (lambda (i) (1+ i)) 3)") == "6"


def check_live_application(work, call, disabled, dump):
    # FUNCTION must capture the value at lookup time. A cached name may
    # be removed and reinstalled while an older function is still live.
    (work / "capture.lisp").write_text(
        "(defun capture-target (x) (list :old x))\n"
        "(defun capture-now () #'capture-target)\n")
    assert call('(load (compile-file "capture.lisp" :verbose nil))') == "T"
    assert call("(dotimes (i 20000) (capture-now))") == "NIL"
    call("(defparameter *saved-target* (capture-now))")
    call("(egcl-ext:gc :full t)")
    assert call("(eq *saved-target* (capture-now))") == "T"
    call("(defun capture-target (x) (list :new x))")
    assert call("(list (funcall *saved-target* 1) (funcall (capture-now) 2))") == (
        "((:OLD 1) (:NEW 2))")
    call("(fmakunbound 'capture-target)")
    assert call("(handler-case (capture-now) (undefined-function () :missing))") == ":MISSING"
    call("(setf (symbol-function 'capture-target) *saved-target*)")
    assert call("(eq *saved-target* (capture-now))") == "T"

    # Each definition uses the same local object number. Its entry counter
    # and snapshot must follow the pinned callable across redefinition.
    call("(defun live-step (x) (+ x 1))")
    for delta in (1, -1):
        if delta < 0:
            call("(defparameter *original-step* #'live-step)")
            (work / "replacement.lisp").write_text("(defun live-step (x) (- x 1))")
            assert call('(load (compile-file "replacement.lisp" :verbose nil))') == "T"
        # Read both tiers inside one input. Bound the wait on slow hosts.
        limit = 4 if disabled else 1000
        result = call(f"""(let ((before (egcl-ext:function-tier 'live-step)))
          (dotimes (k {limit})
            (unless (= (loop repeat 1000000 sum (live-step 41)) {(41 + delta) * 1000000})
              (error "wrong result during promotion"))
            (when (= 2 (egcl-ext:function-tier 'live-step)) (return)))
          (egcl-ext:gc :full t)
          (list before (egcl-ext:function-tier 'live-step) (live-step 41)))""")
        assert result == f"(1 {1 if disabled else 2} {41 + delta})", result
    assert call("(list (funcall *original-step* 41) (live-step 41))") == "(42 40)"
    # Keep the original binding slot live through GC and replacement.
    call("(defun live-wrapper (x) (live-step x))")
    (work / "opaque-wrapper.lisp").write_text(
        "(defun opaque-wrapper (x) (declare (notinline live-step)) (live-step x))\n"
        "(defun live-adjust (x) (+ 2 (live-step x)))")
    assert call('(load (compile-file "opaque-wrapper.lisp" :verbose nil))') == "T"
    # The outer and middle imports have independent local indices.
    # Promote the FASL wrapper first to exercise retained slot metadata.
    call("(defun live-outer (x) (+ (live-adjust x) 3))")
    call("(defun live-opaque (x) (+ (opaque-wrapper x) 3))")
    for name, extra, guards in (("live-wrapper", 0, 1), ("opaque-wrapper", 0, 0),
                                ("live-adjust", 2, 1), ("live-outer", 5, 2),
                                ("live-opaque", 3, 0)):
        result = call(f"""(progn
          (dotimes (k {limit})
            (unless (= (loop repeat 100000 sum ({name} 41)) {(40 + extra) * 100000})
              (error "wrong target during promotion"))
            (when (= 2 (egcl-ext:function-tier '{name})) (return)))
          (egcl-ext:function-tier '{name}))""")
        assert result == ("1" if disabled else "2"), result
        if not disabled:
            assert binding_guard_count(dump, name.upper()) == guards, name
        assert call(f"({name} most-negative-fixnum)") == str(-(2**62) - 1 + extra)
        # In the nested path the subtraction succeeds and the following
        # addition overflows. The fallback needs the original argument.
        assert call(f"({name} most-positive-fixnum)") == str(2**62 - 2 + extra)
        assert call(f"({name} 3.5)") == str(2.5 + extra)
    # A leaf miss must restore both callers. Count effects inside the
    # replacement and collect while the restored frames own the stack.
    call("(defparameter *live-effects* 0)")
    call("(defun live-step (x) (incf *live-effects*) (egcl-ext:gc :full t) (values x :new))")
    assert call("(list (live-outer 41) *live-effects*)") == "(46 1)"
    assert call("(list (live-opaque 41) *live-effects*)") == "(44 2)"
    assert call("(multiple-value-list (live-adjust 41))") == "(43)"
    for name in ("live-wrapper", "opaque-wrapper"):
        assert call(f"(let ((n 40)) (list (multiple-value-list ({name} (incf n))) n))") == (
            "((41 :NEW) 41)")
    call("(defun live-adjust (x) (incf *live-effects*) (+ 10 x))")
    assert call("(list (live-outer 41) *live-effects*)") == "(54 6)"
    call("(fmakunbound 'live-step)")
    assert call("(handler-case (live-wrapper 41) (undefined-function () :missing))") == ":MISSING"
    call("(defun live-step (x) (- 42 x))")
    assert call("(live-wrapper 41)") == "1"


def check(work, disabled, dump=None, *, during_input=False):
    env = dict(HOME=str(work), PATH="/nonexistent")
    if dump:
        env["EGCL_PERF_JITDUMP"] = str(dump)
    if disabled:
        env["EGCL_AUTO_T2"] = "0"
    with subprocess.Popen([binary], text=True, cwd=work, env=env, stdin=-1,
                          stdout=-1, stderr=-1) as proc:
        def call(form, *, watch=None):
            print(form, file=proc.stdin, flush=True)
            if watch:
                deadline = time.monotonic() + 15
                while not installed(dump, watch):
                    assert time.monotonic() < deadline, watch
                    assert proc.poll() is None, watch
                    time.sleep(.02)
                (work / "dispatch-ready").touch()
            assert select.select([proc.stdout], [], [], 15)[0], form
            result = proc.stdout.readline().strip()
            assert result, form
            return result

        def worker_ids():
            ids = set()
            for path in Path(f"/proc/{proc.pid}/task").glob("*/comm"):
                try:
                    if path.read_text().strip() == "egcl-t2":
                        ids.add(int(path.parent.name))
                except FileNotFoundError:
                    # A task may exit between directory lookup and open.
                    continue
            return ids

        def promoted(name):
            # The worker compiles on another thread. A loaded CI runner
            # has taken more than 20 seconds to schedule it (eg2-0rvw).
            deadline = time.monotonic() + 90
            while (tier := call(f"(egcl-ext:function-tier '{name})")) != "2":
                assert time.monotonic() < deadline, f"{name} is still in tier {tier}"
                time.sleep(.02)

        try:
            if options.primary or options.bindings:
                if options.primary:
                    check_primary_inlining(work, call, promoted, during_input)
                else:
                    check_live_application(work, call, disabled, dump)
                    # Below the active entry threshold. The owner must
                    # resolve the same binding for a REPL boundary job.
                    call("(defun reverse-step (x) (- 100 x))")
                    call("(defun reverse-wrapper (x) (reverse-step x))")
                    assert call("(dotimes (i 12000) (reverse-wrapper i))") == "NIL"
                    if not disabled:
                        promoted("reverse-wrapper")
                        assert binding_guard_count(dump, "REVERSE-WRAPPER") == 1
                    assert call("(reverse-wrapper 58)") == "42"
                    call("(defun reverse-step (x) (values x :changed))")
                    assert call("(multiple-value-list (reverse-wrapper 58))") == "(58 :CHANGED)"
                    if not disabled:
                        check_stream_calls(call, dump)
                        check_literal_callers(call, dump)
                        check_cursor_fields(call, dump)
                        check_field_recovery(call, dump)
                        check_shared_writers(call, dump)
                        check_field_shifts(call, dump)
                        check_box_writes(call, dump)
                        check_slot_writer(call, dump)
                        check_scan_interior(call, dump, promoted)
                        check_byte_scan(call, dump, promoted)
                        check_bounded_slice(call, dump, promoted)
                        check_scaled_words(call, dump, promoted)
                        check_word_loop(call, dump, promoted)
                        check_xor_loop(call, dump, promoted)
                        check_index_loop(call, dump, promoted)
                        check_variable_shift(call, dump, promoted)
                        check_product_retry(call, dump)
                        check_live_chain(work, call, dump, promoted)
                        check_live_arithmetic(call, dump)
                        check_live_pairs(work, call, dump)
                        check_live_closures(work, call, dump)
                        check_capture_arithmetic(work, call, dump, promoted)
                out, err = proc.communicate(timeout=15)
                assert (proc.returncode, out, err) == (0, "", ""), (out, err)
                return
            if dump:
                check_saved_dispatch(call, dump, disabled)
                # Refresh the cancelled job after the long input. The
                # scheduler ignores counters unchanged for 250 ms.
                assert call("(interrupted-add 41)") == "42"
                if not disabled:
                    promoted("interrupted-add")
                check_saved_hash(call, dump, disabled)
                check_saved_streams(call, dump, disabled)
                check_saved_input(call, dump, disabled)
                check_saved_numbers(call, dump, disabled)
                check_saved_arithmetic(call, dump, disabled)
                check_initializer(work, call, dump, disabled)
                check_saved_cells(work, call, dump, disabled, promoted)
                check_saved_list_scan(call, dump, disabled)
                check_saved_radix_sort(call, dump, disabled)
                if options.saved:
                    if not disabled:
                        check_string_layout(call, dump, promoted)
                        check_declared_sum(call, dump, promoted)
                    out, err = proc.communicate(timeout=15)
                    assert (proc.returncode, out, err) == (0, "", ""), (out, err)
                    return
                check_live_application(work, call, disabled, dump)
                if not disabled:
                    check_string_layout(call, dump, promoted)
                    check_declared_sum(call, dump, promoted)
                    check_stream_calls(call, dump)
                    check_large_application(call)
                    check_literal_callers(call, dump)
                    check_structure_writers(call, dump)
                    check_slot_writer(call, dump)
                    check_scan_interior(call, dump, promoted)
                    check_byte_scan(call, dump, promoted)
                    check_bounded_slice(call, dump, promoted)
                    check_scaled_words(call, dump, promoted)
                    check_word_loop(call, dump, promoted)
                    check_xor_loop(call, dump, promoted)
                    check_index_loop(call, dump, promoted)
                    check_variable_shift(call, dump, promoted)
                    check_product_retry(call, dump)
                    check_live_chain(work, call, dump, promoted)
                    check_live_arithmetic(call, dump)
                    check_live_pairs(work, call, dump)
                    check_live_closures(work, call, dump)
                    check_capture_arithmetic(work, call, dump, promoted)
                    check_primary_inlining(work, call, promoted, during_input=True)
                    for name in ("LIVE-PRIMARY", "FILE-PRIMARY"):
                        code = installed_body(dump, name)
                        if platform.machine() == "aarch64":
                            check_arm_primary(code, name)
                            continue
                        # Check the profile and both cache lines. The non-NIL
                        # line already proved the layout for SVREF 1.
                        hit = code.index(bytes.fromhex("48 89 39 e9"))  # store hit count
                        version = code.index(bytes.fromhex("81 78 19"), hit)
                        fast = code[hit:version]
                        assert bytes.fromhex("83 78 f9 03") not in fast, name
                        # The inline guard still tests the callable tag.
                        # No designator resolution precedes that guard.
                        assert bytes.fromhex("41 f6 c3 0f") in fast, name
                        assert bytes.fromhex("41 83 fb 03") not in fast, name
                        # Only misses load the continuation, receiver and
                        # second argument into RDI, RSI and RDX.
                        miss = version + 13 + int.from_bytes(
                            code[version + 9:version + 13], "little", signed=True)
                        for i, reg in enumerate((7, 6, 2)):
                            short = bytes((0x48, 0x8b, 0x45 + 8 * reg))
                            wide = bytes((0x48, 0x8b, 0x85 + 8 * reg))
                            assert short not in code[hit:miss] and wide not in code[hit:miss], name
                            assert code.startswith(short, miss + 4 * i), (name, code[miss:miss + 21].hex())
                check_application_frames(work, call, dump, disabled, promoted)
                out, err = proc.communicate(timeout=15)
                assert (proc.returncode, out, err) == (0, "", ""), (out, err)
                return
            assert call("(defun probe (x) (+ x 1))") == "PROBE"
            assert call("(dotimes (i 1023) (probe i))") == "NIL"
            assert call("(egcl-ext:function-invoke-count 'probe)") == "1023"
            assert call("(egcl-ext:function-tier 'probe)") == "1"
            assert not worker_ids()
            assert call("(probe 41)") == "42"
            if disabled:
                # Exercise both out-of-line T1 arithmetic exits and a
                # following operation that consumes the restored result.
                assert call("(defun adjust (x y) (- (+ x y) 2))") == "ADJUST"
                assert call("(adjust most-positive-fixnum 1)") == str(2**62 - 2)
                assert call("(adjust 3.5 2)") == "3.5"
                assert call("(adjust most-negative-fixnum 0)") == str(-2**62 - 2)
                assert call("(dotimes (i 20000) (probe i))") == "NIL"
                assert call("(egcl-ext:function-tier 'probe)") == "1"
                assert not worker_ids()
            else:
                promoted("probe")
                original = worker_ids()
                assert original
                assert call("(probe 1.5)") == "2.5"
                assert call("(probe most-positive-fixnum)") == str(2**62)
                assert call('(egcl-ext:setenv "EGCL_TEST" "ok")') == '"ok"'
                assert call('(egcl-ext:getenv "EGCL_TEST")') == '"ok"'
                # SETENV joins the worker. Its task can briefly remain
                # visible in procfs. Never accept a replacement worker.
                deadline = time.monotonic() + 1
                while remaining := worker_ids():
                    assert remaining <= original, (original, remaining)
                    assert time.monotonic() < deadline, remaining
                    time.sleep(.001)
                assert call('(load (compile-file "loop.lisp" :verbose nil))') == "T"
                assert call("(from-file 20000)") == "20000"
                # Cancel an unpublished job. Its original entry must
                # remain eligible once the next worker can start, even
                # when its counters have aged past the 250 ms cutoff.
                time.sleep(.4)
                assert call('(egcl-ext:unsetenv "EGCL_TEST")') == "NIL"
                promoted("from-file")
                assert call("(from-file 42)") == "42"
                # Neither 800 calls nor 16000 backedges reaches the
                # individual threshold. The combined rule admits both.
                assert call("(defun mixed (x) (dotimes (i 20 x) (incf x)))") == "MIXED"
                assert call("(dotimes (i 800) (mixed i))") == "NIL"
                promoted("mixed")
                assert call("(mixed 22)") == "42"
                # The session owns the policy even if the process
                # environment changes after startup. A guarded sum must
                # retire after eight misses, then retry without speculation.
                assert call('(egcl-ext:setenv "EGCL_AUTO_T2" "0")') == '"0"'
                assert call("(defun live-sum (v) (let ((s 0)) "
                            "(dotimes (i (length v) s) (incf s (svref v i)))))") == "LIVE-SUM"
                assert call("(dotimes (i 20000) (live-sum #(1 2 3)))") == "NIL"
                promoted("live-sum")
                for _ in range(7):
                    assert call("(live-sum #(1 2.5 3))") == "6.5"
                assert call("(egcl-ext:function-tier 'live-sum)") == "2"
                assert call("(live-sum #(1 2.5 3))") == "6.5"
                assert call("(egcl-ext:function-tier 'live-sum)") == "1"
                assert call("(dotimes (i 20000) (live-sum #(1 2.5 3)))") == "NIL"
                promoted("live-sum")
                assert call("(dotimes (i 32) (live-sum #(1 2.5 3)))") == "NIL"
                assert call("(egcl-ext:function-tier 'live-sum)") == "2"
                # A copied predicate guards the same integer under both
                # its local parameter name and its outer name.
                assert call("(defun bounded (x) (flet ((step-up (y) "
                            "(let ((ok (typep y '(integer 0 100)))) "
                            "(if ok (+ x 1) 0)))) (step-up x)))") == "BOUNDED"
                assert call("(dotimes (i 3000) (bounded 49))") == "NIL"
                promoted("bounded")
                assert call("(list (bounded -1) (bounded 0) (bounded 100) "
                            "(bounded 101) (bounded 1.5) (bounded nil))") == "(0 1 101 0 0 0)"
                assert call("(egcl-ext:function-tier 'bounded)") == "2"
                assert call("(defun narrow (x) (if (typep x '(integer 0 100)) "
                            "(if (typep x '(integer 0 99)) 1 2) 3))") == "NARROW"
                assert call("(dotimes (i 3000) (narrow 49))") == "NIL"
                promoted("narrow")
                assert call("(list (narrow 99) (narrow 100) (narrow 101) "
                            "(narrow -1) (narrow 0.5))") == "(1 2 3 3 3)"
                # Each arm reads a different vector before the join.
                # Either read covers index zero, only one covers index two.
                for name, index in (("pick-low", 0), ("pick-high", 2)):
                    assert call(f"(defun {name} (v w flag) (let ((a v)) "
                                "(let ((x (if flag (svref v 2) "
                                "(progn (setq a w) (svref w 1))))) "
                                f"(values (svref a {index}) x))))") == name.upper()
                    assert call(f"(dotimes (i 3000) ({name} #(1 2 3) #(4 5 6) (oddp i)))") == "NIL"
                    promoted(name)
                assert call("(multiple-value-list (pick-low #(1 2 3) #(4 5) nil))") == "(4 5)"
                assert call("(multiple-value-list (pick-low #(1 2 3) #(4 5) t))") == "(1 3)"
                assert call("(handler-case (pick-high #(1 2 3) #(4 5) nil) "
                            "(error () :short))") == ":SHORT"
                assert call("(multiple-value-list (pick-high #(1 2 3) #(4 5 6) nil))") == "(6 5)"
                assert call("(defparameter *bytes* (make-array 4 :element-type '(unsigned-byte 8) "
                            ":initial-contents '(0 255 100 67)))") == "*BYTES*"
                assert call("(defparameter *slice* (make-array 2 :element-type '(unsigned-byte 8) "
                            ":displaced-to *bytes* :displaced-index-offset 1))") == "*SLICE*"
                assert call("(defparameter *short* (make-array 4 :element-type '(unsigned-byte 8) "
                            ":fill-pointer 1 :initial-element 99))") == "*SHORT*"
                assert call("(defun changing-byte (v i) (let ((n 0)) "
                            "(list (elt (progn (incf n) v) (progn (setq v nil) (incf n) i)) n)))") == "CHANGING-BYTE"
                # Feed layout samples to a FASL-loaded function. A miss
                # must restore the sum and index before AREF, without
                # replaying the write just before it.
                assert call("(defparameter *visits* (vector 0))") == "*VISITS*"
                assert call("(dotimes (i 20000) (file-sum *bytes* 4 *visits*))") == "NIL"
                promoted("file-sum")
                assert call("(file-sum nil 0 *visits*)") == "0"
                assert call("(file-sum *bytes* 4 *visits*)") == "422"
                assert call("(setf (aref *bytes* 2) 11)") == "11"
                assert call("(file-sum *bytes* 4 *visits*)") == "333"
                assert call("(setf (aref *bytes* 2) 100)") == "100"
                assert call("(setf (svref *visits* 0) 0)") == "0"
                assert call("(file-sum *slice* 2 *visits*)") == "355"
                assert call("(file-sum *short* 2 *visits*)") == "198"
                assert call("(file-sum #(1 2.5 3) 3 *visits*)") == "6.5"
                assert call("(svref *visits* 0)") == "7"
                assert call("(handler-case (file-sum *bytes* 5 *visits*) "
                            "(error () :bounds))") == ":BOUNDS"
                assert call("(svref *visits* 0)") == "12"
                for _ in range(4):
                    assert call("(file-sum #(1 2 3) 3 *visits*)") == "6"
                assert call("(egcl-ext:function-tier 'file-sum)") == "1"
                assert call("(dotimes (i 20000) (file-sum #(1 2 3) 3 *visits*))") == "NIL"
                promoted("file-sum")
                assert call("(file-sum *bytes* 4 *visits*)") == "422"
                # A constant trip count admits an entry length check.
                # Mutation after a moving collection must be visible.
                fixed_body = ("(v collect) (let ((s 0)) "
                              "(dotimes (i 4 s) (when (and collect (= i 2)) "
                              "(egcl-ext:gc :full t) (setf (aref v 3) 12)) "
                              "(incf s (aref v i))))")
                assert call(f"(defun fixed-sum {fixed_body})") == "FIXED-SUM"
                assert call("(dotimes (i 12000) (fixed-sum *bytes* nil))") == "NIL"
                promoted("fixed-sum")
                assert call("(fixed-sum *bytes* t)") == "367"
                assert call("(setf (aref *bytes* 3) 67)") == "67"
                # The guarded hit proves the accumulator is a fixnum.
                # On overflow, T1 must still check its declaration.
                assert call("(defun checked-sum (v seed) (declare (type fixnum seed)) "
                            "(let ((s seed)) (declare (type fixnum s)) "
                            "(dotimes (i 4 s) (incf s (aref v i)))))") == "CHECKED-SUM"
                overflow = ("(handler-case (checked-sum *bytes* (- most-positive-fixnum 421)) "
                            "(type-error () :overflow))")
                assert call(overflow) == ":OVERFLOW"
                assert call("(dotimes (i 12000) (checked-sum *bytes* i))") == "NIL"
                promoted("checked-sum")
                assert call("(checked-sum *bytes* -422)") == "0"
                assert call(overflow) == ":OVERFLOW"
                assert call("(handler-case (checked-sum #(1 1 1 2.5) 0) "
                            "(type-error () :float))") == ":FLOAT"
                assert call("(handler-case (fixed-sum (make-array 3 :element-type "
                            "'(unsigned-byte 8)) nil) (error () :short))") == ":SHORT"
                assert call("(fixed-sum *short* nil)") == "396"
                for _ in range(6):
                    assert call("(fixed-sum #(1 2 3 4.5) nil)") == "10.5"
                assert call("(egcl-ext:function-tier 'fixed-sum)") == "1"
                assert call("(dotimes (i 12000) (fixed-sum #(1 2 3 4) nil))") == "NIL"
                promoted("fixed-sum")
                # A selective retry learned the new layout. Switching back
                # must miss again. A generic AREF would stay in T2 here.
                for _ in range(7):
                    assert call("(fixed-sum *bytes* nil)") == "422"
                assert call("(egcl-ext:function-tier 'fixed-sum)") == "2"
                assert call("(fixed-sum *bytes* nil)") == "422"
                assert call("(egcl-ext:function-tier 'fixed-sum)") == "1"
                assert call("(dotimes (i 12000) (fixed-sum *bytes* nil))") == "NIL"
                promoted("fixed-sum")
                for _ in range(10):
                    assert call("(fixed-sum #(1 2 3 4) nil)") == "10"
                assert call("(egcl-ext:function-tier 'fixed-sum)") == "2"
                # Start with simple vectors this time. A simple-vector
                # miss must leave a fresh octet profile eligible.
                assert call(f"(defun layout-sum {fixed_body})") == "LAYOUT-SUM"
                for hot, other, expected in (("#(1 2 3 4)", "*bytes*", "422"),
                                             ("*bytes*", "#(1 2 3 4)", "10")):
                    assert call(f"(dotimes (i 12000) (layout-sum {hot} nil))") == "NIL"
                    promoted("layout-sum")
                    for _ in range(8):
                        assert call(f"(layout-sum {other} nil)") == expected
                    assert call("(egcl-ext:function-tier 'layout-sum)") == "1"
                # A packed-word miss must leave a fresh octet profile eligible too.
                call("""(defparameter *words* (make-array 4 :element-type '(unsigned-byte 16)
                                                            :initial-element 65535))""")
                assert call(f"(defun word-sum {fixed_body})") == "WORD-SUM"
                for hot, other, expected in (("*words*", "*bytes*", "422"),
                                             ("*bytes*", "*words*", "262140")):
                    assert call(f"(dotimes (i 12000) (word-sum {hot} nil))") == "NIL"
                    promoted("word-sum")
                    assert call(f"(loop repeat 8 always (= {expected} (word-sum {other} nil)))") == "T"
                    assert call("(egcl-ext:function-tier 'word-sum)") == "1"
                assert call("(defun sized-sum (v) (let ((s 0)) "
                            "(dotimes (i (length v) s) (incf s (aref v i)))))") == "SIZED-SUM"
                assert call("(dotimes (i 12000) (sized-sum *bytes*))") == "NIL"
                promoted("sized-sum")
                assert call("(list (sized-sum *bytes*) (sized-sum nil) (sized-sum *slice*) "
                            "(sized-sum *short*) (sized-sum (make-array 0 :element-type "
                            "'(unsigned-byte 8))))") == "(422 0 355 99 0)"
                # Equality stops the recursive walk even when LENGTH is zero.
                # Replacing the function must also replace its guarded body.
                for op, expected in (("+", "422"), ("-", "-422")):
                    assert call("(defun eq-sum (v) (let ((limit (length v))) "
                                "(labels ((walk (i s) (if (eq i limit) s "
                                f"(walk (1+ i) ({op} s (aref v i)))))) "
                                "(walk 0 0))))") == "EQ-SUM"
                    assert call("(eq-sum *bytes*)") == expected
                    assert call("(dotimes (i 20000) (eq-sum *bytes*))") == "NIL"
                    promoted("eq-sum")
                    assert call("(eq-sum *bytes*)") == expected
                    if op == "+":
                        assert call("(list (eq-sum *short*) (eq-sum *slice*) (eq-sum nil) "
                                    "(eq-sum (make-array 0 :element-type '(unsigned-byte 8))) "
                                    "(eq-sum #(1 2.5 3)))") == "(99 355 0 0 6.5)"
                # An entry miss can precede a skipped read. A shared
                # check must cover the largest of the loop bounds.
                assert call("(defun two-reads (v more) (let ((s 0)) "
                            "(dotimes (i 2) (incf s (aref v i))) "
                            "(when more (dotimes (i 4) (incf s (aref v i)))) s))") == "TWO-READS"
                assert call("(dotimes (i 12000) (two-reads *bytes* t))") == "NIL"
                promoted("two-reads")
                check_character_reads(call, promoted)
                assert call("(two-reads *bytes* t)") == "677"
                assert call("(let ((v (make-array 2 :element-type '(unsigned-byte 8) "
                            ":initial-element 7))) (list (two-reads v nil) "
                            "(handler-case (two-reads v t) (error () :short))))") == "(14 :SHORT)"
                for tier in (1, 2):
                    if tier == 2:
                        for name in ("file-elt", "changing-byte"):
                            assert call(f"(dotimes (i 3000) ({name} *bytes* 1))") == "NIL"
                            promoted(name)
                    assert call(f"(egcl-ext:function-tier 'file-elt)") == str(tier)
                    assert call("(list (file-elt *bytes* 0) (file-elt *bytes* 1) "
                                "(file-elt *slice* 0) (file-elt *short* 0))") == "(0 255 255 99)"
                    assert call("(multiple-value-list (file-elt #(nil) 0))") == "(NIL)"
                    assert call('(char-code (file-elt "abc" 1))') == "98"
                    assert call("(list (changing-byte *bytes* 0) (changing-byte '(4 5) 1))") == "((0 2) (5 2))"
                    for args in ("*bytes* -1", "*bytes* 4", "*short* 1"):
                        assert call(f"(handler-case (file-elt {args}) (type-error () :bad))") == ":BAD"
                assert call('(defun join-range (s i j) (concatenate \'string ">" (subseq s i j)))') == "JOIN-RANGE"
                for tier in (1, 2):
                    if tier == 2:
                        assert call('(dotimes (i 20000) (join-range "abc" 1 3))') == "NIL"
                        promoted("join-range")
                    assert call('(join-range "abc" 1 nil)') == '">bc"'
                    for bounds in ("-1 2", "2 1", "1 5"):
                        assert call(f'(handler-case (join-range "abc" {bounds}) '
                                    '(type-error () :bad))') == ":BAD"
                check_branch_tests(work, call, promoted)
                if options.guards:
                    out, err = proc.communicate(timeout=15)
                    assert (proc.returncode, out, err) == (0, "", ""), (out, err)
                    return
                check_primary_inlining(work, call, promoted)
                assert call("(defun probe (x) (- x 1))") == "PROBE"
                assert call("(probe 41)") == "40"
            out, err = proc.communicate(timeout=15)
            assert (proc.returncode, out, err) == (0, "", ""), (out, err)
        finally:
            if proc.poll() is None:
                proc.kill()


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    (work / "loop.lisp").write_text("(defun from-file (n) (let ((x 0)) (dotimes (i n x) (incf x))))\n"
                                    "(defun file-elt (v i) (elt v i))\n"
                                    "(defun file-sum (v n visits) (let ((s 0)) "
                                    "(dotimes (i n s) (incf (svref visits 0)) (incf s (aref v i)))))\n")
    if options.bindings:
        for disabled in (False, True):
            check(work, disabled, work / ("disabled.dump" if disabled else "automatic.dump"))
        print("Live binding guards, nested calls, stream calls and redefinition passed.")
        raise SystemExit(0)
    if options.saved:
        for disabled in (False, True):
            check(work, disabled, work / ("disabled.dump" if disabled else "automatic.dump"))
        print("Saved dispatch, streams, arithmetic, bindings, alists and radix sort passed with promotion enabled and disabled.")
        raise SystemExit(0)
    if options.primary:
        check(work, False)
        check(work, False, during_input=True)
        print("Primary method inlining and optional argument forwarding passed.")
        raise SystemExit(0)
    for disabled in (False, True):
        check(work, disabled)
        if not options.guards:
            check(work, disabled, work / ("disabled.dump" if disabled else "automatic.dump"))
    if options.guards:
        print("Worker restart, arithmetic and array guard retries passed.")
        raise SystemExit(0)
    # Worker creation can fail. Keep calling T1 without losing state.
    failed = subprocess.run([binary], cwd=work, text=True, capture_output=True,
                            env=dict(HOME=directory, PATH="/nonexistent", EGCL_WORKER_START="invalid"),
                            input="(defun cold (x) (1+ x))\n(dotimes (i 2000) (cold i))\n"
                                  "(list (egcl-ext:function-tier 'cold) (cold 41))\n",
                            check=True, timeout=15)
    assert failed.stdout.splitlines() == ["COLD", "NIL", "(1 42)"] and not failed.stderr, failed

    # A promoted library entry shares its baseline callable. It must not
    # shift the saved helper ordinals when the image starts again at T1.
    subprocess.run([binary, "--no-init", "--eval", "(defun answer () (print (ash 21 1)))",
                    "--eval", '(egcl-ext:save-lisp-and-die "app" :executable t '
                    ":application t :toplevel (function answer))"],
                   cwd=work, env=dict(HOME=directory, EGCL_FORCE_T2="EGCL-NUMBERS::%ASH"),
                   capture_output=True, check=True, timeout=60)
    app = subprocess.run([work / "app"], cwd=work, text=True, capture_output=True,
                         check=True, timeout=15)
    assert app.stdout.strip() == "42" and not app.stderr, app

    # No REPL boundary separates the first promotion, eight guard misses
    # and the fresh sample window for the retry.
    (work / "retry.lisp").write_text("""
(defun affine (x) (+ (* x 2) 1))
(defun heat-affine (v expected)
  (loop repeat 1200 until (= 2 (egcl-ext:function-tier 'affine))
        do (dotimes (j 10000) (assert (= expected (affine v))))
           (sleep .002))
  (print (egcl-ext:function-tier 'affine)))
(progn
  (heat-affine 2 5)
  (dotimes (i 8) (assert (= 5.5 (affine 2.25))))
  (print (egcl-ext:function-tier 'affine))
  (heat-affine 2.25 5.5)
  (dotimes (i 128) (assert (= 5.5 (affine 2.25))))
  (print (egcl-ext:function-tier 'affine)))
""")
    retry = subprocess.run([binary, "--no-init", "--load", "retry.lisp"], cwd=work,
                           env=dict(HOME=directory), input="", text=True,
                           capture_output=True, check=True, timeout=20)
    assert retry.stdout.split() == ["2", "1", "2", "2"] and not retry.stderr, retry
