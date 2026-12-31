;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun read-edn-tag (in where)
  (let ((first (take in)) (options (source-options in)))
    (unless (and first (alpha-char-p first)) (error "~A: invalid EDN tag" where))
    (let* ((tag (clojure-name (token-text in first)))
           (reader (lookup (lookup options (keyword-name "readers")) tag))
           (default (lookup options (keyword-name "default")))
           (item (or (read-form in) (error "~A: missing tagged value" where))))
      (form (cond (reader (funcall (call-target reader) (quoted-data item)))
                  ((equal (symbol-name tag) "uuid") (uuid-literal (quoted-data item)))
                  ((equal (symbol-name tag) "inst") (instant-literal (quoted-data item)))
                  (default (funcall (call-target default) tag (quoted-data item)))
                  (t (error "~A: no EDN reader for ~A" where (symbol-name tag))))
            where))))

(defun edn-value (stream options required)
  ;; Parse one form without compiling it. Lists remain data and only
  ;; handlers explicitly supplied by the caller can process custom tags.
  (let* ((in (make-source :stream stream :name "<edn>" :edn-p t :options options))
         (node (read-form in))
         (eof (has-entry options (keyword-name "eof"))))
    (cond (node (quoted-data node))
          (eof (cdr eof))
          (required (error "end of EDN input")))))

(defun edn-read-string (options-or-text &optional (text nil supplied))
  (let ((value (if supplied text options-or-text)))
    (when value
      (unless (stringp value) (error "expected an EDN string"))
      (when (and supplied (not (and (pmap-p options-or-text) (not (pmap-set-p options-or-text)))))
        (error "expected an EDN options map"))
      (with-input-from-string (in value)
        (edn-value in (when supplied options-or-text) supplied)))))

(defun edn-read (&optional (options-or-stream (var-value (gethash "clojure.core/*in*" *vars*)))
                           (stream nil supplied))
  (edn-value (if supplied stream options-or-stream) (when supplied options-or-stream) t))

(defun edn-procedures (bind)
  (funcall bind "read" #'edn-read)
  (funcall bind "read-string" #'edn-read-string))
