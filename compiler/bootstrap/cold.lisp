;;; First cold entry. Reuse the running image's syntax identities.
(in-package #:egcl.xc)

(defun emit-cold-helper (unit core)
  ;; Special-variable instructions carry an immediate index into the
  ;; running compiler's globals. The helper's symbol pool is local.
  (dolist (op (core-function-operations core))
    (when (member (second op) '(:bind-special :read-special :write-special))
      (let* ((symbol (aref (session-symbol-pool unit) (fourth op)))
             (index (egcl-prim:pinned-symbol-index symbol)))
        (unless index (error "No compiler binding index for ~S" symbol))
        (setf (fourth op) index))))
  (emit-seed core 1 1))

(defun install-cold-helper (s form env)
  ;; Expansion may recursively compile another helper. Each emitted body
  ;; owns its relocation indices, while syntax and declarations stay shared.
  (let* ((unit (copy-session s))
         (view (copy-environment (checked-environment s env)))
         (*source-environment* view))
    (setf (environment-session view) unit
          (session-symbol-pool unit) (make-array 8 :adjustable t :fill-pointer 0)
          (session-string-pool unit) (make-array 8 :adjustable t :fill-pointer 0)
          (session-literal-roots unit) (make-array 8 :adjustable t :fill-pointer 0)
          (session-literal-indices unit) (make-hash-table :test #'eq))
    (let* ((definition (list* 'defun (gensym "HELPER") (cdr form)))
           (links (make-array 4 :adjustable t :fill-pointer 0))
           (core (lower-seed unit definition
                             (lambda (name)
                               (let ((fn (gethash name (session-helpers s))))
                                 (when fn
                                   (cons name (or (position fn links)
                                                  (vector-push-extend fn links))))))))
           (object (emit-cold-helper unit core)))
      (egcl-prim:install-code
       (coerce object 'simple-vector)
       (vector (coerce links 'simple-vector)
               (coerce (session-symbol-pool unit) 'simple-vector)
               (coerce (session-string-pool unit) 'simple-vector)
               (coerce (session-literal-roots unit) 'simple-vector))))))

(defun cold-session ()
  (let* ((world (%world)) (cl (find-package "CL"))
         (user (find-package "CL-USER")) (keywords (find-package "KEYWORD"))
         (cltl2 (find-package "EGCL-CLTL2")))
    (setf (gethash "CL" (world-packages world)) cl
          (gethash "COMMON-LISP" (world-packages world)) cl
          (gethash "EGCL-PRIM" (world-packages world)) (find-package "EGCL-PRIM")
          (gethash "KEYWORD" (world-packages world)) keywords
          (gethash "CL-USER" (world-packages world)) user
          (gethash "COMMON-LISP-USER" (world-packages world)) user
          (gethash keywords (world-names world)) "KEYWORD"
          (gethash user (world-names world)) "COMMON-LISP-USER"
          (gethash cl (world-names world)) "COMMON-LISP"
          (gethash "EGCL-CLTL2" (world-packages world)) cltl2
          (gethash cltl2 (world-names world)) "EGCL-CLTL2"
          (world-current world) user)
    (let ((session (new-session world)))
      (setf (session-helper-installer session) #'install-cold-helper)
      ;; Cold bodies do not share the compiled image's format plan table.
      (remhash 'format (session-compiler-macros session))
      (install-conditionals session)
      session)))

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
