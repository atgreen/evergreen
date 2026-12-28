;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Calls to JavaScript, on WebAssembly only. EGCL-PRIM:FOREIGN-OPERATION
;;;; 28 passes one string to the host (runtime/wasm/javascript.mjs) and
;;;; answers another. A string is a sequence of items: a kind character, a
;;;; decimal length, a colon and that much text. The first item of a request
;;;; is a string that names the operation.
;;;;
;;;; JavaScript here is that of the worker that runs Lisp. It has no
;;;; document, and it returns to its event loop only when Lisp ends, so a
;;;; promise never settles while Lisp waits.
(defpackage #:egcl-js
  (:use #:cl)
  (:export #:js-object #:js-error #:js-error-object #:js-eval #:js-call #:js-invoke #:js-new
           #:js-ref #:js-type #:js-string #:js-octets #:js-typed-array #:js-replace
           #:js-function #:js-release))
(in-package #:egcl-js)

;; References are numbers in the host's table. They die with the process.
(defvar *session* (list nil))
(defstruct (js-object (:constructor %make-js-object (id)) (:copier nil) (:predicate js-object-p))
  id (session *session*))
(defmethod print-object ((object js-object) stream)
  (print-unreadable-object (object stream)
    (format stream "JS-OBJECT ~:[released~;~:*~D~]" (js-object-id object))))

(define-condition js-error (error)
  ((text :initarg :text :reader %js-error-text)
   (object :initarg :object :initform nil :reader js-error-object))
  (:report (lambda (condition stream)
             (format stream "JavaScript: ~A" (%js-error-text condition)))))

;;; Weak tokens and the numbers of live references, swept when the list has
;;; doubled. A sweep releases what the collector has found dead.
(defvar *references* nil)
(defvar *reference-count* 0)
(defvar *sweep-at* 64)
;; Lisp functions that JavaScript can call, by number.
(defvar *functions* (make-hash-table))
(defvar *next-function* 0)
(push (lambda ()
        (setf *session* (list nil) *references* nil *reference-count* 0 *sweep-at* 64)
        (clrhash *functions*))
      egcl-ext:*init-hooks*)

(defun %reference (id)
  (when (>= *reference-count* *sweep-at*) (%sweep))
  (let ((object (%make-js-object id)))
    (push (cons (egcl-prim:weak-reference (cons nil nil) object) id) *references*)
    (incf *reference-count*)
    object))

(defun %sweep ()
  (let ((live nil) (count 0) (dead nil))
    (dolist (entry *references*)
      (let ((object (egcl-prim:weak-reference (car entry))))
        (cond ((null object) (push (cdr entry) dead))
              ((js-object-id object) (push entry live) (incf count)))))
    (setf *references* live *reference-count* count *sweep-at* (max 64 (* 2 count)))
    (mapc #'%release dead)))

;;; Items

(defun %decimal (n)
  (let ((*print-base* 10) (*print-radix* nil)) (princ-to-string n)))

;; Lengths count UTF-16 units on the way out, as JavaScript does, and
;; characters on the way in.
(defun %item (kind text out)
  (write-char kind out)
  (write-string (%decimal (loop for c across text sum (if (> (char-code c) #xffff) 2 1))) out)
  (write-char #\: out)
  (write-string text out))

(defun %put (value out)
  (typecase value
    (string (%item #\s value out))
    (integer (%item #\i (%decimal value) out))
    (real
     (let ((x (coerce value 'double-float)))
       (%item #\d (%decimal (logior (ash (egcl-prim:double-high x) 32) (egcl-prim:double-low x)))
              out)))
    (js-object
     (unless (and (js-object-id value) (eq (js-object-session value) *session*))
       (error 'js-error :text "The reference has been released or belongs to an earlier process"))
     (%item #\o (%decimal (js-object-id value)) out))
    ((vector (unsigned-byte 8)) (%item #\x (map 'string #'code-char value) out))
    (t (%item (case value
                ((t :true) #\t) ((nil :false) #\f) (:null #\z) (:undefined #\u)
                (t (error 'type-error :datum value
                                      :expected-type '(or string real js-object function
                                                       (vector (unsigned-byte 8))
                                                       (member t nil :true :false :null :undefined)))))
              "" out))))

(defun %values (text)
  "The list of values in TEXT, and true if they describe an error."
  (let ((at 0) (values nil) (failed nil))
    (loop while (< at (length text))
          do (let* ((kind (char text at))
                    (colon (position #\: text :start at))
                    (end (+ colon 1 (parse-integer text :start (1+ at) :end colon)))
                    (item (subseq text (1+ colon) end)))
               (setf at end)
               (push (ecase kind
                       (#\s item)
                       (#\e (setf failed t) item)
                       (#\i (parse-integer item))
                       (#\d (let ((bits (parse-integer item)))
                              (egcl-prim:words-double (ldb (byte 32 0) bits) (ash bits -32))))
                       (#\o (%reference (parse-integer item)))
                       (#\x (map '(vector (unsigned-byte 8)) #'char-code item))
                       (#\t t) (#\f nil) (#\z :null) (#\u :undefined))
                     values)))
    (values (nreverse values) failed)))

;;; A callback runs Lisp nested at its caller's call site, so this body
;;; holds nothing that it needs after the call. See %FOREIGN-ENTER.
(declaim (notinline %enter))
(defun %enter (request) (egcl-prim:foreign-operation 28 request))

(defun %request (operation arguments)
  ;; A Lisp function among ARGUMENTS can be called until this returns.
  (let ((temporary nil))
    (unwind-protect
         (multiple-value-bind (values failed)
             (%values
              (%enter
               (with-output-to-string (out)
                 (%item #\s operation out)
                 (dolist (argument arguments)
                   (%put (if (functionp argument)
                             (let ((function (js-function argument)))
                               (push function temporary)
                               function)
                             argument)
                         out)))))
           (when failed
             (error 'js-error :text (first values) :object (second values)))
           (first values))
      (mapc #'js-release temporary))))

(defun %release (id)
  ;; The host answers the number of the Lisp function it wrapped, if any.
  (let ((function (%request "release" (list id))))
    (when (integerp function) (remhash function *functions*))))

;;; The runtime enters this, nested, when JavaScript calls a Lisp function.
;;; The host keeps the arguments and takes the result.
(defun %dispatch (id)
  (handler-case
      (let ((function (or (gethash id *functions*)
                          (error 'js-error :text "The Lisp function has been released"))))
        (%request "return" (list (apply function (%request-list "arguments")))))
    (serious-condition (condition)
      (%request "fail" (list (or (ignore-errors (princ-to-string condition)) "a Lisp error")))))
  1)

(defun %request-list (operation)
  (values (%values (%enter (with-output-to-string (out) (%item #\s operation out))))))

(setf egcl-ffi::*javascript-dispatch* #'%dispatch)

;;; Interface

(defun js-eval (code)
  "The value of the JavaScript program CODE, in the global scope."
  (check-type code string)
  (%request "eval" (list code)))

(defun js-call (function &rest arguments)
  (%request "call" (cons function arguments)))

(defun js-invoke (object method &rest arguments)
  "Call the method of OBJECT that METHOD names."
  (%request "invoke" (list* object method arguments)))

(defun js-new (constructor &rest arguments)
  (%request "new" (cons constructor arguments)))

(defun js-ref (object key)
  (%request "get" (list object key)))

(defun (setf js-ref) (value object key)
  (%request "set" (list object key value))
  value)

(defun js-type (value)
  "What JavaScript's typeof says of VALUE, as a string."
  (%request "type" (list value)))

(defun js-string (value)
  "VALUE converted to a string, as JavaScript's String does."
  (%request "string" (list value)))

(defun js-octets (buffer)
  "A copy of the octets in an ArrayBuffer or a view of one."
  (%request "octets" (list buffer)))

(defun js-typed-array (vector &optional (start 0) (end (length vector)))
  "A new typed array with the elements of a simple numeric VECTOR from START to
END. This copies memory, so it is much faster than an octet vector argument."
  (check-type vector (simple-array * (*)))
  (unless (and (typep start 'fixnum) (typep end 'fixnum) (<= 0 start end (length vector)))
    (error "~S and ~S are not bounds of a vector of length ~D" start end (length vector)))
  (%reference (or (egcl-prim:foreign-operation 29 vector start end)
                  (error 'type-error :datum vector
                                     :expected-type '(or (simple-array single-float (*))
                                                      (simple-array double-float (*))
                                                      (simple-array (unsigned-byte 8) (*))
                                                      (simple-array (signed-byte 8) (*))
                                                      (simple-array (unsigned-byte 16) (*))
                                                      (simple-array (signed-byte 16) (*))
                                                      (simple-array (unsigned-byte 32) (*))
                                                      (simple-array (signed-byte 32) (*))
                                                      (simple-array (unsigned-byte 64) (*))
                                                      (simple-array (signed-byte 64) (*)))))))

(defun js-replace (vector array &optional (start 0))
  "Copy all of a JavaScript typed array to a simple numeric VECTOR from START.
Both must have the same element type. Returns VECTOR."
  (check-type vector (simple-array * (*)))
  (check-type array js-object)
  (unless (typep start `(integer 0 ,(length vector)))
    (error "~S is not a bound of a vector of length ~D" start (length vector)))
  (unless (and (js-object-id array) (eq (js-object-session array) *session*))
    (error 'js-error :text "The reference has been released or belongs to an earlier process"))
  (unless (egcl-prim:foreign-operation 30 vector start (js-object-id array))
    (error "~S does not fit in ~S from ~D, or has other elements" array (type-of vector) start))
  vector)

(defun js-function (function)
  "A JavaScript function that calls FUNCTION. It lasts until its reference is
released. JavaScript gets the first value, or an exception for a Lisp error."
  (check-type function function)
  (let ((id (incf *next-function*)))
    (setf (gethash id *functions*) function)
    (%request "function" (list id))))

(defun js-release (object)
  "Drop a reference before the collector finds it dead."
  (check-type object js-object)
  (let ((id (js-object-id object)))
    (when id
      (when (eq (js-object-session object) *session*) (%release id))
      (setf (js-object-id object) nil)))
  nil)

(push :egcl-js *features*)
