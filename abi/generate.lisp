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

(defun generate (dir)
  (let* ((*read-eval* nil)
         (items (with-open-file (in (merge-pathnames "schema.sexp" *load-truename*))
                  (prog1 (constants (read in)) (assert (eq :end (read in nil :end)))))))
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
                       (t (format out "#define EGCL_~A ~D~%" id value))))))))

;; EGCL binds its script arguments in the top-level environment only.
(generate #+sbcl (second sb-ext:*posix-argv*)
          #+egcl-host (first cl-user::*command-line-args*))
