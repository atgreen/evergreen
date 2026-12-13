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
