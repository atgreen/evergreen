(in-package #:egcl.xc)

(defun accumulator-updates (count width)
  ;; Each checked update reads the preceding result. Every accumulator
  ;; remains live for recovery and a later use.
  (loop for i below count for dst = (mod i width)
        collect (list (1+ i) (if (evenp i) :add :sub) dst dst (mod (1- i) width))))

(defun spill-chain-core ()
  (let ((updates (accumulator-updates 128 8)))
    (make-core-function :arity 10 :homes 11
      :operations (append (subseq updates 0 64) '((129 :poll)) (nthcdr 64 updates)
                          '((130 :copy 10 8) (131 :add 0 0 9)
                            (132 :return 0 1 2 3 4 5 6 7 8 10))))))

(defun spill-chain-machine (target)
  (let* ((bank (subseq (register-bank target) 0 2))
         (m (build-assigned-machine (spill-chain-core) 370 1 :target target
                                    :bank bank :guard-fixnums t)))
    (assert (>= (assignment-spill-count (machine-function-assignment m)) 6))
    m))
