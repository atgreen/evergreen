;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defstruct (deferred (:constructor deferred (thunk)))
  thunk result running metadata (lock (egcl-thread:make-mutex :recursive t)))

(defun realize-one (item)
  ;; Publish the value before clearing the function and its captures.
  ;; Failures leave the function available for another attempt.
  (egcl-thread:with-mutex ((deferred-lock item))
    (when (deferred-running item) (error "recursive lazy sequence"))
    (when (deferred-thunk item)
      (setf (deferred-running item) t)
      (unwind-protect
           (let ((value (funcall (deferred-thunk item))))
             (when (eq item value) (error "lazy sequence returned itself"))
             (setf (deferred-result item) value (deferred-thunk item) nil))
        (setf (deferred-running item) nil)))
    (deferred-result item)))

(defun lazy-take (count xs)
  (deferred
   (lambda ()
     (let ((s (and (plusp (require-number count)) (as-seq xs))))
       (when s (seq-pair (seq-head s) (lazy-take (1- (exact-value count)) (seq-tail s))))))))

(defun lazy-drop (count xs)
  (if (direct-drop-p xs)
      (direct-drop count xs)
      (deferred (lambda () (walk-prefix (as-seq xs) (require-number count))))))

(defun take-while (pred &optional (xs nil supplied))
  (if supplied
      (deferred
       (lambda ()
         (let ((s (as-seq xs)))
           (when s
             (let ((item (seq-head s)))
               (unless (member (funcall (call-target pred) item) '(nil :false))
                 (seq-pair item (take-while pred (seq-tail s)))))))))
      (take-while-xf pred)))

(defun take-nth (n &optional (xs nil supplied))
  (if supplied
      (deferred
       (lambda ()
         (let ((s (as-seq xs)))
           (when s (seq-pair (seq-head s) (take-nth n (lazy-drop n s)))))))
      (take-nth-xf n)))

(defun take-last (n xs)
  ;; Advance both cursors until the leading one falls off the end.
  (let ((tail (as-seq xs)))
    (loop for ahead = (as-seq (lazy-drop n xs)) then (seq-next ahead)
          while ahead do (setf tail (seq-next tail)))
    tail))

(defun transform-block (s limit fn mode &optional index)
  ;; Leave the tail of the last item untouched. In particular, a lazy
  ;; source must not be asked for the first element of its next block.
  (let ((items nil))
    (loop repeat limit while s
          for x = (seq-head s) do
            (ecase mode
              (:copy (push x items))
              ((:map :keep)
               (let ((value (if index
                                (prog1 (funcall (call-target fn) index x) (incf index))
                                (funcall (call-target fn) x))))
                 (when (or value (eq mode :map)) (push value items))))
              (:filter (unless (member (funcall (call-target fn) x) '(nil :false))
                         (push x items))))
            (setf s (seq-tail s))
            (when (eq s :empty) (setf s nil)))
    (values items s index)))

(defun lazy-transform (fn xs mode &optional start)
  (deferred
   (lambda ()
     ;; Skip runs of rejected items without nesting lazy calls.
     (loop with source = xs with index = start for s = (as-seq source) while s
           for width = (chunk-limit s) do
             (multiple-value-bind (items rest next) (transform-block s (or width 1) fn mode index)
               (when items
                 (let ((tail (lazy-transform fn rest mode next)))
                   (return (if width (prepend-chunk items tail) (seq-pair (car items) tail)))))
               (setf source rest index next))))))

(defun mapping-function (mode indexed-p)
  (lambda (fn &optional (xs nil supplied))
    (if supplied
        (lazy-transform fn xs mode (and indexed-p 0))
        (mapping-xf fn (eq mode :keep) indexed-p))))

(defun lazy-map (fn xs &rest more)
  (if (null more)
      (lazy-transform fn xs :map)
      (deferred
       (lambda ()
         (let ((inputs (mapcar #'as-seq (cons xs more))))
           (when (every #'identity inputs)
             (seq-pair (apply (call-target fn) (mapcar #'seq-head inputs))
                       (apply #'lazy-map fn (mapcar #'seq-tail inputs)))))))))

(defun interleave-round (inputs)
  (deferred
   (lambda ()
     (let ((sources (mapcar #'as-seq inputs)))
       (when (every #'identity sources)
         (let ((result (interleave-round (mapcar #'seq-tail sources))))
           (dolist (s (reverse sources) result)
             (setf result (seq-pair (seq-head s) result)))))))))

(defun interleave (&rest inputs)
  (cond ((null inputs) :empty)
        ((null (rest inputs)) (deferred (lambda () (as-seq (first inputs)))))
        (t (interleave-round inputs))))

(defun interpose (separator &optional (xs nil supplied))
  (if supplied
      (lazy-drop 1 (interleave (lazy-repeat separator) xs))
      (interpose-xf separator)))

(defun drop-last (n &optional (xs nil supplied))
  (unless supplied (setf xs n n 1))
  ;; Emit an item only when a second cursor can see n items ahead.
  (lazy-map (lambda (item ahead) (declare (ignore ahead)) item)
            xs (lazy-drop n xs)))

(defun drop-while (pred &optional (xs nil supplied))
  (if supplied
      (deferred
       (lambda ()
         (loop for s = (as-seq xs) then (seq-next s) while s
               when (member (funcall (call-target pred) (seq-head s)) '(nil :false))
                 return s)))
      (drop-while-xf pred)))

(defun lazy-filter (pred xs)
  (lazy-transform pred xs :filter))

(defun lazy-distinct (xs seen)
  ;; Stop on the first unseen item, even for a chunked input. Skip runs
  ;; of duplicates iteratively so they cannot exhaust the control stack.
  (deferred
   (lambda ()
     (loop for s = (as-seq xs) then (seq-next s) while s
           for x = (seq-head s)
           when (eq :false (contains-key seen x))
             return (seq-pair x (lazy-distinct (seq-tail s) (map-put seen x x)))))))

(defun distinct-values (&optional (xs nil supplied))
  (if supplied
      (lazy-distinct xs (set-literal))
      (lambda (rf)
        (let ((seen (set-literal)) (next (call-target rf)))
          (reducing-function next
            (lambda (acc x)
              (if (eq :true (contains-key seen x))
                  acc
                  (progn (setf seen (map-put seen x x))
                         (funcall next acc x)))))))))

(defun random-sample (probability &optional (xs nil supplied))
  (flet ((draw (item)
           (declare (ignore item))
           (if (numeric-compare #'< (random-double) probability) :true :false)))
    (if supplied (lazy-filter #'draw xs) (filter-xf #'draw t))))

(defun tree-sequence (branch children root)
  ;; Keep unvisited siblings in an explicit stack so deep trees do not
  ;; need a native call frame per level.
  (labels ((walk (pending)
             (deferred
              (lambda ()
                (when pending
                  (let* ((nodes (car pending)) (node (seq-head nodes))
                         (siblings (seq-next nodes)) (rest (cdr pending)))
                    (when siblings (push siblings rest))
                    (unless (member (funcall (call-target branch) node) '(nil :false))
                      (let ((kids (as-seq (funcall (call-target children) node))))
                        ;; JVM mapcat reads up to four children while dispatching
                        ;; concat. Their subtrees are still visited on demand.
                        (when kids
                          (loop with s = kids repeat 3 while s do (setf s (seq-next s)))
                          (push kids rest))))
                    (seq-pair node (walk rest))))))))
    (walk (list (prepend root :empty)))))

(defun flatten-sequence (root)
  (flet ((branch (x) (if (sequential-p x) :true :false))
         (leaf (x) (if (sequential-p x) :false :true)))
    (lazy-filter #'leaf (seq-tail (as-seq (tree-sequence #'branch #'as-seq root))))))

(defun concat-parts (current remaining)
  (deferred
   (lambda ()
     (loop with s = (as-seq current) with more = remaining
           while (and (null s) more)
             do (setf s (as-seq (seq-head more)) more (seq-next more))
           finally
             (when s
               (let ((width (chunk-limit s)))
                 (unless width (return (seq-pair (seq-head s) (concat-parts (seq-tail s) more))))
                 (multiple-value-bind (items rest) (transform-block s width nil :copy)
                   (return (prepend-chunk items (concat-parts rest more))))))))))

(defun lazy-concat (&rest inputs)
  (concat-parts (first inputs) (when (rest inputs) (persistent-list (rest inputs)))))

(defun spread-concat (first second more)
  ;; Keep the variadic arguments as a sequence. The outer input may be infinite.
  (concat-parts first (seq-pair second more)))

(defun range-from (start end step)
  (cond ((null end)
         (deferred (lambda () (seq-pair start (range-from (1+ start) nil 1)))))
        ((zerop (exact-value step))
         (if (numeric-compare #'= start end) :empty (repeat-value start nil)))
        ((numeric-compare (if (plusp (exact-value step)) #'< #'>) start end)
         (bounded-range start end step))
        (t :empty)))

(defun lazy-range (&optional (a nil first) (b nil second) (step 1))
  (when first (require-number a))
  (when second (require-number b))
  (require-number step)
  (cond (second (range-from a b step))
        (first (range-from 0 a 1))
        (t (range-from 0 nil 1))))

(defun cycle-from (start current)
  (seq-pair (seq-head current)
            (deferred (lambda () (cycle-from start (or (seq-next current) start))))))

(defun lazy-cycle (xs)
  ;; Keep the original sequence so subsequent passes reuse realized items.
  (let ((start (as-seq xs)))
    (if start (cycle-from start start) :empty)))

(defun repeat-value (value remaining)
  (if (eql remaining 0) :empty (repetition value remaining)))

(defun lazy-repeat (x &optional (value nil counted))
  (if counted
      (repeat-value value (max 0 (checked-integer x -9223372036854775808 9223372036854775807)))
      (repeat-value x nil)))

(defun repeat-call (fn)
  (deferred (lambda () (seq-pair (funcall (call-target fn)) (repeat-call fn)))))

(defun lazy-repeatedly (x &optional (fn nil counted))
  (if counted (lazy-take x (repeat-call fn)) (repeat-call x)))

(defun lazy-iterate (fn value)
  (seq-pair value (deferred (lambda () (lazy-iterate fn (funcall (call-target fn) value))))))

(defun partitions (n step xs mode pad vector-p)
  (deferred
   (lambda ()
     (let ((s (as-seq xs)))
       (when s
         (let* ((part (lazy-take n s))
                (full (or (eq mode :all) (value-equal (collection-size part) n))))
           (when (or full (eq mode :pad))
             (unless full (setf part (lazy-take n (lazy-concat part pad))))
             (seq-pair (if vector-p (seq-reduce #'conj-one (make-vec) part) part)
                       (when full
                         (partitions n step (lazy-drop step s) mode pad vector-p))))))))))

(defun partition-function (vector-p)
  (lambda (n step-or-xs &optional (pad-or-xs nil three) (xs nil four))
    (cond (four (partitions n step-or-xs xs :pad pad-or-xs vector-p))
          (three (partitions n step-or-xs pad-or-xs :full nil vector-p))
          (t (partitions n n step-or-xs :full nil vector-p)))))

(defun partition-all-function (vector-p)
  (lambda (n &optional (step-or-xs nil two) (xs nil three))
    (cond (three (partitions n step-or-xs xs :all nil vector-p))
          (two (partitions n n step-or-xs :all nil vector-p))
          (t (partition-xf (checked-integer n -9223372036854775808 9223372036854775807)
                           nil)))))

(defun lazy-procedures (bind)
  (funcall bind "partition" (partition-function nil))
  (funcall bind "partitionv" (partition-function t))
  (funcall bind "partition-all" (partition-all-function nil))
  (funcall bind "partitionv-all" (partition-all-function t))
  (funcall bind "take" (lambda (n &optional (xs nil supplied))
                           (if supplied (lazy-take n xs) (count-xf n t))))
  (funcall bind "take-while" #'take-while)
  (funcall bind "take-nth" #'take-nth)
  (funcall bind "take-last" #'take-last)
  (funcall bind "drop" (lambda (n &optional (xs nil supplied))
                           (if supplied (lazy-drop n xs) (count-xf n nil))))
  (funcall bind "drop-last" #'drop-last)
  (funcall bind "drop-while" #'drop-while)
  (funcall bind "distinct" #'distinct-values)
  (funcall bind "interleave" #'interleave)
  (funcall bind "interpose" #'interpose)
  (funcall bind "map" (lambda (fn &rest inputs)
                        (if inputs (apply #'lazy-map fn inputs) (map-xf fn))))
  (funcall bind "map-indexed" (mapping-function :map t))
  (funcall bind "keep" (mapping-function :keep nil))
  (funcall bind "keep-indexed" (mapping-function :keep t))
  (funcall bind "filter" (lambda (pred &optional (xs nil supplied))
                           (if supplied (lazy-filter pred xs) (filter-xf pred t))))
  (let ((concat (register-variadic #'lazy-concat 2 nil #'spread-concat)))
    (funcall bind "concat" concat)
    (funcall bind "mapcat" (lambda (fn &rest inputs)
                             (if inputs (seq-apply concat (apply #'lazy-map fn inputs))
                                 (compose-functions (map-xf fn) #'cat-xf)))))
  (funcall bind "range" #'lazy-range)
  (funcall bind "cycle" #'lazy-cycle)
  (funcall bind "random-sample" #'random-sample)
  (funcall bind "tree-seq" #'tree-sequence)
  (funcall bind "flatten" #'flatten-sequence)
  (funcall bind "repeat" #'lazy-repeat)
  (funcall bind "repeatedly" #'lazy-repeatedly)
  (funcall bind "iterate" #'lazy-iterate)
  (funcall bind "even?" (lambda (x) (if (evenp (if (big-int-p x) (big-int-value x) (unbox-small x))) :true :false)))
  (funcall bind "odd?" (lambda (x) (if (oddp (if (big-int-p x) (big-int-value x) (unbox-small x))) :true :false))))

(defun matching-run (fn key xs)
  (deferred
   (lambda ()
     (let ((s (as-seq xs)))
       (when (and s (value-equal key (funcall fn (seq-head s))))
         (seq-pair (seq-head s) (matching-run fn key (seq-tail s))))))))

(defun lazy-partition-by (keyfn xs)
  ;; The group itself can be infinite. Only find its end when the
  ;; caller actually asks for the next group.
  (deferred
   (lambda ()
     (let ((s (as-seq xs)))
       (when s
         (let* ((fn (call-target keyfn))
                (head (seq-head s))
                (run (seq-pair head (matching-run fn (funcall fn head) (seq-tail s)))))
           (seq-pair run (deferred
                          (lambda ()
                            (lazy-partition-by fn (lazy-drop (collection-size run) s)))))))))))
