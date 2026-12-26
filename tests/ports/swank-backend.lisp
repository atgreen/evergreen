;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The rest of what a Swank backend needs: recorded lambda lists,
;;; EGCL-EXT:DEFINITION-SOURCE through source LOAD, COMPILE-FILE and
;;; EVAL, *SOURCE-TRACKING-POLICY*, the frame API and arguments kept at
;;; DEBUG 2. tests/ports/run.sh expects SWANK-BACKEND-PASS.

(defpackage :swank-backend-test (:use :cl))
(in-package :swank-backend-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form
                   (error (e) (list :error (type-of e) (princ-to-string e))))))
     (unless (equal actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(defvar *dir* (uiop:ensure-directory-pathname
               (format nil "~Aegcl-swank-~D/" (namestring (uiop:temporary-directory))
                       (random 1000000000 (make-random-state t)))))
(ensure-directories-exist *dir*)
(defun path (name) (namestring (merge-pathnames name *dir*)))

(defparameter *source*
  ";; A comment before the first definition.
#| and a block comment |#
(in-package :swank-backend-test)

(defun sb-two (a b) (list a b))
  ;; Indented, after a comment.
(defun sb-opt (a &optional (b 2) &key c) (list a b c))
(defmacro sb-mac (x &body body) `(list ,x ,@body))
(progn (defvar *sb-v* 1) (defparameter *sb-p* 2))
(defconstant +sb-k+ 3)
(defclass sb-class () ((a :initarg :a)))
(defstruct sb-struct a)
(define-condition sb-condition (error) ())
(defgeneric sb-gf (x &key y))
(defmethod sb-gf ((x sb-class) &key y) y)
(defmethod sb-gf :before ((x (eql :k)) &key y) y)
(deftype sb-type () 'integer)
(define-compiler-macro sb-two (&whole w a b) (declare (ignore a b)) w)
(defsetf sb-thing set-sb-thing)
(define-method-combination sb-combination :operator list)
(defpackage :sb-package (:use :cl))
#+(or) (defun sb-skipped ())
(defun sb-αβγ (x) x)
(defun sb-after () 1)
")

(defun source-for (prefix)
  ;; *SOURCE* with its SB- names renamed, for a second set of definitions.
  (with-output-to-string (out)
    (loop with start = 0
          for hit = (search "sb-" *source* :start2 start)
          do (write-string *source* out :start start :end hit)
             (unless hit (return))
             (format out "~(~A~)-" prefix)
             (setf start (+ hit 3)))))

(defun write-source (prefix)
  (with-open-file (out (path (format nil "~(~A~).lisp" prefix)) :direction :output
                       :if-exists :supersede :external-format :utf-8)
    (write-string (source-for prefix) out)))

(defun at (prefix name &optional kind)
  ;; The text at NAME's recorded offset and its form path.
  (multiple-value-bind (file offset form-path) (egcl-ext:definition-source name kind)
    (when file
      (let ((text (source-for prefix)))
        ;; Compare truenames: macOS's temporary directory is behind a
        ;; symlink, and COMPILE-FILE records the source's truename.
        (list (equal (namestring (truename file))
                     (namestring (truename (path (format nil "~(~A~).lisp" prefix)))))
              (subseq text offset (min (length text) (+ offset 12)))
              form-path)))))

(defun check-sources (prefix)
  (flet ((at (name &optional kind) (at prefix name kind))
         (n (suffix &optional (control "~A-~A")) (intern (format nil control prefix suffix)))
         (e (text form-path)
            (list t (subseq (format nil text (string-downcase prefix)) 0 12) form-path)))
    (check (list prefix :defun) (at (n "TWO")) (e "(defun ~a-tw" '(1)))
    (check (list prefix :indented) (at (n "OPT") :function) (e "(defun ~a-op" '(2)))
    (check (list prefix :macro) (at (n "MAC")) (e "(defmacro ~a" '(3)))
    (check (list prefix :progn-defvar) (at (n "V" "*~A-~A*")) (e "(progn (defv" '(4 1)))
    (check (list prefix :progn-defparameter) (at (n "P" "*~A-~A*") :variable) (e "(progn (defv" '(4 2)))
    (check (list prefix :constant) (at (n "K" "+~A-~A+") :constant) (e "(defconstant" '(5)))
    (check (list prefix :class) (at (n "CLASS") :class) (e "(defclass ~a" '(6)))
    (check (list prefix :class-object) (at (find-class (n "CLASS"))) (e "(defclass ~a" '(6)))
    (check (list prefix :structure) (at (n "STRUCT") :structure) (e "(defstruct ~a-" '(7)))
    (check (list prefix :condition) (at (n "CONDITION") :condition) (e "(define-cond" '(8)))
    (check (list prefix :generic) (at (n "GF") :generic-function) (e "(defgeneric " '(9)))
    (check (list prefix :generic-object) (at (fdefinition (n "GF"))) (e "(defgeneric " '(9)))
    (check (list prefix :methods)
           (sort (mapcar (lambda (m) (third (at m)))
                         (egcl-mop:generic-function-methods (fdefinition (n "GF"))))
                 #'< :key #'car)
           '((10) (11)))
    (check (list prefix :method-key) (at (list (n "GF") '(:before) '((eql :k))) :method)
           (e "(defmethod ~a-" '(11)))
    (check (list prefix :type) (at (n "TYPE") :type) (e "(deftype ~a-" '(12)))
    (check (list prefix :compiler-macro) (at (n "TWO") :compiler-macro) (e "(define-comp" '(13)))
    (check (list prefix :setf-expander) (at (n "THING") :setf-expander) (e "(defsetf ~a-" '(14)))
    (check (list prefix :method-combination) (at (n "COMBINATION") :method-combination)
           (e "(define-meth" '(15)))
    (check (list prefix :package) (at (find-package (n "PACKAGE"))) (e "(defpackage " '(16)))
    ;; Character offsets, after a skipped form and a multibyte name.
    (check (list prefix :after-utf-8) (at (n "AFTER")) (e "(defun ~a-af" '(18)))
    (check (list prefix :lambda-list) (egcl-ext:function-lambda-list (n "OPT"))
           (list 'a '&optional '(b 2) '&key 'c))
    (check (list prefix :macro-lambda-list) (multiple-value-list (egcl-ext:function-lambda-list (n "MAC")))
           '((x &body body) t))))

(write-source :sb)
(load (path "sb.lisp"))
(check-sources :sb)
(check :unknown (multiple-value-list (egcl-ext:definition-source 'no-such-definition)) '(nil))

;; A FASL records them as it loads.
(write-source :sf)
(compile-file (path "sf.lisp") :output-file (path "sf.fasl") :verbose nil)
(egcl-ext:clear-definition-sources)
(check :cleared (egcl-ext:definition-source 'sb-two) nil)
(check :cleared-lambda-list (egcl-ext:function-lambda-list 'sb-two) '(a b))
(load (path "sf.fasl"))
(check-sources :sf)

;; EVAL takes the location from *SOURCE-FILE* and *SOURCE-POSITION*.
(let ((egcl-ext:*source-file* "/editor/buffer.lisp") (egcl-ext:*source-position* 42))
  (eval '(defun sb-evaluated (p &rest q) (list p q))))
(check :eval (multiple-value-list (egcl-ext:definition-source 'sb-evaluated))
       '("/editor/buffer.lisp" 42 nil))
(check :eval-lambda-list (egcl-ext:function-lambda-list #'sb-evaluated) '(p &rest q))
(eval '(defun sb-evaluated (p) p))
(check :eval-unlocated (egcl-ext:definition-source 'sb-evaluated) nil)
(check :eval-redefined (egcl-ext:function-lambda-list 'sb-evaluated) '(p))

;; *SOURCE-TRACKING-POLICY*: NIL keeps lambda lists only; (DEBUG n)
;; records definitions compiled at that DEBUG quality or more.
(with-open-file (out (path "policy.lisp") :direction :output :if-exists :supersede)
  (format out "(in-package :swank-backend-test)~%(defun sb-p1 (x) x)~%~
               (defun sb-p2 (y) (declare (optimize (debug 2))) y)~%"))
(let ((egcl-ext:*source-tracking-policy* nil)) (load (path "policy.lisp")))
(check :policy-nil (list (egcl-ext:definition-source 'sb-p1) (egcl-ext:function-lambda-list 'sb-p1))
       '(nil (x)))
(let ((egcl-ext:*source-tracking-policy* '(debug 2))) (load (path "policy.lisp")))
(check :policy-debug (list (null (egcl-ext:definition-source 'sb-p1))
                           (null (egcl-ext:definition-source 'sb-p2)))
       '(t nil))

;;; Frames.
(defun sb-inner (x) (declare (optimize (debug 2))) (egcl-ext:compute-backtrace 0 3))
(defun sb-outer (a &optional (b 7) &key c)
  (declare (optimize (debug 2)))
  (list (sb-inner (+ a 1)) b c))
(defun sb-plain (x) (list (egcl-ext:compute-backtrace 0 1) x))

(let ((frames (first (sb-outer 1 2 :c 3))))
  (check :frame-names (mapcar #'egcl-ext:frame-name (subseq frames 0 2)) '(sb-inner sb-outer))
  (check :frame-tiers (mapcar #'egcl-ext:frame-tier (subseq frames 0 2)) '(1 1))
  (check :frame-functions (mapcar #'egcl-ext:frame-function (subseq frames 0 2))
         (list #'sb-inner #'sb-outer))
  (check :frame-arguments (mapcar #'egcl-ext:frame-arguments (subseq frames 0 2)) '((2) (1 2 3)))
  (check :print-frame (with-output-to-string (s) (egcl-ext:print-frame (second frames) s))
         "(SB-OUTER 1 2 3)"))
(let ((frame (first (first (sb-plain 5)))))
  (check :plain-frame (list (egcl-ext:frame-name frame) (egcl-ext:frame-arguments-available-p frame))
         '(sb-plain nil))
  (check :plain-print (with-output-to-string (s) (egcl-ext:print-frame frame s)) "(SB-PLAIN ...)"))

;; Inside a debugging environment the frames are captured once.
(check :stable-frames
       (catch 'done
         (handler-bind ((error (lambda (c)
                                 (declare (ignore c))
                                 (egcl-ext:call-with-debugging-environment
                                  (lambda ()
                                    (let ((all (egcl-ext:compute-backtrace 0 nil)))
                                      (throw 'done
                                        (list (eq (second all) (first (egcl-ext:compute-backtrace 1 2)))
                                              (equal all (egcl-ext:compute-backtrace 0 nil))
                                              (and (member 'sb-outer all :key #'egcl-ext:frame-name)
                                                   (egcl-ext:frame-arguments
                                                    (find 'sb-outer all :key #'egcl-ext:frame-name)))))))))))
           (sb-outer :not-a-number)))
       '(t t (:not-a-number 7 nil)))
(check :empty-range (egcl-ext:compute-backtrace 5 5) nil)

;; A DEBUG 2 definition keeps no Core to promote or inline it with.
(defun sb-hot (x) (declare (optimize (debug 2))) (+ x 1))
(defun sb-cold (x) (+ x 1))
(check :debug-core (list (null (egcl.xc::loaded-core #'sb-hot)) (null (egcl.xc::loaded-core #'sb-cold)))
       '(t nil))

(uiop:delete-directory-tree *dir* :validate t)
(format t "~:[SWANK-BACKEND-FAIL~;SWANK-BACKEND-PASS~]~%" (zerop *failures*))
