;;; Private target library. The first two slots are read by native array
;;; templates. NIL denotes the absence of a fill pointer, zero is active.
(defstruct (%vector (:constructor %make (storage fill adjustable)) (:copier nil))
  storage fill adjustable)

;; Rank-one dimensions include storage beyond an active fill pointer.
(defun %array-dimensions (v)
  (list (array-total-size v)))

(defun %bit (v i)
  (%require (bit-vector-p v))
  (aref v i))

(defun %sbit (v i)
  (%require (simple-bit-vector-p v))
  (aref v i))

(defun %set-bit (v i value)
  (%require (bit-vector-p v))
  (setf (aref v i) value))

(defun %set-sbit (v i value)
  (%require (simple-bit-vector-p v))
  (setf (aref v i) value))

(defun %checked-fill (storage fill)
  (%require (typep fill '(integer 0 4294967293)))
  (%require (typep (- (array-total-size storage) fill) '(integer 0 4294967293)))
  fill)

(defun %wrap (storage fill adjustable)
  (if fill
      (%make storage (if (eq fill t) (array-total-size storage)
                         (%checked-fill storage fill))
             (if adjustable t nil))
      (if adjustable (%make storage nil t) storage)))

(defun %vectorp (v)
  (or (%vector-p v) (simple-vector-p v) (simple-string-p v)
      (simple-bit-vector-p v) (typep v '(vector (unsigned-byte 8)))))

(defun %array-element-type (array)
  ;; Literal packing does not change the Lisp element type.
  (let ((v (if (%vector-p array) (%vector-storage array) array)))
    (cond ((simple-string-p v) 'character)
          ((simple-bit-vector-p v) 'bit)
          ((typep v '(vector (unsigned-byte 8))) '(unsigned-byte 8))
          (t (%require (simple-vector-p v)) t))))

(defun %typed-storage (size type initial supplied)
  ;; Select the same specialized backing stores and default fills as the
  ;; constant-type lowering. Leave wrapping and contents to the caller.
  (let ((width (and (consp type) (eq (car type) 'unsigned-byte)
                    (consp (cdr type)) (null (cddr type)) (second type))))
    (cond ((eq type t) (make-array size :initial-element initial))
          ((or (eq type 'bit) (eq width 1))
           (make-array size :element-type 'bit :initial-element (if supplied initial 0)))
          ((eq width 8)
           (make-array size :element-type '(unsigned-byte 8) :initial-element (if supplied initial 0)))
          (t (%check-string-type type)
             (make-string size :initial-element (if supplied initial (code-char 0)))))))

(defun %check-string-type (type)
  (%require (or (eq type 'character) (eq type 'base-char)
                (eq type 'standard-char) (eq type 'extended-char))))

(defun %adjustable-array-p (v)
  (if (%vector-p v) (%vector-adjustable v) (progn (array-total-size v) nil)))

(defun %array-has-fill-pointer-p (v)
  (if (%vector-p v) (if (%vector-fill v) t nil) (progn (array-total-size v) nil)))

(defun %fill-pointer (v)
  (%require (%vector-fill v)))

(defun %set-fill (v fill)
  (%fill-pointer v)
  (setf (%vector-fill v) (%checked-fill (%vector-storage v) fill)))

(defun %append-at (v storage index value)
  (setf (aref storage index) value)
  (setf (%vector-fill v) (+ index 1))
  index)

(defun %vector-push (value v)
  (let ((index (%fill-pointer v)))
    (if (eq index (array-total-size v)) nil
        (%append-at v (%vector-storage v) index value))))

(defun %vector-push-extend (value v &optional (extension 1 supplied))
  (%require (typep extension '(integer 1 4294967293)))
  (let* ((index (%fill-pointer v))
         (storage (%vector-storage v)))
    (if (eq index (array-total-size storage))
        (progn
          (%require (%vector-adjustable v))
          (let* ((delta (if supplied extension (if (eq index 0) 1 index)))
                 (size (+ index delta))
                 (next (cond ((stringp storage) (make-string size))
                             ((bit-vector-p storage) (make-array size :element-type 'bit))
                             ((typep storage '(vector (unsigned-byte 8)))
                              (make-array size :element-type '(unsigned-byte 8)))
                             (t (make-array size)))))
            (dotimes (i index) (setf (aref next i) (aref storage i)))
            ;; Check the element before publishing either change.
            (setf (aref next index) value)
            (setf (%vector-storage v) next)
            (setf (%vector-fill v) (+ index 1))
            index))
        (%append-at v storage index value))))

(defun %vector-pop (v)
  (let* ((index (- (%fill-pointer v) 1))
         (value (aref v index)))
    (setf (%vector-fill v) index)
    value))

(defun %initialize (storage contents)
  ;; Fill the entire capacity before exposing a shorter active length.
  (let ((size (array-total-size storage)))
    (%require (eq size (length contents)))
    (if (listp contents)
        (dotimes (i size)
          (setf (aref storage i) (car contents) contents (cdr contents)))
        (dotimes (i size)
          (setf (aref storage i) (aref contents i))))
    storage))
