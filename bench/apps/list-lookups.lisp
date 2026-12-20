;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)
(defparameter *zones* '(:ar :at :au :be :br :ca :ch :cl :cn :cz :de :dk :es :fi :fr :gb :gr :ie :in :it :jp :kr :mx :nl :no :nz :pl :pt :se :sg :us :za))
(defparameter *codes* (loop for zone in *zones* for i from 101 collect (cons zone i)))
(defun verify-zones (zones codes)
  (loop for rest on zones for code from 101
        for zone = (car rest)
        for pair = (assoc zone codes)
        unless (and (eq rest (member zone zones)) (eql code (cdr pair))
                    (eq pair (rassoc code codes)))
          do (error "Lookup failed for ~S" zone)))
(defun run ()
  (dotimes (i 4096) (verify-zones *zones* *codes*)))
