;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(loop for direction in '(:output :io) collect (loop for policy in '(:append :overwrite) collect (handler-case (with-open-file (s "absent.txt" :direction direction :if-exists policy) (and s :created)) (file-error () :missing))))
(loop for direction in '(:output :io :input) collect (open "missing.txt" :direction direction :if-does-not-exist nil))
(with-open-file (s "fresh.txt" :if-does-not-exist :create) (list (input-stream-p s) (read-line s nil :eof)))
(with-open-file (s "fresh.txt" :direction :output :if-exists :append :if-does-not-exist :error) (write-line "existing" s))
(with-open-file (s "fresh.txt" :if-does-not-exist :create) (read-line s))
(with-open-file (s "fresh.txt" :direction :io :if-exists :overwrite :if-does-not-exist nil) (and s (read-char s)))
(with-open-file (s "append.txt" :direction :output :if-exists :append :if-does-not-exist :create) (write-line "created" s))
(with-open-file (s "append.txt") (read-line s))
(progn (delete-file "fresh.txt") (delete-file "append.txt") :done)
