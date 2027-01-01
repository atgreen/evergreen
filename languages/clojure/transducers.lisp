;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defstruct (reduced (:constructor reduced (value))) value)

(defun ensure-reduced (value)
  (if (reduced-p value) value (reduced value)))

(defun unreduced (value)
  (if (reduced-p value) (reduced-value value) value))

(defun compose-functions (&rest functions)
  (cond ((null functions) #'identity)
        ((null (rest functions)) (first functions))
        (t
         (let ((order (reverse functions)))
           (lambda (&rest args)
             (let ((x (apply (call-target (first order)) args)))
               (dolist (fn (rest order) x)
                 (setf x (funcall (call-target fn) x)))))))))

(defun completing (fn &optional (finish #'identity))
  (lambda (&rest args)
    (if (= 1 (length args))
        (funcall (call-target finish) (car args))
        (apply (call-target fn) args))))

(defun transduce (xf fn init-or-xs &optional (xs nil supplied))
  (let* ((initial (if supplied init-or-xs (funcall (call-target fn))))
         (step (call-target (funcall (call-target xf) fn)))
         (answer (seq-reduce step initial (if supplied xs init-or-xs))))
    (funcall step answer)))

(defun transformed-sequence (xf inputs)
  ;; An input can produce zero or many outputs. The reducing function
  ;; queues them, and the iterator always passes nil as its accumulator.
  (let* ((pending nil) (done nil)
         (emit-item (lambda (acc &optional (item nil supplied))
                      (when supplied (push item pending))
                      acc))
         (step (call-target (funcall (call-target xf) emit-item))))
    (labels ((advance ()
               (let ((sources nil))
                 (dolist (xs inputs)
                   (let ((s (as-seq xs)))
                     (unless s (return-from advance nil))
                     (push s sources)))
                 (setf sources (nreverse sources)
                       inputs (mapcar #'seq-tail sources))
                 (not (reduced-p (apply step nil (mapcar #'seq-head sources))))))
             (ready ()
               (loop until (or pending done) do
                 (unless (advance)
                   (setf done t inputs nil)
                   (funcall step nil))
                 (setf pending (nreverse pending)))
               pending)
             (chunk ()
               (when (ready)
                 (deferred
                  (lambda ()
                    ;; The JVM fills 32 outputs and probes for a next chunk.
                    (let ((items nil))
                      (loop repeat 32 while (ready) do (push (pop pending) items))
                      (prepend-chunk items (or (chunk) :empty))))))))
      (or (chunk) :empty))))

(defun as-sequence (first &rest more)
  (cond (more (transformed-sequence first more))
        ((seq-p first) first)
        (t (or (as-seq first) :empty))))

(defun into-step (collection item)
  ;; Bulk insertion in a hash set preserves the original key for
  ;; iteration, but replaces the value returned by get.
  (if (and (pmap-p collection) (pmap-set-p collection))
      (map-put collection item item)
      (conj-one collection item)))

(defun seq-into (&optional (to (make-vec)) (xf-or-xs nil two) (xs nil three))
  (cond (three (transduce xf-or-xs (completing #'into-step) to xs))
        (two (seq-reduce #'into-step to xf-or-xs))
        (t to)))

(defun seq-conj (&optional (collection (make-vec)) &rest items)
  (dolist (item items collection)
    (setf collection (conj-one collection item))))

;; A reducing function has three jobs, selected by its argument count.
;; The zero- and one-argument calls start and finish a reduction. Only
;; the step that receives a new input normally needs to change.
(defun reducing-function (downstream step &optional (finish downstream))
  (lambda (&rest args)
    (case (length args)
      (0 (funcall downstream))
      (1 (funcall finish (first args)))
      (otherwise (apply step args)))))

(defun map-xf (fn)
  (lambda (rf)
    (let ((next (call-target rf)))
      (reducing-function next
        (lambda (acc &rest inputs)
          (funcall next acc (apply (call-target fn) inputs)))))))

(defun mapping-xf (fn keep-p indexed-p)
  (lambda (rf)
    (let ((next (call-target rf)) (index -1))
      (reducing-function next
        (lambda (acc x)
          (let ((value (if indexed-p
                           (funcall (call-target fn) (incf index) x)
                           (funcall (call-target fn) x))))
            (if (and keep-p (null value)) acc (funcall next acc value))))))))

(defun cat-xf (rf)
  (let ((next (call-target rf)))
    (flet ((forward (acc item)
             ;; The inner reduce unwraps one layer. Preserve the stop signal
             ;; for the outer reduction too.
             (let ((result (funcall next acc item)))
               (if (reduced-p result) (reduced result) result))))
      (reducing-function next (lambda (acc group) (seq-reduce #'forward acc group))))))

(defun filter-xf (pred keep-p)
  (lambda (rf)
    (let ((next (call-target rf)))
      (reducing-function next
        (lambda (acc x)
          (let ((keep (not (member (funcall (call-target pred) x) '(nil :false)))))
            (if (eq keep keep-p) (funcall next acc x) acc)))))))

(defun interpose-xf (separator)
  (lambda (rf)
    (let ((next (call-target rf)) (started nil))
      (reducing-function next
        (lambda (acc x)
          (if started
              (setf acc (funcall next acc separator))
              (setf started t))
          ;; The separator itself may have satisfied a downstream take.
          (if (reduced-p acc) acc (funcall next acc x)))))))

(defun take-while-xf (pred)
  (lambda (rf)
    (let ((next (call-target rf)))
      (reducing-function next
        (lambda (acc x)
          (if (member (funcall (call-target pred) x) '(nil :false))
              (reduced acc)
              (funcall next acc x)))))))

(defun take-nth-xf (n)
  ;; Unlike the lazy form, the transducer tests the index of each input.
  (lambda (rf)
    (let ((next (call-target rf)) (index -1))
      (reducing-function next
        (lambda (acc x)
          (if (zerop (exact-value (truncated-division (incf index) n t)))
              (funcall next acc x)
              acc))))))

(defun drop-while-xf (pred)
  (lambda (rf)
    (let ((next (call-target rf)) (dropping t))
      (reducing-function next
        (lambda (acc x)
          (when (and dropping (member (funcall (call-target pred) x) '(nil :false)))
            (setf dropping nil))
          (if dropping acc (funcall next acc x)))))))

(defun count-xf (n take-p)
  ;; Allocate mutable counters when applying the transformation, so a
  ;; saved transformation is reusable across independent reductions.
  (lambda (rf)
    (let ((next (call-target rf)) (left n))
      (reducing-function next
        (lambda (acc x)
          (let* ((count (require-number left)) (inside (plusp count)))
            (setf left (1- count))
            (when (eq inside take-p) (setf acc (funcall next acc x)))
            (if (and take-p (not (plusp left))) (ensure-reduced acc) acc)))))))

(defun partition-xf (n keyfn)
  (lambda (rf)
    ;; The JVM allocates a signed-int-sized buffer when applying the
    ;; transducer. A size of zero flushes only at completion.
    (when n
      (unless (typep n '(signed-byte 32)) (error 'numeric-error :message "integer overflow"))
      (when (minusp n) (error 'invalid-argument :format-control "negative partition size")))
    (let ((next (call-target rf)) (buffer (make-vec)) (previous nil))
      (labels ((flush-group (acc)
                 (let ((group buffer))
                   (setf buffer (make-vec))
                   (funcall next acc group))))
        (reducing-function next
          (lambda (acc x)
            (unless n
              (let ((key (funcall (call-target keyfn) x)))
                (when (and (plusp (pvec-size buffer)) (not (value-equal key previous)))
                  (setf acc (flush-group acc)))
                (setf previous key)))
            (unless (reduced-p acc) (setf buffer (conj-one buffer x)))
            (if (and n (= (pvec-size buffer) n)) (flush-group acc) acc))
          (lambda (acc)
            (when (plusp (pvec-size buffer)) (setf acc (unreduced (flush-group acc))))
            (funcall next acc)))))))

(defun transducer-procedures (bind)
  (funcall bind "identity" #'identity)
  (funcall bind "comp" #'compose-functions)
  (funcall bind "reduced" #'reduced)
  (funcall bind "reduced?" (lambda (x) (if (reduced-p x) :true :false)))
  (funcall bind "ensure-reduced" #'ensure-reduced)
  (funcall bind "unreduced" #'unreduced)
  (funcall bind "completing" #'completing)
  (funcall bind "transduce" #'transduce)
  (funcall bind "sequence" #'as-sequence)
  (funcall bind "cat" #'cat-xf)
  (funcall bind "into" #'seq-into)
  (funcall bind "conj" #'seq-conj))
