# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Fiber-aware socket waits (runtime/src/code/netpoll.rs, eg2-6zj).

A fiber waiting in accept, read or write parks on the poller, so its
carrier runs other fibers meanwhile. Most checks run one carrier and a
heartbeat fiber that ticks every 10 ms: before netpoll it ticked 0 times
while another fiber waited. For a cross target set EGCL and
QEMU_LD_PREFIX as for tests/ffi/fixture.py."""
import os
import shutil
from pathlib import Path
import tempfile

import harness

root = Path(__file__).resolve().parents[2]
egcl = os.environ.get("EGCL", str(root / "target/release/egcl"))

CHECKS = r"""
(defun cause (e)
  "What failed inside the fiber that E, a FIBER-ERROR, reports."
  (when (typep e 'egcl-fiber:fiber-error)
    (let ((c (ignore-errors (slot-value e :cause))))
      (if (typep c 'condition) (list (type-of c) (princ-to-string c)) c))))

(defmacro check (form test)
  `(let ((value (handler-case ,form (error (e) (list :error (type-of e) (princ-to-string e) (cause e))))))
     (format t "~:[FAIL~;ok~] ~S~%" (funcall ,test value) ',form)
     (unless (funcall ,test value) (format t "  got ~S~%" value))
     (finish-output)))

(defun now () (/ (get-internal-real-time) (float internal-time-units-per-second 1d0)))
(defun listener () (egcl-sockets:socket-listen "127.0.0.1" 0 :backlog 128))
(defun port (l) (nth-value 1 (egcl-sockets:socket-local-name l)))

;;; Run WAITER beside a fiber that ticks every 10 ms until WAITER ends, on
;;; one carrier. Answer WAITER's value and the ticks seen while it ran.
(defun with-heartbeat (waiter)
  (let* ((done nil) (ticks 0)
         (w (egcl-fiber:make-fiber (lambda () (unwind-protect (funcall waiter) (setf done t)))))
         (b (egcl-fiber:make-fiber (lambda () (loop until done do (incf ticks) (egcl-fiber:fiber-sleep 0.01))))))
    (list (first (egcl-fiber:run-fibers (list w b) :carrier-count 1)) ticks)))

;;; Ticks per second of the heartbeat beside a plain fiber sleep: about
;;; 100, but a host that coalesces short timers, as a macOS CI runner does,
;;; gives fewer. A check expects N ticks at 100 per second; scale that to
;;; this host, keeping half, and at least 3: a blocked carrier ticks once
;;; before the wait and perhaps once after.
(defvar *rate* (/ (second (with-heartbeat (lambda () (egcl-fiber:fiber-sleep 0.3)))) 0.3))
(defun ticks (n) (max 3 (floor (* n *rate* 0.5) 100)))

(defun later (seconds function)
  (egcl-thread:make-thread (lambda () (sleep seconds) (funcall function))))

;; Accept: a thread connects after 0.5 s.
(defvar *l* (listener))
(later 0.5 (lambda () (close (egcl-sockets:socket-connect "127.0.0.1" (port *l*)))))
(check (with-heartbeat (lambda () (let ((s (egcl-sockets:socket-accept *l*))) (close s) :accepted)))
       (lambda (v) (and (eq (first v) :accepted) (>= (second v) (ticks 25)))))

;; Read: the peer sends one byte after 0.5 s.
(defvar *c* (egcl-sockets:socket-connect "127.0.0.1" (port *l*)))
(defvar *s* (egcl-sockets:socket-accept *l*))
(later 0.5 (lambda () (write-byte 7 *s*) (finish-output *s*)))
(check (with-heartbeat (lambda () (read-byte *c*)))
       (lambda (v) (and (eql (first v) 7) (>= (second v) (ticks 25)))))

;; Write: 8 MB fills the socket buffers; the peer starts reading after 0.5 s.
(defvar *big* (let ((v (make-array (* 8 1024 1024) :element-type '(unsigned-byte 8))))
                (dotimes (i (length v) v) (setf (aref v i) (mod (* i 31) 251)))))
(defvar *sum* nil)
(later 0.5 (lambda ()
             (let ((v (make-array (length *big*) :element-type '(unsigned-byte 8))))
               (read-sequence v *s*)
               (setf *sum* (equalp v *big*)))))
(check (with-heartbeat (lambda () (write-sequence *big* *c*) (finish-output *c*) :written))
       (lambda (v) (and (eq (first v) :written) (>= (second v) (ticks 25)))))
(loop repeat 500 until *sum* do (sleep 0.01))
(check *sum* (lambda (v) (eq v t)))

;; A receive timeout signals IO-TIMEOUT after about that long.
(egcl::%socket-read-timeout *c* 300)
(check (with-heartbeat (lambda ()
                         (let ((start (now)))
                           (handler-case (read-byte *c*)
                             (egcl-ext:io-timeout () (- (now) start))))))
       (lambda (v) (and (realp (first v)) (< 0.25 (first v) 1.0) (>= (second v) (ticks 15)))))
(egcl::%socket-read-timeout *c* nil)

;; Cancellation wakes a fiber blocked in a read, which signals
;; FIBER-CANCELLED. The socket still works afterwards.
(check (let* ((a (egcl-fiber:make-fiber
                  (lambda () (handler-case (read-byte *c*)
                               (egcl-fiber:fiber-cancelled () :cancelled)))))
              (b (egcl-fiber:make-fiber
                  (lambda () (egcl-fiber:fiber-sleep 0.2) (egcl-fiber:cancel-fiber a) :cancelled-it))))
         (egcl-fiber:run-fibers (list a b) :carrier-count 1))
       (lambda (v) (equal v '(:cancelled :cancelled-it))))
(write-byte 9 *s*) (finish-output *s*)
(check (first (egcl-fiber:run-fibers (list (egcl-fiber:make-fiber (lambda () (read-byte *c*))))
                                     :carrier-count 1))
       (lambda (v) (eql v 9)))

;; Closing a listener wakes a fiber waiting in accept.
(defvar *l2* (listener))
(later 0.3 (lambda () (egcl-sockets:socket-close *l2*)))
(check (with-heartbeat (lambda () (handler-case (egcl-sockets:socket-accept *l2*)
                                    (error () :closed))))
       (lambda (v) (and (eq (first v) :closed) (>= (second v) (ticks 10)))))

;; Peer close: a waiting read sees end of file.
(later 0.3 (lambda () (close *s*)))
(check (with-heartbeat (lambda () (read-byte *c* nil :eof)))
       (lambda (v) (eq (first v) :eof)))
(close *c*)

;; A UDP receive and a read from a child's output pipe park too.
(defvar *u* (egcl-sockets:udp-open :local-host "127.0.0.1" :local-port 0))
(later 0.5 (lambda ()
             (egcl-sockets:udp-send (egcl-sockets:udp-open)
                                    (make-array 3 :element-type '(unsigned-byte 8) :initial-contents '(1 2 3))
                                    :host "127.0.0.1" :port (nth-value 1 (egcl-sockets:socket-local-name *u*)))))
(check (with-heartbeat (lambda () (egcl-sockets:udp-receive *u* (make-array 10 :element-type '(unsigned-byte 8)))))
       (lambda (v) (and (eql (first v) 3) (>= (second v) (ticks 25)))))
(egcl-sockets:socket-close *u*)
;; The same on Windows with cmd.exe, whose children cannot sleep without
;; a console, so the delays come from this side: a thread writes the line
;; the child waits for, or starts draining its output, after 0.5 s.
#+windows
(progn
(defun cr-trimmed (line) (string-right-trim '(#\Return) line))
(defvar *wp* (egcl-process:launch-program "set /p x=& call echo %x%" :input :stream :output :stream))
(later 0.5 (lambda ()
             (write-line "hello" (egcl-process:process-input *wp*))
             (finish-output (egcl-process:process-input *wp*))))
(check (with-heartbeat (lambda () (cr-trimmed (read-line (egcl-process:process-output *wp*)))))
       (lambda (v) (and (equal (first v) "hello") (>= (second v) (ticks 25)))))
(egcl-process:process-wait *wp*)
(egcl-process:process-close *wp*)
;; PROCESS-WAIT parks on the child's handle, and a write to a child's
;; input pipe parks while the child, blocked on its full output, reads none.
(defvar *wq* (egcl-process:launch-program "set /p x=& exit /b 3" :input :stream))
(later 0.5 (lambda ()
             (write-line "go" (egcl-process:process-input *wq*))
             (finish-output (egcl-process:process-input *wq*))))
(check (with-heartbeat (lambda () (egcl-process:process-wait *wq*)))
       (lambda (v) (and (eql (first v) 3) (>= (second v) (ticks 25)))))
(egcl-process:process-close *wq*)
(check (with-heartbeat
        (lambda ()
          ;; The child is this Lisp, echoing each line as it arrives.
          (let* ((p (egcl-process:launch-program
                     (list (first (egcl-ext:raw-command-line-arguments)) "--noinform" "--no-userinit" "--eval"
                           "(loop (let ((line (read-line *standard-input* nil))) (unless line (egcl::%exit 0)) (write-line line) (finish-output)))")
                     :input :stream :output :stream))
                 (in (egcl-process:process-input p))
                 (out (egcl-process:process-output p))
                 (drain (later 0.5 (lambda () (loop while (read-line out nil) count t))))
                 (line (make-array 100 :element-type '(unsigned-byte 8) :initial-element 120)))
            (setf (aref line 99) 10)
            (dotimes (i 2000) (write-sequence line in))
            (close in)
            (prog1 (egcl-thread:join-thread drain)
              (egcl-process:process-wait p)
              (egcl-process:process-close p)))))
       (lambda (v) (and (eql (first v) 2000) (>= (second v) (ticks 25))))))

;; The checks above with /bin/sh.
#-windows
(progn
(defvar *p* (egcl-process:launch-program '("/bin/sh" "-c" "@SLEEP@ 0.5; echo hello") :output :stream))
(check (with-heartbeat (lambda () (read-line (egcl-process:process-output *p*))))
       (lambda (v) (and (equal (first v) "hello") (>= (second v) (ticks 25)))))
(egcl-process:process-wait *p*)
(egcl-process:process-close *p*)

;; PROCESS-WAIT parks on the child's pidfd, and a write to a child's
;; input pipe parks until the child reads.
(check (with-heartbeat (lambda ()
                         (egcl-process:process-wait
                          (egcl-process:launch-program '("/bin/sh" "-c" "@SLEEP@ 0.5; exit 3")))))
       (lambda (v) (and (eql (first v) 3) (>= (second v) (ticks 25)))))
(check (with-heartbeat
        (lambda ()
          (let* ((p (egcl-process:launch-program '("/bin/sh" "-c" "@SLEEP@ 0.5; @WC@ -c")
                                                 :input :stream :output :stream))
                 (in (egcl-process:process-input p)))
            (write-sequence (make-array 200000 :element-type '(unsigned-byte 8) :initial-element 65) in)
            (close in)
            (prog1 (string-trim " " (read-line (egcl-process:process-output p)))
              (egcl-process:process-wait p)
              (egcl-process:process-close p)))))
       (lambda (v) (and (equal (first v) "200000") (>= (second v) (ticks 25))))))

;; A connect to a listener whose accept queue is full waits for its
;; timeout: Linux drops the SYN. The carrier keeps running meanwhile, and
;; the failure is the same :TIMEOUT a thread gets. Windows refuses the
;; connection at once instead.
#-windows
(progn
(defvar *full* (egcl-sockets:socket-listen "127.0.0.1" 0 :backlog 1))
(defvar *held* (loop repeat 4 collect (ignore-errors (egcl-sockets:socket-connect "127.0.0.1" (port *full*) :timeout 0.2))))
(check (with-heartbeat (lambda ()
                         (handler-case (egcl-sockets:socket-connect "127.0.0.1" (port *full*) :timeout 0.5)
                           (egcl-sockets:socket-os-error (e) (egcl-sockets:socket-os-error-kind e)))))
       (lambda (v) (and (eq (first v) :timeout) (>= (second v) (ticks 25)))))
(mapc (lambda (s) (when s (close s))) *held*)
(egcl-sockets:socket-close *full*))

;; Name lookups run on the blocking pool: more fibers than workers.
(check (let ((fibers (loop repeat 40 collect (egcl-fiber:make-fiber (lambda () (egcl-sockets:resolve-host "localhost"))))))
         (every (lambda (addresses) (member (vector 127 0 0 1) addresses :test #'equalp))
                (egcl-fiber:run-fibers fibers :carrier-count 4)))
       (lambda (v) (eq v t)))

;; Connects by name: a lookup, then a connect, each parked.
(defvar *named* (listener))
(check (let ((servers (loop repeat 8 collect (egcl-fiber:make-fiber
                                               (lambda () (let ((s (egcl-sockets:socket-accept *named*)))
                                                            (prog1 (read-byte s) (close s)))))))
             (clients (loop for i below 8
                            collect (let ((i i))
                                      (egcl-fiber:make-fiber
                                       (lambda () (let ((s (egcl-sockets:socket-connect "localhost" (port *named*))))
                                                    (write-byte i s) (finish-output s) (close s) i)))))))
         (let ((results (egcl-fiber:run-fibers (append servers clients) :carrier-count 4)))
           (list (sort (subseq results 0 8) #'<) (subseq results 8))))
       (lambda (v) (equal v '((0 1 2 3 4 5 6 7) (0 1 2 3 4 5 6 7)))))
(egcl-sockets:socket-close *named*)

;; Operations that resolve a name inside themselves park on the pool and
;; are repeated: listening, UDP sends and reverse lookups by name.
(check (first
        (egcl-fiber:run-fibers
         (list (egcl-fiber:make-fiber
                (lambda ()
                  (let* ((l (egcl-sockets:socket-listen "localhost" 0))
                         (u (egcl-sockets:udp-open :local-host "127.0.0.1" :local-port 0))
                         (v (egcl-sockets:udp-open))
                         (buffer (make-array 8 :element-type '(unsigned-byte 8))))
                    (unwind-protect
                         (list (integerp (nth-value 1 (egcl-sockets:socket-local-name l)))
                               (egcl-sockets:udp-send v (make-array 2 :element-type '(unsigned-byte 8) :initial-contents '(5 6))
                                                      :host "localhost"
                                                      :port (nth-value 1 (egcl-sockets:socket-local-name u)))
                               (egcl-sockets:udp-receive u buffer)
                               (stringp (egcl-sockets:reverse-lookup (vector 127 0 0 1))))
                      (egcl-sockets:socket-close l)
                      (egcl-sockets:socket-close u)
                      (egcl-sockets:socket-close v)))))
               (egcl-fiber:make-fiber (lambda () (egcl-fiber:fiber-sleep 0.01) :other)))
         :carrier-count 2))
       (lambda (v) (equal v '(t 2 2 t))))

;; %SOCKET-WAIT-FOR-ANY parks once on many sockets and answers the
;; ready one promptly; a thread polling them in turn took seconds.
(defvar *many-listener* (listener))
(defvar *many* (loop repeat 50 collect (let ((c (egcl-sockets:socket-connect "127.0.0.1" (port *many-listener*))))
                                         (list c (egcl-sockets:socket-accept *many-listener*)))))
(defvar *sent-at* nil)
(later 0.3 (lambda () (let ((s (second (nth 37 *many*)))) (setf *sent-at* (now)) (write-byte 1 s) (finish-output s))))
(check (with-heartbeat (lambda ()
                         (let ((ready (egcl::%socket-wait-for-any (mapcar #'first *many*) 5000)))
                           (list (length ready) (eq (first ready) (first (nth 37 *many*)))
                                 (< (- (now) *sent-at*) 0.1)))))
       (lambda (v) (and (equal (first v) '(1 t t)) (>= (second v) (ticks 15)))))
(check (egcl::%socket-wait-for-any (mapcar #'first *many*) 0) (lambda (v) (eql (length v) 1)))
(dolist (p *many*) (mapc #'close p))
(egcl-sockets:socket-close *many-listener*)

;; 64 echo connections on 4 carriers: server fibers wait together on one
;; listener, every exchange parks, and a garbage fiber forces collections
;; while they are parked.
(defvar *echo* (listener))
(defvar *n* 64)
(defvar *rounds* 40)
(defun server ()
  (let ((s (egcl-sockets:socket-accept *echo* :element-type 'character)))
    (unwind-protect
         (loop for line = (read-line s nil) while line
               do (write-line line s) (finish-output s))
      (close s))))
(defun client (i)
  (let ((s (egcl-sockets:socket-connect "127.0.0.1" (port *echo*) :element-type 'character)))
    (unwind-protect
         (loop for r below *rounds*
               always (let ((text (format nil "~D-~D-~A" i r (make-string (mod (* i r) 200) :initial-element #\x))))
                        (write-line text s) (finish-output s)
                        (equal (read-line s) text)))
      (close s))))
;; Clients finish on four carriers at once, and INCF on a special is
;; not atomic: a lost increment left the garbage fiber looping forever.
(defvar *clients-done* 0)
(defvar *clients-done-lock* (egcl-thread:make-mutex))
(check (let* ((servers (loop repeat *n* collect (egcl-fiber:make-fiber #'server)))
              (clients (loop for i below *n*
                             collect (let ((i i)) (egcl-fiber:make-fiber
                                                   (lambda () (prog1 (client i) (egcl-thread:with-mutex (*clients-done-lock*) (incf *clients-done*))))))))
              (garbage (egcl-fiber:make-fiber
                        (lambda () (loop while (< *clients-done* *n*)
                                         do (make-list 20000) (egcl-fiber:fiber-sleep 0.005))
                          :garbage)))
              (results (egcl-fiber:run-fibers (append servers clients (list garbage)) :carrier-count 4)))
         (count t (subseq results *n* (* 2 *n*))))
       (lambda (v) (eql v *n*)))
(egcl-sockets:socket-close *echo*)
"""

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    # The child runs with PATH unset, so name sleep(1) and wc(1) absolutely.
    checks = (CHECKS.replace("@SLEEP@", shutil.which("sleep") or "/bin/sleep")
              .replace("@WC@", shutil.which("wc") or "/usr/bin/wc"))
    proc = harness.run(egcl, work, checks + '\n(format t "done~%")\n')
    lines = proc.stdout.splitlines()
    failures = [line for line in lines if not line.startswith("ok ")]
    for line in failures[:-2]:
        print(line)
    assert proc.returncode == 0 and proc.stderr == "", proc
    assert failures == ["done", "T"], "failures above"
    print(f"{len(lines) - 2} fiber socket checks passed")
