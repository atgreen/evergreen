;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl-asdf-probe)

(eval-when (:compile-toplevel)
  (with-open-file (out "compiled.log" :direction :output
                      :if-exists :append :if-does-not-exist :create)
    (write-line "consumer" out)))

(defun answer ()
  (add-offset (probe-cl:1+ 40)))
