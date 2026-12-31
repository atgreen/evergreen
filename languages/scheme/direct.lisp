;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; Control for a build that keeps Scheme continuations on the native
;; stack (eg2-qt2r, eg2-zdjt). Nothing here binds a special variable or
;; holds a saved packet across a call into Scheme: the runtime refuses to
;; copy a frame that owns either, and the continuation could then only
;; escape.

;; Where the frames of the current top-level form end, from FRAME-MARK,
;; and the saved-packet depth there.
(defvar *base-limit* nil)
(defvar *base-depth* 0)
;; The continuations whose CALL/CC is still on the stack, innermost first.
(defvar *live-konts* nil)
(defvar +resumed+ (list :resumed))
;; How often CAPTURE-FRAMES refused, by its code. (evergreen diagnostics)
;; reports these as continuation-refusals.
(defvar *refusals* (make-array 9 :initial-element 0))

;; SEGMENT is the vector CAPTURE-FRAMES returned, or the fixnum with which
;; it refused. PARENT is the enclosing live continuation, whose own
;; segment supplies the frames above this one's. CHAIN is *LIVE-KONTS* as
;; it must be once this continuation has returned.
(defstruct (kont (:constructor make-kont (tag segment parent winds chain)))
  tag segment parent winds chain)

(defun direct-switch-winds (target)
  ;; Run exits from the inside out, then entries from the outside in.
  (loop until (eq target *winds*) do
    (let ((enter (loop for tail on target when (eq (cdr tail) *winds*) return tail)))
      (if enter
          (progn (scall (caar enter)) (setf *winds* enter))
          (let ((leaving (pop *winds*))) (scall (cdr leaving)))))))

(defun direct-dynamic-wind (before thunk after)
  (scall before)
  (let ((outer *winds*))
    (setf *winds* (cons (cons before after) outer))
    (let ((answer (scall thunk)))
      (setf *winds* outer)
      (scall after)
      answer)))

(defun direct-call-with-values (producer consumer)
  (let ((answer (scall producer)))
    (if (packet-p answer)
        ;; APPLY would hold a saved packet for as long as CONSUMER runs.
        (let ((items (packet-values answer)))
          (case (length items)
            (0 (funcall consumer))
            (2 (funcall consumer (first items) (second items)))
            (3 (funcall consumer (first items) (second items) (third items)))
            (4 (funcall consumer (first items) (second items) (third items) (fourth items)))
            (t (apply consumer items))))
        (funcall consumer answer))))

(defun kont-segments (k)
  (let ((segments (loop for x = k then (kont-parent x) while x collect (kont-segment x))))
    (and (every #'simple-vector-p segments) (coerce segments 'simple-vector))))

(defun continue-kont (k value)
  (unless (eq (kont-winds k) *winds*) (direct-switch-winds (kont-winds k)))
  (if (member k *live-konts* :test #'eq)
      ;; Its CALL/CC has not returned. Unwind to it.
      (throw (kont-tag k) value)
      ;; Its frames are gone. Unwind to the base, which puts them back.
      (throw 'scheme-reinstate (cons k value))))

(defun kont-procedure (k)
  (lambda (&optional (value nil supplied) &rest more)
    (when (or more (not supplied))
      (setf value (apply #'scheme-values (and supplied (cons value more)))))
    (continue-kont k value)))

(defun direct-call/cc (procedure &optional raw escape)
  ;; Copy the frames between here and the nearest live continuation that
  ;; has its own copy, or the base. CAPTURE-FRAMES returns a second
  ;; time, with a marked value, each time the continuation is entered
  ;; after this call returned.
  ;;
  ;; ESCAPE says the compiler has shown the continuation is only ever
  ;; entered while this call is running, so it copies nothing. Its frame
  ;; is still inside the copy any continuation captured within it takes,
  ;; and is live again whenever that one is put back.
  (let* ((chain *live-konts*)
         (parent (loop for k in chain
                       unless (eq (kont-segment k) :escape) return k))
         (limit (cond (escape nil)
                      ((null parent) *base-limit*)
                      ((simple-vector-p (kont-segment parent)) (svref (kont-segment parent) 2))))
         (below (if (and parent limit) (svref (kont-segment parent) 4) *base-depth*))
         (winds *winds*)
         (captured (cond (escape :escape)
                         (limit (egcl-thread:capture-frames limit below))
                         (t 0))))
    (when (typep captured '(integer 0 8)) (incf (svref *refusals* captured)))
    (if (and (consp captured) (eq (car captured) +resumed+))
        (cdr captured)
        (let* ((tag (list nil))
               (k (make-kont tag captured parent winds chain)))
          (setf *live-konts* (cons k chain))
          (let ((value (catch tag (funcall procedure (if raw k (kont-procedure k))))))
            (setf *live-konts* chain)
            value)))))

(defun direct-call/ec (procedure)
  (direct-call/cc procedure nil t))

(defun reinstate-kont (k value)
  (let ((segments (kont-segments k)))
    (unless (and segments *base-limit*)
      (error "This continuation cannot be entered after it has returned (~A)"
             (loop for x = k then (kont-parent x) while x
                   unless (simple-vector-p (kont-segment x)) return (kont-segment x))))
    (setf *live-konts* (kont-chain k))
    (let ((refusal (egcl-thread:reinstate-frames segments *base-limit* (cons +resumed+ value))))
      (error "This continuation cannot be entered here (~A)" refusal))))

(defun scheme-base (thunk)
  ;; Every continuation of this top-level form ends at this frame. The
  ;; assignment after the call keeps the call out of tail position.
  (let ((limit (egcl-thread:frame-mark)))
    (setf *base-limit* limit
          *base-depth* (egcl-thread:frame-mark t))
    (let ((value (scall thunk)))
      (setf *base-limit* limit)
      value)))

(defun direct-signal-exception (object continuable)
  (cond (*handlers*
         (let ((handler (car *handlers*)))
           (with-handlers (cdr *handlers*)
             (lambda ()
               (let ((value (scall handler object)))
                 (if continuable
                     value
                     (signal-exception
                      (scheme-error "handler returned from raise" (list object)) nil)))))))
        (t
         (direct-switch-winds nil)
         (throw 'scheme-top (uncaught object)))))

(defun direct-guard (handler body)
  ;; The clauses run in the guard's own dynamic extent. If none matches,
  ;; HANDLER calls the thunk it was given, which goes back to where the
  ;; object was raised and raises it again there.
  (let* ((tag (list nil)) (winds *winds*) (chain *live-konts*)
         (clauses
           (catch tag
             (return-from direct-guard
               (with-exception-handler
                (lambda (condition)
                  (funcall
                   (direct-call/cc
                    (lambda (raised)
                      (direct-switch-winds winds)
                      (throw tag
                        (lambda ()
                          (funcall handler condition
                                   (lambda ()
                                     (if (kont-segments raised)
                                         (continue-kont
                                          raised (lambda () (signal-exception condition t)))
                                         ;; The raise came through frames that
                                         ;; cannot be copied. Raise from here.
                                         (signal-exception condition t)))))))
                    t)))
                body)))))
    (setf *live-konts* chain)
    (funcall clauses)))

(defun direct-force (promise)
  ;; As FORCE-PROMISE-1, one step at a time on the native stack.
  (loop
    (let* ((p (promise-root promise)) (kind (promise-kind p)) (data (promise-data p)))
      (when (eq kind :ready) (return data))
      (let ((answer (scall data)))
        ;; Recursive force or re-entry may already have delivered a result.
        (when (and (eq (promise-kind p) kind) (eq (promise-data p) data))
          (if (eq kind :delay)
              (setf (promise-kind p) :ready (promise-data p) answer)
              (let ((target (promise-root answer)))
                (unless (eq p target)
                  (setf (promise-kind p) (promise-kind target)
                        (promise-data p) (promise-data target)
                        (promise-kind target) :link
                        (promise-data target) p)))))
        (setf promise p)))))

(defun direct-sequence-operation (kind collect fn inputs)
  ;; Keep the answer as an immutable reversed list. A continuation saved
  ;; inside FN and entered again then builds its own answer. REVERSE
  ;; copies, so the list a suspended call still holds is never changed.
  (when (and (eq kind 'list) (null (cdr inputs)))
    (return-from direct-sequence-operation
      (let ((reversed nil))
        (dolist (item (car inputs))
          (let ((value (scall fn item)))
            (when collect (setf reversed (cons value reversed)))))
        (if collect (reverse reversed) +unspecified+))))
  (let ((cursors (if (eq kind 'list) inputs
                     (mapcar (lambda (seq)
                               (unless (typep seq kind) (error "unexpected sequence type"))
                               (coerce seq 'list))
                             inputs)))
        (reversed nil))
    (loop until (some #'null cursors) do
      (let ((value (case (length cursors)
                     (1 (scall fn (car (first cursors))))
                     (2 (scall fn (car (first cursors)) (car (second cursors))))
                     (3 (scall fn (car (first cursors)) (car (second cursors))
                               (car (third cursors))))
                     (t (let ((value (apply fn (mapcar #'car cursors))))
                          (if (eq value +pending+) (run-pending) value))))))
        (when collect (setf reversed (cons value reversed)))
        (setf cursors (mapcar #'cdr cursors))))
    (if collect (coerce (reverse reversed) kind) +unspecified+)))

(defun direct-list-search (association-p key items compare)
  (loop for tail on items
        do (let ((found (scall compare key (if association-p (caar tail) (car tail)))))
             (unless (eq found +false+)
               (return (if association-p (car tail) tail))))
        finally (return +false+)))

(defun direct-load (reader env)
  (loop
    (let ((step (funcall reader)))
      (cond ((null step) (return +unspecified+))
            ((scheme-error-p step) (return (signal-exception step nil)))
            (t (when (eq (compile-in-environment (car step) env) +pending+) (run-pending))
               (setf reader (cdr step)))))))

(defun direct-parameterize (body args)
  (let ((outer *parameters*) (bindings *parameters*))
    (loop for (parameter value) on args by #'cddr do
      (let ((key (gethash parameter *parameter-procedures*)))
        (unless key (error "expected a parameter"))
        (push (cons key (scall (parameter-converter key) value)) bindings)))
    (direct-dynamic-wind (lambda () (setf *parameters* bindings))
                         body
                         (lambda () (setf *parameters* outer)))))
