;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A macro may put a hash table into its expansion (eg2-4hmg). Its keys
;;; may be any interned symbols, from any packages, as cl-environments'
;;; walker uses lambda-list keywords, both at the REPL and from a
;;; compiled file. Compared with SBCL.
(progn (defmacro lt-table (test &rest keys)
         (let ((h (make-hash-table :test test)))
           (loop for k in keys for i from 0 do (setf (gethash k h) i))
           `',h))
       (defun lt-rows (h)
         (sort (loop for k being the hash-keys of h using (hash-value v) collect (list v k)) #'< :key #'first))
       t)
(lt-rows (lt-table eq &optional &rest &key &aux))
(lt-rows (lt-table eql :a b car nil t))
(list (hash-table-test (lt-table equal x y)) (lt-rows (lt-table equal x y)))
(lt-rows (lt-table equalp :k q))
(let ((path (merge-pathnames "egcl-literal-symbol-tables-test.lisp")))
  (with-open-file (out path :direction :output :if-exists :supersede)
    (write-string "(defun lt-file-cl () (lt-table eq &optional &rest &key &aux &body))
(defun lt-file-mixed () (lt-table eql :z :a zz aa car nil t))
(defun lt-file-keys () (lt-table eq :only :keywords :here))
(defun lt-file-empty () (lt-table eq))" out))
  (load (compile-file path :verbose nil :print nil))
  (prog1 (list (lt-rows (lt-file-cl)) (lt-rows (lt-file-mixed)) (lt-rows (lt-file-keys))
               (hash-table-count (lt-file-empty)) (eq (lt-file-cl) (lt-file-cl))
               (gethash '&key (lt-file-cl)) (gethash 'car (lt-file-mixed)))
    (delete-file path)
    (delete-file (compile-file-pathname path))))
