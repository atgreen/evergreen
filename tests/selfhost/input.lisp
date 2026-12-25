;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun read-enabled () *read-eval*)

(defmacro host-input ()
  (with-input-from-string (s "abc")
    (list 'quote (list *read-eval* (let ((*read-eval* nil)) *read-eval*)
                       (peek-char nil s) (read-char s) (read-line s)))))

(defun read-character-token (text suppress)
  (let ((egcl.xc::*suppress* suppress))
    (with-input-from-string (s text)
      (list (egcl.xc::character-token (egcl.xc::%world) s) (peek-char nil s nil nil)))))

(defmacro folded-name ()
  (list 'quote (list (char-code (char-upcase #\λ)) (string-equal "É" "é"))))

(defun main ()
  (let ((index 99) (events nil) (world (egcl.xc::%world)))
    (values
     (multiple-value-list
      (with-input-from-string (s (progn (push :source events) "?! abc!")
                                 :end (progn (push :end events) 6)
                                 :start (progn (push :start events) 2) :index index)
        (values (peek-char t s) (file-position s) (read-char s) (peek-char #\c s))))
     index events
     (let ((s (make-string-input-stream "abc

λ")))
       (list (multiple-value-list (read-line s)) (multiple-value-list (read-line s))
             (multiple-value-list (read-line s)) (multiple-value-list (read-line s nil :end))
             (peek-char nil s nil :done)
             (handler-case (read-char s) (end-of-file (c) (eq s (stream-error-stream c))))))
     (let ((s (make-string-input-stream "ABC")))
       (file-position s :end)
       (let ((c (read-char s nil :done)))
         (file-position s :start)
         (list c (read-char s) (peek-char nil s))))
     (catch 'escape
       (with-input-from-string (s "q" :index index) (throw 'escape (read-char s))))
     index
     (with-input-from-string (s " ; first
; second
   q; final")
       (list (egcl.xc::next-char world s) (read-char s) (egcl.xc::next-char world s)))
     (with-input-from-string (s ";visible")
       (setf (egcl.xc::world-terminator-lookup world)
             (lambda (char) (when (eql char #\;) :constituent)))
       (assert (eql #\; (egcl.xc::next-char world s)))
       (read-char s))
     (read-character-token "nEwLiNe)" nil)
     (read-character-token ");" nil)
     (read-character-token "unknown;" t)
     (list (string-equal "xλB!" "Λb" :start1 1 :end1 3)
           (string-equal #\a "A") (string-equal :tab "TaB")
           (string-equal "xy" "x") (string-equal "ab" "ac")
           (string-equal "" "") (char-code (char-upcase #\😀)) (char-code (char-upcase #\é)))
     (folded-name) (host-input) (read-enabled) (let ((*read-eval* nil)) (read-enabled)) (read-enabled))))
