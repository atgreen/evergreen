;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Terminal building blocks: raw mode, the window size, keys and display
;;;; widths, for line editors and full-screen programs (docs/developer/terminal.md).
;;;; The runtime half is EGCL-PRIM:FOREIGN-OPERATION 22
;;;; (runtime/src/code/terminal.rs). The width tables are generated into
;;;; lisp/width-table.lisp, which the bundle loads after this file and
;;;; which returns to CL-USER.
(defpackage #:egcl-terminal
  (:use #:cl)
  (:export #:terminal-p #:terminal-size #:terminal-error #:terminal-error-errno
           #:with-raw-mode #:enable-raw-mode #:disable-raw-mode #:raw-mode-depth
           #:resized-p #:read-octets #:read-key #:*escape-timeout*
           #:display-width #:string-display-width))
(in-package #:egcl-terminal)

(define-condition terminal-error (error)
  ((errno :initarg :errno :reader terminal-error-errno)
   (operation :initarg :operation :reader terminal-error-operation))
  (:report (lambda (condition stream)
             (format stream "Terminal ~A failed: ~A" (terminal-error-operation condition)
                     (egcl-prim:foreign-operation 20 0 (terminal-error-errno condition))))))

(defun %checked (operation result)
  (when (minusp result)
    (error 'terminal-error :operation operation :errno (- result)))
  result)

(defun %fd (fd)
  (check-type fd (integer 0 2147483647))
  fd)

(defun terminal-p (&optional (fd 0))
  "True when the file descriptor FD (standard input by default) is a terminal."
  (eql 1 (egcl-prim:foreign-operation 22 0 (%fd fd))))

(defun terminal-size (&optional fd)
  "Return the window's size as (VALUES ROWS COLUMNS), or (VALUES NIL NIL)
when it is unknown. Without FD, ask standard output, then standard input."
  (let ((size (if fd
                  (egcl-prim:foreign-operation 22 3 (%fd fd))
                  (let ((size (egcl-prim:foreign-operation 22 3 1)))
                    (if (minusp size) (egcl-prim:foreign-operation 22 3 0) size)))))
    (if (minusp size)
        (values nil nil)
        (floor size 65536))))

(defun raw-mode-depth ()
  "How many ENABLE-RAW-MODE calls are in effect. Raw mode is process-wide."
  (egcl-prim:foreign-operation 22 7))

(defun enable-raw-mode (&key (fd 0) (output-processing t))
  "Put the terminal on FD in raw mode: no echo, no line editing, no signal
keys, eight-bit input. The first call saves the settings; nested calls only
count. With OUTPUT-PROCESSING, output still turns newline into CR LF. The
runtime restores the saved settings at exit and on fatal signals. Return the
new depth."
  (%checked "raw mode" (egcl-prim:foreign-operation 22 1 (%fd fd) (and output-processing t))))

(defun disable-raw-mode ()
  "Undo one ENABLE-RAW-MODE. The last restores the saved settings. Return the
remaining depth."
  (%checked "restore" (egcl-prim:foreign-operation 22 2)))

(defun %leave-to (depth)
  (loop while (> (raw-mode-depth) depth)
        do (disable-raw-mode)))

(defmacro with-raw-mode ((&key (fd 0) (output-processing t)) &body body)
  "Run BODY with the terminal on FD in raw mode, restoring it however BODY
exits. The cleanup goes back to the depth seen on entry, so an interrupt
between entering raw mode and the body cannot leave it on."
  (let ((depth (gensym "DEPTH")))
    `(let ((,depth (raw-mode-depth)))
       (unwind-protect
            (progn (enable-raw-mode :fd ,fd :output-processing ,output-processing)
                   ,@body)
         (%leave-to ,depth)))))

(defun resized-p ()
  "True when the window has changed size (SIGWINCH) since the last check by
this function, READ-OCTETS or READ-KEY."
  (eql 1 (egcl-prim:foreign-operation 22 4)))

;;; Waiting and raw reads

(defun %wait (fd timeout)
  "Wait up to TIMEOUT seconds (NIL: indefinitely) for FD. Return :READY,
:TIMEOUT or :RESIZE. A queued INTERRUPT-THREAD runs while waiting."
  (let ((deadline (and timeout
                       (+ (get-internal-real-time)
                          (* timeout internal-time-units-per-second)))))
    (loop
      (let* ((ms (if deadline
                     (max 0 (ceiling (* 1000 (- deadline (get-internal-real-time)))
                                     internal-time-units-per-second))
                     -1))
             (result (egcl-prim:foreign-operation 22 5 fd ms)))
        (case result
          ;; Deferred to the next park, or an interrupt is queued: yield
          ;; (which runs it) and ask again.
          (-65538 (egcl-thread:thread-yield))
          (0 (return :timeout))
          (1 (return :ready))
          (2 (return :resize))
          (t (%checked "wait" result)))))))

(defun read-octets (buffer &key (fd 0) (start 0) end timeout)
  "Wait up to TIMEOUT seconds (NIL: indefinitely, 0: poll) for input on FD,
then read what is there into BUFFER, an (UNSIGNED-BYTE 8) vector, from START
to END. Return (VALUES COUNT STATUS), STATUS one of :DATA, :TIMEOUT, :RESIZE
(the window changed) or :EOF. Reads the descriptor directly, past any
buffering in *STANDARD-INPUT*."
  (let ((end (or end (length buffer))))
    (check-type start (integer 0))
    (assert (<= start end (length buffer)) (start end) "Bad bounds ~D..~D" start end)
    (if (= start end)
        (values 0 :data)
        (case (%wait (%fd fd) timeout)
          (:timeout (values 0 :timeout))
          (:resize (values 0 :resize))
          (t (let* ((result (egcl-prim:foreign-operation 22 6 fd buffer start end))
                    (count (if (eql result -11) ; EAGAIN: nothing after all
                               (return-from read-octets (values 0 :timeout))
                               (- (%checked "read" result) start))))
               (if (zerop count) (values 0 :eof) (values count :data))))))))

;;; Keys. Input is read into a small buffer, so a key that arrives with
;;; others (a paste, or a fast typist) is decoded from what is left.

(defvar *escape-timeout* 0.05
  "Seconds READ-KEY waits for the rest of an escape sequence before taking
ESC as the Escape key.")

(defvar *input* (make-array 256 :element-type '(unsigned-byte 8)))
(defvar *input-start* 0)
(defvar *input-end* 0)
(defvar *resize-pending* nil)
(push (lambda () (setq *input-start* 0 *input-end* 0 *resize-pending* nil))
      egcl-ext:*init-hooks*)

(defun %next-byte (fd timeout)
  "The next input octet, or :TIMEOUT, :RESIZE or :EOF."
  (when (< *input-start* *input-end*)
    (return-from %next-byte
      (prog1 (aref *input* *input-start*) (incf *input-start*))))
  (multiple-value-bind (count status) (read-octets *input* :fd fd :timeout timeout)
    (cond ((eq status :data)
           (setq *input-start* 1 *input-end* count)
           (aref *input* 0))
          (t status))))

(defun %unread-byte ()
  (decf *input-start*))

(defun %following (fd timeout)
  "The next octet of a sequence, or NIL when none comes within TIMEOUT. A
resize seen meanwhile is reported by the next READ-KEY."
  (let ((byte (%next-byte fd timeout)))
    (cond ((integerp byte) byte)
          (t (when (eq byte :resize) (setq *resize-pending* t))
             nil))))

(defun %utf-8 (lead fd timeout)
  "The character LEAD starts. A malformed sequence is U+FFFD."
  (let ((count (cond ((< lead #x80) 0)
                     ((= (logand lead #xE0) #xC0) 1)
                     ((= (logand lead #xF0) #xE0) 2)
                     ((= (logand lead #xF8) #xF0) 3)
                     (t (return-from %utf-8 (code-char #xFFFD)))))
        (code (logand lead (case (integer-length (logxor lead #xFF))
                             (8 #x7F) (6 #x1F) (5 #x0F) (t #x07)))))
    (dotimes (i count)
      (let ((byte (%following fd timeout)))
        (unless (and byte (= (logand byte #xC0) #x80))
          (when byte (%unread-byte))
          (return-from %utf-8 (code-char #xFFFD)))
        (setq code (logior (ash code 6) (logand byte #x3F)))))
    (if (or (> code #x10FFFF) (<= #xD800 code #xDFFF)
            (< code (case count (0 0) (1 #x80) (2 #x800) (t #x10000))))
        (code-char #xFFFD)
        (code-char code))))

(defun %modifiers (parameter)
  "The modifier keys an xterm parameter (1 + bits) names."
  (when (and parameter (> parameter 1))
    (let ((bits (1- parameter)))
      (loop for (bit key) in '((1 :shift) (2 :alt) (4 :control) (8 :meta))
            when (logtest bit bits) collect key))))

(defun %letter-key (byte)
  (case (code-char byte)
    (#\A :up) (#\B :down) (#\C :right) (#\D :left) (#\E :begin)
    (#\H :home) (#\F :end) (#\Z :backtab)
    (#\P :f1) (#\Q :f2) (#\R :f3) (#\S :f4)))

(defun %tilde-key (number)
  (case number
    ((1 7) :home) (2 :insert) (3 :delete) ((4 8) :end) (5 :page-up) (6 :page-down)
    (11 :f1) (12 :f2) (13 :f3) (14 :f4) (15 :f5) (17 :f6) (18 :f7) (19 :f8)
    (20 :f9) (21 :f10) (23 :f11) (24 :f12) (200 :paste-start) (201 :paste-end)))

(defun %csi (fd timeout)
  "Decode the rest of ESC [ ... as (VALUES KEY MODIFIERS)."
  (let ((parameters '()) (number nil))
    (loop
      (let ((byte (%following fd timeout)))
        (cond ((null byte) (return (values :unknown nil)))
              ((<= 48 byte 57) (setq number (+ (* 10 (or number 0)) (- byte 48))))
              ((= byte 59) (push number parameters) (setq number nil))
              ((<= #x3C byte #x3F) nil)   ; private markers: < = > ?
              ((<= #x20 byte #x2F) nil)   ; intermediates
              ((and (= byte 91) (null parameters) (null number))
               ;; The Linux console's ESC [ [ A .. E for F1 .. F5.
               (let ((next (%following fd timeout)))
                 (return (values (and next (<= 65 next 69)
                                      (nth (- next 65) '(:f1 :f2 :f3 :f4 :f5)))
                                 nil))))
              ((<= #x40 byte #x7E)
               (push number parameters)
               (setq parameters (nreverse parameters))
               (return
                 (let ((key (if (= byte 126)
                                (%tilde-key (first parameters))
                                (%letter-key byte))))
                   (if key
                       (values key (%modifiers (second parameters)))
                       (values :unknown nil)))))
              (t (return (values :unknown nil))))))))

(defun read-key (&key (fd 0) timeout (escape-timeout *escape-timeout*))
  "Read one key from the terminal on FD, waiting up to TIMEOUT seconds (NIL:
indefinitely). Return (VALUES KEY MODIFIERS). KEY is a character for text
and control keys (Return is #\\Return, Backspace usually #\\Rubout, Ctrl-A
(CODE-CHAR 1)), or one of :UP :DOWN :LEFT :RIGHT :HOME :END :BEGIN :INSERT
:DELETE :PAGE-UP :PAGE-DOWN :BACKTAB :F1 .. :F12 :ESCAPE :PASTE-START
:PASTE-END :UNKNOWN, or :RESIZE when the window changed size, :EOF at end of
input, or NIL when TIMEOUT expired. MODIFIERS lists :SHIFT, :ALT, :CONTROL
or :META where the terminal reports them; Alt (ESC before a character) shows
as :ALT. Use inside WITH-RAW-MODE."
  (when *resize-pending*
    (setq *resize-pending* nil)
    (return-from read-key (values :resize nil)))
  (let ((byte (%next-byte fd timeout)))
    (case byte
      (:timeout (values nil nil))
      ((:resize :eof) (values byte nil))
      (27
       (let ((next (%following fd escape-timeout)))
         (cond ((null next) (values :escape nil))
               ((= next 91) (%csi fd escape-timeout))
               ((= next 79)
                (let* ((last (%following fd escape-timeout))
                       (key (and last (%letter-key last))))
                  (values (or key :unknown) nil)))
               ((= next 27) (%unread-byte) (values :escape nil))
               (t (values (%utf-8 next fd escape-timeout) '(:alt))))))
      (t (values (%utf-8 byte fd escape-timeout) nil)))))

;;; Display widths

(defun %in-ranges-p (code ranges)
  "True when CODE lies in one of the (low, high) character pairs of RANGES."
  (let ((low 0) (high (1- (floor (length ranges) 2))))
    (loop
      (when (> low high) (return nil))
      (let* ((middle (floor (+ low high) 2))
             (base (* 2 middle)))
        (cond ((< code (char-code (char ranges base))) (setq high (1- middle)))
              ((> code (char-code (char ranges (1+ base)))) (setq low (1+ middle)))
              (t (return t)))))))

(defun display-width (character)
  "The number of terminal cells CHARACTER takes: 0 for controls, combining
marks and other zero-width characters, 2 for East Asian Wide and Fullwidth
characters, 1 otherwise."
  (let ((code (char-code character)))
    (cond ((< code 32) 0)
          ((< code 127) 1)
          ((< code 160) 0)
          ((< code #x300) 1)
          ((%in-ranges-p code (%zero-width-ranges)) 0)
          ((< code #x1100) 1)
          ((%in-ranges-p code (%wide-ranges)) 2)
          (t 1))))

(defun string-display-width (string &key (start 0) end)
  "The number of terminal cells the characters of STRING from START to END take."
  (let ((end (or end (length string))))
    (loop for i from start below end
          sum (display-width (char string i)))))

(provide :egcl-terminal)
