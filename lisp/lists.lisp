;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; List, tree, alist and set functions for the sequence library.
;;; Several follow Evergreen lib/boot.lisp. Library units use explicit
;;; loops instead of EVERY with a #'PREDICATE argument (eg2-18gl).

;;; Remaining list mappers. MAPL and MAPCON pass successive tails.
;;; Library units avoid the MAPCAR and EVERY source transforms.
(defun %all-consp (lists)
  (loop while lists do
    (unless (consp (car lists)) (return-from %all-consp nil))
    (setf lists (cdr lists)))
  t)

(defun %cdrs (lists)
  (let* ((head (cons nil nil)) (tail head))
    (loop while lists do
      (setf tail (%write-cdr tail (list (cdr (car lists)))))
      (setf lists (cdr lists)))
    (cdr head)))

(defun %map-tails (mode fn first more)
  (let* ((lists (cons first more)) (head (cons nil nil)) (tail head) (pending nil))
    (loop while (%all-consp lists) do
      (let ((value (apply fn lists)))
        (if (eq mode :collect)
            (setf tail (%write-cdr tail (list value)))
            (when (eq mode :nconc)
              ;; NCONC leaves its last argument untouched, even an atom.
              (when pending
                (%write-cdr tail pending)
                (setf tail (%last pending)))
              (setf pending value))))
      (setf lists (%cdrs lists)))
    ;; A list argument ends in NIL: an atom or dotted tail is an error.
    (loop while lists do
      (unless (listp (car lists))
        (error 'type-error :datum (car lists) :expected-type 'list))
      (setf lists (cdr lists)))
    (when (eq mode :nconc) (%write-cdr tail pending))
    (if (eq mode :side) first (cdr head))))

(defun %maplist (fn first &rest more) (%map-tails :collect fn first more))
(defun %mapl (fn first &rest more) (%map-tails :side fn first more))
(defun %mapcon (fn first &rest more) (%map-tails :nconc fn first more))

(defun %mapcan (fn first &rest more)
  (%nconc-parts (%map-lists t fn first more)))

;;; Shared :TEST / :TEST-NOT protocol. KEY applies only to VALUE.
(defun %test-match (item value key test negate)
  (let* ((v (if key (funcall key value) value))
         (hit (funcall test item v)))
    (if negate (not hit) hit)))

(defun %choose-test (test supplied test-not negate)
  (%require (not (and supplied negate)))
  (if negate test-not test))

;;; The inline stores leave a non-cons to a fatal runtime code. Signal
;;; the TYPE-ERROR here, where handlers can see it.
(defun %rplaca (cell value)
  (unless (consp cell) (error 'type-error :datum cell :expected-type 'cons))
  (setf (car cell) value)
  cell)

(defun %rplacd (cell value)
  (unless (consp cell) (error 'type-error :datum cell :expected-type 'cons))
  (%write-cdr cell value)
  cell)

(defun %revappend (list tail)
  (loop while (consp list) do
    (setf tail (cons (car list) tail))
    (setf list (cdr list)))
  (when list (error 'type-error :datum list :expected-type 'list))
  tail)

(defun %tailp (object list)
  (loop while (consp list) do
    (when (eql object list) (return-from %tailp t))
    (setf list (cdr list)))
  (eql object list))

(defun %nbutlast (list &optional (n 1))
  (%require (and (listp list) (typep n '(integer 0 *))))
  (when (typep n 'bignum) (return-from %nbutlast nil))
  (let ((length 0) (cells list))
    (loop while (consp cells) do
      (setf length (+ length 1))
      (setf cells (cdr cells)))
    (if (not (< n length))
        nil
        (progn (%write-cdr (%nthcdr (- length (+ n 1)) list) nil)
               list))))

(defun %copy-alist (alist)
  (let* ((head (cons nil nil)) (tail head))
    (loop while (consp alist) do
      (let ((entry (car alist)))
        (setf tail (%write-cdr tail (list (if (consp entry) (cons (car entry) (cdr entry)) entry)))))
      (setf alist (cdr alist)))
    (when alist (error 'type-error :datum alist :expected-type 'list))
    (cdr head)))

(defun %get-properties (plist indicators)
  (loop while plist do
    (unless (and (consp plist) (consp (cdr plist)))
      (error 'type-error :datum (if (consp plist) (cdr plist) plist) :expected-type 'cons))
    (when (%member (car plist) indicators :test (lambda (a b) (eq a b)))
      (return-from %get-properties (values (car plist) (car (cdr plist)) plist)))
    (setf plist (cdr (cdr plist))))
  (values nil nil nil))

;;; Association lists. NIL entries are skipped.
(defun %assoc-scan (pred alist key cdr-side negate)
  (loop while alist do
    (unless (consp alist) (error 'type-error :datum alist :expected-type 'list))
    (let ((entry (car alist)))
      (when entry
        (unless (consp entry) (error 'type-error :datum entry :expected-type 'list))
        (let* ((field (if cdr-side (cdr entry) (car entry)))
               (hit (funcall pred (if key (funcall key field) field))))
          (when (if negate (not hit) hit)
            (return-from %assoc-scan entry)))))
    (setf alist (cdr alist)))
  nil)

(defun %assoc-if (pred alist &key key) (%assoc-scan pred alist key nil nil))
(defun %assoc-if-not (pred alist &key key) (%assoc-scan pred alist key nil t))
(defun %rassoc-if (pred alist &key key) (%assoc-scan pred alist key t nil))
(defun %rassoc-if-not (pred alist &key key) (%assoc-scan pred alist key t t))

;; With no key or test, EQ implements EQL for all but boxed numbers.
;; Keep the general searches for numbers with multiple representations.
(defun %member-default (item list)
  (when (and (not (characterp item)) (not (typep item 'fixnum)) (numberp item))
    (return-from %member-default (%member item list)))
  (loop while list do
    (when (eq item (car list)) (return-from %member-default list))
    (setf list (cdr list)))
  nil)

(defun %assoc-default (item alist)
  (when (and (not (characterp item)) (not (typep item 'fixnum)) (numberp item))
    (return-from %assoc-default (%assoc item alist)))
  (let ((result (%try-alist :try-assoc item alist)))
    (when result (return-from %assoc-default (if (consp result) result nil))))
  (dolist (pair alist)
    (when (and pair (eq item (car pair)))
      (return-from %assoc-default pair))))

(defun %rassoc-eq (item alist)
  (when (and (not (characterp item)) (not (typep item 'fixnum)) (numberp item))
    ;; Supplying the test selects the general scan even without a key.
    (return-from %rassoc-eq (%rassoc item alist :test #'eql)))
  (when (and (characterp item) (%try-alist :exclude-char item alist))
    (return-from %rassoc-eq nil))
  (let ((result (%try-alist :try-rassoc item alist)))
    (when result (return-from %rassoc-eq (if (consp result) result nil))))
  (dolist (entry alist)
    (when (and (consp entry) (eq item (cdr entry)))
      (return-from %rassoc-eq entry))))

(defun %rassoc (item alist &key key (test #'eql supplied) (test-not nil negate))
  (when (and (not supplied) (not negate) (not key))
    (return-from %rassoc (%rassoc-eq item alist)))
  (let ((fn (%choose-test test supplied test-not negate)))
    (dolist (entry alist)
      (when (and (consp entry) (%test-match item (cdr entry) key fn negate))
        (return-from %rassoc entry)))))

(defun %member-if-not (pred list &key key)
  (loop while list do
    (unless (funcall pred (if key (funcall key (car list)) (car list)))
      (return-from %member-if-not list))
    (setf list (cdr list)))
  nil)

;;; Trees. Recurse on CAR and iterate along CDR.
(defun %tree-equal-1 (a b test negate)
  (loop while t do
    (cond ((and (consp a) (consp b))
           (unless (%tree-equal-1 (car a) (car b) test negate)
             (return-from %tree-equal-1 nil))
           (setf a (cdr a) b (cdr b)))
          ((or (consp a) (consp b)) (return-from %tree-equal-1 nil))
          (t (let ((hit (funcall test a b)))
               (return-from %tree-equal-1 (if negate (not hit) hit)))))))

(defun %tree-equal (a b &key (test #'eql supplied) (test-not nil negate))
  (%tree-equal-1 a b (%choose-test test supplied test-not negate) negate))

;;; MATCH returns the replacement and T, or NIL and NIL. Unchanged
;;; subtrees are shared, as SUBST permits.
(defun %subst-tree (match tree)
  (multiple-value-bind (new found) (funcall match tree)
    (cond (found new)
          ((atom tree) tree)
          (t (let ((a (%subst-tree match (car tree)))
                   (d (%subst-tree match (cdr tree))))
               (if (and (eq a (car tree)) (eq d (cdr tree))) tree (cons a d)))))))

(defun %nsubst-tree (match tree)
  (multiple-value-bind (new found) (funcall match tree)
    (if found
        new
        (let ((cell tree))
          (loop while (consp cell) do
            (setf (car cell) (%nsubst-tree match (car cell)))
            (multiple-value-bind (tail hit) (funcall match (cdr cell))
              (when hit
                (%write-cdr cell tail)
                (return-from %nsubst-tree tree)))
            (setf cell (cdr cell)))
          tree))))

(defun %subst-matcher (new old key test negate)
  (lambda (x) (if (%test-match old x key test negate) (values new t) (values nil nil))))

(defun %subst-pred-matcher (new pred key negate)
  (lambda (x)
    (let ((hit (funcall pred (if key (funcall key x) x))))
      (if (if negate (not hit) hit) (values new t) (values nil nil)))))

(defun %sublis-matcher (alist key test negate)
  (lambda (x)
    (let ((v (if key (funcall key x) x)))
      (dolist (entry alist (values nil nil))
        (when (consp entry)
          (let ((hit (funcall test v (car entry))))
            (when (if negate (not hit) hit)
              (return-from nil (values (cdr entry) t)))))))))

(defun %subst (new old tree &key key (test #'eql supplied) (test-not nil negate))
  (%subst-tree (%subst-matcher new old key (%choose-test test supplied test-not negate) negate) tree))
(defun %subst-if (new pred tree &key key) (%subst-tree (%subst-pred-matcher new pred key nil) tree))
(defun %subst-if-not (new pred tree &key key) (%subst-tree (%subst-pred-matcher new pred key t) tree))
(defun %nsubst (new old tree &key key (test #'eql supplied) (test-not nil negate))
  (%nsubst-tree (%subst-matcher new old key (%choose-test test supplied test-not negate) negate) tree))
(defun %nsubst-if (new pred tree &key key) (%nsubst-tree (%subst-pred-matcher new pred key nil) tree))
(defun %nsubst-if-not (new pred tree &key key) (%nsubst-tree (%subst-pred-matcher new pred key t) tree))
(defun %sublis (alist tree &key key (test #'eql supplied) (test-not nil negate))
  (%subst-tree (%sublis-matcher alist key (%choose-test test supplied test-not negate) negate) tree))
(defun %nsublis (alist tree &key key (test #'eql supplied) (test-not nil negate))
  (%nsubst-tree (%sublis-matcher alist key (%choose-test test supplied test-not negate) negate) tree))

;;; Sets. The test always receives the LIST1 key first.
(defun %in-set (kx list key test negate)
  (loop while list do
    (when (%test-match kx (car list) key test negate) (return-from %in-set t))
    (setf list (cdr list)))
  nil)

(defun %union (a b &key key (test #'eql supplied) (test-not nil negate))
  (let ((fn (%choose-test test supplied test-not negate)) (result nil))
    (dolist (x a)
      (unless (%in-set (if key (funcall key x) x) b key fn negate)
        (setf result (cons x result))))
    (%revappend result (%copy-list b))))

(defun %subsetp (a b &key key (test #'eql supplied) (test-not nil negate))
  (let ((fn (%choose-test test supplied test-not negate)))
    (dolist (x a t)
      (unless (%in-set (if key (funcall key x) x) b key fn negate)
        (return-from %subsetp nil)))))

(defun %nunion (a b &rest options) (apply #'%union a b options))
(defun %nintersection (a b &rest options) (apply #'%intersection a b options))
(defun %nset-difference (a b &rest options) (apply #'%set-difference a b options))
(defun %nset-exclusive-or (a b &rest options) (apply #'%set-exclusive-or a b options))

;;; Remaining -IF-NOT scans and destructive aliases. DELETE may return
;;; a fresh sequence; callers must use its result.
(defun %find-if-not (fn seq &rest options)
  (apply #'%find-if (%complement fn) seq options))
(defun %position-if-not (fn seq &rest options)
  (apply #'%position-if (%complement fn) seq options))
(defun %count-if-not (fn seq &rest options)
  (apply #'%count-if (%complement fn) seq options))
(defun %delete (item seq &rest options) (apply #'%remove item seq options))
(defun %delete-if (fn seq &rest options) (apply #'%remove-if fn seq options))
(defun %delete-if-not (fn seq &rest options) (apply #'%remove-if-not fn seq options))

(defun %complement (fn)
  (lambda (&rest args) (not (apply fn args))))

(defun %notany (fn first &rest more)
  (not (apply #'%some fn first more)))
(defun %notevery (fn first &rest more)
  (not (apply #'%every fn first more)))

;;; Store NEW at each selected position of SEQ in place.
(defun %replace-matching (new seq pred start end count from-end)
  (let* ((n (length seq)) (stop (or end n))
         (width (%size (- (%size stop) (%size start)))))
    (%size (- n stop))
    (when (and count (<= count 0)) (return-from %replace-matching seq))
    ;; Visit the predicate in the requested order. Only a backwards
    ;; list traversal needs a snapshot of the cells in the selected span.
    (if (listp seq)
        (let ((cell (%nthcdr start seq)) (reverse-cells nil))
          (when from-end
            (dotimes (i width)
              (push cell reverse-cells)
              (setf cell (cdr cell))))
          (dotimes (i width)
            (when from-end (setf cell (pop reverse-cells)))
            (when (funcall pred (car cell))
              (setf (car cell) new)
              (when (and count (zerop (decf count))) (return)))
            (unless from-end (setf cell (cdr cell)))))
        (dotimes (i width)
          (let ((index (if from-end (- (1- stop) i) (+ start i))))
            (when (funcall pred (aref seq index))
              (setf (aref seq index) new)
              (when (and count (zerop (decf count))) (return))))))
    seq))

(defun %nsubstitute (new old seq &key key (test #'eql supplied) (test-not nil negate)
                                    (start 0) end count from-end)
  (let ((fn (%choose-test test supplied test-not negate)))
    (%replace-matching new seq (lambda (x) (%test-match old x key fn negate))
                       start end count from-end)))

(defun %nsubstitute-if (new pred seq &key key (start 0) end count from-end)
  (%replace-matching new seq (lambda (x) (funcall pred (if key (funcall key x) x)))
                     start end count from-end))

(defun %nsubstitute-if-not (new pred seq &key key (start 0) end count from-end)
  (%replace-matching new seq (lambda (x) (not (funcall pred (if key (funcall key x) x))))
                     start end count from-end))

(defun %fill (seq item &key (start 0) end)
  (%replace-matching item seq (lambda (x) (declare (ignore x)) t) start end nil nil))

(defun %mismatch (seq1 seq2 &key key (test #'eql supplied) (test-not nil negate)
                                 (start1 0) end1 (start2 0) end2 from-end)
  (let* ((fn (%choose-test test supplied test-not negate))
         (stop1 (or end1 (length seq1))) (stop2 (or end2 (length seq2))))
    (let ((same (lambda (i j)
                  (let* ((a (elt seq1 i)) (b (elt seq2 j))
                         (hit (funcall fn (if key (funcall key a) a) (if key (funcall key b) b))))
                    (if negate (not hit) hit)))))
      (if from-end
          (let ((i stop1) (j stop2))
            (loop while (and (> i start1) (> j start2)) do
              (unless (funcall same (- i 1) (- j 1)) (return-from %mismatch i))
              (setf i (- i 1) j (- j 1)))
            (if (and (eql i start1) (eql j start2)) nil i))
          (let ((i start1) (j start2))
            (loop while (and (< i stop1) (< j stop2)) do
              (unless (funcall same i j) (return-from %mismatch i))
              (setf i (+ i 1) j (+ j 1)))
            (if (and (eql i stop1) (eql j stop2)) nil i))))))

;;; Stable merge: on ties the element of SEQ1 comes first.
(defun %merge (result-type seq1 seq2 predicate &key key)
  (let* ((a (%coerce seq1 'list)) (b (%coerce seq2 'list))
         (head (cons nil nil)) (tail head))
    (loop while (and a b) do
      (if (funcall predicate (if key (funcall key (car b)) (car b))
                   (if key (funcall key (car a)) (car a)))
          (progn (setf tail (%write-cdr tail (list (car b)))) (setf b (cdr b)))
          (progn (setf tail (%write-cdr tail (list (car a)))) (setf a (cdr a)))))
    (%write-cdr tail (if a a b))
    (%coerce (cdr head) result-type)))
