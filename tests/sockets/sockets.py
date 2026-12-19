# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Exercise the EGCL::%SOCKET-* primitives over loopback in one process.

A connection completes through the listen backlog before it is accepted,
so a single thread can play both ends. For a cross target set EGCL and
QEMU_LD_PREFIX as for tests/ffi/fixture.py."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
egcl = os.environ.get("EGCL", str(root / "target/release/egcl"))

CHECKS = r"""
(defmacro check (form expected)
  `(let ((value (handler-case ,form (error (e) (list :error (type-of e) (princ-to-string e))))))
     (format t "~:[FAIL~;ok~] ~S~%" (equalp value ,expected) ',form)
     (unless (equalp value ,expected) (format t "  got ~S~%" value))))

(defun octets (&rest bytes) (make-array (length bytes) :element-type '(unsigned-byte 8)
                                                         :initial-contents bytes))
(defun errno-of (thunk)
  (handler-case (progn (funcall thunk) :no-error)
    (egcl-ext:socket-os-error (e) (egcl-ext:socket-os-error-errno e))))

(defvar *listener* (egcl::%socket-listen "127.0.0.1" 0))
(defvar *port* (egcl::%socket-local-port *listener*))
(check (typep *port* '(integer 1 65535)) t)
(check (egcl::%socket-listener-local-name *listener*) (list (octets 127 0 0 1) *port*))
(check (egcl::%socket-listener-ready-p *listener* 0) nil)

(defvar *client* (egcl::%socket-connect "127.0.0.1" *port* 2000))
(check (egcl::%socket-listener-ready-p *listener* 2000) t)
(defvar *server* (egcl::%socket-accept *listener*))
(check (list (input-stream-p *client*) (output-stream-p *client*) (open-stream-p *client*))
       '(t t t))
(check (stream-element-type *client*) '(unsigned-byte 8))
(check (second (egcl::%socket-peer-name *server*)) (second (egcl::%socket-local-name *client*)))
(check (egcl::%socket-peer-name *client*) (list (octets 127 0 0 1) *port*))
(check (typep (egcl::%socket-fd *client*) '(integer 0)) t)

;; Bytes stay in the client's buffer until FORCE-OUTPUT.
(write-byte 10 *client*)
(write-sequence (octets 20 30 40) *client*)
(check (egcl::%socket-wait-for-input *server* 0) nil)
(force-output *client*)
(check (egcl::%socket-wait-for-input *server* 2000) t)
(check (listen *server*) t)
(check (read-byte *server*) 10)
(check (let ((v (make-array 3 :element-type '(unsigned-byte 8))))
         (list (read-sequence v *server*) v))
       (list 3 (octets 20 30 40)))

;; A large transfer crosses the 8 KiB buffers in both directions.
(defvar *big* (let ((v (make-array 100000 :element-type '(unsigned-byte 8))))
                (dotimes (i (length v) v) (setf (aref v i) (mod (* i 7) 256)))))
(write-sequence *big* *server* :start 1000 :end 60000)
(finish-output *server*)
(check (let ((v (make-array 59000 :element-type '(unsigned-byte 8))))
         (read-sequence v *client*)
         (equalp v (subseq *big* 1000 60000)))
       t)

;; Receive timeouts signal IO-TIMEOUT and leave the stream usable.
(check (egcl::%socket-read-timeout *client*) nil)
(check (egcl::%socket-read-timeout *client* 100) 100)
(check (handler-case (read-byte *client*)
         (egcl-ext:io-timeout (e) (list (eq (stream-error-stream e) *client*)
                                        (typep e 'stream-error))))
       '(t t))
(write-byte 99 *server*)
(force-output *server*)
(check (read-byte *client*) 99)
(check (egcl::%socket-read-timeout *client* nil) nil)

;; INTERRUPT-THREAD wakes a thread blocked in a read or an accept, and
;; the stream stays usable afterwards.
(defun interrupted-wait (fn)
  (let ((th (egcl-thread:make-thread (lambda () (catch 'stop (funcall fn) :finished)))))
    (sleep 0.2)
    (egcl-thread:interrupt-thread th (lambda () (throw 'stop :interrupted)))
    (egcl-thread:join-thread th)))
(check (interrupted-wait (lambda () (read-byte *server*))) :interrupted)
(check (interrupted-wait (lambda () (egcl::%socket-accept *listener*))) :interrupted)
(check (let ((th (egcl-thread:make-thread (lambda () (read-byte *server*)))))
         (sleep 0.1)
         (write-byte 77 *client*)
         (force-output *client*)
         (egcl-thread:join-thread th))
       77)

;; End of file after the peer closes.
(close *server*)
(check (open-stream-p *server*) nil)
(check (read-byte *client* nil :eof) :eof)
(check (listen *client*) nil)
(check (egcl::%socket-wait-for-input *client* 0) t)
(close *client*)
(check (handler-case (read-byte *client*) (stream-error () :closed)) :closed)

;; OS failures carry their errno.
(check (errno-of (lambda () (egcl::%socket-listen "127.0.0.1" *port* 5 nil))) 98)
(egcl::%socket-close *listener*)
(check (egcl::%socket-local-port *listener*) nil)
(check (egcl::%socket-listener-local-name *listener*) nil)
(check (errno-of (lambda () (egcl::%socket-connect "127.0.0.1" *port*))) 111)
(check (errno-of (lambda () (egcl::%socket-accept *listener*))) 9)
(check (let ((e (handler-case (egcl::%socket-connect "127.0.0.1" *port*) (error (e) e))))
         (list (typep e 'file-error) (and (search "refused" (princ-to-string e)) t)))
       '(t t))
(check (errno-of (lambda () (egcl::%socket-connect "host.invalid" 80))) nil)
(check (handler-case (egcl::%socket-connect "127.0.0.1" 0) (type-error () :type-error)) :type-error)

(check (egcl-internal::%expand-type-spec '(unsigned-byte 8)) '(unsigned-byte 8))
(deftype octet () '(unsigned-byte 8))
(check (egcl-internal::%expand-type-spec 'octet) '(unsigned-byte 8))
(check (egcl-internal::%expand-type-spec 'base-char) 'base-char)
(check (egcl-internal::%expand-type-spec '(mod 256)) '(unsigned-byte 8))
(check (egcl-internal::%expand-type-spec '(integer 0 (256))) '(unsigned-byte 8))
(check (egcl-internal::%expand-type-spec '(unsigned-byte 16)) '(unsigned-byte 16))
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
    print(f"{len(lines) - 2} socket checks passed")

# A primitive in result position of a whole program, as in the bundled
# REPL source, must lower to the runtime call rather than a named call.
TAIL = r"""
(defun fd (x) (egcl-prim:socket-operation 11 x))
(defun guarded (x) (when x (egcl-prim:socket-operation 11 x)))
(defun foreign (x) (if x (egcl-prim:foreign-operation 1 x) 0))
(defun main () (format t "~S~%" (list (fd 2) (guarded 2) (foreign 2))) (finish-output) (egcl::%exit 0))
"""
if "QEMU_LD_PREFIX" not in os.environ and "EGCL" not in os.environ:
    with tempfile.TemporaryDirectory() as tmp:
        (Path(tmp) / "tail.lisp").write_text(TAIL)
        proc = subprocess.run([root / "target/release/egcl-bootstrap", "--cold-file",
                               root / "build/compiler.cold", "tail.lisp"],
                              cwd=tmp, text=True, capture_output=True, timeout=300)
        assert proc.stdout == "(-9 -9 NIL)\n" and proc.returncode == 0, proc
        print("primitives in result position passed")

