;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;;
;;; LOAD-OP records each source file under the path the application opens.
;;; ASDF tracks the selected build inputs, and a fresh Lisp session loads
;;; them again before the application is saved.

(defpackage :egcl-embed-asdf
  (:use :cl)
  (:export #:embedded-file #:embedded-tree
           #:embedded-path #:embedded-source #:embedded-only
           #:embedded-files-of))
(in-package :egcl-embed-asdf)

(defclass embedded-file (asdf:static-file)
  ((path :initarg :path :initform nil :reader embedded-path
         :documentation "The absolute path the application opens at run time.")
   (source :initarg :source :initform nil :reader embedded-source
           :documentation "The build-host file to read; default the same path."))
  (:documentation "One build-host file carried in the image at :path."))

(defclass embedded-tree (asdf:static-file)
  ((path :initarg :path :initform nil :reader embedded-path
         :documentation "The absolute directory the application reads at run time.")
   (source :initarg :source :initform nil :reader embedded-source
           :documentation "The build-host directory to read; default the same path.")
   (only :initarg :only :initform nil :reader embedded-only
         :documentation "Wild relative pathnames; when given, only matching files are carried."))
  (:documentation "The files under a build-host directory, carried in the image under :path."))

;; The keyword forms (:embedded-file ...) and (:embedded-tree ...) resolve
;; through the ASDF package, the way cffi-grovel's component types do.
(defclass asdf::embedded-file (embedded-file) ())
(defclass asdf::embedded-tree (embedded-tree) ())

(defun required-path (component)
  (let ((path (embedded-path component)))
    (unless (and path (uiop:absolute-pathname-p path) (not (wild-pathname-p path)))
      (error "~A: :path must be an absolute, non-wild pathname"
             (asdf:component-name component)))
    (namestring path)))

(defun source-of (component)
  "The build-host file or directory to read, as a namestring: :source, else
the run-time path, resolved against the system's directory when relative."
  (let ((source (or (embedded-source component) (required-path component))))
    (namestring (merge-pathnames source (asdf:component-pathname (asdf:component-parent component))))))

;; The component's own pathname is its source, so ASDF's input-file stamps and
;; "missing input" checks apply to the build-host file.
(defmethod asdf:component-pathname ((c embedded-file))
  (pathname (source-of c)))

(defmethod asdf:component-pathname ((c embedded-tree))
  (uiop:ensure-directory-pathname (source-of c)))

(defun embedded-files-of (tree)
  "The build-host files an embedded-tree carries, as absolute pathnames."
  (let* ((root (asdf:component-pathname tree))
         (patterns (mapcar (lambda (pattern) (merge-pathnames pattern root))
                           (embedded-only tree))))
    (unless (uiop:directory-exists-p root)
      (error "~A: no directory at ~A to embed" (asdf:component-name tree) root))
    ;; Preserve aliases such as zoneinfo/UTC. EGCL's recursive directory
    ;; walk checks canonical directories for cycles even in this mode.
    (loop for file in (directory (merge-pathnames "**/*.*" root) :resolve-symlinks nil)
          when (and (not (uiop:directory-pathname-p file))
                    (or (null patterns)
                        (some (lambda (pattern) (pathname-match-p file pattern)) patterns)))
            collect file)))

(defmethod asdf:input-files ((o asdf:load-op) (c embedded-file))
  (list (asdf:component-pathname c)))

(defmethod asdf:input-files ((o asdf:load-op) (c embedded-tree))
  (embedded-files-of c))

(defmethod asdf:perform ((o asdf:load-op) (c embedded-file))
  (egcl-ext:embed-file (required-path c) (source-of c))
  nil)

(defmethod asdf:perform ((o asdf:load-op) (c embedded-tree))
  (let* ((root (asdf:component-pathname c))
         (target (uiop:ensure-directory-pathname (required-path c)))
         (files (asdf:input-files o c)))
    (dolist (file files)
      (let ((relative (uiop:enough-pathname file root)))
        (egcl-ext:embed-file (namestring (merge-pathnames relative target))
                             (namestring file))))
    nil))
