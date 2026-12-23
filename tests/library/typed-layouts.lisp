;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defstruct (ls-base (:type list) (:initial-offset 1) :named) (x 3))
(defstruct (ls-child (:include ls-base (x 22)) (:initial-offset 2) (:type list) :named) (y 7))
(let ((a (make-ls-child)))
  (list (ls-base-p a) (ls-child-p a) (ls-child-p (make-ls-base)) (ls-base-p 4)
        (second a) (sixth a) (ls-base-x a) (setf (ls-child-x a) 11)
        (ls-base-x a) (ls-child-y (copy-ls-child a))))
(defstruct (vec-base (:type vector) :named (:initial-offset 2) (:predicate vec-tagged)) x)
(defstruct (vec-child (:type vector) (:include vec-base) (:initial-offset 1)) y)
(let ((v (make-vec-child :x 8 :y 10)))
  (list (vec-tagged v) (vec-tagged #()) (vec-tagged nil)
        (aref v 2) (aref v 3) (aref v 5) (vec-base-x v)
        (setf (vec-child-y v) 7) (aref v 5)))
(defstruct :kw-record a)
(let ((r (make-kw-record :a 5))) (list (kw-record-a r) (kw-record-p r) (typep r :kw-record)))

;;; File loading must also restore the typed plan for a later :INCLUDE.
(flet ((compile-and-load (path contents)
         (with-open-file (s path :direction :output :if-exists :supersede)
           (write-string contents s))
         (let ((fasl (compile-file path :verbose nil :print nil)))
           (unwind-protect (load fasl :verbose nil :print nil)
             (delete-file fasl) (delete-file path)))))
  (compile-and-load "typed-parent.lisp"
                    "(defstruct (wire-parent (:type vector) :named (:initial-offset 1)) a)")
  (compile-and-load "typed-child.lisp"
                    "(defstruct (wire-child (:type vector) (:include wire-parent) :named) b)")
  (let ((v (make-wire-child :a 42 :b 23)))
    (list (wire-parent-p v) (wire-child-p v) (wire-parent-a v) (wire-child-b v))))
