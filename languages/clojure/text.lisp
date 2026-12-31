;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun input-line (stream)
  ;; A blank line is the empty string. Only EOF before any input is nil.
  (with-output-to-string (out)
    (loop for ch = (read-char stream nil) for i from 0 do
      (case ch
        ((nil) (when (zerop i) (return-from input-line nil)) (return))
        (#\Newline (return))
        (#\Return
         (when (eql #\Newline (peek-char nil stream nil)) (read-char stream))
         (return))
        (t (write-char ch out))))))

(defun slurp-text (source)
  (flet ((contents (stream)
           (with-output-to-string (out)
             (loop for ch = (read-char stream nil) while ch do (write-char ch out)))))
    (cond ((stringp source)
           (with-open-file (in source :external-format :utf-8) (contents in)))
          ((and (streamp source) (input-stream-p source)) (contents source))
          (t (error "slurp expects a UTF-8 file name or input stream")))))

(defun sort-by-key (keyfn cmp-or-xs &optional (xs nil supplied))
  (let ((compare (if supplied (comparator cmp-or-xs) #'compare-values-in-order))
        (items (collect-items (if supplied xs cmp-or-xs))))
    (let ((ordered (stable-sort items (lambda (a b) (minusp (funcall compare a b)))
                                :key (call-target keyfn))))
      (reduce #'traversal-step (nreverse ordered) :initial-value :empty))))

(defun text-procedures (bind)
  (funcall bind "read-line" (lambda () (input-line (var-value (gethash "clojure.core/*in*" *vars*)))))
  (funcall bind "slurp" #'slurp-text)
  (funcall bind "set" (lambda (xs) (seq-reduce #'conj-one (set-literal) xs)))
  (funcall bind "partition-by"
           (lambda (fn &optional (xs nil supplied))
             (if supplied (lazy-partition-by fn xs) (partition-xf nil fn))))
  (funcall bind "remove"
           (lambda (pred &optional (xs nil supplied))
             (if supplied
                 (lazy-filter (lambda (x) (if (member (funcall (call-target pred) x) '(nil :false))
                                              :true :false))
                              xs)
                 (filter-xf pred nil))))
  (funcall bind "frequencies"
           (lambda (xs)
             (seq-reduce (lambda (counts x) (map-put counts x (1+ (lookup counts x 0))))
                         (map-literal) xs)))
  (funcall bind "sort-by" #'sort-by-key)
  (funcall bind "run!"
           (lambda (proc xs)
             (loop for s = (as-seq xs) then (seq-next s) while s
                   when (reduced-p (funcall (call-target proc) (seq-head s))) do (return))
             nil)))
