(in-package #:egcl.xc)

(defun rotation-core ()
  (make-core-function
   :arity 5 :homes 7
   :operations '((1 :constant 5 -2) (2 :constant 6 0)
                 (3 :label head) (4 :poll) (5 :exit-ge 0 1 done)
                 (6 :branch-eq 0 2 done) (7 :add 6 6 3)
                 (8 :sub 0 0 5) (9 :jump head)
                 (10 :label done) (11 :return 6 0 4))))

(defun rotation-machine (target rotate)
  (let* ((core (rotation-core))
         (machine (build-assigned-machine core 220 1 :target target :rotate rotate :guard-fixnums t))
         (cfg (machine-function-cfg machine))
         (ops (core-function-operations (cfg-core cfg))))
    (assert (equal (core-function-operations core) (core-function-operations (rotation-core))))
    (assert (eq (if rotate :exit-lt :exit-ge) (second (assoc 5 ops))))
    (assert (equal (mapcar #'first ops)
                   (if rotate '(1 2 9 12 6 7 8 3 4 5 10 11) '(1 2 3 4 5 6 7 8 9 10 11))))
    (assert (equal '((7 :guard-add) (8 :guard-sub)) (selected-guards machine)))
    (verify-cfg-ssa cfg)
    machine))

;; The recurrence can use either operand of ADD and pass through copies.
;; A changing bound, unrelated producer or counter on the right of SUB
;; cannot justify the same induction.
(flet ((recognize (body)
         (let ((core (make-core-function
                      :arity 2 :homes 5
                      :operations (append '((1 :constant 2 1) (2 :label head)
                                            (3 :poll) (4 :exit-ge 0 1 done))
                                          body '((10 :jump head) (11 :label done)
                                                 (12 :return 0))))))
           (multiple-value-bind (cfg loops) (build-loop-ssa core 1 1)
             (let ((iv (counted-induction (first loops))))
               (values (and iv (induction-stride iv))
                       (not (eq core (rotated-core cfg loops)))))))))
  (assert (equal '(1 t)
                 (multiple-value-list
                  (recognize '((5 :copy 3 0) (6 :add 4 2 3) (7 :copy 0 4))))))
  (assert (equal '(-1 nil) (multiple-value-list (recognize '((5 :sub 0 0 2))))))
  (dolist (body '(((5 :add 0 0 2) (6 :sub 1 1 2))
                  ((5 :add 0 0 1)) ((5 :sub 0 2 0))
                  ((5 :call 0 0 0)) ((5 :add 0 0 2) (6 :branch-eq 0 1 head))))
    (assert (equal '(nil nil) (multiple-value-list (recognize body))))))

;; Inverting the physical branch must invert both the profile counts and
;; interval facts. The original taken edge now falls through to DONE.
(let* ((core (make-core-function
              :arity 0 :homes 3
              :operations '((1 :constant 0 0) (2 :constant 1 10) (3 :constant 2 1)
                            (4 :label head) (5 :poll) (6 :exit-ge 0 1 done)
                            (7 :add 0 0 2) (8 :jump head) (9 :label done) (10 :return 0))))
       (batch `(:egcl-profile 1 (11 1 6 ,egcl.abi::+profile-branch+ 1100 0 (1 1000) (2 100))))
       (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) (constantly t))))
  (multiple-value-bind (cfg regions analysis) (build-analyzed-ssa core 11 1 :rotate t)
    (declare (ignore regions))
    (apply-profile-weights cfg snapshot)
    (loop for b in (cfg-blocks cfg) do
      (dolist (inst (bb-instructions b))
        (case (instruction-id inst)
          (6 (assert (eq :exit-lt (instruction-op inst)))
             (dolist (edge (bb-outgoing b))
               (assert (eql (arc-samples edge)
                            (ecase (arc-kind edge) (:next 100) (:exit 1000) (:transfer nil))))))
          (7 (assert (gethash inst (range-analysis-safe analysis)))
             (assert (equal '(0 . 9) (first (gethash inst (range-analysis-inputs analysis))))))
          (10 (assert (equal '(10 . 10) (first (gethash inst (range-analysis-inputs analysis)))))))))))
