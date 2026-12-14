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
