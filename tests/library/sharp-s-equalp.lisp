;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; #S(name slot value ...) (CLHS 2.4.8.13), EQUALP on numbers and
;;; structures, and EQUALP hash tables keyed by numbers.
(progn (defstruct ss-pz a b) (defstruct ss-pw a b)
       (defstruct (ss-q (:constructor ss-mk-q (x)) (:constructor ss-new-q)) x) t)
(let ((v (read-from-string "#S(SS-PZ :A 5)")))
  (list (ss-pz-p v) (ss-pz-a v) (ss-pz-b v)))
(list (ss-pz-a (read-from-string "#s(ss-pz a 5 b (1 2))"))
      (ss-pz-b (read-from-string "#S(ss-pz :b (1 2))"))
      (ss-q-x (read-from-string "#S(SS-Q :X 9)"))
      (let ((*read-suppress* t)) (read-from-string "#S(no-such-structure :a 1)"))
      (handler-case (read-from-string "#S(no-such-structure :a 1)") (error () :error))
      (let ((r (read-from-string (prin1-to-string (make-ss-pz :a 1 :b "x")))))
        (list (ss-pz-a r) (ss-pz-b r))))
(list (equalp 1 1.0) (equalp 1/2 0.5) (equalp #c(1 0) 1) (equalp #c(1.0 0.0) 1) (equalp "Ab" "aB")
      (equalp #(1 2) #(1.0 2)) (equalp (list 1) (list 1.0)) (equalp 1 2) (equalp 1 'a)
      (equalp (make-ss-pz :a 1 :b "x") (make-ss-pz :a 1.0 :b "X"))
      (equalp (make-ss-pz :a 1) (make-ss-pw :a 1)) (equalp (make-ss-pz :a 1) (make-ss-pz :a 2))
      (equalp (make-ss-pz) 1) (equalp 'a 'b))
(let ((h (make-hash-table :test 'equalp)))
  (setf (gethash 1 h) :one (gethash (list 2) h) :two (gethash 1/2 h) :half
        (gethash (expt 2 70) h) :big (gethash "Key" h) :key)
  (list (gethash 1.0 h) (gethash 1d0 h) (gethash (list 2.0) h) (gethash 0.5 h)
        (gethash (expt 2.0d0 70) h) (gethash #c(1.0 0.0) h) (gethash 3 h) (gethash "KEY" h)
        (hash-table-count h)))
(let ((p (read-from-string "#S(SS-PZ \"A\" 4 #\\B 8)"))) (list (ss-pz-a p) (ss-pz-b p)))
