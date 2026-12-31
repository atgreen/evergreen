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

(defun text-options (options)
  (let* ((args (build-map options nil))
         (encoding (lookup args (keyword-name "encoding"))))
    (unless (or (null encoding)
                (and (stringp encoding) (member encoding '("UTF-8" "UTF8") :test #'string-equal)))
      (error "only UTF-8 text encoding is supported"))
    args))

(defun slurp-text (source &rest options)
  (text-options options)
  (flet ((contents (stream)
           (with-output-to-string (out)
             (loop for ch = (read-char stream nil) while ch do (write-char ch out)))))
    (cond ((stringp source)
           (with-open-file (in source :external-format :utf-8) (contents in)))
          ((and (streamp source) (input-stream-p source))
           (unwind-protect (contents source)
             (unless (eq source *standard-input*) (close source))))
          (t (error "slurp expects a UTF-8 file name or input stream")))))

(defun spit-text (path content &rest options)
  (let* ((args (text-options options))
         (append-p (lookup args (keyword-name "append"))))
    (with-open-file (out (require-text path) :external-format :utf-8
                         :direction :output :if-does-not-exist :create
                         :if-exists (if (member append-p '(nil :false)) :supersede :append))
      (write-string (str content) out)))
  nil)

(defun io-procedures (bind)
  (funcall bind "delete-file"
           (lambda (path &optional silently)
             (handler-case (delete-file (require-text path))
               (file-error (condition)
                 (when (member silently '(nil :false)) (error condition))))
             :true)))

(defun sort-by-key (keyfn cmp-or-xs &optional (xs nil supplied))
  (let ((compare (if supplied (comparator cmp-or-xs) #'compare-values-in-order))
        (items (collect-items (if supplied xs cmp-or-xs))))
    (let ((ordered (stable-sort items (lambda (a b) (minusp (funcall compare a b)))
                                :key (call-target keyfn))))
      (reduce #'traversal-step (nreverse ordered) :initial-value :empty))))

(defun text-procedures (bind)
  (funcall bind "read-line" (lambda () (input-line (var-value (gethash "clojure.core/*in*" *vars*)))))
  (funcall bind "slurp" #'slurp-text)
  (funcall bind "spit" #'spit-text)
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
