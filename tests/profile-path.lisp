(in-package #:egcl.xc)

(defun test-profiled-path (leaf target)
  ;; The leaf increments a special before its guarded addition. Recovery
  ;; must preserve that increment and never run it a second time.
  (let* ((caller (make-core-function
                  :arity 1 :homes 3
                  :operations '((1 :constant 2 0) (2 :write-special 2 0)
                                (3 :call 1 1 0) (4 :read-special 2 0) (5 :return 1 2))))
         (token (1+ (ash 33 32)))
         (call egcl.abi::+profile-call+)
         (tags egcl.abi::+profile-tags+))
    (labels ((resolve (def rev)
               (when (= rev 1) (case def (131 caller) (33 leaf))))
             (job (bins &optional (parent caller) (child leaf))
               (let* ((batch `(:egcl-profile 1 (131 1 3 ,call 9000 0 ,@bins)
                                               (33 1 5 ,tags 9000 0 (1 300))))
                      (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) #'resolve)))
                 (profiled-inline-job
                  (build-pruned-ssa parent 131 1) snapshot
                  (lambda (def rev) (when (and (= def 33) (= rev 1)) child))
                  :target target))))
      (let* ((hot (list (list token 300)))
             (selected (job hot))
             (opaque (copy-core-function caller))
             (wrong (copy-core-function leaf)))
        (setf (core-function-notinline opaque) '(3)
              (core-function-arity wrong) 2)
        (assert (null (job hot opaque)))
        (assert (null (job hot caller wrong)))
        (assert (null (job (list (list token 255)))))
        (assert (null (job (list (list (1+ token) 300)))))
        (assert (null (job (list (list token 150) (list (+ token (ash 1 32)) 150)))))
        (assert (equal '(131 33) (mapcar #'first (inline-job-path selected))))
        (let ((guards (selected-guards (inline-job-machine selected))))
          (assert (= 1 (length guards)))
          (let ((frames (gethash (caar guards) (inline-job-sites selected))))
            (assert (equal '(3 5) (mapcar #'inline-frame-site frames)))))
        (values caller selected)))))
