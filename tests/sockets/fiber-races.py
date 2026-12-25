# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Races around parked socket waits (netpoll.rs, blocking.rs, eg2-6zj.5).

Each check repeats a race many times with random timing: close against a
waiting read, a receive timeout against arriving data, cancellation
against arriving data, an interrupt of a thread parked in a read, and
descriptor reuse after a close. A lost wakeup hangs the run, which the
timeout below reports. The last check asks the runtime how many parked
waits it still holds (socket operation 31); it must be zero."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
egcl = os.environ.get("EGCL", str(root / "target/release/egcl"))

CHECKS = r"""
(defmacro check (form test)
  `(let ((value (handler-case ,form (error (e) (list :error (type-of e) (princ-to-string e))))))
     (format t "~:[FAIL~;ok~] ~S~%" (funcall ,test value) ',form)
     (unless (funcall ,test value) (format t "  got ~S~%" value))))

(defvar *random* (make-random-state t))
(defun jitter (ms) (egcl-fiber:fiber-sleep (/ (random ms *random*) 1000.0)))
(defun listener () (egcl-sockets:socket-listen "127.0.0.1" 0 :backlog 128))
(defun port (l) (nth-value 1 (egcl-sockets:socket-local-name l)))
(defvar *l* (listener))
(defun pair ()
  "A connected (client server) pair of octet streams."
  (let ((c (egcl-sockets:socket-connect "127.0.0.1" (port *l*))))
    (list c (egcl-sockets:socket-accept *l*))))
(defun fibers (&rest functions)
  (egcl-fiber:run-fibers (mapcar #'egcl-fiber:make-fiber functions) :carrier-count 2))

;; Close against a waiting read: the peer's close gives end of file, a
;; local close an error. Every iteration finishes.
(check (let ((seen nil))
         (dotimes (i 200 (sort (remove-duplicates seen) #'string< :key #'symbol-name))
           (destructuring-bind (c s) (pair)
             (let ((local (evenp i)))
               (push (first (fibers (lambda () (handler-case (read-byte c nil :eof) (error () :error)))
                                    (lambda () (jitter 3) (close (if local c s)) :closed)))
                     seen)
               (ignore-errors (close c))
               (ignore-errors (close s))))))
       (lambda (v) (and v (subsetp v '(:eof :error)))))

;; A receive timeout against arriving data: whichever wins, the byte is
;; read exactly once.
(check (let ((lost 0) (timeouts 0))
         (dotimes (i 100 (list lost (plusp timeouts)))
           (destructuring-bind (c s) (pair)
             (egcl::%socket-read-timeout c 5)
             (let ((first (first (fibers (lambda () (handler-case (read-byte c)
                                                      (egcl-ext:io-timeout () :timeout)))
                                         (lambda () (jitter 10) (write-byte 42 s) (finish-output s) :sent)))))
               (when (eq first :timeout)
                 (incf timeouts)
                 (egcl::%socket-read-timeout c nil)
                 (setf first (read-byte c)))
               (unless (eql first 42) (incf lost)))
             (close c) (close s))))
       (lambda (v) (equal v '(0 t))))

;; Cancellation against arriving data: a cancelled reader consumes
;; nothing, so the next read gets the byte.
(check (let ((lost 0) (cancelled 0))
         (dotimes (i 100 (list lost (plusp cancelled)))
           (destructuring-bind (c s) (pair)
             (let* ((reader (egcl-fiber:make-fiber
                             (lambda () (handler-case (read-byte c)
                                          (egcl-fiber:fiber-cancelled () :cancelled)))))
                    (results (egcl-fiber:run-fibers
                              (list reader
                                    (egcl-fiber:make-fiber (lambda () (jitter 3) (egcl-fiber:cancel-fiber reader) :cancel))
                                    (egcl-fiber:make-fiber (lambda () (jitter 3) (write-byte 7 s) (finish-output s) :sent)))
                              :carrier-count 2))
                    (got (first results)))
               (when (eq got :cancelled)
                 (incf cancelled)
                 (setf got (read-byte c)))
               (unless (eql got 7) (incf lost)))
             (close c) (close s))))
       (lambda (v) (and (eql (first v) 0))))

;; INTERRUPT-THREAD runs in a thread parked in a socket read, which then
;; resumes and reads the byte sent afterwards.
(check (destructuring-bind (c s) (pair)
         (let* ((ran nil)
                (reader (egcl-thread:make-thread (lambda () (read-byte c)))))
           (sleep 0.1)
           (egcl-thread:interrupt-thread reader (lambda () (setf ran t)))
           (sleep 0.1)
           (write-byte 9 s) (finish-output s)
           (prog1 (list ran (egcl-thread:join-thread reader))
             (close c) (close s))))
       (lambda (v) (equal v '(t 9))))

;; Descriptor reuse: a waiter on a closed socket must not receive the
;; data of a new socket that reuses its descriptor number.
(check (let ((stray 0))
         (dotimes (i 50 stray)
           (destructuring-bind (c s) (pair)
             (let ((next nil))
               (let ((got (first (fibers (lambda () (handler-case (read-byte c nil :eof) (error () :error)))
                                         (lambda ()
                                           (jitter 2)
                                           (close c)
                                           (setf next (pair))
                                           (write-byte 99 (second next)) (finish-output (second next))
                                           :reused)))))
                 (when (eql got 99) (incf stray))
                 (unless (eql (read-byte (first next)) 99) (incf stray))
                 (mapc #'close next)
                 (ignore-errors (close s)))))))
       (lambda (v) (eql v 0)))

;; Cancelling fibers in the middle of name lookups leaves no ticket behind.
(check (dotimes (i 50 :done)
         (let* ((looker (egcl-fiber:make-fiber
                         (lambda () (handler-case (egcl-sockets:resolve-host "localhost")
                                      (egcl-fiber:fiber-cancelled () :cancelled))))))
           (egcl-fiber:run-fibers
            (list looker (egcl-fiber:make-fiber (lambda () (jitter 2) (egcl-fiber:cancel-fiber looker) :cancel)))
            :carrier-count 2)))
       (lambda (v) (eq v :done)))

;; A wait on several sockets against one becoming ready at a random
;; moment, including while the others are still being registered.
(check (let ((missed 0))
         (dotimes (i 100 missed)
           (let* ((pairs (loop repeat 8 collect (pair)))
                  (target (nth (random 8 *random*) pairs))
                  (ready (first (fibers (lambda () (egcl::%socket-wait-for-any (mapcar #'first pairs) 2000))
                                        (lambda () (jitter 2) (write-byte 3 (second target)) (finish-output (second target)) :sent)))))
             (unless (equal ready (list (first target))) (incf missed))
             (dolist (p pairs) (mapc #'close p)))))
       (lambda (v) (eql v 0)))

;; Nothing is left registered, queued or pending.
(egcl-sockets:socket-close *l*)
(check (progn (sleep 0.2) (egcl-prim:socket-operation 31)) (lambda (v) (eql v 0)))
"""

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    (work / "test.lisp").write_text(CHECKS + '\n(format t "done~%")\n')
    env = dict(PATH="/nonexistent", HOME=str(work))
    if "QEMU_LD_PREFIX" in os.environ:
        env["QEMU_LD_PREFIX"] = os.environ["QEMU_LD_PREFIX"]
    proc = subprocess.run([egcl, "--noinform", "--no-userinit"], input='(load "test.lisp")\n',
                          text=True, cwd=work, env=env, capture_output=True, timeout=300)
    lines = proc.stdout.splitlines()
    failures = [line for line in lines if not line.startswith("ok ")]
    for line in failures[:-2]:
        print(line)
    assert proc.returncode == 0 and proc.stderr == "", proc
    assert failures == ["done", "T"], "failures above"
    print(f"{len(lines) - 2} fiber race checks passed")
