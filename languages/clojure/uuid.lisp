;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defstruct (uuid (:constructor uuid (bits))) bits)

(defun parse-uuid (text)
  (unless (stringp text) (error "parse-uuid expects a string"))
  (when (> (length text) 36) (return-from parse-uuid nil))
  ;; JVM Clojure accepts abbreviated hexadecimal fields and keeps the
  ;; low bits of an oversized field if it fits in a signed long.
  (let ((pos 0) (bits 0))
    (dolist (width '(32 16 16 16 48))
      (let* ((dash (position #\- text :start pos))
             (end (or dash (length text))) (value 0))
        (unless (if (= width 48) (null dash) dash) (return-from parse-uuid nil))
        (when (and (< pos end) (char= (char text pos) #\+)) (incf pos))
        (when (= pos end) (return-from parse-uuid nil))
        (loop for i from pos below end for digit = (digit-char-p (char text i) 16) do
          (unless digit (return-from parse-uuid nil))
          (setf value (+ (ash value 4) digit)))
        (when (> value #x7fffffffffffffff) (return-from parse-uuid nil))
        (setf bits (+ (ash bits width) (ldb (byte width 0) value))
              pos (1+ end))))
    (uuid bits)))

(defun uuid-literal (text)
  (or (parse-uuid text) (error "invalid UUID literal")))

(defun uuid-string (id)
  (let ((bits (uuid-bits id)))
    (string-downcase
     (format nil "~8,'0X-~4,'0X-~4,'0X-~4,'0X-~12,'0X"
             (ldb (byte 32 96) bits) (ldb (byte 16 80) bits)
             (ldb (byte 16 64) bits) (ldb (byte 16 48) bits)
             (ldb (byte 48 0) bits)))))

(defun random-uuid ()
  (let ((bytes (egcl-ext:os-random-bytes 16)) (bits 0))
    (setf (aref bytes 6) (logior #x40 (logand #x0f (aref bytes 6)))
          (aref bytes 8) (logior #x80 (logand #x3f (aref bytes 8))))
    (loop for octet across bytes do (setf bits (+ (ash bits 8) octet)))
    (uuid bits)))

(defun uuid-hash (id)
  (let ((bits (uuid-bits id)))
    (narrow-integer (logxor bits (ash bits -32) (ash bits -64) (ash bits -96)) 32)))

(defun compare-uuids (a b)
  ;; UUID.compareTo compares the high and low halves as signed longs.
  (let* ((mask #x80000000000000008000000000000000)
         (left (logxor mask (uuid-bits a))) (right (logxor mask (uuid-bits b))))
    (signum (- left right))))
