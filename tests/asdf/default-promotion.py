# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check the plain Linux x86-64 bundle with selective saved library promotion."""
from pathlib import Path
import mmap
import re
import select
import subprocess
import tempfile
import time

binary = Path(__file__).resolve().parents[2] / "target/release/egcl"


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


def installed(dump, marker):
    with dump.open("rb") as records, mmap.mmap(records.fileno(), 0, access=mmap.ACCESS_READ) as data:
        return data.find(marker) >= 0


def check_frame(dump, marker):
    # The jitdump load record puts code immediately after the terminated
    # name. Bound the frame without fixing its exact spill count.
    with dump.open("rb") as records, mmap.mmap(records.fileno(), 0, access=mmap.ACCESS_READ) as data:
        start = data.find(marker)
        assert start >= 0, marker
        entry = data[start + len(marker):start + len(marker) + 11]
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
    if not disabled:
        # The predicate and linked writer each check the layout once.
        # The reads reuse the predicate. Keep the writer barrier.
        code = installed_body(dump, "%WRITE-CHAR-TO", "EGCL-STREAMS")
        assert sum(code[i:i+3] == b"\x4c\x8b\x1d" and code[i+7:i+10] == b"\x4c\x3b\x1d"
                   for i in range(len(code) - 9)) == 1
        assert code.count(bytes.fromhex("c6 04 0e 01")) == 1
        # CMP dword [base-5], layout. The predicate can use its assigned
        # base while the linked writer uses RAX. R12 needs a SIB byte.
        guards = re.findall(rb"\x81(?:[\x78-\x7b\x7d-\x7f]|\x7c\x24)\xfb(.{4})(..)",
                            code, re.DOTALL)
        assert len(guards) == 2, guards
        layout = guards[0][0]
        assert guards == [(layout, b"\x0f\x85")] * 2, guards  # JNE on both misses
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
    def shifts(n):
        assert call(f"(let ((k -1) (v (expt 2 70))) (loop repeat {n} sum (ash v k)))") == str(n * 2**69)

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
        assert int(call("(let ((l (list 1 2 3)) (start (egcl-prim:clock 5))) "
                        "(dotimes (i 10000) (apply #'+ i l)) (- (egcl-prim:clock 5) start))")) < 16 * 10000
    # Bignum sums allocate inside the fold, so collections move the
    # bignums the frame cells refer to. Cover register, packet and heap
    # list lengths (7 to 20 arguments).
    b = 2**70
    assert call(f"(let ((b (expt 2 70))) (loop for i below 20000 sum (apply #'+ (* b i) b (list b i))))") == (
        str(sum(b * i + 2 * b + i for i in range(20000))))
    assert call(f"(let ((b (expt 2 70))) (loop for i below 20000 sum (apply #'- (* b i) b (list b i))))") == (
        str(sum(b * i - 2 * b - i for i in range(20000))))
    for n in (7, 13, 20):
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
        assert call(f"(let ((s (make-string-input-stream (make-string {n} "
                    r":initial-element #\λ)))) (loop repeat " + str(n) +
                    r" count (char= (peek-char t s) (read-char s))))") == str(n)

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
        # The cursor branches on NIL in its own register (any but RAX; with
        # copy coalescing it can stay in the argument register). CONSP checks
        # the entry in RAX.
        assert re.search(rb"\x49\x3b[\x4f\x57\x5f\x77\x7f]\x20\x0f\x84", code), code.hex()
        assert bytes.fromhex("49 3b 47 20 0f 84") in code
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
            assert (bytes.fromhex("660ff6d1660fd4c2") in code) == (spec == "fixnum"), (name, tier)
            if spec == "fixnum":
                assert call("(sum-fix *octets* 513 -77)") == "130738"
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
    for i in range(len(code) - 22):
        if (code[i:i + 2] == b"\x48\xa1" and code[i + 10:i + 12] == b"\x49\xbb"
                and code[i + 20:i + 23] == b"\x4c\x39\xd8"):
            # The successful arithmetic path needs no frame clear.
            if arithmetic:
                assert b"\x0f\x57\xc0" not in code[:i], name
            guards += 1
    return guards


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
    call("(defun inc-leaf (x) (- x 1))")
    call("(defun pick-leaf (x tag) (list tag x))")
    call("(egcl-ext:gc :full t)")
    assert call(r"(list (tag-check #\x) (tag-check 41) (send-tag 41))") == "(0 40 (:ITEM 41))"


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
        hot = installed_body(dump, name.upper()).split(bytes.fromhex("5dc3"), 1)[0]
        # Each incoming fixnum tag is checked once. Both overflow exits remain.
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
    # promotion guesses fixnum at the unsampled subtraction. Repeated
    # misses there demote it, and the retry keeps the returning numeric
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
        # Keep RDI and RSI across the guard. Either order of the two
        # independent moves into RAX and RDX is valid.
        assert any(bytes.fromhex(moves + " b902000000 f8") in code
                   for moves in ("4889f8 4889f2", "4889f2 4889f8")), caller
        call(f"(defun {reader} (p) (egcl-ext:gc :full t) (values p p))")
        assert call(f"""(let ((i 0))
          (multiple-value-bind (a b) ({caller} (incf i) (incf i))
            (list i (eq a b) (car a) (cdr b))))""") == "(2 T 1 2)"


def check_live_closures(work, call, dump):
    for source in ("repl", "file"):
        factory = source + "-offset"
        walk = source + "-walk"
        forms = [
            f"(defun {factory} (x) (values (lambda (i) (+ i x)) (lambda (y) (setq x y))))",
            f"(defun {walk} (fn n) (let ((s 0)) (dotimes (i n s) (incf s (funcall fn i)))))",
        ]
        if source == "file":
            (work / "offset.lisp").write_text("\n".join(forms))
            assert call('(load (compile-file "offset.lisp" :verbose nil))') == "T"
        else:
            for form in forms:
                call(form)
        call(f"(defparameter *pair* (multiple-value-list ({factory} 7)))")
        call("(defparameter *offset* (first *pair*))")
        assert call(f"""(let ((before (egcl-ext:function-tier '{walk})))
          (dotimes (k 1000)
            (unless (= (loop repeat 10000 sum ({walk} *offset* 8)) 840000)
              (error "wrong capture"))
            (when (= 2 (egcl-ext:function-tier '{walk})) (return)))
          (list before (egcl-ext:function-tier '{walk})))""") == "(1 2)"
        code = installed_body(dump, walk.upper())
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


def check(work, disabled, dump=None):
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
            deadline = time.monotonic() + 20
            while call(f"(egcl-ext:function-tier '{name})") != "2":
                assert time.monotonic() < deadline, name
                time.sleep(.02)

        try:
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
                check_live_application(work, call, disabled, dump)
                if not disabled:
                    check_declared_sum(call, dump, promoted)
                    check_large_application(call)
                    check_literal_callers(call, dump)
                    check_live_chain(work, call, dump, promoted)
                    check_live_arithmetic(call, dump)
                    check_live_pairs(work, call, dump)
                    check_live_closures(work, call, dump)
                    check_capture_arithmetic(work, call, dump, promoted)
                    check_primary_inlining(work, call, promoted, during_input=True)
                    for name in ("LIVE-PRIMARY", "FILE-PRIMARY"):
                        code = installed_body(dump, name)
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
                for _ in range(8):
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
                assert call("(defun fixed-sum (v collect) (let ((s 0)) "
                            "(dotimes (i 4 s) (when (and collect (= i 2)) "
                            "(egcl-ext:gc :full t) (setf (aref v 3) 12)) "
                            "(incf s (aref v i)))))") == "FIXED-SUM"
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
                assert call("(fixed-sum *bytes* nil)") == "422"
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
    for disabled in (False, True):
        check(work, disabled)
        check(work, disabled, work / ("disabled.dump" if disabled else "automatic.dump"))
    # Worker creation can fail. Keep calling T1 without losing state.
    failed = subprocess.run([binary], cwd=work, text=True, capture_output=True,
                            env=dict(HOME=directory, PATH="/nonexistent", EGCL_WORKER_START="invalid"),
                            input="(defun cold (x) (1+ x))\n(dotimes (i 2000) (cold i))\n"
                                  "(list (egcl-ext:function-tier 'cold) (cold 41))\n",
                            check=True, timeout=15)
    assert failed.stdout.splitlines() == ["COLD", "NIL", "(1 42)"] and not failed.stderr, failed
