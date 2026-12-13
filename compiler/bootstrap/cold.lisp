;;; First cold entry. Reuse the running image's syntax identities.
(in-package #:egcl.xc)

(defun cold-session ()
  (let* ((world (%world)) (cl (find-package "CL"))
         (user (find-package "CL-USER")) (keywords (find-package "KEYWORD"))
         (session (%session world)))
    (setf (gethash "CL" (world-packages world)) cl
          (gethash "COMMON-LISP" (world-packages world)) cl
          (gethash "EGCL-PRIM" (world-packages world)) (find-package "EGCL-PRIM")
          (gethash "KEYWORD" (world-packages world)) keywords
          (gethash "CL-USER" (world-packages world)) user
          (gethash "COMMON-LISP-USER" (world-packages world)) user
          (gethash keywords (world-names world)) "KEYWORD"
          (gethash user (world-names world)) "COMMON-LISP-USER"
          (gethash cl (world-names world)) "COMMON-LISP"
          (world-current world) user
          (session-root session) (environment session))
    (install-conditionals session)
    session))

(defun main (source)
  (let* ((session (cold-session)) (world (session-world session)))
    (with-input-from-string (input source)
      (let ((form (read-target world input)))
        (unless (and (consp form) (eq (car form) 'lambda)
                     (eq input (read-target world input nil input)))
          (error "Expected one lambda expression"))
        (let* ((definition (list* 'defun 'main (cdr form)))
               (core (lower-seed session definition nil))
               (object (emit-seed core 1 1))
               ;; Discover nested symbols and strings before copying their pools.
               (edges (encode-literal-graph session)))
          (values (coerce object 'simple-vector)
                  (coerce (session-symbol-pool session) 'simple-vector)
                  (coerce (session-string-pool session) 'simple-vector)
                  (length (session-literal-roots session))
                  (coerce edges 'simple-vector)))))))
