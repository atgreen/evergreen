;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((answer 42))
  (defgeneric nested-reader (x))
  (defclass nested-record () ())
  (defmethod nested-reader ((x nested-record)) answer)
  (nested-reader (make-instance 'nested-record)))
(handler-case (progn (defmethod nested-reader ((x unknown-nested-class)) 0) :bad)
  (error () :rejected))
(progn (defgeneric combination-reader (x))
       (defmethod combination-reader ((x method-combination)) 1)
       (defmethod combination-reader ((x t)) 2)
       (list (class-name (find-class 'method-combination))
             (combination-reader 42) (typep 42 'method-combination)))
