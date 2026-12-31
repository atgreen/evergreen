;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Each committed version is a fresh box. Writing the original value
;; back still invalidates readers of the earlier version.
(defstruct (tx-ref (:constructor tx-ref (version options))) version options)
(defstruct (observation (:constructor observation (ref before after))) ref before after)
(defstruct transaction reads actions)
(defvar *transaction* nil)
(defvar *commit-lock* (egcl-thread:make-mutex :name "egclj ref commit"))

(defun still-current-p (tx)
  (loop for entry in (transaction-reads tx)
        always (eq (observation-before entry) (tx-ref-version (observation-ref entry)))))

(defun observe (ref)
  (unless *transaction* (error "ref update outside dosync"))
  (or (find ref (transaction-reads *transaction*) :key #'observation-ref)
      (egcl-thread:with-mutex (*commit-lock*)
        ;; Never hand a mixed snapshot to the user function. Retry before
        ;; extending a snapshot that no longer matches the committed state.
        (unless (still-current-p *transaction*) (throw 'retry-transaction nil))
        (let* ((version (tx-ref-version ref)) (entry (observation ref version version)))
          (push entry (transaction-reads *transaction*))
          entry))))

(defun ref-read (ref)
  (if *transaction* (car (observation-after (observe ref)))
      (egcl-thread:with-mutex (*commit-lock*) (car (tx-ref-version ref)))))

(defun ref-write (ref value)
  (setf (observation-after (observe ref)) (list value))
  value)

(defun ref-alter (ref fn &rest args)
  (let ((entry (observe ref)))
    (ref-write ref (apply (call-target fn) (car (observation-after entry)) args))))

(defun written-p (entry)
  (not (eq (observation-before entry) (observation-after entry))))

(defun commit-transaction (tx)
  ;; Validate only the final proposals, outside the publication lock.
  ;; A validator may read another ref, extending the snapshot.
  (dolist (entry (transaction-reads tx))
    (when (written-p entry)
      (validate-state (get-validator (observation-ref entry)) (car (observation-after entry)))))
  (egcl-thread:with-mutex (*commit-lock*)
    (when (still-current-p tx)
      (dolist (entry (transaction-reads tx))
        (when (written-p entry)
          (setf (tx-ref-version (observation-ref entry)) (observation-after entry))))
      t)))

(defun dosync (body)
  (when *transaction* (return-from dosync (funcall body)))
  (loop
    (catch 'retry-transaction
      (let ((tx (make-transaction)) (answer nil))
        (when (let ((*transaction* tx))
                (setf answer (funcall body))
                (commit-transaction tx))
          ;; Watches may start their own transactions on the published state.
          (dolist (job (nreverse (transaction-actions tx))) (dispatch-action job))
          (dolist (entry (transaction-reads tx))
            (when (written-p entry)
              (notify-watches (observation-ref entry)
                              (car (observation-before entry)) (car (observation-after entry)))))
          (return answer))))
    (egcl-thread:thread-yield)))

(defun transaction-procedures (bind)
  (funcall bind "ref" (lambda (value &rest options)
                        (tx-ref (list value) (initial-ref-options value options))))
  (funcall bind "ref-set" #'ref-write)
  (funcall bind "alter" #'ref-alter)
  (funcall bind "ensure" (lambda (ref) (car (observation-after (observe ref))))))
