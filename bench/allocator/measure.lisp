;;; Run from the repository root. Use the same inputs for both revisions.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals"
                "bootstrap/reader" "bootstrap/expand" "bootstrap/environment"
                "bootstrap/cltl2" "front" "optimize" "regalloc" "facts" "cfg"
                "pruned" "loops" "ranges" "select" "live" "assign"))
  (load (format nil "~A/compiler/~A.lisp" (third sb-ext:*posix-argv*) file)))
(load "tests/single.lisp")
(in-package #:egcl.xc)

(defun allocator-cpu-ns ()
  (multiple-value-bind (s ns) (sb-unix:clock-gettime 2)
    (+ (* s 1000000000) ns)))

(defun measure-assignments (core name target)
  ;; Selection and liveness are outside the timer. Include assignment,
  ;; edge moves, recovery recipes, verification and any intervening GC.
  (let* ((machine (build-live-machine core 366 1 :target target :guard-fixnums t))
         (bank (subseq (register-bank target) 0 2))
         (one (assign-machine machine :bank bank))
         (count 0) (spills 0))
    (dotimes (i 100) (assign-machine machine :bank bank))
    (sb-ext:gc :full t)
    (let ((bytes (sb-ext:get-bytes-consed)) (start (allocator-cpu-ns)))
      (loop do (dotimes (i 100)
                 (incf spills (assignment-spill-count (assign-machine machine :bank bank))))
               (incf count 100)
            until (>= (- (allocator-cpu-ns) start) 100000000))
      (let ((elapsed (- (allocator-cpu-ns) start))
            (allocated (- (sb-ext:get-bytes-consed) bytes)))
        (assert (= spills (* count (assignment-spill-count one))))
        (format t "~A,~A,~D,~D,~D,~D~%" name target count elapsed allocated spills)))))

(dolist (target '(:x64 :arm64))
  (measure-assignments (single-pressure-core) "single" target)
  (measure-assignments
   (make-core-function :arity 4 :homes 8
     :operations '((1 :add 4 0 1) (2 :sub 5 2 3) (3 :add 6 5 5)
                   (4 :add 7 4 6) (5 :add 5 7 4) (6 :poll)
                   (7 :add 6 5 4) (8 :return 6 7 4)))
   "integer" target))
