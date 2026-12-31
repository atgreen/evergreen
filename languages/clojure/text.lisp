;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun slurp-text (source)
  (flet ((contents (stream)
           (with-output-to-string (out)
             (loop for ch = (read-char stream nil) while ch do (write-char ch out)))))
    (cond ((stringp source)
           (with-open-file (in source :external-format :utf-8) (contents in)))
          ((and (streamp source) (input-stream-p source)) (contents source))
          (t (error "slurp expects a UTF-8 file name or input stream")))))

(defun ordered-before (a b)
  (cond ((value-equal a b) nil)
        ((null a) t)
        ((null b) nil)
        ((and (realp a) (realp b)) (< a b))
        ((and (stringp a) (stringp b)) (string< a b))
        ((and (characterp a) (characterp b)) (char< a b))
        ((and (member a '(:true :false)) (member b '(:true :false))) (eq a :false))
        (t (error "sort-by needs comparable keys or a custom comparator"))))

(defun sort-by-key (keyfn cmp-or-xs &optional (xs nil supplied))
  (let ((compare (when supplied (call-target cmp-or-xs)))
        (items (collect-items (if supplied xs cmp-or-xs))))
    (flet ((before (a b)
             (if compare
                 (let ((result (funcall compare a b)))
                   (if (realp result) (minusp result) (not (member result '(nil :false)))))
                 (ordered-before a b))))
      (persistent-list (stable-sort items #'before :key (call-target keyfn))))))

(defun text-procedures (bind)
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
