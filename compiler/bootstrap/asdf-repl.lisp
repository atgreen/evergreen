;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)

(defun checkout-source-registry ()
  ;; The checkout binary can find its sibling ports even when launched
  ;; elsewhere. Never search an arbitrary current directory for code.
  (let* ((exe (ignore-errors (truename "/proc/self/exe")))
         (dir (and exe (pathname-directory exe))))
    (when (and dir (equal (last dir 2) '("target" "release")))
      (let* ((root (make-pathname :directory (butlast dir 2)))
             (ports (merge-pathnames "build/babel-ports/ocicl/" root)))
        (when (probe-file ports)
          ;; Appending preserves ASDF's :IGNORE-INHERITED-CONFIGURATION.
          (setf asdf:*default-source-registries*
                (append asdf:*default-source-registries*
                        (list (list :source-registry (list :tree ports)
                                    :inherit-configuration)))))))))

(defun asdf-repl-error (condition)
  (when (typep condition 'asdf:missing-component)
    (format nil "ASDF could not find component ~S. Check CL_SOURCE_REGISTRY."
            (asdf/find-component:missing-requires condition))))

(defun start-asdf-repl (&optional step)
  ;; The owner can resume this same session after a compilation boundary.
  (unless (eql step 2)
    (setf *package* (find-package :cl-user)
          *default-pathname-defaults* (uiop:getcwd))
    #-windows (checkout-source-registry))
  (egcl-ext::%resident-repl #'asdf-repl-error step))

;;; Built-in modules. REQUIRE finds them in *MODULES*, and ASDF's
;;; :DEPENDS-ON finds them as preloaded systems.
(defparameter *builtin-modules*
  '("EGCL-EXT" "EGCL-THREAD" "EGCL-FIBER" "EGCL-MOP" "EGCL-MOP-PROTOCOL"
    "EGCL-GRAY-STREAMS" "EGCL-FFI" #-windows "EGCL-POSIX" #-windows "EGCL-SOCKETS" "EGCL-CLTL2"
    "EGCL-MACROEXPAND-ALL" "EGCL-CONCURRENCY"))

(defun provide-builtin-modules ()
  (dolist (name *builtin-modules*)
    (when (find-package name)
      (provide name)
      (asdf:register-preloaded-system (string-downcase name)))))

(defun main ()
  (assert (string= (asdf:asdf-version) "3.3.7"))
  (provide-builtin-modules)
  ;; Keep the lambda lists of the bundled ports, not their build paths.
  (funcall (find-symbol "CLEAR-DEFINITION-SOURCES" "EGCL-EXT"))
  (egcl-ext:save-lisp-and-die "egcl-asdf" :application t :executable t
                             :toplevel #'start-asdf-repl))
