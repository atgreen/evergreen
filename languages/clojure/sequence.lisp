;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; A view remembers its starting index, sharing the original collection.
;; A cons may point at any sequence, including a view of a vector.
(defstruct (view (:constructor view (source index &optional metadata))) source index metadata)
(defstruct (seq-pair (:constructor seq-pair (first rest &optional metadata chunk-size)))
  first rest metadata chunk-size)
(defstruct (bounded-range (:constructor bounded-range (start end step &optional metadata)))
  start end step metadata)
(defstruct (repetition (:constructor repetition (value remaining &optional metadata)))
  value remaining metadata)

(defun seq-p (x)
  (or (persistent-list-p x) (deferred-p x) (view-p x) (seq-pair-p x)
      (bounded-range-p x) (repetition-p x)))

(defun chunk-limit (s)
  ;; A vector keeps its original block boundaries after rest. A numeric
  ;; range starts a new block at the current value, possibly ending early.
  (cond ((bounded-range-p s) 32)
        ((and (view-p s) (vector-tree-p (view-source s))) (- 32 (mod (view-index s) 32)))
        ((seq-pair-p s) (seq-pair-chunk-size s))))

(defun prepend-chunk (reversed tail)
  (let ((size 0))
    (dolist (item reversed tail)
      (setf tail (seq-pair item tail nil (incf size))))))

(defun sequential-p (x)
  (or (seq-p x) (pvec-p x)))

(defun indexed-source-p (x)
  (or (pvec-p x) (stringp x) (native-array-p x)))

(defun indexed-size (x)
  (cond ((pvec-p x) (pvec-size x))
        ((native-array-p x) (length (native-array-data x)))
        (t (length x))))

(defun indexed-read (x i)
  (cond ((pvec-p x) (vec-nth x i))
        ((native-array-p x) (svref (native-array-data x) i))
        (t (char x i))))

(defun seqable-p (x)
  ;; Probing by invoking seq would realize lazy inputs and call user code.
  (or (null x) (seq-p x) (indexed-source-p x) (pmap-p x)
      (and (reified-p x) (reified-seqable-p x))))

(defun as-seq (x)
  (loop while (deferred-p x) do (setf x (realize-one x)))
  (cond ((or (null x) (and (persistent-list-p x) (zerop (list-size x)))) nil)
        ((seq-p x) x)
        ((reified-p x) (reified-seq x))
        ((indexed-source-p x) (when (plusp (indexed-size x)) (view x 0)))
        ((pmap-p x)
         (map-items x (if (pmap-set-p x)
                          (lambda (k v) (declare (ignore v)) k)
                          #'entry-vector)))
        (t (error "expected a sequence or collection"))))

(defun seq-head (s)
  (cond ((null s) nil)
        ((view-p s) (indexed-read (view-source s) (view-index s)))
        ((bounded-range-p s) (bounded-range-start s))
        ((repetition-p s) (repetition-value s))
        ((seq-pair-p s) (seq-pair-first s))
        (t (list-node-first s))))

(defun seq-tail (s)
  (cond ((null s) :empty)
        ((view-p s)
         (let ((next (1+ (view-index s))) (source (view-source s)))
           (if (< next (indexed-size source)) (view source next) :empty)))
        ((bounded-range-p s)
         (let ((step (bounded-range-step s)))
           (range-from (numeric-operation #'+ (bounded-range-start s) step t)
                       (bounded-range-end s) step)))
        ((seq-pair-p s) (seq-pair-rest s))
        ((repetition-p s)
         (if (repetition-remaining s)
             (repeat-value (repetition-value s) (1- (repetition-remaining s)))
             s))
        (t (list-node-rest s))))

(defun seq-next (s)
  (as-seq (seq-tail s)))

(defun direct-drop-p (xs)
  ;; Only a LongRange with a representable count implements IDrop.
  ;; General numeric ranges still support chunked traversal.
  (cond ((vector-tree-p xs) (not (map-entry-p xs)))
        ((view-p xs) (vector-tree-p (view-source xs)))
        ((repetition-p xs) t)
        ((bounded-range-p xs)
         (let ((a (bounded-range-start xs)) (b (bounded-range-end xs))
               (step (bounded-range-step xs)))
           (and (fixed-integer-p a) (fixed-integer-p b) (fixed-integer-p step)
                (let ((distance (- (unbox-small b) (unbox-small a))))
                  (and (fixed-integer-p distance)
                       (<= (ceiling distance (unbox-small step)) 2147483647))))))))

(defun counted-p (x)
  (or (persistent-list-p x) (pvec-p x) (pmap-p x) (view-p x) (editable-p x)
      ;; A finite range can still exceed the JVM Counted interface's int.
      (and (bounded-range-p x) (direct-drop-p x))))

(defun drop-count (count)
  ;; IDrop rounds a positive count up before narrowing it to an int.
  (let* ((number (require-number count))
         (value (if (and (not (floatp number)) (plusp number))
                    (float (min number most-positive-double-float) 1d0)
                    number)))
    (cond ((or (eq (float-special value) :nan) (not (plusp value))) 0)
          ((> value 9223372036854775808d0)
           (error 'invalid-argument :format-control "drop count out of range for long"))
          ((> value 2147483647) (error 'numeric-error :message "integer overflow"))
          (t (ceiling value)))))

(defun direct-drop (count xs)
  (let ((n (drop-count count)) (s (as-seq xs)))
    (cond ((null s) :empty)
          ((zerop n) s)
          ((view-p s)
           (let ((i (+ n (view-index s))) (v (view-source s)))
             (when (> i 2147483647) (error "vector index overflow"))
             (if (< i (pvec-size v)) (view v i) :empty)))
          ((repetition-p s)
           (let ((left (repetition-remaining s)))
             (if left (repeat-value (repetition-value s) (max 0 (- left n))) s)))
          (t
           (let ((step (unbox-small (bounded-range-step s))))
             (range-from (+ (unbox-small (bounded-range-start s)) (* n step))
                         (bounded-range-end s) step))))))

(defun walk-prefix (s left)
  (loop while (and s (plusp left)) do (setf s (seq-next s)) (decf left)
        finally (return s)))

(defun nth-next (xs n)
  (if (direct-drop-p xs)
      (as-seq (direct-drop n xs))
      (let ((s (as-seq xs)))
        (when s (walk-prefix s (require-number n))))))

(defun nth-rest (xs n)
  (if (plusp (require-number n)) (or (nth-next xs n) :empty) xs))

(defun seq-cons (item xs)
  (cond ((null xs) (prepend item :empty))
        ((seq-p xs) (seq-pair item xs))
        (t (seq-pair item (or (as-seq xs) :empty)))))

(defun spliced-list (first &rest more)
  (if (null more)
      (as-seq first)
      (let* ((items (reverse more))
             ;; The variadic form spreads its final argument with seq.
             ;; Shorter forms use cons directly and can defer a lazy tail.
             (tail (if (cdddr items) (as-seq (car items)) (car items))))
        (dolist (item (cdr items) (seq-cons first tail))
          (setf tail (seq-cons item tail))))))

(defun traversal-step (tail item)
  (seq-pair item (or tail :empty)))

(defun collect-items (xs)
  (loop for s = (as-seq xs) then (seq-next s) while s collect (seq-head s)))

(defun collection-size (x)
  (when (editable-p x) (setf x (transient-value x)))
  (cond ((null x) 0)
        ((persistent-list-p x) (list-size x))
        ((pmap-p x) (pmap-size x))
        ((indexed-source-p x) (indexed-size x))
        ((view-p x) (- (indexed-size (view-source x)) (view-index x)))
        (t (loop for s = (as-seq x) then (seq-next s) while s count t))))

(defun item-at (x i &optional (default nil supplied))
  (when (editable-p x)
    (setf x (transient-value x))
    (unless (pvec-p x) (error "nth expects a transient vector")))
  (setf i (checked-integer i -2147483648 2147483647))
  (cond ((null x) (return-from item-at default))
        ((and (regex-matcher-p x) (<= 0 i (regex-groups (regex-matcher-pattern x))))
         (return-from item-at (rx-group-text x i)))
        ((and (indexed-source-p x) (<= 0 i) (< i (indexed-size x)))
         (return-from item-at (indexed-read x i)))
        ((and (seq-p x) (<= 0 i))
         (loop for s = (as-seq x) then (seq-next s) for j from 0 while s
               when (= i j) do (return-from item-at (seq-head s)))))
  (if supplied default (error "index ~A out of bounds" i)))

(defun ordered-equal (x y)
  (and (sequential-p y)
       (loop for a = (as-seq x) then (seq-next a)
             for b = (as-seq y) then (seq-next b)
             unless (and a b) return (eq a b)
             unless (value-equal (seq-head a) (seq-head b)) return nil)))

(defun seq-apply (fn first &rest more)
  (let* ((args (cons first more))
         (prefix (butlast args))
         (xs (car (last args)))
         (target (if (consp fn) (var-value fn) fn))
         (branch (and (functionp target) (variadic-branch target))))
    ;; JVM promises implement direct unary invocation but lack IFn.applyTo.
    (when (promise-p target) (error "apply is unsupported for a promise"))
    (unless branch
      (return-from seq-apply (apply (call-target target) (append prefix (collect-items xs)))))
    (destructuring-bind (minimum named body) branch
      (dolist (item (reverse prefix)) (setf xs (seq-cons item xs)))
      (let* ((tail (as-seq xs))
             (fixed (loop repeat minimum while tail collect (seq-head tail)
                          do (setf tail (seq-next tail)))))
        ;; A fixed arity at the minimum still takes precedence. Above it,
        ;; match boundedLength's one extra next and pass the remaining seq.
        (if tail
            (progn
              (seq-next tail)
              (apply body (append (when named (list target)) fixed (list tail))))
            (apply target fixed))))))

(defun seq-reduce (fn initial &optional (xs nil supplied))
  (let ((s (as-seq (if supplied xs initial))))
    (unless supplied
      (unless s (return-from seq-reduce (funcall (call-target fn))))
      (setf initial (seq-head s) s (seq-next s)))
    (loop while s do
      (setf initial (funcall (call-target fn) initial (seq-head s)))
      (when (reduced-p initial) (return-from seq-reduce (reduced-value initial)))
      (setf s (seq-next s)))
    initial))

(defun reduce-kv (fn initial xs)
  (flet ((visit (key value)
           (setf initial (funcall (call-target fn) initial key value))
           (when (reduced-p initial) (return-from reduce-kv (reduced-value initial)))))
    (cond ((and (pmap-p xs) (not (pmap-set-p xs))) (each-entry xs #'visit))
          ((and (pvec-p xs) (not (map-entry-p xs)))
           (dotimes (index (pvec-size xs)) (visit index (vec-nth xs index))))
          ;; The fallback accepts a sequence of map entries, not arbitrary pairs.
          (t (loop for s = (as-seq xs) then (seq-next s) while s
                   for entry = (seq-head s)
                   do (visit (entry-item entry 0) (entry-item entry 1))))))
  initial)

(defun realize-sequence (retain)
  (lambda (x &optional (xs nil bounded))
    ;; The JVM checks for another element before testing the bound.
    ;; Even a bound of zero can realize the first element.
    (let* ((items (if bounded xs x)) (s (as-seq items)))
      (loop while (and s (or (not bounded) (plusp (require-number x))))
            do (setf s (seq-next s))
               (when bounded (setf x (1- (exact-value x)))))
      (when retain items))))

(defun seq-butlast (xs)
  (let ((out (make-vec)))
    (loop for s = (as-seq xs) then next while s
          for next = (seq-next s) while next do
            (setf out (conj-one out (seq-head s))))
    (as-seq out)))

(defun seq-last (xs)
  (loop for s = (as-seq xs) then (seq-next s) while s
        for value = (seq-head s) finally (return value)))

(defun seq-some (pred xs)
  (loop for s = (as-seq xs) then (seq-next s) while s
        for value = (funcall (call-target pred) (seq-head s))
        unless (member value '(nil :false)) return value))

(defun seq-every (pred xs)
  (loop for s = (as-seq xs) then (seq-next s) while s
        never (member (funcall (call-target pred) (seq-head s)) '(nil :false))))

(defun seq-group-by (fn xs)
  (let ((groups (map-literal)) (empty (make-vec)))
    (loop for s = (as-seq xs) then (seq-next s) while s do
      (let* ((item (seq-head s)) (k (funcall (call-target fn) item)))
        (setf groups (map-put groups k (conj-one (lookup groups k empty) item)))))
    groups))

(defun stack-peek (x)
  (cond ((null x) nil)
        ((pvec-p x) (when (plusp (pvec-size x)) (vec-nth x (1- (pvec-size x)))))
        ((persistent-list-p x) (when (plusp (list-size x)) (list-node-first x)))
        (t (error "peek expects a list, vector or nil"))))

(defun stack-pop (x)
  (cond ((null x) nil)
        ((pvec-p x) (vec-pop x))
        ((persistent-list-p x)
         (case (list-size x)
           (0 (error "Can't pop empty list"))
           (1 (with-meta :empty (metadata x)))
           (otherwise (list-node-rest x))))
        (t (error "pop expects a list, vector or nil"))))

(defun sequence-procedures (bind)
  (funcall bind "peek" #'stack-peek)
  (funcall bind "pop" #'stack-pop)
  (funcall bind "some" #'seq-some)
  (funcall bind "not-any?" (lambda (pred xs) (if (seq-some pred xs) :false :true)))
  (funcall bind "every?" (lambda (pred xs) (if (seq-every pred xs) :true :false)))
  (funcall bind "not-every?" (lambda (pred xs) (if (seq-every pred xs) :false :true)))
  (funcall bind "group-by" #'seq-group-by)
  (funcall bind "seq" #'as-seq)
  (funcall bind "seq?" (lambda (x) (if (seq-p x) :true :false)))
  (funcall bind "seqable?" (lambda (x) (if (seqable-p x) :true :false)))
  (funcall bind "counted?" (lambda (x) (if (counted-p x) :true :false)))
  (funcall bind "chunked-seq?" (lambda (x) (if (chunk-limit x) :true :false)))
  (funcall bind "empty?" (lambda (x) (if (as-seq x) :false :true)))
  (funcall bind "doall" (realize-sequence t))
  (funcall bind "dorun" (realize-sequence nil))
  (funcall bind "last" #'seq-last)
  (funcall bind "butlast" #'seq-butlast)
  (funcall bind "not-empty" (lambda (xs) (when (as-seq xs) xs)))
  (funcall bind "first" (lambda (x) (seq-head (as-seq x))))
  (funcall bind "second" (lambda (x) (seq-head (seq-next (as-seq x)))))
  (funcall bind "ffirst" (lambda (x) (seq-head (as-seq (seq-head (as-seq x))))))
  (funcall bind "nfirst" (lambda (x) (seq-next (as-seq (seq-head (as-seq x))))))
  (funcall bind "fnext" (lambda (x) (seq-head (seq-next (as-seq x)))))
  (funcall bind "nnext" (lambda (x) (seq-next (seq-next (as-seq x)))))
  (funcall bind "rest" (lambda (x) (seq-tail (as-seq x))))
  (funcall bind "next" (lambda (x) (seq-next (as-seq x))))
  (funcall bind "nthnext" #'nth-next)
  (funcall bind "nthrest" #'nth-rest)
  (funcall bind "cons" #'seq-cons)
  (funcall bind "list*" #'spliced-list)
  (funcall bind "count" #'collection-size)
  (funcall bind "nth" #'item-at)
  (funcall bind "apply" #'seq-apply)
  (funcall bind "reduce" #'seq-reduce)
  (funcall bind "reduce-kv" #'reduce-kv)
  (funcall bind "mapv" (lambda (fn xs &rest more)
                         (seq-reduce #'conj-one (make-vec) (apply #'lazy-map fn xs more))))
  (funcall bind "filterv" (lambda (pred xs)
                            (seq-reduce #'conj-one (make-vec) (lazy-filter pred xs))))
  (funcall bind "vec" (lambda (x)
                        (cond ((and (pvec-p x) (not (map-entry-p x))) (with-meta x nil))
                              ((and (reference-array-p x) (<= (indexed-size x) 32))
                               (pvec (indexed-size x) 0 (native-array-data x)))
                              (t (seq-reduce #'conj-one (make-vec) x)))))
  (funcall bind "reverse" (lambda (xs) (seq-reduce #'conj-one :empty xs))))
