;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; Each callback goes through the same dispatcher as a direct Scheme
;; application. A continuation can retain the input cursors and partial
;; answer at any iteration, so neither may be destructively advanced.
(defun sequence-operation (kind collect)
  (lambda (fn first &rest rest)
   (block sequence-operation-entry
    (when *direct*
      (return-from sequence-operation-entry
        (direct-sequence-operation kind collect fn (cons first rest))))
    (let ((inputs (cons first rest)))
      (labels ((advance (cursors reversed)
                 (cond ((some #'null cursors)
                        (if collect (coerce (reverse reversed) kind) +unspecified+))
                       (t
                        (push-next
                         (lambda (value)
                           (advance (mapcar #'cdr cursors)
                                    (when collect (cons value reversed)))))
                        (transfer fn (mapcar #'car cursors))))))
        (settled
        (advance (if (eq kind 'list) inputs
                     (mapcar (lambda (seq)
                               (unless (typep seq kind) (error "unexpected sequence type"))
                               (coerce seq 'list))
                             inputs))
                 nil)))))))

;; MEMQ, MEMV, ASSQ and ASSV as plain loops. MEMBER and ASSOC with a
;; :TEST argument parse keywords on every call. Like them, these skip an
;; empty alist entry and reject an improper list.
(defun identity-member (key xs numbers)
  (loop
    (cond ((consp xs)
           (when (if numbers (eql (car xs) key) (eq (car xs) key)) (return xs))
           (setf xs (cdr xs)))
          ((null xs) (return +false+))
          (t (error "expected a proper list")))))

(defun identity-assoc (key xs numbers)
  (loop
    (cond ((consp xs)
           (let ((entry (car xs)))
             (cond ((consp entry)
                    (when (if numbers (eql (car entry) key) (eq (car entry) key))
                      (return entry)))
                   (entry (error "expected an association list"))))
           (setf xs (cdr xs)))
          ((null xs) (return +false+))
          (t (error "expected a proper list")))))

(defun list-search (association-p default)
  (lambda (key items &optional (compare default))
   (if *direct*
    (direct-list-search association-p key items compare)
    (labels ((scan (tail)
               (if (null tail) +false+
                   (progn
                     (push-next (lambda (found)
                                  (cond ((eq found +false+) (scan (cdr tail)))
                                        (association-p (car tail))
                                        (t tail))))
                     (tail-call compare key (if association-p (caar tail) (car tail)))))))
      (settled (scan items))))))

(defparameter *cxr-names*
  (loop for depth in '(3 4) append
    (loop for mask below (ash 1 depth) collect
      (with-output-to-string (out)
        (write-char #\c out)
        (dotimes (i depth) (write-char (if (logbitp i mask) #\d #\a) out))
        (write-char #\r out)))))

(defun pair-selector (name)
  ;; Read the path from right to left. Unlike Common Lisp's CAR and
  ;; CDR, Scheme's operations require a pair even at intermediate steps.
  (lambda (x)
    (loop for i downfrom (- (length name) 2) to 1 do
      (unless (consp x) (error "~A needs a pair" name))
      (setf x (if (char= (char name i) #\a) (car x) (cdr x))))
    x))

(defun sequence-procedures (bind)
  (dolist (entry '(("map" "for-each" list)
                   ("vector-map" "vector-for-each" simple-vector)
                   ("string-map" "string-for-each" string)))
    (funcall bind (first entry) (sequence-operation (third entry) t))
    (funcall bind (second entry) (sequence-operation (third entry) nil)))
  (funcall bind "append" #'append)
  (funcall bind "list-ref" (lambda (xs i)
                             (let ((pair (nthcdr i xs)))
                               (unless (consp pair) (error "invalid list index"))
                               (car pair))))
  (funcall bind "list-tail" (lambda (xs i)
                              (dotimes (n i xs)
                                (unless (consp xs) (error "invalid list tail"))
                                (setf xs (cdr xs)))))
  (funcall bind "list-copy" (lambda (x) (if (consp x) (copy-list x) x)))
  (funcall bind "memq" (lambda (key xs) (identity-member key xs nil)))
  (funcall bind "memv" (lambda (key xs) (identity-member key xs t)))
  (funcall bind "assq" (lambda (key xs) (identity-assoc key xs nil)))
  (funcall bind "assv" (lambda (key xs) (identity-assoc key xs t)))
  (let ((equal (lambda (x y) (boolean-value (datum-equal x y)))))
    (funcall bind "member" (list-search nil equal))
    (funcall bind "assoc" (list-search t equal)))
  (dolist (name (append '("caar" "cadr" "cdar" "cddr") *cxr-names*))
    (funcall bind name (pair-selector name)))
  (funcall bind "length" #'length)
  (funcall bind "reverse" #'reverse)
  (funcall bind "null?" (lambda (x) (boolean-value (null x))))
  (funcall bind "pair?" (lambda (x) (boolean-value (consp x))))
  (funcall bind "set-cdr!" (lambda (x v) (rplacd x v) +unspecified+))
  (funcall bind "set-car!" (lambda (x v) (rplaca x v) +unspecified+))
  (funcall bind "make-list" (lambda (n &optional (x +unspecified+))
                              (make-list n :initial-element x)))
  (funcall bind "list-set!" (lambda (xs i v)
                              (setf (nth i xs) v) +unspecified+))
  (funcall bind "make-vector" (lambda (n &optional (x +unspecified+))
                                (make-array n :initial-element x)))
  (funcall bind "vector" #'vector)
  (funcall bind "vector-ref" #'svref)
  (funcall bind "vector-set!" (lambda (xs i v)
                                (setf (svref xs i) v) +unspecified+)))

(defun bytevector-p (x)
  (typep x '(simple-array (unsigned-byte 8) (*))))

;; Most data has no cycles. Compare it directly, following the cdr in a
;; loop and the car by recursion, within a budget of visits and of
;; nesting. Data that exhausts either may be cyclic or very deep, and
;; goes to the table below.
(defparameter *equal-visits* 2000000)
(defparameter *equal-nesting* 2000)

(defun datum-equal (x y)
  (let ((visits *equal-visits*))
    (labels ((same (a b nesting)
               (loop
                 (cond ((eql a b) (return t))
                       ((or (< (decf visits) 0) (> nesting *equal-nesting*))
                        (return :unknown))
                       ((consp a)
                        (unless (consp b) (return nil))
                        (let ((first (same (car a) (car b) (1+ nesting))))
                          (unless (eq first t) (return first)))
                        (setf a (cdr a) b (cdr b)))
                       ((bytevector-p a)
                        (return (and (bytevector-p b) (equalp a b))))
                       ((simple-vector-p a)
                        (unless (and (simple-vector-p b) (= (length a) (length b)))
                          (return nil))
                        (return
                          (dotimes (i (length a) t)
                            (let ((item (same (svref a i) (svref b i) (1+ nesting))))
                              (unless (eq item t) (return item))))))
                       (t (return (and (stringp a) (stringp b) (string= a b) t)))))))
      (let ((answer (same x y 0)))
        (if (eq answer :unknown) (datum-equal-graph x y) answer)))))

(defun datum-equal-graph (x y)
  ;; Remember pairs of subgraphs. A cycle can revisit one object with
  ;; a different counterpart. Keep unfinished comparisons off the native
  ;; stack, including when the input is a long list or nested vectors.
  (let ((seen (make-hash-table :test 'eq)) (pending nil))
    (flet ((known (a b)
             (or (member b (gethash a seen) :test #'eq)
                 (progn (push b (gethash a seen)) nil)))
           (schedule (a b)
             (unless (eql a b)
               (push a pending)
               (push b pending))))
      (schedule x y)
      (loop while pending do
        (let* ((b (pop pending)) (a (pop pending)))
          (cond ((consp a)
                 (unless (consp b) (return-from datum-equal-graph nil))
                 (unless (known a b)
                   (schedule (cdr a) (cdr b))
                   (schedule (car a) (car b))))
                ((bytevector-p a)
                 (unless (and (bytevector-p b) (equalp a b))
                   (return-from datum-equal-graph nil)))
                ((simple-vector-p a)
                 (unless (and (simple-vector-p b) (= (length a) (length b)))
                   (return-from datum-equal-graph nil))
                 (unless (known a b)
                   (loop for i downfrom (1- (length a)) to 0
                         do (schedule (svref a i) (svref b i)))))
                ((not (and (stringp a) (stringp b) (string= a b)))
                 (return-from datum-equal-graph nil)))))
      t)))

(defun copy-range (to at from &optional (start 0) (end (length from)))
  (unless (and (<= 0 start end (length from)) (<= 0 at (+ at (- end start)) (length to)))
    (error "invalid copy range"))
  (replace to from :start1 at :start2 start :end2 end)
  +unspecified+)

(defun convert-range (type)
  (lambda (seq &optional (start 0) end)
    (coerce (subseq seq start end) type)))

(defun vector-procedures (bind)
  (funcall bind "vector?" (lambda (x) (boolean-value (simple-vector-p x))))
  (funcall bind "vector-length" #'length)
  (funcall bind "vector->list" (convert-range 'list))
  (funcall bind "vector->string" (convert-range 'string))
  (funcall bind "list->vector" (lambda (xs) (coerce xs 'simple-vector)))
  (funcall bind "string->vector" (convert-range 'simple-vector))
  (funcall bind "vector-copy" (lambda (v &optional (start 0) end) (subseq v start end)))
  (funcall bind "vector-copy!" #'copy-range)
  (funcall bind "vector-append" (lambda (&rest args) (apply #'concatenate 'simple-vector args)))
  (funcall bind "vector-fill!" (lambda (v x &optional (start 0) end)
                                 (fill v x :start start :end end) +unspecified+))
  (funcall bind "bytevector?" (lambda (x) (boolean-value (bytevector-p x))))
  (funcall bind "make-bytevector" (lambda (n &optional (x 0))
                                    (make-array n :element-type '(unsigned-byte 8)
                                                :initial-element x)))
  (funcall bind "bytevector" (lambda (&rest bytes)
                               (make-array (length bytes) :element-type '(unsigned-byte 8)
                                           :initial-contents bytes)))
  (funcall bind "bytevector-length" #'length)
  (funcall bind "bytevector-u8-ref" (lambda (v i) (aref v i)))
  (funcall bind "bytevector-u8-set!" (lambda (v i x) (setf (aref v i) x) +unspecified+))
  (funcall bind "bytevector-copy" (lambda (v &optional (start 0) end) (subseq v start end)))
  (funcall bind "bytevector-copy!" #'copy-range)
  (funcall bind "bytevector-append" (lambda (&rest args)
                                      (apply #'concatenate '(vector (unsigned-byte 8)) args)))
  (funcall bind "utf8->string" (lambda (v &optional (start 0) end)
                                 (egcl-ports::octets-to-string v :start start :end end)))
  (funcall bind "string->utf8" (lambda (v &optional (start 0) end)
                                 (egcl-ports::string-to-octets v :start start :end end))))
