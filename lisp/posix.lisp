;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Unix bindings, with the old Evergreen's EGCL-POSIX interface. The
;;;; calls are EGCL-PRIM:FOREIGN-OPERATION 20 (runtime/src/code/posix.rs),
;;;; which reads errno on the thread that made the call and answers -errno
;;;; on failure.
(defpackage #:egcl-posix
  (:use #:cl)
  (:shadow #:open #:close)
  (:export #:syscall-error #:syscall-errno #:syscall-name #:raw-syscall
           #:strerror #:getpid #:getppid #:kill #:waitpid #:open #:close #:chmod #:o-rdonly
           #:getpagesize #:mmap #:munmap #:prot-read #:prot-write #:prot-none
           #:map-shared #:map-private #:map-anon
           #:stat #:stat-dev #:stat-ino #:stat-mode #:stat-nlink #:stat-uid #:stat-gid
           #:stat-rdev #:stat-size #:stat-atime #:stat-mtime #:stat-ctime
           #:stat-blksize #:stat-blocks
           #:wifexited #:wifsignaled #:wifstopped #:wexitstatus #:wtermsig #:wstopsig
           #:wnohang #:wuntraced #:sigstop #:sigcont #:sigterm #:sigkill))
(in-package #:egcl-posix)

(define-condition syscall-error (error)
  ((errno :initarg :errno :reader syscall-errno)
   (name :initarg :name :reader syscall-name))
  (:report (lambda (condition stream)
             (format stream "POSIX ~A failed with errno ~D"
                     (syscall-name condition) (syscall-errno condition)))))

(defun %operation (arguments)
  ;; FOREIGN-OPERATION is a primitive, not a function: no APPLY.
  (ecase (length arguments)
    (1 (egcl-prim:foreign-operation 20 (nth 0 arguments)))
    (2 (egcl-prim:foreign-operation 20 (nth 0 arguments) (nth 1 arguments)))
    (3 (egcl-prim:foreign-operation 20 (nth 0 arguments) (nth 1 arguments) (nth 2 arguments)))
    (4 (egcl-prim:foreign-operation 20 (nth 0 arguments) (nth 1 arguments) (nth 2 arguments) (nth 3 arguments)))
    (5 (egcl-prim:foreign-operation 20 (nth 0 arguments) (nth 1 arguments) (nth 2 arguments) (nth 3 arguments) (nth 4 arguments)))
    (6 (egcl-prim:foreign-operation 20 (nth 0 arguments) (nth 1 arguments) (nth 2 arguments) (nth 3 arguments) (nth 4 arguments) (nth 5 arguments)))
    (7 (egcl-prim:foreign-operation 20 (nth 0 arguments) (nth 1 arguments) (nth 2 arguments) (nth 3 arguments) (nth 4 arguments) (nth 5 arguments) (nth 6 arguments)))
    (8 (egcl-prim:foreign-operation 20 (nth 0 arguments) (nth 1 arguments) (nth 2 arguments) (nth 3 arguments) (nth 4 arguments) (nth 5 arguments) (nth 6 arguments) (nth 7 arguments)))))

(defun %call (&rest arguments)
  ;; A call that can block while other threads run is deferred to this
  ;; thread's next park: the runtime answers -65538, the thread yields
  ;; and asks again for the result.
  (loop
    (let ((result (%operation arguments)))
      (unless (eql result -65538) (return result))
      (egcl-thread:thread-yield))))

(defun %errno (result)
  "The errno a call's RESULT reports, or NIL when it succeeded."
  (and (integerp result) (<= -4095 result -1) (- result)))

(defun %checked (name &rest arguments)
  (let ((result (apply #'%call arguments)))
    (let ((errno (%errno result)))
      (when errno (error 'syscall-error :name name :errno errno)))
    result))

(defun %word (value)
  "A syscall argument: an integer, or a foreign pointer's address."
  (if (egcl-ffi:pointerp value) (egcl-ffi:pointer-address value) value))

(defun %path (path)
  (let ((name (namestring path)))
    (when (find (code-char 0) name)
      (error "POSIX path ~S contains a null character" name))
    name))

(defmacro %with-foreign ((var bytes) &body body)
  `(let ((,var (egcl-ffi:foreign-alloc ,bytes)))
     (unwind-protect (progn ,@body) (egcl-ffi:foreign-free ,var))))

(defun strerror (errno)
  "Return a fresh string describing the native error number ERRNO."
  (check-type errno (signed-byte 32))
  (egcl-prim:foreign-operation 20 0 errno))
(defun getpid () (%checked :getpid 1))
(defun getppid () (%checked :getppid 2))
(defun getpagesize () (%checked :getpagesize 3))
(defun raw-syscall (number &rest arguments)
  "Call a Linux syscall with up to six native words or foreign pointers.
On macOS, which has no stable syscall numbers, return -1 and ENOSYS.
Return the result and errno (NIL on success). The caller owns foreign storage
through completion and must obey the syscall's ABI and lifetime requirements."
  (when (> (length arguments) 6) (error "RAW-SYSCALL takes at most six arguments"))
  (let* ((result (apply #'%call 12 number (mapcar #'%word arguments)))
         (errno (%errno result)))
    (values (if errno -1 result) errno)))
(defun kill (pid signal) (%checked :kill 4 pid signal))
(defun waitpid (pid options)
  "Wait for PID. Return its pid, or 0 under WNOHANG, and its wait status."
  (%with-foreign (status 4)
    (egcl-ffi:mem-set 0 status :int)
    (let ((result (%checked :waitpid 5 pid options (egcl-ffi:pointer-address status))))
      (values result (egcl-ffi:mem-ref status :int)))))
(defun open (path flags &optional (mode 0)) (%checked :open 6 (%path path) flags mode))
(defun close (fd) (%checked :close 7 fd))
(defun chmod (path mode)
  "Set PATH's permission bits to MODE, whatever the process umask is.

OPEN's mode argument can only be narrowed by the umask, so it cannot make a
file more restrictive than the caller already asked for; this can. A private
key written by a library must not depend on its caller having set umask 077."
  (%checked :chmod 8 (%path path) mode))
(defun mmap (address length protection flags fd offset)
  "Return an EGCL-FFI foreign pointer. Release the mapping with MUNMAP."
  (egcl-ffi:make-pointer
   (%checked :mmap 9 (if address (%word address) 0) length protection flags fd offset)))
(defun munmap (address length) (%checked :munmap 10 (%word address) length))

(defstruct (stat (:constructor %make-stat
                    (dev ino mode nlink uid gid rdev size atime mtime ctime blksize blocks)))
  dev ino mode nlink uid gid rdev size atime mtime ctime blksize blocks)
(defun stat (path)
  (%with-foreign (fields (* 13 8))
    (%checked :stat 11 (%path path) (egcl-ffi:pointer-address fields))
    ;; Identity fields are unsigned; sizes and times are signed.
    (flet ((field (i signed) (egcl-ffi:mem-ref fields (if signed :int64 :uint64) (* 8 i))))
      (%make-stat (field 0 nil) (field 1 nil) (field 2 nil) (field 3 nil) (field 4 nil)
                  (field 5 nil) (field 6 nil) (field 7 t) (field 8 t) (field 9 t)
                  (field 10 t) (field 11 t) (field 12 t)))))

(defun %wait-status (status which) (egcl-prim:foreign-operation 20 13 status which))
(defun wifexited (status) (= 1 (%wait-status status 0)))
(defun wifsignaled (status) (= 1 (%wait-status status 1)))
(defun wifstopped (status) (= 1 (%wait-status status 2)))
(defun wexitstatus (status) (%wait-status status 3))
(defun wtermsig (status) (%wait-status status 4))
(defun wstopsig (status) (%wait-status status 5))


;;; The same on every Linux target EGCL supports (x86-64, AArch64,
;;; ppc64le, s390x); macOS differs where #+DARWIN says. posix.rs's
;;; constants test checks them against libc.
;;; DEFVAR, not DEFCONSTANT: a bundle DEFCONSTANT is not yet bound at
;;; run time.
(defvar wnohang 1)
(defvar o-rdonly 0)
(defvar prot-read 1)
(defvar prot-write 2)
(defvar prot-none 0)
(defvar map-shared 1)
(defvar map-private 2)
(defvar map-anon #+darwin #x1000 #-darwin #x20)
(defvar wuntraced 2)
(defvar sigstop #+darwin 17 #-darwin 19)
(defvar sigcont #+darwin 19 #-darwin 18)
(defvar sigterm 15)
(defvar sigkill 9)
(provide :egcl-posix)
