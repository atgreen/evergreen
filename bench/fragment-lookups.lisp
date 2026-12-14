;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Run in runtime/ under SBCL with the generated ABI Lisp path.
;;; Replay successful FRAGMENT-AT requests without changing assignments.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals"
                "bootstrap/reader" "bootstrap/expand" "bootstrap/environment"
                "bootstrap/places" "bootstrap/cltl2" "bootstrap/structures"
                "front" "optimize" "cfg" "pruned" "regalloc" "facts" "loops"
                "ranges" "select" "live" "assign"))
  (load (format nil "../compiler/~A.lisp" file)))
(load "../bench/compile.lisp")
(in-package #:egcl.xc)

(defun lookup-study (target label cores)
  (let ((queries 0) (linear 0) (binary 0) (hybrid 0) (max-pieces 0)
        (vectors (make-hash-table :test #'eq))
        (cursors (make-hash-table :test #'eq)))
    (labels ((index-pieces (parts)
               (or (gethash parts vectors)
                   (progn
                     (loop for (a b) on parts while b
                           do (assert (<= (fragment-end a) (fragment-start b))))
                     (setf max-pieces (max max-pieces (length parts)))
                     (setf (gethash parts vectors) (coerce parts 'simple-vector)))))
             (probe (original allocation name point)
               (let* ((f (funcall original allocation name point))
                      (parts (gethash name (assignment-fragments allocation)))
                      (v (index-pieces parts))
                      (last (gethash parts cursors))
                      (lo 0) (hi (length v)) (cost 0))
                 (incf queries)
                 (incf linear (1+ (position f v :test #'eq)))
                 (loop while (< lo hi)
                       for mid = (ash (+ lo hi) -1)
                       for piece = (aref v mid) do
                         (incf cost)
                         (cond ((< point (fragment-start piece)) (setf hi mid))
                               ((>= point (fragment-end piece)) (setf lo (1+ mid)))
                               (t (setf lo mid) (return))))
                 (assert (and (< lo (length v)) (eq f (aref v lo))))
                 (incf binary cost)
                 ;; Probe the last hit, then its successor for a forward
                 ;; request. Charge the measured binary cost on misses.
                 (flet ((hit (i)
                          (incf hybrid)
                          (let ((part (aref v i)))
                            (and (<= (fragment-start part) point)
                                 (< point (fragment-end part)) i))))
                   (let ((result
                           (or (and last (hit last))
                               (and last (>= point (fragment-end (aref v last)))
                                    (< (1+ last) (length v)) (hit (1+ last)))
                               (progn (incf hybrid cost) lo))))
                     (assert (eq f (aref v result)))
                     (setf (gethash parts cursors) result)))
                 f)))
      (sb-int:encapsulate 'fragment-at 'study #'probe)
      (unwind-protect
           (loop for core in cores for id from 1 do
             (build-assigned-machine core id 1 :target target))
        (sb-int:unencapsulate 'fragment-at 'study)))
    (assert (plusp queries))
    (format t "~A,~A,~D,~D,~D,~D,~D~%" target label queries max-pieces linear binary hybrid)))

(format t "target,corpus,queries,max_pieces,linear,binary,cursor_binary~%")
(dolist (target '(:x64 :arm64))
  (lookup-study target "kernels" (benchmark-cores))
  (dolist (n '(8 32 128 512))
    ;; Keep the second argument live across every call and its snapshots.
    (lookup-study target n
                  (list (make-core-function
                         :name 'chain :arity 2 :homes 2
                         :operations (append (loop for i from 1 to n collect (list i :call 0 0 0))
                                             (list (list (1+ n) :return 0 1))))))))
