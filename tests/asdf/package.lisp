;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage #:egcl-asdf-probe
  (:use #:cl)
  (:local-nicknames (#:probe-cl #:cl))
  (:export #:answer))
(in-package #:egcl-asdf-probe)

(eval-when (:compile-toplevel)
  (with-open-file (out "compiled.log" :direction :output
                      :if-exists :append :if-does-not-exist :create)
    (write-line "package" out)))

(defmacro add-offset (value &optional (amount 1))
  `(+ ,value ,amount))
