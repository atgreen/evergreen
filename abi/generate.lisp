;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; sbcl --script abi/generate.lisp OUTPUT-DIRECTORY
;;; $EGCL_HOST_LISP abi/generate.lisp -- OUTPUT-DIRECTORY
(in-package #:cl-user)

(defun constants (schema)
  (let ((output nil))
    (labels ((emit (name value)
               (assert (typep value '(unsigned-byte 32)))
               (assert (not (assoc name output :test #'string=)))
               (push (cons name value) output))
             (target (arch roles)
               (flet ((role (key) (cdr (assoc key roles)))
                      (key (suffix) (format nil "~A-~A" arch suffix)))
                 (let* ((regs (role 'registers))
                        (args (role 'args))
                        (results (role 'results))
                        (available (append args (role 'callable) (role 'temps)))
                        (all (append available (role 'count) (role 'transition)
                                     (role 'execution) (role 'frame) (role 'stack)
                                     (role 'status))))
                   (assert (= 6 (length args)))
                   (assert (= 3 (length results) (length (remove-duplicates results))))
                   (assert (subsetp results available))
                   (assert (= (length all) (length (remove-duplicates all))))
                   (assert (= (length regs) (length (remove-duplicates regs))))
                   (dolist (pair roles)
                     (unless (member (car pair) '(registers temps))
                       (let ((many (member (car pair) '(args results))))
                         (unless many (assert (= 2 (length pair))))
                         (loop for reg in (cdr pair) for n from 0
                               for suffix = (if many (format nil "~A-~D" (car pair) n)
                                                (car pair))
                               do (emit (key suffix)
                                        (if (eq reg 'carry) 255
                                            (position reg regs)))))))
                   (emit (key 'root-mask)
                         (loop for r in available sum (ash 1 (position r regs))))))))
      (loop for (name . values) in schema
            do (if (member name '(x64 arm64 s390x ppc64le)) (target name values)
                   (progn (assert (= 1 (length values)))
                          (emit (symbol-name name) (first values)))))
      (nreverse output))))

(defun check-operations (family rows)
  (let (codes names)
    (dolist (row rows)
      (destructuring-bind (name code arities result lock &rest effects) row
        (assert (and (keywordp name) (not (member name names))))
        (assert (and (typep code '(unsigned-byte 8)) (not (member code codes))))
        (push name names)
        (push code codes)
        (assert (and arities (every (lambda (n) (typep n '(integer 0 15))) arities)
                     (equal arities (remove-duplicates arities))))
        (assert (eq result :tagged))
        (assert (member lock (ecase family
                               (thread '(:team :none :heap :internal))
                               (atomic '(:published :barrier :none)))))
        (assert (and (subsetp effects '(:block :allocate :after :defer :reenter))
                     (equal effects (remove-duplicates effects))))
        (when (member :allocate effects) (assert (member lock '(:heap :internal))))
        (when (member :block effects) (assert (intersection effects '(:after :defer))))
        (when (member :after effects) (assert (not (member :defer effects))))
        (when (or (member :block effects) (member :reenter effects))
          (assert (not (eq lock :heap))))))))

(defun rust-operation-name (name)
  (substitute #\_ #\- (symbol-name name)))

(defun emit-operations (out file family rows)
  (cond
    ((string= file "abi.lisp")
     ;; Selectors are ordinary Lisp values until the argument is tagged.
     (dolist (row rows)
       (format out "(defconstant +~A-~A+ ~D)~%" family (first row) (second row)))
     (format out "(defparameter *~A-OPERATIONS* '(~%" family)
     (dolist (row rows) (format out "  ~S~%" row))
     (format out "))~%"))
    ((string= file "abi.rs")
     (format out "pub mod ~A_op {~%" (string-downcase (symbol-name family)))
     (dolist (row rows)
       (format out "    pub const ~A: usize = ~D;~%" (rust-operation-name (first row)) (* 2 (second row))))
     ;; Keep the hot path a single match. The input includes the selector.
     (format out "    pub fn accepts(op: usize, len: usize) -> bool {~%        match op {~%")
     (dolist (row rows)
       (let ((sizes (mapcar #'1+ (third row))))
         (format out "            ~A => " (rust-operation-name (first row)))
         (cond ((not (rest sizes)) (format out "len == ~D,~%" (first sizes)))
               ((loop for (left right) on sizes while right always (= right (1+ left)))
                (format out "(~D..=~D).contains(&len),~%" (first sizes) (car (last sizes))))
               (t (format out "matches!(len, ~{~D~^ | ~}),~%" sizes)))))
     (format out "            _ => false,~%        }~%    }~%")
     (when (eq family 'thread)
       (format out "    pub fn needs_heap(op: usize) -> bool {~%        matches!(op, ~{~A~^ | ~})~%    }~%"
               (loop for (name nil nil nil lock) in rows
                     when (eq lock :heap) collect (rust-operation-name name))))
     (format out "}~%"))))

(defun generate (dir)
  (let* ((*read-eval* nil)
         (schema (with-open-file (in (merge-pathnames "schema.sexp" *load-truename*))
                   (prog1 (read in) (assert (eq :end (read in nil :end))))))
         (operations (remove-if-not (lambda (row) (eq (car row) 'operations)) schema))
         (items (constants (remove 'operations schema :key #'first))))
    (assert (equal (mapcar #'second operations) '(thread atomic)))
    (loop for (nil family . rows) in operations do (check-operations family rows))
    (dolist (file '("abi.rs" "abi.lisp" "abi.h" "abi.inc"))
      (with-open-file (out (format nil "~A/~A" dir file)
                           :direction :output :if-exists :supersede)
        (when (string= file "abi.lisp")
          (format out "(defpackage #:egcl.abi (:use #:cl))~%(in-package #:egcl.abi)~%")
          ;; The architecture a cold image's resident compiler targets.
          ;; A cross build sets it after loading this file.
          (format out "(defvar *target-architecture* :x86-64)~%")
          ;; :ANDROID for a bionic runtime, which also keeps :LINUX.
          (format out "(defvar *target-os* :linux)~%"))
        (loop for (name . value) in items
              for id = (substitute #\_ #\- name)
              do (cond ((string= file "abi.lisp")
                        (format out "(defconstant +~A+ ~D)~%" name value))
                       ((string= file "abi.rs")
                        (format out "pub const ~A: u32 = ~D;~%" id value))
                       ((string= file "abi.inc")
                        (format out ".equ EGCL_~A, ~D~%" id value))
                       (t (format out "#define EGCL_~A ~D~%" id value))))
        (loop for (nil family . rows) in operations do (emit-operations out file family rows))))))

;; EGCL binds its script arguments in the top-level environment only.
(generate #+sbcl (second sb-ext:*posix-argv*)
          #+egcl-host (first cl-user::*command-line-args*))
