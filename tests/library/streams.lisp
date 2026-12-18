;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(with-input-from-string (s "abc") (list (read-char s) (unread-char #\a s) (read-char s) (read-char s)))
(with-input-from-string (s "xy") (list (listen s) (read-char s) (read-char s) (listen s)))
(with-input-from-string (s "q") (list (read-char-no-hang s) (read-char-no-hang s nil :eof)))
(with-input-from-string (s "q") (list (clear-input s) (read-char s)))
(with-input-from-string (s "q") (list (stream-element-type s) (interactive-stream-p s)))
(clear-output)
(with-open-file (o "/tmp/egcl-lib-test.txt" :direction :output :if-exists :supersede) (write-string "héllo
" o))
(with-open-file (i "/tmp/egcl-lib-test.txt") (list (file-length i) (read-char i) (char-code (read-char i)) (unread-char (code-char 233) i) (char-code (read-char i)) (read-char i) (listen i)))
(with-open-file (i "/tmp/egcl-lib-test.txt" :element-type '(unsigned-byte 8)) (list (stream-element-type i) (file-length i) (read-byte i)))
(let ((s (make-string-output-stream))) (dotimes (i 4097) (write-char (if (evenp i) #\λ #\a) s)) (write-string "end" s) (write-char #\! s) (fresh-line s) (let ((x (get-output-stream-string s))) (write-char #\Z s) (list (length x) (subseq x 1021 1027) (subseq x 4094) (get-output-stream-string s) (get-output-stream-string s))))
(let ((s (make-string-output-stream)) (x (copy-seq "ab"))) (write-char #\a s) (write-string x s) (setf (char x 0) #\z) (write-char #\λ s) (write-char #\Newline s) (list (fresh-line s) (get-output-stream-string s)))
(let ((s (make-string-output-stream))) (write-char #\a s) (close s) (handler-case (write-char #\b s) (stream-error () :closed)))
(let ((s (make-string-output-stream))) (write-char #\! s) (write-string "0123456789" s :start 2 :end 9) (write-char #\λ s) (write-string (string #\Newline) s) (list (fresh-line s) (get-output-stream-string s)))
(let ((s (make-string-input-stream "xλ水y" 1 3))) (list (char-code (peek-char nil s)) (char-code (peek-char nil s)) (char-code (read-char s)) (char-code (read-char s)) (peek-char nil s nil :end) (read-char s nil :end)))
(let ((s (make-string-input-stream "x"))) (close s) (handler-case (read-char s) (stream-error () :closed)))
(let ((s (make-string-input-stream ""))) (list (peek-char nil s nil :empty) (handler-case (read-char s) (end-of-file () :end))))
(let ((s (make-string-input-stream "   abcx" 1 6))) (list (peek-char t s) (read-char s) (peek-char #\c s) (read-char s) (peek-char t s nil :end)))
(let ((s (make-string-input-stream "  "))) (list (peek-char t s nil :end) (read-char s nil :end)))
(let ((s (make-string-input-stream (coerce '(#\Tab #\Space #\Newline #\Return #\Page #\a) 'string)))) (list (peek-char t s) (read-char s) (read-char s nil :end)))
(let ((s (make-string-output-stream)) (x (make-string 8197 :initial-element #\λ))) (setf (char x 4097) #\😀) (write-string x s :start 1 :end 8195) (setf (char x 4097) #\!) (write-string "0123456789" s) (let ((v (get-output-stream-string s))) (write-string "abcdefgh" s) (list (length v) (subseq v 4095 4098) (subseq v 8193) (get-output-stream-string s))))
(let* ((s (make-string-output-stream)) (x (make-array 11 :element-type 'character :displaced-to (copy-seq "ab0123456789!") :displaced-index-offset 2 :fill-pointer 9))) (write-string x s :start 1) (get-output-stream-string s))

(progn (defvar *lib-line-sink* nil) t)
(let* ((*lib-line-sink* (make-string-output-stream)) (alias (make-synonym-stream '*lib-line-sink*))) (format alias "~&~D" 12) (format alias "~&~D" 34) (let ((*lib-line-sink* (make-string-output-stream))) (format alias "~&~D" 56) (unless (string= "56" (get-output-stream-string *lib-line-sink*)) (error "Wrong binding"))) (get-output-stream-string *lib-line-sink*))
(let* ((s (make-string-output-stream)) (*lib-line-sink* s) (alias (make-synonym-stream '*lib-line-sink*))) (close s) (list (open-stream-p s) (handler-case (format s "~&~D" 12) (stream-error () :closed)) (handler-case (format alias "~&~D" 12) (stream-error () :closed))))
