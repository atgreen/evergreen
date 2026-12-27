# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Check pair borrowing and escape across real calls in the profiled loop-worker bundle."""
from pathlib import Path
import select
import subprocess
import tempfile
import time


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


if __name__ == "__main__":
    binary = Path(__file__).resolve().parents[2] / "target/release/egcl"
    with tempfile.TemporaryDirectory() as home:
        env = dict(PATH="/nonexistent", HOME=home, EGCL_AUTO_T2="background")
        with tempfile.TemporaryFile(mode="w+") as err, subprocess.Popen(
                [binary], cwd=home, env=env, stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, stderr=err, text=True) as p:
            def call(form):
                print(form, file=p.stdin, flush=True)
                assert select.select([p.stdout], [], [], 60)[0], form
                result = p.stdout.readline().strip()
                if not result:
                    err.seek(0)
                    raise RuntimeError(form, p.poll(), err.read(500))
                return result

            try:
                check_shared_pair(call, Path(home))
                p.communicate(":quit\n", timeout=30)
                assert p.returncode == 0
                print("PASS shared pair borrowing and escape")
            finally:
                if p.poll() is None:
                    p.kill()
