;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Workers inherit dynamic bindings but have no compiler Var table.
(defvar *in-var* (list nil "clojure.core/*in*" (map-literal (keyword-name "dynamic") :true)))

(defun current-input ()
  (var-value *in-var*))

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

(defun text-reader (source &rest options)
  (text-options options)
  (cond ((stringp source) (open source :external-format :utf-8))
        ((and (streamp source) (input-stream-p source)) source)
        (t (error "expected a UTF-8 file name or input stream"))))

(defun text-writer (path &rest options)
  (let* ((args (text-options options))
         (append-p (lookup args (keyword-name "append"))))
    (if (and (streamp path) (output-stream-p path)) path
        (open (require-text path) :external-format :utf-8
              :direction :output :if-does-not-exist :create
              :if-exists (if (member append-p '(nil :false)) :supersede :append)))))

(defun close-resource (resource)
  (cond ((net-listener-p resource) (close-listener resource))
        ((not (streamp resource))
         (funcall (method-function *closeable-protocol* "close") resource))
        ((or (eq resource *standard-output*) (eq resource *error-output*))
         (finish-output resource))
        ((not (eq resource *standard-input*)) (close resource)))
  nil)

(defun slurp-text (source &rest options)
  (let ((in (apply #'text-reader source options)))
    (unwind-protect
         (with-output-to-string (out)
           (loop for ch = (read-char in nil) while ch do (write-char ch out)))
      (close-resource in))))

(defun spit-text (path content &rest options)
  (let ((out (apply #'text-writer path options)))
    (unwind-protect (write-string (str content) out)
      (close-resource out)))
  nil)

(defun line-sequence (stream)
  ;; Read the head immediately. The tail keeps the same stream even if
  ;; the caller changes the binding of *in* before asking for more.
  (let ((line (input-line stream)))
    (when line
      (seq-pair line (deferred (lambda () (line-sequence stream)))))))

(defun io-procedures (bind)
  (funcall bind "reader" #'text-reader)
  (funcall bind "writer" #'text-writer)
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
  (funcall bind "line-seq" #'line-sequence)
  (funcall bind "read-line" (lambda () (input-line (current-input))))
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
