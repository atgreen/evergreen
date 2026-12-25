;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :py
  (:use :cl)
  (:shadow :import :typep :call-method)
  (:export :exec :import :resolve :call :call-method :getattr :str :typep
           :object :objectp :release :exception :exception-kind :exception-text))
(in-package :py)
(defstruct (object (:constructor %object (id)) (:predicate objectp) (:copier nil))
  id)
(define-condition exception (error)
  ((kind :initarg :kind :reader exception-kind)
   (text :initarg :text :reader exception-text))
  (:report (lambda (c s) (format s "~A: ~A" (exception-kind c) (exception-text c)))))
(defun %fail (control &rest args)
  (error 'exception :kind "BridgeError" :text (apply #'format nil control args)))

;;; CPython is loaded through EGCL-FFI and embedded in this process. Each
;;; request takes the GIL, calls bridge.py's REQUEST with a memoryview over
;;; the request buffer and releases the GIL. Everything else happens in
;;; Python. The optional shim (make -C lib/egcl-python) does those steps in
;;; one foreign call; without it Lisp makes the C API calls itself.
(defparameter *source*
  (uiop:read-file-string (asdf:system-relative-pathname "egcl-python" "bridge.py")))
(defparameter *probe* "import os, sys, sysconfig
v = sysconfig.get_config_var
names = [v('LDLIBRARY') or '', v('INSTSONAME') or '']
dirs = [v('LIBDIR') or '', os.path.join(v('LIBDIR') or '', v('MULTIARCH') or ''), v('LIBPL') or '']
found = [os.path.join(d, n) for n in names for d in dirs if n.endswith(tuple(['.so', '.dylib'])) or '.so.' in n]
found = [f for f in found if os.path.exists(f)]
print(found[0] if found else '')
for p in sys.path:
    if p: print(p)")

(defvar *lock* (egcl-thread:make-mutex :name "egcl-python"))
(defvar *api* nil "C API entry points by name, as raw addresses.")
(defvar *dispatch* nil "Address of bridge.py's REQUEST function.")
(defvar *none* nil "Address of Py_None, which needs no reference count.")
(defvar *views* (make-hash-table) "Buffer address to (capacity . memoryview address).")
(defvar *views-lock* (egcl-thread:make-mutex :name "egcl-python views"))
(defvar *shim* nil "Raw address of the shim's egcl_py_request, when it is built.")
(defparameter *default-shim*
  (namestring (asdf:system-relative-pathname "egcl-python" "build/libegcl_python.so")))
(pushnew (lambda () (setf *api* nil *dispatch* nil *none* nil *shim* nil) (clrhash *views*))
         egcl-ext:*init-hooks*)

(defun %discover ()
  "Return libpython's path and the interpreter's sys.path, or NIL for the path."
  (let ((library (egcl-ext:getenv "EGCL_PYTHON_LIBRARY")))
    (if library
        (values library nil)
        (let* ((python (or (egcl-ext:getenv "EGCL_PYTHON") "python3"))
               (lines (handler-case
                          (uiop:split-string (uiop:run-program (list python "-c" *probe*) :output :string)
                                             :separator '(#\Newline))
                        (error (e) (%fail "Cannot run ~A to find libpython (set EGCL_PYTHON or EGCL_PYTHON_LIBRARY): ~A" python e)))))
          (when (zerop (length (first lines)))
            (%fail "~A has no shared libpython; set EGCL_PYTHON_LIBRARY" python))
          (values (first lines) (remove "" (rest lines) :test #'string=))))))

(defun %api (name) (or (getf *api* name) (%fail "Python is not initialized")))
(defun %c (name result types &rest args)
  (egcl-ffi:foreign-call (%api name) result types args))
(defmacro %with-c-string ((pointer string) &body body)
  (let ((octets (gensym)) (buffer (gensym)))
    `(let* ((,octets (egcl-ext:string-to-octets ,string :null-terminate t))
            (,buffer (egcl-ffi:make-shareable-byte-vector (length ,octets))))
       (replace ,buffer ,octets)
       (egcl-ffi:with-pointer-to-vector-data (,pointer ,buffer) ,@body))))
(defmacro %with-gil (&body body)
  (let ((state (gensym)))
    `(let ((,state (%c :ensure :int nil)))
       (unwind-protect (progn ,@body) (%c :release :void '(:int) ,state)))))
(defun %check (pointer what)
  (when (egcl-ffi:null-pointer-p pointer)
    (%c :print :void nil)                ; reports and clears the Python error
    (%fail "~A failed; see the Python traceback above" what))
  pointer)

(defun %start ()
  (multiple-value-bind (path sys-path) (%discover)
    (let ((library (handler-case (egcl-ffi:load-foreign-library path)
                     (error (e) (%fail "Cannot load ~A: ~A" path e)))))
      (flet ((entry (symbol)
               (egcl-ffi:make-pointer
                (egcl-ffi:pointer-address (egcl-ffi:foreign-symbol-pointer symbol library)))))
        (setf *api* (loop for (key symbol) on '(:initialized "Py_IsInitialized" :initialize "Py_InitializeEx"
                                                :save "PyEval_SaveThread" :ensure "PyGILState_Ensure"
                                                :release "PyGILState_Release" :module "PyModule_New"
                                                :dict "PyModule_GetDict" :run "PyRun_String"
                                                :item "PyDict_GetItemString" :view "PyMemoryView_FromMemory"
                                                :call "PyObject_CallOneArg" :decref "Py_DecRef"
                                                :print "PyErr_Print")
                          by #'cddr
                          nconc (list key (entry symbol)))
              *none* (egcl-ffi:pointer-address (entry "_Py_NoneStruct")))))
    (when (zerop (%c :initialized :int nil))
      ;; Leave signals to Lisp, then release the GIL the new thread state holds.
      (%c :initialize :void '(:int) 0)
      (%c :save :pointer nil))
    (setf *dispatch*
          (%with-gil
            (let* ((module (%check (%with-c-string (name "egcl_bridge")
                                     (%c :module :pointer '(:pointer) name))
                                   "Creating the bridge module"))
                   (dict (%c :dict :pointer '(:pointer) module)))
              (%c :decref :void '(:pointer)
                  (%check (%with-c-string (code *source*)
                            (%c :run :pointer '(:pointer :int :pointer :pointer) code 257 dict dict))
                          "Loading bridge.py"))
              ;; The module is never released, so its REQUEST stays alive.
              (egcl-ffi:pointer-address
               (%check (%with-c-string (key "request") (%c :item :pointer '(:pointer :pointer) dict key))
                       "Finding REQUEST")))))
    (let ((shim (or (egcl-ext:getenv "EGCL_PYTHON_SHIM") *default-shim*)))
      (when (probe-file shim)
        (let ((library (egcl-ffi:load-foreign-library shim)))
          (egcl-ffi:foreign-call (egcl-ffi:foreign-symbol-pointer "egcl_py_setup" library)
                                 :void '(:int64) (list *dispatch*))
          (setf *shim* (egcl-ffi:make-pointer
                        (egcl-ffi:pointer-address (egcl-ffi:foreign-symbol-pointer "egcl_py_request" library)))))))
    (when sys-path (apply #'%request 12 (mapcar #'%encode sys-path)))))
(defun %ensure ()
  (or *dispatch* (egcl-thread:with-mutex (*lock*) (or *dispatch* (%start)))))

(defun %view (pointer capacity)
  "A memoryview over the buffer at POINTER. Pooled buffers keep theirs."
  (let* ((address (egcl-ffi:pointer-address pointer))
         (known (egcl-thread:with-mutex (*views-lock*) (gethash address *views*))))
    (if (and known (= (car known) capacity))
        (values (cdr known) t)
        (let ((view (egcl-ffi:pointer-address
                     (%check (%c :view :pointer '(:pointer :int64 :int) pointer capacity #x200)
                             "Creating a memoryview"))))
          (if (> capacity 4096)
              (values view nil)
              (egcl-thread:with-mutex (*views-lock*)
                (let ((old (gethash address *views*)))
                  (when old (%c :decref :void '(:int64) (cdr old))))
                (setf (gethash address *views*) (cons capacity view))
                (values view t)))))))
(defun %send (pointer)
  (if *shim* (%send-shim pointer) (%send-direct pointer)))
(defun %send-shim (pointer)
  (let ((n (egcl-ffi:foreign-call *shim* :int64 '(:pointer) (list pointer))))
    (cond ((plusp n) (values n 8))
          ((= n (- (ash 1 63))) (%fail "The Python bridge failed; see the Python traceback above"))
          (t n))))
(defun %send-direct (pointer)
  (let ((capacity (egcl-ffi:mem-ref pointer :uint32 0)))
    (%with-gil
      (multiple-value-bind (view kept) (%view pointer capacity)
        (unwind-protect
             (let ((result (%check (%c :call :pointer '(:int64 :int64) *dispatch* view) "The Python bridge")))
               (unless (= (egcl-ffi:pointer-address result) *none*)
                 (%c :decref :void '(:pointer) result)))
          (unless kept (%c :decref :void '(:int64) view)))))
    (let ((n (egcl-ffi:mem-ref pointer :int64 0)))
      (if (plusp n) (values n 8) n))))
(defun %take (pointer)
  (setf (egcl-ffi:mem-ref pointer :unsigned-char 4) 11)
  (%send pointer))

(defun %decode (reader)
  (multiple-value-bind (tag payload) (egcl-wire:read-field reader)
    (flet ((text () (egcl-ext:octets-to-string payload)))
      (case tag
        (#\N nil) (#\T t) (#\S (text))
        ((#\I #\D) payload)
        (#\B (values (parse-integer (text))))
        (#\O payload)
        (#\H (%object payload))
        (#\E (let* ((value (text)) (split (position #\Newline value)))
               (error 'exception :kind (if split (subseq value 0 split) "BridgeError")
                                 :text (if split (subseq value (1+ split)) value))))
        (otherwise (%fail "Invalid Python reply tag ~S" tag))))))
(defun %encode (x)
  (cond ((null x) '(#\N)) ((eq x t) '(#\T))
        ((stringp x) (cons #\S x))
        ((cl:typep x '(signed-byte 64)) (cons #\I x))
        ((integerp x) (cons #\B (format nil "~D" x)))
        ((floatp x) (cons #\D x))
        ((cl:typep x '(vector (unsigned-byte 8))) (cons #\O x))
        ((and (objectp x) (object-id x)) (cons #\H (object-id x)))
        ((objectp x) (%fail "Python object ~S was released" x))
        (t (%fail "Invalid Python argument ~S" x))))
(defun %arguments (args)
  "Encode ARGS, turning each :KEYWORD VALUE pair into a Python keyword argument."
  (loop while args
        collect (let ((x (pop args)))
                  (if (keywordp x)
                      (if args
                          (list* #\K (cons #\S (substitute #\_ #\- (string-downcase (symbol-name x))))
                                 (%encode (pop args)))
                          (%fail "Keyword argument ~S has no value" x))
                      (%encode x)))))
(defun %request (op &rest items)
  (%ensure)
  (handler-case (egcl-wire:exchange #'%send #'%take op items #'%decode)
    (egcl-wire:bridge-failure (e) (%fail "~A" e))))

(defun exec (code) (%request 1 (%encode code)))
(defun import (name) (%request 2 (%encode name)))
(defun resolve (name) (%request 3 (%encode name)))
(defun call (fn &rest args)
  "Call FN, a dotted name or Python object. :NAME VALUE pairs in ARGS become
keyword arguments, with dashes as underscores."
  (apply #'%request 4 (%encode fn) (%arguments args)))
(defun call-method (obj name &rest args) (apply #'%request 5 (%encode obj) (%encode name) (%arguments args)))
(defun getattr (obj name) (%request 6 (%encode obj) (%encode name)))
(defun (setf getattr) (value obj name) (%request 7 (%encode obj) (%encode name) (%encode value)) value)
(defun str (obj) (%request 8 (%encode obj)))
(defun typep (obj class) (%request 9 (%encode obj) (%encode class)))
(defun release (obj)
  (when (object-id obj)
    (%request 10 (cons #\H (object-id obj)))
    (setf (object-id obj) nil)))
