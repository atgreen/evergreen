;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-JS. Load this in the WebAssembly REPL; it signals an error if a
;;; check fails.
(in-package :cl-user)
(use-package :egcl-js)

(defun check (form got expected)
  (unless (equalp got expected)
    (error "~S gave ~S, not ~S" form got expected)))
(defmacro is (form expected) `(check ',form ,form ,expected))

;; Values, both ways
(defvar *same* (js-eval "(x) => x"))
(dolist (x (list 0 -7 (1- (expt 2 53)) (- (expt 2 80)) 1.5d0 -0d0 "" "a:b" "straße λ 😀" t nil :null :undefined))
  (check x (js-call *same* x) x))
(is (js-call *same* 1/4) 0.25d0)
(is (js-string (js-call *same* 3.0)) "3")
(is (js-eval "1 / 3") (/ 1d0 3))
(is (js-ref "😀x" "length") 3)
(is (js-type (js-eval "Symbol('s')")) "symbol")
(is (js-type (expt 10 30)) "bigint")
(let ((octets (coerce '(0 127 128 255) '(vector (unsigned-byte 8)))))
  (is (js-octets (js-call *same* octets)) octets)
  (is (js-ref (js-call *same* octets) 3) 255))
(is (length (js-octets (js-eval "new Uint8Array(100000)"))) 100000)

;; Typed arrays
(defun elements (type &rest values) (make-array (length values) :element-type type :initial-contents values))
(defun text-of (array) (format nil "~a ~a" (js-ref (js-ref array "constructor") "name") (js-string array)))
(is (text-of (js-typed-array (elements 'single-float 1.5 -2.0 0.25))) "Float32Array 1.5,-2,0.25")
(is (text-of (js-typed-array (elements 'double-float 1d-3 2d0) 1)) "Float64Array 2")
(is (text-of (js-typed-array (elements '(unsigned-byte 8) 1 2 255) 1 3)) "Uint8Array 2,255")
(is (text-of (js-typed-array (elements '(signed-byte 8) -1 2))) "Int8Array -1,2")
(is (text-of (js-typed-array (elements '(unsigned-byte 16) 65535 2))) "Uint16Array 65535,2")
(is (text-of (js-typed-array (elements '(signed-byte 16) -3 2))) "Int16Array -3,2")
(is (text-of (js-typed-array (elements '(unsigned-byte 32) 4294967295))) "Uint32Array 4294967295")
(is (text-of (js-typed-array (elements '(signed-byte 32) -5 7) 1)) "Int32Array 7")
(is (text-of (js-typed-array (elements '(unsigned-byte 64) (1- (expt 2 64))))) "BigUint64Array 18446744073709551615")
(is (text-of (js-typed-array (elements '(signed-byte 64) -9))) "BigInt64Array -9")
(is (text-of (js-typed-array (elements 'single-float 1.0) 1)) "Float32Array ")
(is (handler-case (js-typed-array (vector 1 2)) (type-error () :refused)) :refused)
(is (handler-case (js-typed-array (elements 'single-float 1.0) 0 2) (error () :refused)) :refused)

;; Objects
(let ((map (js-new (js-eval "Map") (js-eval "[[1, 'one']]"))))
  (is (js-invoke map "get" 1) "one")
  (js-invoke map "set" "two" 2)
  (is (js-ref map "size") 2))
(let ((object (js-eval "({ a: 1 })")))
  (setf (js-ref object "b") "new")
  (is (js-invoke (js-eval "JSON") "stringify" object) "{\"a\":1,\"b\":\"new\"}"))

;; Errors, with the value thrown
(is (handler-case (js-eval "null.x") (js-error (e) (js-ref (js-error-object e) "name"))) "TypeError")
(is (handler-case (js-eval "throw 5") (js-error (e) (js-error-object e))) 5)
(is (handler-case (js-eval "(") (js-error (e) (search "SyntaxError" (princ-to-string e)))) 12)
(is (handler-case (js-call *same* 'foo) (type-error (e) (type-error-datum e))) 'foo)

;; Callbacks
(is (js-invoke (js-invoke (js-eval "[3, 1, 2]") "map" (lambda (x &rest more) (declare (ignore more)) (* x x)))
               "join" "+")
    "9+1+4")
(is (js-invoke (js-invoke (js-eval "[3, 10, 2]") "sort" #'-) "join" ",") "2,3,10")
;; nested, and moving the heap meanwhile
(let ((kept (list 1 2 3)))
  (is (js-call (js-eval "(f) => f(4)")
               (lambda (n)
                 (gc)
                 (js-call (js-eval "(f, n) => f(n) + 1") (lambda (n) (gc) (+ n (length kept))) n)))
      8)
  (is kept '(1 2 3)))
(is (js-call (js-eval "(f) => { try { f(); } catch (e) { return e.message; } }") (lambda () (error "Lisp said no")))
    "Lisp said no")
(is (handler-case (js-call (js-eval "(f) => f()") (lambda () (error "through")))
      (js-error (e) (princ-to-string e)))
    "JavaScript: Error: through")
;; A transfer cannot cross JavaScript.
(is (catch 'out (handler-case (js-call (js-eval "(f) => f()") (lambda () (throw 'out :crossed)))
                  (js-error () :stopped)))
    :stopped)
;; deep recursion inside a callback, which suspends the engine's stack
(is (labels ((depth (n) (if (= n 0) 0 (1+ (depth (1- n))))))
      (js-call (js-eval "(f) => f(200000)") #'depth))
    200000)

;; Lifetimes
(let ((f (js-function (lambda (x) (list x) (* 2 x)))))
  (setf (js-ref (js-eval "globalThis") "twice") f)
  (is (js-eval "twice(21)") 42)
  (js-release f)
  (is (handler-case (js-eval "twice(21)") (js-error () :released)) :released)
  (is (handler-case (js-call f 1) (js-error () :released)) :released))
(js-eval "globalThis.saved = undefined")
(js-call (js-eval "(f) => { saved = f; }") #'identity)
(is (handler-case (js-eval "saved(1)") (js-error () :released)) :released)
(gc :full t)
(dotimes (i 5000) (js-eval "({})") (when (zerop (mod i 500)) (gc :full t)))
(let ((held egcl-js::*reference-count*))
  (unless (< held 2500) (error "~D references are held" held)))

(format t "JavaScript: all passed~%")
