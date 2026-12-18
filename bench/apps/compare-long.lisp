;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun compare-long (a b)
  (let ((count 0))
    (dotimes (i 512 count)
      (when (string= a b :start1 3 :end1 131076 :start2 7 :end2 131080)
        (incf count)))))
(let ((a (make-string 131078 :initial-element #\水))
      (b (make-string 131080 :initial-element #\水)))
  (setf (char b 131079) #\z)
  (assert (zerop (compare-long a b)))
  (setf (char b 131079) #\水)
  (let ((start (get-internal-real-time)))
    (assert (= (compare-long a b) 512))
    (format t "CHECKED ~D ~D~%" (- (get-internal-real-time) start) internal-time-units-per-second)))
