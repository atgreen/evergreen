;;; Copy complete declarations from the compiler into one target unit.
;;; The host reader only finds their boundaries. Never evaluate the
;;; compiler or use a host DEFSTRUCT expansion to generate target code.
(let ((*read-eval* nil) (names nil))
  (dolist (path '("compiler/front.lisp" "compiler/optimize.lisp"
                  "compiler/regalloc.lisp" "compiler/interface.lisp" "compiler/template.lisp"
                  "compiler/bootstrap/reader.lisp" "compiler/bootstrap/expand.lisp"))
    (with-open-file (input path)
      (loop for start = (file-position input) for line = (read-line input nil nil)
            while line when (eql 0 (search "(defstruct " line)) do
              (file-position input start)
              (let* ((head (second (read input)))
                     (end (file-position input)))
                (let ((name (if (consp head) (first head) head)))
                  ;; SESSION still needs hash tables.
                  (unless (eq name 'session)
                    (push name names)
                    (file-position input start)
                    (loop while (< (file-position input) end) do (write-char (read-char input)))
                    (terpri)))))))
  (assert (equal (reverse names)
                 '(core-function ssa-value ssa-node join edge frame-state graph
                   allocation placement register-plan inline-export body-code comma link environment))))

(write-line "
(defun main ()
  (let* ((code (make-body-code))
         (bytes (body-code-bytes code))
         (core (make-core-function :name :inc :homes 3))
         (value (value 7 :tagged nil))
         (node (node 9 :add))
         (state (state :before node value 2))
         (graph (make-graph :core core :entry node))
         (place (make-placement :node node))
         (plan (make-register-plan :target :x64 :placements place)))
    (setf (ssa-node-before node) state)
    (setf (ssa-node-output node) value)
    (dotimes (i 130) (vector-push-extend i bytes))
    (values (length (body-code-bytes code)) (aref bytes 129)
            (environment-policy (environment nil :shadowed t))
            (core-function-name (graph-core graph))
            (core-function-recovery core)
            (ssa-value-home (ssa-node-output (graph-entry graph)))
            (frame-state-depth (ssa-node-before (placement-node
                                                 (register-plan-placements plan))))
            (ssa-node-op (edge-source (edge node :exit nil nil)))
            (join-edges (join node nil nil))
            (allocation-locations (allocation 12 13))
            (inline-export-revision (make-inline-export :body core :revision 14))
            (link-number (comma-value (make-comma :value (make-link :number 15)))))))")
