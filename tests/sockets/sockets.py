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
;; Winsock numbers its errors from 10000.
(check (errno-of (lambda () (egcl::%socket-listen "127.0.0.1" *port* 5 nil))) #+windows 10048 #-windows 98)
(egcl::%socket-close *listener*)
(check (egcl::%socket-local-port *listener*) nil)
(check (egcl::%socket-listener-local-name *listener*) nil)
(check (errno-of (lambda () (egcl::%socket-connect "127.0.0.1" *port*))) #+windows 10061 #-windows 111)
(check (errno-of (lambda () (egcl::%socket-accept *listener*))) #+windows 10009 #-windows 9)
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

;;; The EGCL-SOCKETS interface: error kinds, options, non-blocking
;;; accept, character streams, UDP and name lookups.
(defun kind-of (thunk)
  (handler-case (progn (funcall thunk) :no-error)
    (error (e) (egcl-sockets:socket-os-error-kind e))))
(check (eq 'egcl-ext:socket-os-error-kind 'egcl-sockets:socket-os-error-kind) t)
(check (kind-of (lambda () (egcl::%socket-connect "127.0.0.1" *port*))) :connection-refused)
(check (kind-of (lambda () (egcl::%socket-connect "host.invalid" 80))) :host-not-found)
(check (kind-of (lambda () (egcl::%socket-accept *listener*))) :bad-file-descriptor)

(defvar *l2* (egcl-sockets:socket-listen "127.0.0.1" 0 :reuse-address nil))
(defvar *p2* (nth-value 1 (egcl-sockets:socket-local-name *l2*)))
(check (kind-of (lambda () (egcl-sockets:socket-listen "127.0.0.1" *p2*))) :address-in-use)
(check (egcl-sockets:socket-option *l2* :reuse-address) nil)
(check (egcl-sockets:socket-accept *l2* :wait nil) nil)

(defvar *c2* (egcl-sockets:socket-connect "127.0.0.1" *p2* :timeout 2 :element-type 'character))
(check (egcl::%socket-listener-ready-p *l2* 2000) t)
(defvar *s2* (egcl-sockets:socket-accept *l2* :wait nil :element-type 'character))
(check (typep *s2* 'egcl-sockets:socket-stream) t)
(check (multiple-value-list (egcl-sockets:socket-peer-name *c2*))
       (list (octets 127 0 0 1) *p2*))

;; Options read back what was set.
(check (progn (setf (egcl-sockets:socket-option *c2* :tcp-nodelay) t)
              (egcl-sockets:socket-option *c2* :tcp-nodelay))
       t)
(check (progn (setf (egcl-sockets:socket-option *c2* :tcp-nodelay) nil)
              (egcl-sockets:socket-option *c2* :tcp-nodelay))
       nil)
(check (progn (setf (egcl-sockets:socket-option *c2* :keepalive) t)
              (egcl-sockets:socket-option *c2* :keepalive))
       t)
(check (egcl-sockets:socket-option *c2* :receive-timeout) nil)
;; 200 ms is a whole number of ticks on 100, 250 and 1000 Hz kernels.
;; A 250 Hz kernel rounds 250 ms up to 252 ms.
(check (progn (setf (egcl-sockets:socket-option *c2* :receive-timeout) 1/5)
              (egcl-sockets:socket-option *c2* :receive-timeout))
       1/5)
(check (egcl::%socket-read-timeout *c2*) 200)
(check (progn (setf (egcl-sockets:socket-option *c2* :send-timeout) 2)
              (egcl-sockets:socket-option *c2* :send-timeout))
       2)
(check (progn (setf (egcl-sockets:socket-option *c2* :receive-timeout) nil)
              (egcl-sockets:socket-option *c2* :receive-timeout))
       nil)
(check (progn (setf (egcl-sockets:socket-option *c2* :receive-buffer) 65536)
              (>= (egcl-sockets:socket-option *c2* :receive-buffer) 65536))
       t)
(check (plusp (egcl-sockets:socket-option *c2* :send-buffer)) t)
(check (handler-case (egcl-sockets:socket-option *c2* :no-such-option)
         (error () :error))
       :error)

;; Character streams encode and decode UTF-8 and stay bivalent.
(check (stream-element-type *c2*) 'character)
(write-string "héllo €𝄞" *c2*)
(terpri *c2*)
(write-char #\x *c2*)
(write-byte 10 *c2*)
(write-line "second" *c2*)
(write-sequence (octets 206 187) *c2*)
(write-char #\Newline *c2*)
(check (fresh-line *c2*) nil)
(force-output *c2*)
(check (read-line *s2*) "héllo €𝄞")
(check (read-char *s2*) #\x)
(check (peek-char nil *s2*) #\Newline)
(check (read-byte *s2*) 10)
(check (read-line *s2*) "second")
(check (read-char *s2*) (code-char 955))
(check (progn (unread-char (code-char 955) *s2*) (read-char *s2*)) (code-char 955))
(check (read-char *s2*) #\Newline)
(write-sequence (octets 255 65) *c2*)
(format *c2* "~A~%" 42)
(force-output *c2*)
(check (read-char *s2*) (code-char #xfffd))
(check (read-line *s2*) "A42")
(check (let ((s (make-string 3))) (write-string "abcdef" *s2*) (finish-output *s2*)
            (list (read-sequence s *c2*) s))
       '(3 "abc"))
(check (read-char-no-hang *c2*) #\d)
(close *s2*)
(check (read-line *c2* nil :eof) "ef")
(check (read-char *c2* nil :eof) :eof)
(close *c2*)
(egcl-sockets:socket-close *l2*)
(check (kind-of (lambda () (egcl-sockets:socket-accept *l2* :wait nil))) :bad-file-descriptor)

;; UDP: unconnected send-to and receive-from, then a connected pair.
(defvar *u1* (egcl-sockets:udp-open :local-host "127.0.0.1" :local-port 0))
(defvar *u2* (egcl-sockets:udp-open))
(check (typep *u1* 'egcl-sockets:datagram-socket) t)
(defvar *up1* (nth-value 1 (egcl-sockets:socket-local-name *u1*)))
(check (typep *up1* '(integer 1 65535)) t)
(check (egcl-sockets:udp-send *u2* (octets 1 2 3 4 5) :start 1 :host "127.0.0.1" :port *up1*) 4)
(check (let ((buf (make-array 16 :element-type '(unsigned-byte 8))))
         (multiple-value-bind (n host port) (egcl-sockets:udp-receive *u1* buf)
           (list n (subseq buf 0 n) host
                 (eql port (nth-value 1 (egcl-sockets:socket-local-name *u2*))))))
       (list 4 (octets 2 3 4 5) (octets 127 0 0 1) t))
(egcl-sockets:udp-connect *u2* "127.0.0.1" *up1*)
(check (multiple-value-list (egcl-sockets:socket-peer-name *u2*)) (list (octets 127 0 0 1) *up1*))
(check (egcl-sockets:udp-send *u2* (octets 9 8 7)) 3)
(check (let ((buf (make-array 2 :element-type '(unsigned-byte 8))))
         (list (egcl-sockets:udp-receive *u1* buf) buf))
       (list 2 (octets 9 8)))
(check (progn (setf (egcl-sockets:socket-option *u1* :broadcast) t)
              (egcl-sockets:socket-option *u1* :broadcast))
       t)
(setf (egcl-sockets:socket-option *u1* :receive-timeout) 1/10)
(check (kind-of (lambda () (egcl-sockets:udp-receive *u1* (make-array 4 :element-type '(unsigned-byte 8)))))
       :timeout)
(defvar *u3* (egcl-sockets:udp-open :family :ipv4))
(egcl-sockets:udp-bind *u3* "127.0.0.1" 0)
(check (first (multiple-value-list (egcl-sockets:socket-local-name *u3*))) (octets 127 0 0 1))
(egcl-sockets:socket-close *u3*)
;; Sending to a closed local port: the connected socket sees the ICMP refusal.
(defvar *u4* (egcl-sockets:udp-open :host "127.0.0.1" :port *up1*))
(egcl-sockets:socket-close *u1*)
(egcl-sockets:udp-send *u4* (octets 1))
(sleep 0.1)
;; A refusal that never arrives (wine drops it) fails instead of hanging.
(setf (egcl-sockets:socket-option *u4* :receive-timeout) 2)
(check (kind-of (lambda () (egcl-sockets:udp-receive *u4* (make-array 4 :element-type '(unsigned-byte 8)))))
       :connection-refused)
(egcl-sockets:socket-close *u4*)
(egcl-sockets:socket-close *u2*)
(check (kind-of (lambda () (egcl-sockets:udp-send *u2* (octets 1)))) :bad-file-descriptor)

;; IPv6-only on an IPv6 datagram socket, when the host has IPv6.
(defvar *u6* (ignore-errors (egcl-sockets:udp-open :family :ipv6 :ipv6-only t)))
(check (or (null *u6*) (egcl-sockets:socket-option *u6* :ipv6-only)) t)
(when *u6* (egcl-sockets:socket-close *u6*))

;; Name lookups.
(check (egcl-sockets:resolve-host "127.0.0.1") (list (octets 127 0 0 1)))
(check (egcl-sockets:resolve-host "::1") (list (octets 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1)))
(check (kind-of (lambda () (egcl-sockets:resolve-host "host.invalid"))) :host-not-found)
(check (stringp (egcl-sockets:reverse-lookup (octets 127 0 0 1))) t)
(check (egcl-sockets:socket-os-error-kind
        (make-condition 'egcl-ext:io-timeout :stream nil :format-control "" :format-arguments nil))
       :timeout)
"""

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    (work / "test.lisp").write_text(CHECKS + '\n(format t "done~%")\n', encoding="utf-8")
    env = dict(PATH="/nonexistent", HOME=str(work))
    if "QEMU_LD_PREFIX" in os.environ:
        env["QEMU_LD_PREFIX"] = os.environ["QEMU_LD_PREFIX"]
    if os.name == "nt":
        # Winsock does not start without it (WSAEPROVIDERFAILEDINIT).
        env["SYSTEMROOT"] = os.environ["SYSTEMROOT"]
        # The Windows homes, isolated as HOME is: ASDF's cache needs one.
        for name in ("USERPROFILE", "LOCALAPPDATA", "APPDATA"):
            env[name] = str(work)
    proc = subprocess.run([egcl, "--noinform", "--no-userinit"], input='(load "test.lisp")\n',
                          text=True, encoding="utf-8", cwd=work, env=env, capture_output=True, timeout=300)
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

