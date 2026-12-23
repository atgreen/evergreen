;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun make-equalp-bytes (n) (make-array n :element-type '(unsigned-byte 8) :initial-element 128))
(loop for n in '(0 1 31 32 4095 4096 4097 8193) collect (equalp (make-equalp-bytes n) (make-equalp-bytes n)))
(let ((a (make-equalp-bytes 8193)) (b (make-equalp-bytes 8193))) (loop for i in '(0 1 4095 4096 4097 8192) collect (progn (setf (aref b i) 127) (prog1 (equalp a b) (setf (aref b i) 128)))))
(let ((a (make-equalp-bytes 4100)) (b (make-array 4100 :initial-element 128.0))) (list (equalp a b) (equalp b a) (equalp a (make-equalp-bytes 4099)) (progn (setf (aref b 0) 127.0) (equalp b a))))
(let* ((a (make-equalp-bytes 4097)) (v (make-array 4096 :element-type '(unsigned-byte 8) :displaced-to a :displaced-index-offset 1)) (b (make-equalp-bytes 4096))) (setf (aref a 0) 1) (list (equalp v b) (progn (setf (aref a 1) 2) (equalp v b))))
(let ((a (make-equalp-bytes 40)) (b (make-array 48 :element-type '(unsigned-byte 8) :initial-element 128 :fill-pointer 40))) (setf (aref b 45) 0) (list (equalp a b) (progn (setf (aref b 0) 42) (equalp a b))))
(list (equalp (make-string 64 :initial-element #\a) (make-string 64 :initial-element #\A)) (equalp (make-equalp-bytes 64) (make-string 64 :initial-element #\a)))
