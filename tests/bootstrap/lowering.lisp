;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals"
                "bootstrap/reader" "bootstrap/expand" "bootstrap/environment" "bootstrap/places"
                "bootstrap/cltl2" "bootstrap/structures" "bootstrap/metadata" "front"))
  (load (format nil "../../compiler/~A.lisp" file)))
(in-package #:egcl.xc)

(let* ((s (new-session))
       (w (session-world s))
       (pkg (lookup-package w "EGCL-PRIM"))
       (groups (lowering-operators s (find-symbol "PINNED-SYMBOL-INDEX" pkg)))
       (install (intern "INSTALL-CODE" pkg))
       (env (checked-environment s *source-environment*)))
  (flet ((source (text) (with-input-from-string (in text) (read-target w in))))
    ;; The result of a function can be a bare variable, even in a
    ;; session that can create primitive adapters for FUNCALL.
    (let ((core (lower-seed s (source "(defun identity-probe (x) x)") nil
                            :primitive-slot (lambda (name) (error "Unexpected slot ~S" name)))))
      (assert (find :return (core-function-operations core) :key #'second)))
    (multiple-value-bind (name args body macro-p aux keys rest marker required minimum arity)
        (seed-parameters s (source "(defun f (x &optional y &rest r &key z &aux w) x)"))
      (declare (ignore name args body))
      (assert (not macro-p))
      (assert (and aux keys rest marker (= (length required) 1)))
      (assert (= 1 minimum)) (assert (= 3 arity)))
    (assert (equal (multiple-value-list (seed-loop s '(loop while t do 7)))
                   '(:while nil t nil 7)))
    (assert (equal (multiple-value-list
                    (seed-loop s (list 'loop 'for 'i 'below 8 'do 1 'finally
                                       (list (standard-name s "RETURN") 5))))
                   '(:counted i 8 5 1)))
    (let ((arms (assigned-arms s env '(a b) (source "(if t (values 1 2 3) (values 4))"))))
      (assert (eq (car arms) 'if))
      (assert (= 3 (length (second (third arms)))))
      (assert (null (car (last (third (fourth arms)))))))
    (assert (null (assigned-arms s env '(a) (source "(values 1)"))))
    (assert (null (resolve-call-slot install (list (cons install 4)) nil nil groups)))
    (assert (equal '(f . 4) (resolve-call-slot 'f '((f . 4)) nil nil groups)))
    (assert (equal '(f . 5) (resolve-call-slot 'f nil (lambda (name) (cons name 5)) t groups)))
    (let ((body '((1 :return 0))) (cells '((1 . 2))))
      (multiple-value-bind (rewritten retained) (finalize-local-calls body cells nil)
        (assert (eq body rewritten)) (assert (eq cells retained))))))

;; One read-only capture becomes an extra argument. A write in the
;; parent must preserve the original shared cell and indirect call.
(dolist (write '(nil t))
  (let* ((child (make-core-function :arity 0 :homes 3
                  :operations (copy-tree '((1 :environment 0) (2 :car 1 0)
                                           (3 :car 2 1) (4 :return 2)))))
         (creation (list 1 :cons 4 3 2))
         (ref (cons :lexical 5))
         (call (list 3 :invoke 6 ref))
         (body (append (list creation (list 2 :fetch ref))
                       (when write (list (list nil :update-cell 0)))
                       (list call)))
         (installed 0)
         (local (list 5 17 '(3) child nil (lambda () (incf installed)) (list creation))))
    (multiple-value-bind (ops cells) (finalize-local-calls body '((0 . 3)) (list local))
      (assert (= installed 1))
      (if write
          (progn (assert (eq body ops)) (assert cells) (assert (eq (second call) :invoke)))
          (progn (assert (not (member creation ops))) (assert (null cells))
                 (assert (equal call '(3 :call 6 17 0)))
                 (assert (= 1 (core-function-arity child)))
                 (assert (equal (core-function-operations child)
                                '((3 :copy 2 0) (4 :return 2)))))))))

;; Two worlds with identically spelled primitives must not share symbols.
(let* ((s (new-session))
       (w (session-world s))
       (pkg (lookup-package w "EGCL-PRIM"))
       (install (intern "INSTALL-CODE" pkg))
       (clock (intern "CLOCK" pkg))
       (operators (primitive-operators pkg)))
  (flet ((decode (name &rest args)
           (multiple-value-list (decode-primitive (cons name args) operators))))
    (assert (equal (decode install 'x 'y) '(:install-code 0 (x y))))
    (assert (equal (decode install 'x 'y 'z 'w) '(:install-code 0 (x y z w))))
    (assert (equal (decode clock 5) '(:process-env 37 (5))))
    (assert (equal (decode (intern "CLOCK" (lookup-package (make-world) "EGCL-PRIM")) 5)
                   '(nil)))
    (assert (handler-case (progn (decode install 'x 'y 'z) nil)
              (error (e) (search "2 or 4 arguments" (princ-to-string e))))))
  (let* ((form (with-input-from-string (in "(defun probe (x y) (egcl-prim::install-code x y))")
                 (read-target w in)))
         (core (lower-seed s form nil))
         (ops (core-function-operations core))
         (copy (find :copy ops :key #'second))
         (call (find :install-code ops :key #'second)))
    ;; INPUTS saves X before evaluating Y. Track that value through
    ;; its temporary without pinning a particular scratch slot.
    (assert (eql (fourth copy) 0))
    (assert (equal (cdddr call) (list 0 (third copy) 1)))
    (assert (eql (third (find :return ops :key #'second)) (third call)))))

;; A named selector and its historical numeric value lower identically.
(let ((threads egcl.abi::*thread-operations*))
  (dolist (row threads)
    (destructuring-bind (name code arities result lock &rest effects) row
      (declare (ignore result lock effects))
      (dolist (n arities)
        (let ((args (make-list n)))
          (multiple-value-bind (decoded poll) (operation-arguments (cons name args) threads)
            (assert (equal decoded (cons code args)))
            (assert (eq (not (null poll)) (not (null (member code '(6 17 25 40)))))))))))
  (assert (equal (operation-arguments '(:sleep 42) threads) '(17 42)))
  (assert (equal (operation-arguments '(:fence 0) egcl.abi::*atomic-operations*) '(3 0)))
  (dolist (bad '((:sleep) (:current nil) (:unknown)))
    (assert (handler-case (progn (operation-arguments bad threads) nil) (error () t)))))

;; Saved numeric callers must retain the historical selectors, including
;; both retired holes. Lock and poll policy come from the same rows.
(loop for code from 0
      for name in '(:current :spawn :status :name :next :take-result :yield :micros
                    :try-lock :unlock :wait-condition :wait-status :notify :spawn-fiber
                    :current-fiber :parallelism :idle :sleep :cancel-fiber :suspended
                    :register-fiber :fibers :backtrace :handle :busy :wait :events
                    :mutex-token :wake-lock :enqueue-waiter :handshake nil :interrupt
                    :record-frames nil :arity-signaller :callback-dispatcher :bindings
                    :nested :stop-carrier :start-dump :read-dump :memory :read-json
                    :retention :cancel-dump :join :frame-mark :capture-frames
                    :reinstate-frames)
      for row = (find code egcl.abi::*thread-operations* :key #'second)
      do (assert (eq name (first row))))
(assert (equal (mapcar #'second egcl.abi::*atomic-operations*) '(0 1 2 3)))
(assert (equal (mapcar #'first egcl.abi::*atomic-operations*) '(:car :cdr :slot :fence)))
