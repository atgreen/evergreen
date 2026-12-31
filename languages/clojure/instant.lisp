;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defstruct (instant (:constructor instant (milliseconds))) milliseconds)

;; Day zero is 1970-01-01. java.util.Date's reader and printer use the
;; historical Julian/Gregorian changeover on 1582-10-15 (day -141427).
(defun year-start (year gregorian)
  (let* ((y (1- year)) (days (+ (* 365 y) (floor y 4))))
    (if gregorian
        (+ days (- (floor y 100)) (floor y 400) -719162)
        (- days 719164))))

(defun month-size (year month gregorian)
  (if (and (= month 2) (zerop (mod year 4))
           (or (not gregorian) (plusp (mod year 100)) (zerop (mod year 400))))
      29
      (aref #(31 28 31 30 31 30 31 31 30 31 30 31) (1- month))))

(defun instant-day (year month day)
  (unless (and (<= 1 month 12) (<= 1 day (month-size year month t)))
    (error "invalid calendar date"))
  (let ((gregorian (>= (+ (* 10000 year) (* 100 month) day) 15821015)))
    (+ (year-start year gregorian) (1- day)
       (loop for m from 1 below month sum (month-size year m gregorian)))))

(defun instant-literal (text)
  (unless (stringp text) (error "expected an instant string"))
  (let ((pos 0) (year 0) (month 1) (day 1) (hour 0) (minute 0) (second 0)
        (millis 0) (offset 0))
    (labels ((peek () (when (< pos (length text)) (char text pos)))
             (eat (c) (when (eql c (peek)) (incf pos)))
             (digit () (and (peek) (digit-char-p (peek))))
             (field (width limit)
               (let ((n 0))
                 (dotimes (i width)
                   (unless (digit) (error "missing instant field"))
                   (setf n (+ (* n 10) (digit)))
                   (incf pos))
                 (when (> n limit) (error "instant field out of range"))
                 n)))
      (setf year (field 4 9999))
      (when (eat #\-)
        (setf month (field 2 12))
        (when (eat #\-)
          (setf day (field 2 31))
          (when (eat #\T)
            (setf hour (field 2 23))
            (when (eat #\:)
              (setf minute (field 2 59))
              (when (eat #\:)
                (setf second (field 2 (if (= minute 59) 60 59)))
                (when (eat #\.)
                  (unless (digit) (error "missing fractional seconds"))
                  (loop for scale = 100 then (floor scale 10) while (digit) do
                    (incf millis (* scale (digit))) (incf pos))))))))
      (unless (eat #\Z)
        (let ((sign (cond ((eat #\+) 1) ((eat #\-) -1))))
          (when sign
            (let ((hours (field 2 23)))
              (unless (eat #\:) (error "invalid timezone offset"))
              (setf offset (* sign (+ (* hours 60) (field 2 59))))))))
      (when (peek) (error "unexpected text after instant"))
      (instant (+ millis (* 1000 (+ (* (instant-day year month day) 86400)
                                    (* hour 3600) (* (- minute offset) 60) second)))))))

(defun instant-string (value)
  (multiple-value-bind (days millis) (floor (instant-milliseconds value) 86400000)
    (let ((gregorian (>= days -141427)) (year -1) (upper 10001) (month 1))
      (loop while (> (- upper year) 1)
            for mid = (floor (+ year upper) 2)
            do (if (<= (year-start mid gregorian) days) (setf year mid) (setf upper mid)))
      (decf days (year-start year gregorian))
      (loop for size = (month-size year month gregorian) while (>= days size)
            do (decf days size) (incf month))
      (format nil "~4,'0D-~2,'0D-~2,'0DT~2,'0D:~2,'0D:~2,'0D.~3,'0D-00:00"
              (if (plusp year) year (- 1 year)) month (1+ days)
              (floor millis 3600000) (mod (floor millis 60000) 60)
              (mod (floor millis 1000) 60) (mod millis 1000)))))

(defun source-instant (text)
  ;; For dates before 1 CE the JVM compiler's literal round trip loses
  ;; the era. EDN instead returns the original millisecond value.
  (let ((value (instant-literal text)))
    (if (< (instant-milliseconds value) (* 86400000 (year-start 1 nil)))
        (instant-literal (instant-string value))
        value)))

(defun instant-hash (value)
  (let ((ms (instant-milliseconds value)))
    (narrow-integer (logxor ms (ash ms -32)) 32)))
