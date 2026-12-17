# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare local recursion and explicit jumps in warmed REPL processes."""
import argparse
import csv
import os
from pathlib import Path
import random
import select
from statistics import median
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack

forms = [
    """(defun sum-down (n)
         (labels ((walk (i acc)
                    (if (zerop i) acc (walk (1- i) (+ acc i)))))
           (walk n 0)))""",
    """(defun sum-jump (n)
         (let ((i n) (acc 0))
           (tagbody again
             (if (zerop i) (return-from sum-jump acc))
             (psetq i (1- i) acc (+ acc i))
             (go again))))""",
]
sum_names = ["sum-down", "sum-jump"]
for name in sum_names:
    forms.append(f"""(defun many-{name} (n)
                       (let ((result 0))
                         (dotimes (k n result) (incf result ({name} 100)))))""")


def definitions(typed):
    if not typed:
        return forms
    # Keep the driver identical. Only the two 0..100 sum kernels gain
    # integer facts, with the same bounds in both implementations.
    result = forms.copy()
    for i in range(2):
        result[i] = result[i].replace("(n)", "(n) (declare (type (integer 0 100) n))", 1)
    facts = " (declare (type (integer 0 100) i) (type (integer 0 5050) acc))"
    result[0] = result[0].replace("(walk (i acc)", "(walk (i acc)" + facts)
    result[1] = result[1].replace("(acc 0))", "(acc 0))" + facts)
    return result


array_forms = [
    """(defun walk-array (a)
         (declare (type (simple-array double-float (*)) a))
         (let ((i 0) (n (length a)))
           (tagbody again
             (if (eq i n) (return-from walk-array i))
             (setq i (+ i 1))
             (go again))))""",
    """(defun many-walk-array (n)
         (let ((result 0) (v (make-array 100 :element-type 'double-float :initial-element 0d0)))
           (dotimes (k n result) (incf result (walk-array v)))))""",
]


def process_clock(pid):
    # POSIX process clocks include all threads, including compiler work.
    import ctypes
    clock = ctypes.c_int()
    error = ctypes.CDLL(None).clock_getcpuclockid(pid, ctypes.byref(clock))
    if error:
        raise OSError(error, os.strerror(error))
    return clock.value


def masked_recurrence(n, alternating=False):
    # Compose the affine map by squaring, independently of the Lisp loop.
    mask = (1 << 32) - 1
    x, a, b = mask, mask - 2, mask - 4
    if alternating:
        # Compose one pair of steps, with the first step applied again
        # at the end for an odd trip count.
        n, odd = divmod(n, 2)
        a, b = (a * b) & mask, (b * b + b) & mask
    while n:
        if n & 1:
            x = (a * x + b) & mask
        a, b = (a * a) & mask, ((a + 1) * b) & mask
        n >>= 1
    return ((mask - 2) * x + mask - 4) & mask if alternating and odd else x


def prepare(stack, binary, t1, names, sources, expected, cpu, mixed=None, fallback=False,
            default_promotion=False, sbcl_inline=False, observe_helper=False):
    sbcl = binary == "sbcl"
    image_call = names == ["image-call"]
    work = stack.enter_context(tempfile.TemporaryDirectory())
    args = (["sbcl", "--noinform", "--no-userinit", "--no-sysinit", "--disable-debugger",
             "--eval", "(declaim (optimize (speed 3) (safety 1) (debug 0)))", "--script", "/dev/stdin"]
            if sbcl else [str(Path(binary).resolve())])
    if sbcl and image_call:
        args[-2:-2] = ["--eval", "(require :asdf)"]
    env = dict(os.environ) if sbcl else dict(PATH="/nonexistent", HOME=work)
    if not sbcl and (t1 or not default_promotion):
        env["EGCL_AUTO_T2"] = "0" if t1 else "background"
    proc = stack.enter_context(subprocess.Popen(
        args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=None if sbcl else subprocess.DEVNULL,
        text=True, cwd=work, env=env))

    def call(form):
        if sbcl:
            form = f'(progn (format t "~A~%" {form}) (finish-output))'
        print(form, file=proc.stdin, flush=True)
        if not select.select([proc.stdout], [], [], 30)[0]:
            raise TimeoutError(form)
        return proc.stdout.readline().strip()

    argument = " #(1 2 4)" if mixed else ""
    if mixed == "sites":
        argument = " #(" + "1 " * 100 + ") #(" + "2 " * 100 + ")"
    required = "1" if t1 else "2"

    callees = ["uiop/launch-program::%signal-to-exit-code"] if image_call else names

    def ready():
        if names == ["mix-loop"]:
            return sbcl or call("(egcl-ext:function-tier 'mix-loop)") == required
        if observe_helper:
            # The old caller can retire to T1 or keep a generic T2 body.
            # Record both outcomes and require a hot driver in either case.
            tier = call("(egcl-ext:function-tier 'use-helper)")
            print(f"{binary} use-helper T{tier}", file=sys.stderr)
            return tier in ("1", "2") and call("(egcl-ext:function-tier 'many-use-helper)") == required
        return sbcl or all(call(f"(egcl-ext:function-tier '{fn})") ==
                           (required if fn in names else ("1" if t1 else "2"))
                           for fn in callees + ["many-" + name for name in names])

    clock = process_clock(proc.pid) if cpu else None

    def sample(key, n):
        if cpu:
            before = time.clock_gettime_ns(clock)
        start = time.monotonic_ns()
        value = (call(f"(mix-loop {n} #xffffffff #xfffffffd #xfffffffb)") if key == "mix-loop"
                 else call(f"(many-{key} {n}{argument})"))
        elapsed = time.monotonic_ns() - start
        if key in ("mix-word", "mix-loop", "pick-word"):
            assert int(value) == masked_recurrence(n, key == "pick-word"), value
        elif mixed or isinstance(expected, float):
            assert float(value.lower().replace("d", "e")) == expected, value
        else:
            assert int(value) == n * expected, value
        if cpu:
            return value, elapsed, time.clock_gettime_ns(clock) - before
        return value, elapsed

    if sbcl and sbcl_inline:
        target = names[0] if names[0] in ("mix-word", "pick-word") else "helper-sum"
        call(f"(declaim (inline {target}))")
    for form in sources:
        assert call(" ".join(form.split())).upper() == form.split()[1].upper()
    if mixed:
        # Warm on fixnums. Check both tiers before changing only the data.
        start = time.monotonic()
        deadline = start + 30
        while True:
            sample(names[0], 20000)
            if ready():
                break
            assert time.monotonic() < deadline, "initial promotion"
            time.sleep(.02)
        switched = time.monotonic()
        argument, expected = ((" #(1 2.5 4)", 7.5) if mixed != "long" else
                              (" #(" + "1 " * 99 + "2.5)", 101.5))
        if mixed == "sites":
            argument = " #(" + "1 " * 99 + "2.5) #(" + "2 " * 100 + ")"
            expected = 301.5
        sample(names[0], 32)
        required = "1"
        assert ready(), "expected T1 fallback with T2 driver"
        if not fallback:
            required = "2"
        deadline = switched + 30
        while True:
            sample(names[0], 20000)
            if ready():
                break
            assert time.monotonic() < deadline, "generic retry"
            time.sleep(.02)
        # Train the same retry before varying the position of the single.
        # The integer control also uses this mixed-capable body.
        if mixed in ("first", "last", "integers"):
            argument, expected = {"first": (" #(2.5 1 4)", 7.5),
                                  "last": (" #(1 4 2.5)", 7.5),
                                  "integers": (" #(1 2 4)", 7)}[mixed]
            sample(names[0], 20000)
            assert ready()
        print(f"{binary} warmup {switched-start:.4f}s, phase change "
              f"{time.monotonic()-switched:.4f}s", file=sys.stderr)
        return proc, ready, sample
    for _ in range(8):
        for key in names:
            sample(key, 3000)
        time.sleep(.1)
    deadline = time.monotonic() + 30
    while not ready():
        if time.monotonic() > deadline:
            raise TimeoutError("tier check")
        time.sleep(.01)
    return proc, ready, sample


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline")
    parser.add_argument("candidate")
    parser.add_argument("--pairs", type=int, default=15)
    parser.add_argument("--iterations", type=int, default=1_600_000)
    parser.add_argument("--baseline-iterations", type=int,
                        help="use a different batch size for a slower baseline")
    parser.add_argument("--t1", action="store_true")
    parser.add_argument("--default-promotion", action="store_true",
                        help="use automatic promotion in the ordinary bundle")
    parser.add_argument("--cpu", action="store_true", help="also measure Linux child process CPU time")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--double-reduction", choices=("sum", "dot", "scalar"))
    mode.add_argument("--double-choice", choices=("then", "else", "integers"))
    mode.add_argument("--double-helper", choices=("double", "integers"))
    mode.add_argument("--masked-word", action="store_true",
                      help="iterate a declared unsigned 32-bit affine recurrence")
    mode.add_argument("--masked-loop", action="store_true",
                      help="run the masked recurrence inside a single function")
    mode.add_argument("--masked-join", action="store_true",
                      help="alternate multipliers before a shared sum and mask")
    parser.add_argument("--sbcl-inline", action="store_true")
    mode.add_argument("--mixed-vector", choices=("short", "long", "first", "last", "integers", "sites"),
                      help="switch a promoted fixnum reduction to mixed operands")
    parser.add_argument("--fallback-baseline", action="store_true",
                        help="expect the old EGCL baseline to stay in T1 after the switch")
    mode.add_argument("--sum-list", action="store_true", help="sum a list with CAR and CDR")
    mode.add_argument("--closure", choices=("read", "add"), help="sum 100 indirect closure calls")
    mode.add_argument("--image-call", action="store_true", help="call a preloaded UIOP function by name")
    mode.add_argument("--sum-vector", action="store_true", help="sum a simple vector with SVREF")
    mode.add_argument("--sum-octets", action="store_true", help="sum 100 bytes with AREF")
    mode.add_argument("--stride", choices=("vector", "octets"), help="sum the 256 odd-indexed elements")
    parser.add_argument("--lexical-vector", action="store_true",
                        help="read *xs* once outside the --stride driver loop")
    parser.add_argument("--repeat-length", action="store_true",
                        help="evaluate LENGTH in the --stride loop test")
    parser.add_argument("--equality-limit", choices=("fixed", "length"),
                        help="sum octets with recursive LABELS until the index equals 100 or LENGTH")
    parser.add_argument("--fixnum-sum", action="store_true", help="also declare the octet accumulator")
    mode.add_argument("--generic-length", choices=("vector", "list"), help="DOTIMES over an undeclared sequence")
    mode.add_argument("--sum-index", action="store_true", help="sum DOTIMES indices")
    mode.add_argument("--dotimes", action="store_true", help="use DOTIMES over the vector length")
    mode.add_argument("--walk-array", action="store_true", help="count to a double vector's length")
    parser.add_argument("--typed", action="store_true", help="declare reduction types, sum bounds or a FIXNUM array index")
    parser.add_argument("--forward", action="store_true",
                        help="compile the vector driver before defining its callee")
    parser.add_argument("--length", type=int, help="elements for --sum-vector (default 100) or --double-reduction (default 513)")
    args = parser.parse_args()
    if args.lexical_vector and not args.stride:
        parser.error("--lexical-vector needs --stride")
    if args.repeat_length and not args.stride:
        parser.error("--repeat-length needs --stride")
    if args.equality_limit and not args.sum_octets:
        parser.error("--equality-limit needs --sum-octets")
    if args.fixnum_sum and not (args.sum_octets and args.typed):
        parser.error("--fixnum-sum needs --sum-octets --typed")
    if args.length is not None and (not (args.sum_vector or args.double_reduction) or args.length < 1):
        parser.error("--length requires --sum-vector or --double-reduction and a positive size")
    if args.forward and not (args.mixed_vector or args.sum_vector):
        parser.error("--forward needs --sum-vector or --mixed-vector")
    if args.fallback_baseline and (not args.mixed_vector or args.baseline == "sbcl"):
        parser.error("--fallback-baseline needs --mixed-vector and an EGCL baseline")
    if args.sbcl_inline and not ((args.double_helper or args.masked_word or args.masked_join)
                                 and args.baseline == "sbcl"):
        parser.error("--sbcl-inline needs a named arithmetic helper and an SBCL baseline")
    if args.mixed_vector and args.t1:
        parser.error("--mixed-vector needs automatic promotion")
    if args.masked_loop:
        names, expected = ["mix-loop"], None
        sources = ["""(defun mix-loop (n x y z)
                        (declare (type (unsigned-byte 32) x y z) (type fixnum n)
                                 (optimize (speed 3) (safety 1)))
                        (dotimes (i n x) (setq x (logand #xffffffff (+ (* x y) z)))))"""]
    elif args.masked_join:
        names, expected = ["pick-word"], None
        sources = ["""(defun pick-word (flag x y z)
                        (declare (type (unsigned-byte 32) x y z) (optimize (speed 3) (safety 1)))
                        (logand #xffffffff (+ (if flag (* x y) (* x z)) z)))""",
                   """(defun many-pick-word (n)
                        (let ((x #xffffffff) (flag t))
                          (dotimes (i n x)
                            (setq x (pick-word flag x #xfffffffd #xfffffffb)
                                  flag (not flag)))))"""]
    elif args.masked_word:
        names, expected = ["mix-word"], None
        sources = ["""(defun mix-word (x y z)
                        (declare (type (unsigned-byte 32) x y z) (optimize (speed 3) (safety 1)))
                        (logand #xffffffff (+ (* x y) z)))""",
                   """(defun many-mix-word (n)
                        (let ((x #xffffffff) (y #xfffffffd) (z #xfffffffb))
                          (dotimes (i n x) (setq x (mix-word x y z)))))"""]
    elif args.double_helper:
        names = ["use-helper"]
        integer = args.double_helper == "integers"
        expected = 5.0 if integer else 5.5
        values = "(x 1) (y 2) (r 0)" if integer else "(x 1.5d0) (y 2d0) (r 0d0)"
        types = "fixnum" if integer else "double-float"
        decl = f"(type {types} x y)" if args.typed else ""
        sources = [
            f"""(defun helper-sum (x y)
                  (declare {decl} (optimize (speed 3) (safety 1))) (+ x y))""",
            f"""(defun use-helper (x y)
                  (declare {decl} (optimize (speed 3) (safety 1))) (+ (helper-sum x y) y))""",
            f"""(defun many-use-helper (n)
                  (let ({values})
                    (dotimes (i n r) (setq r (use-helper x y)))))"""]
    elif args.double_choice:
        names = ["either-add"]
        integer = args.double_choice == "integers"
        if integer and args.typed:
            parser.error("the integer control uses undeclared operands")
        flag = "nil" if args.double_choice == "else" else "t"
        expected = 5.0 if integer else (5.5 if flag == "t" else 1.5)
        values = "(x 1) (y 2) (r 0)" if integer else "(x 1.5d0) (y 2d0) (r 0d0)"
        types = "(type double-float x y)" if args.typed else ""
        sources = [
            f"""(defun either-add (flag x y)
                  (declare {types} (optimize (speed 3) (safety 1)))
                  (+ (if flag (+ x y) (- x y)) y))""",
            f"""(defun many-either-add (n)
                  (let ({values})
                    (dotimes (i n r) (setq r (either-add {flag} x y)))))"""]
    elif args.double_reduction == "scalar":
        length = args.length or 513
        names = ["repeat-add"]
        expected = 1.5 + 2.0 * length
        bounds = "(type fixnum n)" if args.typed else ""
        sources = [
            f"""(defun repeat-add (n x y)
                  (declare (type double-float x y) {bounds}
                           (optimize (speed 3) (safety 1)))
                  (dotimes (i n x) (incf x y)))""",
            f"""(defun many-repeat-add (n)
                  (let ((x 1.5d0) (y 2d0) (r 0d0))
                    (dotimes (i n r) (setq r (repeat-add {length} x y)))))"""]
    elif args.double_reduction:
        dot = args.double_reduction == "dot"
        length = args.length or 513
        names = ["reduce-doubles"]
        expected = length * (2.25 if dot else 1.5)
        inputs = "a b" if dot else "a"
        term = "(* (aref a i) (aref b i))" if dot else "(aref a i)"
        sources = [
            f"""(defun reduce-doubles ({inputs})
                  (declare (type (simple-array double-float (*)) {inputs})
                           (optimize (speed 3) (safety 1)))
                  (let ((s 0d0))
                    (declare (type double-float s))
                    (dotimes (i (length a) s) (incf s {term}))))""",
            f"""(defun many-reduce-doubles (n)
                  (let ((v (make-array {length} :element-type 'double-float
                                       :initial-element 1.5d0)) (r 0d0))
                    (dotimes (i n r) (setq r (reduce-doubles {"v v" if dot else "v"})))))"""]
    elif args.image_call:
        if args.typed:
            parser.error("--image-call measures an undeclared call")
        names, expected = ["image-call"], 128
        sources = ["""(defun many-image-call (n)
                        (let ((x 0))
                          (dotimes (i n x)
                            (setq x (uiop/launch-program::%signal-to-exit-code x)))))"""]
    elif args.stride:
        names, expected = ["stride"], 512
        vector = args.stride == "vector"
        kind = "t" if vector else "'(unsigned-byte 8)"
        layout = "simple-vector" if vector else "(simple-array (unsigned-byte 8) (*))"
        decl = f"(declare (type {layout} v))" if args.typed else ""
        counters = "(declare (fixnum i sum))" if args.typed else ""
        item = "(svref v i)" if vector else "(aref v i)"
        if args.typed and vector:
            item = f"(the fixnum {item})"
        binding, bound = ("", "(length v)") if args.repeat_length else ("(n (length v))", "n")
        sources = [
            f"(defparameter *xs* (make-array 513 :element-type {kind} :initial-element 2))",
            f"""(defun stride (v) {decl}
                  (let ({binding} (i 1) (sum 0)) {counters}
                    (tagbody again
                      (if (< i {bound}) (progn (incf sum {item}) (incf i 2) (go again)) nil))
                    sum))""",
            ("""(defun many-stride (n)
                  (let ((s 0) (v *xs*)) (dotimes (i n s) (incf s (stride v)))))"""
             if args.lexical_vector else
             """(defun many-stride (n)
                  (let ((s 0)) (dotimes (i n s) (incf s (stride *xs*)))))"""),
        ]
    elif args.sum_list:
        names, expected = ["walk-list"], sum(range(-40, 60))
        sources = [
            """(defun walk-list (xs)
                 (let ((total 0))
                   (tagbody next
                     (unless xs (return-from walk-list total))
                     (incf total (car xs))
                     (setq xs (cdr xs))
                     (go next))))""",
            """(defun many-walk-list (n)
                 (let ((xs (loop for i from -40 below 60 collect i)) (sum 0))
                   (dotimes (i n sum) (incf sum (walk-list xs)))))""",
        ]
        if args.typed:
            sources[0] = sources[0].replace(
                "(let ((total 0))", "(declare (type list xs)) (let ((total 0)) (declare (fixnum total))"
            ).replace("(car xs)", "(the fixnum (car xs))")
    elif args.closure:
        if args.typed:
            parser.error("--closure measures undeclared captures")
        add = args.closure == "add"
        names, expected = ["walk"], 5650 if add else 700
        sources = [
            "(defun factory (x) (lambda (i) (+ x i)))" if add else "(defun factory (x) (lambda () x))",
            f"""(defun walk (fn) (let ((s 0))
                 (dotimes (i 100 s) (incf s (funcall fn{' i' if add else ''})))))""",
            """(defun many-walk (n) (let ((fn (factory 7)) (s 0))
                 (dotimes (i n s) (incf s (walk fn)))))""",
        ]
    elif args.sum_octets:
        names, expected = ["read-octet"], 4900
        decl = "(declare (type (simple-array (unsigned-byte 8) (*)) v))" if args.typed else ""
        accumulator = "(declare (type fixnum s))" if args.fixnum_sum else ""
        if args.equality_limit:
            limit = "100" if args.equality_limit == "fixed" else "(length v)"
            types = "(declare (type fixnum i s))" if args.fixnum_sum else ""
            body = f"""(let ((limit {limit}))
                        (labels ((walk (i s) {types}
                                   (if (eq i limit) s (walk (1+ i) (+ s (aref v i))))))
                          (walk 0 0)))"""
        else:
            body = f"(let ((s 0)) {accumulator} (dotimes (i 100 s) (incf s (aref v i))))"
        sources = [
            f"(defun read-octet (v) {decl} {body})",
            """(defun many-read-octet (n)
                 (let ((v (make-array 100 :element-type '(unsigned-byte 8) :initial-element 49))
                       (s 0))
                   (dotimes (i n s) (incf s (read-octet v)))))""",
        ]
    elif args.sum_vector or args.mixed_vector:
        if args.typed and args.mixed_vector:
            parser.error("mixed-vector reductions measure undeclared operands")
        length = args.length or 100
        names, expected = ["walk-array"], sum(range(-40, length - 40))
        sources = [
            """(defun walk-array (a)
                 (let ((s 0))
                   (dotimes (i (length a) s) (incf s (svref a i)))))""",
            f"""(defun many-walk-array (n)
                 (let ((result 0) (v (make-array {length})))
                   (dotimes (i {length}) (setf (svref v i) (- i 40)))
                   (dotimes (k n result) (incf result (walk-array v)))))""",
        ]
        if args.typed:
            sources[0] = """(defun walk-array (a)
                            (declare (type simple-vector a))
                            (let ((s 0))
                              (declare (fixnum s))
                              (dotimes (i (length a) s)
                                (incf s (the fixnum (svref a i))))))"""
        if args.mixed_vector:
            expected = 7
            sources[1] = """(defun many-walk-array (n v)
                            (let ((r 0))
                              (dotimes (i n r) (setq r (walk-array v)))))"""
        if args.mixed_vector == "sites":
            expected = 300
            sources = [
                """(defun walk-array (a b)
                     (let ((s 0) (r 0))
                       (dotimes (i (length a) (+ s r))
                         (incf s (svref a i)) (incf r (svref b i)))))""",
                """(defun many-walk-array (n a b)
                     (let ((r 0))
                       (dotimes (i n r) (setq r (walk-array a b)))))"""]
    elif args.dotimes or args.sum_index or args.generic_length:
        if args.typed:
            parser.error("this mode measures an inferred index, omit --typed")
        names, sources, expected = ["walk-array"], array_forms.copy(), 100
        sources[0] = """(defun walk-array (a)
                         (declare (type (simple-array double-float (*)) a))
                         (dotimes (i (length a) i)))"""
        if args.generic_length:
            sources[0] = "(defun walk-array (a) (dotimes (i (length a) i)))"
            if args.generic_length == "list":
                sources[1] = sources[1].replace(
                    "(make-array 100 :element-type 'double-float :initial-element 0d0)", "(make-list 100)")
        if args.sum_index:
            expected = 4950
            sources[0] = sources[0].replace("(dotimes (i (length a) i))",
                "(let ((s 0)) (dotimes (i (length a) s) (incf s i)))")
    elif args.walk_array:
        names, sources, expected = ["walk-array"], array_forms.copy(), 100
        if args.typed:
            sources[0] = sources[0].replace("(tagbody again", "(declare (type fixnum i)) (tagbody again")
    else:
        names, sources, expected = sum_names, definitions(args.typed), 5050
    if args.forward:
        sources.reverse()
    rng = random.Random(771)
    out = csv.writer(sys.stdout, lineterminator="\n")
    metrics = ["wall"] + (["cpu"] if args.cpu else [])
    out.writerow(["pair", "version", "function", "iterations", "result"] + [m + "_ns" for m in metrics])
    ratios = {m: [] for m in metrics}
    with ExitStack() as stack:
        runs = {key: prepare(stack, binary, args.t1, names, sources, expected, args.cpu,
                             args.mixed_vector, args.fallback_baseline and key == "baseline",
                             args.default_promotion, args.sbcl_inline,
                             args.double_helper and key == "baseline" and binary != "sbcl")
                for key, binary in [("baseline", args.baseline), ("candidate", args.candidate)]}
        for i in range(args.pairs):
            jobs = [(key, fn) for key in runs for fn in names]
            rng.shuffle(jobs)
            times = {}
            for key, fn in jobs:
                _, ready, sample = runs[key]
                assert ready()
                n = (args.baseline_iterations if key == "baseline" else None) or args.iterations
                value, *ns = sample(fn, n)
                assert ready() and min(ns) >= 200_000_000, (fn, ns)
                out.writerow([i, key, fn, n, value, *ns])
                sys.stdout.flush()
                times[key, fn] = [t / n for t in ns]
            for j, metric in enumerate(metrics):
                ratios[metric].append(times["candidate", names[0]][j] / times["baseline", names[0]][j])
        for proc, _, _ in runs.values():
            proc.communicate(timeout=15)
            assert proc.returncode == 0
    for metric, samples in ratios.items():
        dist = sorted(median(rng.choices(samples, k=len(samples))) for _ in range(10000))
        print(f"{names[0]} {metric} ratio {median(samples):.4f} 95% [{dist[250]:.4f}, {dist[9750]:.4f}]",
              file=sys.stderr)


if __name__ == "__main__":
    main()
