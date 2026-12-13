;;; Fallbacks for calls left intact by the shared compiler macros.
(defun %size (n)
  (%require (typep n '(integer 0 4294967293)))
  n)

(defun %scan (kind item seq predicate key test negate start end backwards)
  (let* ((length (length seq))
         (limit (if end (%size end) length))
         (remaining (%size (- limit (%size start))))
         (index (if backwards (- limit 1) start))
         (cells (listp seq))
         (result (if (eq kind :count) 0)))
    (%size (- length limit))
    ;; Reverse just the selected list spine, never the user's conses.
    (if cells
        (progn
          (dotimes (i start) (setf seq (cdr seq)))
          (if backwards
              (let ((rev nil))
                (dotimes (i remaining)
                  (setf rev (cons (car seq) rev))
                  (setf seq (cdr seq)))
                (setf seq rev)))))
    (loop while (not (eq remaining 0)) do
      (let* ((value (if cells (car seq) (aref seq index)))
             (projected (if key (funcall key value) value))
             (hit (if predicate (funcall item projected)
                      (funcall test item projected))))
        (setf remaining (- remaining 1))
        (if (if negate (not hit) hit)
            (if (eq kind :count)
                (setf result (+ result 1))
                (progn
                  (setf result (if (eq kind :find) value index))
                  (setf remaining 0))))
        (if cells (setf seq (cdr seq)))
        (setf index (if backwards (- index 1) (+ index 1)))))
    result))

(defun %count (item seq &key key (test #'eql supplied) (test-not nil negate)
                         (start 0) end from-end)
  (%require (if supplied (not negate) t))
  (%scan :count item seq nil key (if negate test-not test) negate start end from-end))

(defun %count-if (fn seq &key key (start 0) end from-end)
  (%scan :count fn seq t key nil nil start end from-end))

(defun %find (item seq &key key (test #'eql supplied) (test-not nil negate)
                         (start 0) end from-end)
  (%require (if supplied (not negate) t))
  (%scan :find item seq nil key (if negate test-not test) negate start end from-end))

(defun %find-if (fn seq &key key (start 0) end from-end)
  (%scan :find fn seq t key nil nil start end from-end))

(defun %position (item seq &key key (test #'eql supplied) (test-not nil negate)
                         (start 0) end from-end)
  (%require (if supplied (not negate) t))
  (%scan :position item seq nil key (if negate test-not test) negate start end from-end))

(defun %position-if (fn seq &key key (start 0) end from-end)
  (%scan :position fn seq t key nil nil start end from-end))

;;; Decode the same storage policies as SEQUENCE-TYPE. A dimension
;;; constrains capacity on an identity conversion, active length on copy.
(defun %result-type (spec)
  (let ((name (if (consp spec) (car spec) spec))
        (options (if (consp spec) (cdr spec)))
        (element '*))
    (if (eq name 'vector)
        (if options
            (progn (setf element (car options)) (setf options (cdr options)))))
    (let ((kind (if (eq spec 'list) :list
                    (if (eq name 'simple-vector) :simple
                        (if (if (eq name 'string) t (eq name 'simple-string)) :string
                            (if (eq name 'vector)
                                (if (eq element '*) :vector
                                    (if (eq element t) :general
                                        (if (eq element 'character) :string
                                            (if (equal element '(unsigned-byte 8)) :octets)))))))))
          (dimension (if options (car options) '*)))
      (%require kind)
      (%require (null (cdr options)))
      (values kind (if (eq dimension '*) nil (%size dimension))))))

(defun %matches (seq kind)
  (if (listp seq) (eq kind :list)
      (if (eq kind :simple) (simple-vector-p seq)
          (if (eq kind :vector) t
              (if (stringp seq) (eq kind :string)
                  (if (typep seq '(vector (unsigned-byte 8)))
                      (eq kind :octets) (eq kind :general)))))))

(defun %allocate (kind dimension n)
  (if dimension (%require (eq n dimension)))
  (if (eq kind :string) (make-string n)
      (if (eq kind :octets) (make-array n :element-type '(unsigned-byte 8))
          (make-array n))))

(defun %finish (kind out n)
  (if (eq kind :list)
      (let ((result nil))
        (dotimes (i n result)
          (setf result (cons (aref out (- (- n 1) i)) result))))
      out))

(defun %join (kind dimension sources)
  (let ((rest sources) (n 0) (pos 0))
    (loop while rest do
      (progn (setf n (+ n (length (car rest)))) (setf rest (cdr rest))))
    (let ((out (%allocate kind dimension n)))
      (loop while sources do
        (let* ((seq (car sources)) (cells (listp seq)))
          (dotimes (i (length seq))
            (setf (aref out pos) (if cells (car seq) (aref seq i)))
            (if cells (setf seq (cdr seq)))
            (setf pos (+ pos 1)))
          (setf sources (cdr sources))))
      (%finish kind out n))))

(defun %concatenate (spec &rest sources)
  (multiple-value-bind (kind dimension) (%result-type spec)
    (%join kind dimension sources)))

(defun %coerce (seq spec)
  (multiple-value-bind (kind dimension) (%result-type spec)
    (if (if (%matches seq kind)
            (if dimension (eq dimension (array-total-size seq)) t))
        seq (%join kind dimension (list seq)))))

(defun %map (spec fn first &rest more)
  (multiple-value-bind (kind dimension) (if spec (%result-type spec) (values nil nil))
    (let* ((n (length first)) (width (+ 1 (length more)))
           (cursors (make-array width)) (sources (cons first more)))
      (dotimes (i width)
        (let* ((seq (car sources)) (size (length seq)))
          (if (typep (- n size) '(integer 1 4294967293)) (setf n size))
          (setf (aref cursors i) seq)
          (setf sources (cdr sources))))
      (let ((out (if kind (%allocate kind dimension n))))
        (dotimes (i n)
          ;; Build arguments backwards so APPLY sees source order.
          (let ((args nil))
            (dotimes (j width)
              (let* ((p (- (- width 1) j)) (seq (aref cursors p)))
                (setf args (cons (if (listp seq) (car seq) (aref seq i)) args))
                (if (listp seq) (setf (aref cursors p) (cdr seq)))))
            (let ((value (apply fn args)))
              (if kind (setf (aref out i) value)))))
        (%finish kind out n)))))

(defun %member (item list &key key (test #'eql supplied) (test-not nil negate))
  (%require (not (and supplied negate)))
  (loop while list do
    (let* ((element (car list))
           (value (if key (funcall key element) element)))
      (when (if negate (not (funcall test-not item value)) (funcall test item value))
        (return-from %member list))
      (setf list (cdr list))))
  nil)
