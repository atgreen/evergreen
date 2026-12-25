;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-POSIX (lisp/posix.lisp), with the old Evergreen's interface.
;;; tests/ports/run.sh runs it from the repository root and expects
;;; POSIX-PASS. Select raw syscall numbers for the running Linux ABI.

(require :egcl-posix)
(defpackage :posix-test (:use :cl))
(in-package :posix-test)

;; Linux asm/unistd_64.h. On Arm, clone(SIGCHLD, NULL, ...) supplies
;; fork semantics and ppoll(NULL, 0, NULL, ...) waits for a signal.
(defparameter *syscalls*
  ;; getpid, uname, fork arguments, exit_group, pause arguments
  (ecase (intern (machine-type) :keyword)
    (:x86-64  '(39 63 (57) 231 (34)))
    (:arm64   '(172 160 (220 17 0 0 0 0) 94 (73 0 0 0 0 0)))
    (:ppc64le '(20 122 (2) 234 (29)))
    (:s390x   '(20 122 (2) 248 (29)))))
;; macOS has no stable syscall numbers, so RAW-SYSCALL answers ENOSYS.
(defvar *raw* (not (member :darwin *features*)))

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form
                   (error (e) (list :error (type-of e) (princ-to-string e))))))
     (unless (equal actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(defun errno-of (thunk)
  (handler-case (progn (funcall thunk) nil)
    (egcl-posix:syscall-error (e) (egcl-posix:syscall-errno e))))

(check "strerror" (egcl-posix:strerror 2) "No such file or directory")
(check "getpid" (if *raw* (= (egcl-posix:getpid) (egcl-posix:raw-syscall (first *syscalls*))) (plusp (egcl-posix:getpid))) t)
(check "getppid" (plusp (egcl-posix:getppid)) t)
(check "pagesize" (zerop (mod (egcl-posix:getpagesize) 4096)) t)
;; uname(NULL) faults on all four targets, including those without open.
(if *raw*
    (check "raw-syscall errno" (multiple-value-list (egcl-posix:raw-syscall (second *syscalls*) 0)) '(-1 14))
    (check "raw-syscall ENOSYS" (multiple-value-list (egcl-posix:raw-syscall 20)) '(-1 78)))
(check "open ENOENT" (errno-of (lambda () (egcl-posix:open "/nonexistent/x" egcl-posix:o-rdonly))) 2)
(check "close EBADF" (errno-of (lambda () (egcl-posix:close 99999))) 9)
(check "kill ESRCH" (errno-of (lambda () (egcl-posix:kill 999999 0))) 3)
(check "open and close"
       (let ((fd (egcl-posix:open "Makefile" egcl-posix:o-rdonly)))
         (list (>= fd 3) (egcl-posix:close fd)))
       '(t 0))
(check "stat directory"
       (logand (egcl-posix:stat-mode (egcl-posix:stat "/")) #o170000) #o040000)
(check "stat ENOENT" (errno-of (lambda () (egcl-posix:stat "/nonexistent"))) 2)

(defvar *file* "target/posix-test.tmp")
(with-open-file (out *file* :direction :output :if-exists :supersede) (write-string "12345" out))
(check "stat size" (egcl-posix:stat-size (egcl-posix:stat *file*)) 5)
(check "chmod"
       (progn (egcl-posix:chmod *file* #o600)
              (logand #o777 (egcl-posix:stat-mode (egcl-posix:stat *file*))))
       #o600)
(delete-file *file*)

(check "mmap"
       (let* ((n (egcl-posix:getpagesize))
              (p (egcl-posix:mmap nil n (logior egcl-posix:prot-read egcl-posix:prot-write)
                                  (logior egcl-posix:map-private egcl-posix:map-anon) -1 0)))
         (egcl-ffi:mem-set 42 p :int)
         (list (egcl-ffi:pointerp p) (egcl-ffi:mem-ref p :int) (egcl-posix:munmap p n)))
       '(t 42 0))

;; A child from a raw fork makes one syscall, then exits.
(defun spawn (&rest syscall)
  (let ((pid (apply #'egcl-posix:raw-syscall (third *syscalls*))))
    (when (minusp pid) (error "Cannot spawn test child"))
    (when (zerop pid)
      (apply #'egcl-posix:raw-syscall syscall)
      (egcl-posix:raw-syscall (fourth *syscalls*) 0))
    pid))

(when *raw*
(check "waitpid exit"
       (let ((pid (spawn (fourth *syscalls*) 7)))
         (multiple-value-bind (r status) (egcl-posix:waitpid pid 0)
           (list (= r pid) (egcl-posix:wifexited status) (egcl-posix:wexitstatus status)
                 (egcl-posix:wifsignaled status))))
       '(t t 7 nil))
(check "waitpid signal"
       (let ((pid (apply #'spawn (fifth *syscalls*))))
         (list (egcl-posix:waitpid pid egcl-posix:wnohang)
               (egcl-posix:kill pid egcl-posix:sigterm)
               (multiple-value-bind (r status) (egcl-posix:waitpid pid 0)
                 (list (= r pid) (egcl-posix:wifsignaled status)
                       (= (egcl-posix:wtermsig status) egcl-posix:sigterm)))))
       '(0 0 (t t t))))

;; Each thread sees its own call's errno, including from OPEN, which is
;; deferred to the thread's next park while other threads run.
(check "threads"
       (mapcar #'egcl-thread:join-thread
               (loop for k below 4
                     collect (let ((k k))
                               (egcl-thread:make-thread
                                (lambda ()
                                  (loop repeat 200
                                        collect (if (evenp k)
                                                    (errno-of (lambda () (egcl-posix:open "/nonexistent" 0)))
                                                    (errno-of (lambda () (egcl-posix:close 99999))))
                                          into codes
                                        finally (return (remove-duplicates codes))))))))
       '((2) (9) (2) (9)))

(format t (if (zerop *failures*) "POSIX-PASS~%" "POSIX-FAIL ~D~%") *failures*)
