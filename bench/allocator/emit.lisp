;;; Write binary and assembly comparison streams, one per backend.
(load "bench/allocator/setup.lisp")
(in-package #:egcl.xc)
(dolist (file '("assigned-x64" "inline" "profiles" "osr" "assigned-arm64"))
  (load (format nil "~A/compiler/~A.lisp" (third sb-ext:*posix-argv*) file)))
(load "tests/rotation.lisp")

(defun emit-comparison (target out)
  (let ((bank (register-bank target)))
    (loop for core in (list (single-pressure-core) (spill-chain-core)
                            (rotation-core) (integer-chain 128))
          for def from 370 do
      (dolist (n (list 0 1 2 4 (length bank)))
        (dolist (*prefer-ties* '(nil t))
          (let ((m (build-assigned-machine core def 1 :target target :guard-fixnums t
                                           :bank (subseq bank 0 n))))
            (ecase target
              (:x64 (write-sequence (emit-assigned-x64 m) out))
              (:arm64 (write-string (arm64-assembly m :installable t) out)))))))))

(let ((prefix (fourth sb-ext:*posix-argv*)))
  (with-open-file (out (concatenate 'string prefix ".s") :direction :output)
    (emit-comparison :arm64 out))
  (with-open-file (out (concatenate 'string prefix ".bin") :direction :output
                       :element-type '(unsigned-byte 8))
    (emit-comparison :x64 out)))

;; Save standalone text for disassembly without object metadata.
(when (equal (fifth sb-ext:*posix-argv*) "reuse")
  (dotimes (n 5)
    (let* ((prefix (format nil "~A-~D" (fourth sb-ext:*posix-argv*) n))
           (object (emit-assigned-x64 (single-reuse-machine :x64 n)))
           (size (loop for i below 4 sum (ash (aref object (+ 44 i)) (* 8 i)))))
      (with-open-file (out (concatenate 'string prefix ".text") :direction :output
                           :element-type '(unsigned-byte 8))
        (write-sequence object out :start (- (length object) size)))
      (with-open-file (out (concatenate 'string prefix ".s") :direction :output)
        (write-string (arm64-assembly (single-reuse-machine :arm64 n) :installable t) out)))))
