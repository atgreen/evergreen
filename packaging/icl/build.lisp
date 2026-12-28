;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Build ICL as one image for web browsers.

;;; build.sh runs this in Evergreen Common Lisp for wasm64. ICL_SOURCE
;;; is ICL's directory, ICL_WEB_IMAGE the image to write and ICL_WEB_PAGE the HTML.

(defpackage #:icl-build (:use #:cl))
(in-package #:icl-build)

(defvar *web* (make-pathname :name nil :type nil :defaults *load-truename*))
(defvar *root* (truename (uiop:ensure-directory-pathname (uiop:getenv "ICL_SOURCE"))))

(push :tuition-single-threaded *features*)

(let ((log (make-broadcast-stream)))
  (flet ((build (directory &rest names)
           (dolist (name names)
             (let* ((source (merge-pathnames (concatenate 'string name ".lisp") directory))
                    (output (uiop:tmpize-pathname
                             (merge-pathnames (substitute #\- #\/ name)
                                              (uiop:ensure-directory-pathname
                                               (or (uiop:getenv "ICL_WEB_TEMP") "/tmp/")))))
                    (start (get-internal-real-time)))
               (let ((*standard-output* log))
                 (load (compile-file source :output-file output)))
               (ignore-errors (delete-file output))
               (when (uiop:getenv "ICL_WEB_VERBOSE")
                 (format t "~&; ~A ~,1F s~%" name
                         (/ (- (get-internal-real-time) start)
                            internal-time-units-per-second 1.0)))))))
    (asdf:initialize-source-registry
     `(:source-registry (:tree ,(uiop:getenv "ICL_WEB_PATCHED"))
                        (:tree ,(namestring (merge-pathnames "ocicl/" *root*)))
                        (:tree ,(namestring (merge-pathnames "3rd-party/cl-sanitize-html/" *root*)))
                        :ignore-inherited-configuration))
    (build *web* "stand-ins" "slynk" "lisp-stat")
    (mapc #'asdf:register-immutable-system
          '("trivial-gray-streams" "closer-mop" "flexi-streams" "version-string"
            "bordeaux-threads" "float-features" "cffi" "cephes" "dexador" "drakma" "duologue"))
    (handler-bind ((warning #'muffle-warning))
      ;; Lisp-Stat sets the printer's variables. data-frame needs local-time,
      ;; and does not say so.
      (let ((*print-pretty* *print-pretty*) (*print-lines* *print-lines*))
        (mapc (lambda (system) (let ((*standard-output* log)) (asdf:load-system system)))
              '("alexandria" "split-sequence" "cl-base64" "cl-ppcre" "com.inuoe.jzon" "tuition"
                "sanitize-html" "local-time" "lisp-stat"))))
    (with-open-file (list (uiop:getenv "ICL_WEB_LIBRARIES") :direction :output :if-exists :supersede)
      (dolist (directory (remove-duplicates
                          (loop for name in (asdf:already-loaded-systems)
                                for directory = (asdf:system-source-directory name)
                                when directory collect (namestring directory))
                          :test #'string=))
        (write-line directory list)))
    ;; The page has no sources, so ASDF must not look for them.
    (mapc #'asdf:register-immutable-system (asdf:already-loaded-systems))
    (build (merge-pathnames "src/" *root*) "package" "specials")
    ;; ICL sends these three to its backend as text. Here they are in the image.
    (build (merge-pathnames "vendor/" *root*)
           "cl-arrow-bundle" "icl-arrow-adapter" "icl-sql-adaptors")
    (eval (read-from-string
           "(progn (defvar icl::*cl-arrow-bundle-source* nil)
                   (defvar icl::*icl-arrow-adapter-source* nil)
                   (defvar icl::*default-lisp* :egcl)
                   (defvar icl::*current-lisp* :egcl)
                   (defvar icl::*lisp-implementations* nil)
                   (defvar icl::*icl-sql-adaptor-source* nil))"))
    ;; One unit, so that a call to a later file gives no warning.
    (with-compilation-unit ()
      (build (merge-pathnames "src/" *root*)
             "themes" "terminal-posix" "terminal-common" "buffer" "paredit" "indent" "completion"
             "inspector-nav" "inspector" "debugger" "editor" "input" "slynk-client"
             "output" "highlight" "eval" "notebook" "commands/registry" "commands/core"
             "commands/sql"
             "browser" "browser-query" "browser-websocket" "browser-ui" "repl")
      (build *web* "glue"))))

;; The page is ICL's own. build.sh adapts it.
(with-open-file (page (uiop:getenv "ICL_WEB_PAGE") :direction :output :if-exists :supersede)
  (write-string (funcall (intern "BROWSER-HTML" "ICL")) page))

(in-package #:cl-user)
(delete-package '#:icl-build)

(egcl-ext:save-lisp-and-die (uiop:getenv "ICL_WEB_IMAGE")
                            :executable t :application t :toplevel (intern "MAIN" "ICL"))
