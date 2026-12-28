;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; ICL's process and server functions, in one image.

(in-package #:icl)

;;; ─────────────────────────────────────────────────────────────────────────────
;;; The backend is this image
;;; ─────────────────────────────────────────────────────────────────────────────

(defun ensure-backend ()
  (unless *slynk-connected-p*
    (slynk-connect)
    (inject-icl-runtime))
  t)
(defun inferior-lisp-alive-p () t)
(defun stop-inferior-lisp () nil)
(defun restart-backend () (error "Reload the page to restart Lisp."))
;; The page interrupts a running evaluation itself.
(defun interrupt-backend-eval () nil)

(defun backend-eval (string) (slynk-eval-form string))
(defun backend-eval-internal (string) (slynk-eval-form-internal string))
(defun backend-eval-capture (string) (slynk-eval-form-capturing string))
(defun backend-eval-all-capture (string) (slynk-eval-all-capturing string))
(defun backend-documentation (name type) (slynk-documentation name type))
(defun backend-describe (name) (slynk-describe name))
(defun backend-apropos (pattern) (slynk-apropos pattern))
(defun backend-set-package (package-name) (slynk-set-package package-name))

;; ICL asks for the backtrace once the error is handled and its frames are gone.
(let ((wrapper #'%eval-wrapper-code) (mark "(setf captured-ctype"))
  (defun %eval-wrapper-code (string &rest options)
    (let* ((code (apply wrapper string options))
           (at (search mark code)))
      (when at
        (setf code (concatenate 'string (subseq code 0 at) "(slynk::note-backtrace) "
                                (subseq code at))))
      ;; ICL's inspector calls the object * and its root **. Only a LET can.
      (let* ((form "(symbol-macrolet ((* current-obj)")
             (at (search form code)))
        (if at
            (concatenate 'string (subseq code 0 at) "(let ((* current-obj)"
                         (subseq code (+ at (length form))))
            code)))))

(define-command slots (expr-string)
  "Show slot names and values for an object.
Example: ,slots (find-class 'standard-object)"
  (let ((data (slynk-inspect-object expr-string)))
    (if data
        (loop for (label value) in (parse-inspector-content (first (getf data :content)))
              do (format t "~&  ~A: ~A~%" label value))
        (format t "~&Could not evaluate ~A.~%" expr-string))))

;; These need another process, a sampling profiler or SBCL's coverage tool.
(dolist (name '("profile" "profile-start" "profile-stop" "profile-reset" "flame" "flame-time"
                "flame-alloc" "cover-start" "cover-stop" "cover-reset" "cover-load" "cover-ql"
                "cover-report" "explain" "ai-cli" "sql"))
  (let ((command (find-command name)))
    (when command
      (setf (command-function command)
            (let ((name name))
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (format t "~&,~A is not available in the browser.~%" name)))))))

(defun start-browser (&key &allow-other-keys) nil)
(defun stop-browser () nil)
(defun stop-mcp-http-server () nil)
(defun stop-eval-generation-poller () nil)
(defun start-ws-keepalive () nil)
(defun stop-ws-keepalive () nil)

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Output: at once at a newline, else when Lisp waits or after 50 ms
;;; ─────────────────────────────────────────────────────────────────────────────

(defvar *unflushed* '() "Streams with output the page has not had.")
(defvar *flushed-at* 0)

(defun flush-terminal ()
  (loop while *unflushed*
        do (trivial-gray-streams:stream-force-output (pop *unflushed*)))
  (setf *flushed-at* (get-internal-real-time)))

(defun ws-schedule-flush (stream)
  (pushnew stream *unflushed*)
  (when (> (- (get-internal-real-time) *flushed-at*)
           (* 0.05 internal-time-units-per-second))
    (flush-terminal)))

;; FRESH-LINE asks where the terminal is.
(defvar *at-line-start* t)
(defmethod trivial-gray-streams:stream-write-char :after ((stream ws-output-stream) char)
  (setf *at-line-start* (char= char #\Newline)))
(defmethod trivial-gray-streams:stream-write-string :after
    ((stream ws-output-stream) string &optional start end)
  (let ((end (or end (length string))))
    (when (< (or start 0) end)
      (setf *at-line-start* (char= (char string (1- end)) #\Newline)))))
(defmethod trivial-gray-streams:stream-start-line-p ((stream ws-output-stream)) *at-line-start*)
(defmethod trivial-gray-streams:stream-fresh-line ((stream ws-output-stream))
  (unless *at-line-start* (terpri stream) t))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Input for the user's code: lines that the terminal edits
;;; ─────────────────────────────────────────────────────────────────────────────

(defclass line-input-stream (trivial-gray-streams:fundamental-character-input-stream)
  ((terminal :initarg :terminal :reader terminal)
   (line :initform "" :accessor line)
   (start :initform 0 :accessor start)))

(defmethod trivial-gray-streams:stream-read-char ((stream line-input-stream))
  (with-slots (terminal line start) stream
    (when (= start (length line))
      (setf line (or (backend-read-line terminal *standard-output*) "")
            start 0))
    (if (string= line "")
        :eof
        (prog1 (char line start) (incf start)))))
(defmethod trivial-gray-streams:stream-unread-char ((stream line-input-stream) char)
  (declare (ignore char))
  (decf (start stream))
  nil)
(defmethod trivial-gray-streams:stream-listen ((stream line-input-stream))
  (< (start stream) (length (line stream))))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; The REPL
;;; ─────────────────────────────────────────────────────────────────────────────

(defun start-browser-repl-thread ()
  "Queue the REPL, as src/browser-server.lisp does. It runs for as long as the page."
  (let* ((in (make-instance 'ws-input-stream :resource *repl-resource*))
         (out (make-instance 'ws-output-stream :client nil))
         (terminal (make-two-way-stream in out)))
    (setf slynk-client:*input-stream* (make-instance 'line-input-stream :terminal in)
          (repl-thread *repl-resource*)
          (bt:make-thread
           (lambda ()
             (let* ((session (make-repl-session :name "Browser" :output-stream out
                                                :input-stream in))
                    (*current-session* session)
                    (*standard-input* in)
                    (*standard-output* out)
                    (*error-output* out)
                    (*trace-output* out)
                    (*terminal-io* terminal)
                    (*query-io* terminal)
                    (*debug-io* terminal)
                    (*in-repl* t)
                    (*input-count* 0))
               (load-history session)
               (print-banner)
               ;; The page has no process to end, so ,quit starts a new REPL.
               (loop (repl-loop session))))
           :name "browser-repl"))))

;; RUN-EDITOR drops input that is there before its prompt, for late answers from
;; a terminal. The page sends none, only what the user typed ahead.
(defun char-available-p () nil)

(defmethod hunchensocket:text-message-received :after ((resource repl-resource) client message)
  "Give the terminal's text colors that suit the page's light or dark theme."
  (declare (ignore client))
  (when (search "\"dark-mode-preference\"" message)
    (let ((theme (if (or (null *current-browser-theme*)
                         (browser-theme-dark-p *current-browser-theme*))
                     *default-dark-terminal-theme*
                     *default-light-terminal-theme*)))
      (apply-terminal-theme theme)
      (setup-highlight-colors))))

;;; A notebook cell's editor is ICL's editor too, and one thread runs one editor
;;; at a time. To let the REPL or another cell have the keyboard, close the open
;;; cell with its text, but do not run it.
(defvar *parked-cells* '())

(defmethod hunchensocket:text-message-received :before ((resource repl-resource) client message)
  (declare (ignore client))
  (when (plusp (hash-table-count *nb-editors*))
    (let* ((json (ignore-errors (com.inuoe.jzon:parse message)))
           (type (and json (gethash "type" json))))
      (when (member type '("input" "paste" "edit-cell") :test #'equal)
        (loop for id being the hash-keys of *nb-editors* using (hash-value editor)
              unless (or (equal id (gethash "cellId" json))
                         (member id *parked-cells* :test #'equal))
                do (push id *parked-cells*)
                   ;; Shift-Enter ends the edit and keeps the text.
                   (loop for char across (format nil "~C[13;2u" #\Escape)
                         do (chanl:send (nb-editor-channel editor) char)))))))

(defmethod hunchensocket:send-text-message :around ((client repl-client) message)
  (when (and *parked-cells* (search "\"cell-edited\"" message))
    (let* ((json (com.inuoe.jzon:parse message))
           (id (gethash "cellId" json)))
      (when (member id *parked-cells* :test #'equal)
        (setf *parked-cells* (remove id *parked-cells* :test #'equal)
              (gethash "submitted" json) nil
              message (com.inuoe.jzon:stringify json)))))
  (call-next-method client message))

;;; The page keeps files under the home directory from one visit to the next.
(defvar *saved-history* nil "The history that is in the file.")
(defun idle ()
  "Do what is due before Lisp waits for the page."
  (flush-terminal)
  (when *current-session*
    (let ((history (repl-session-history *current-session*)))
      (unless (eq history *saved-history*)
        ;; What LOAD-HISTORY read is saved already.
        (when *saved-history* (save-history *current-session*))
        (setf *saved-history* (or history '(nil)))))))

;; Cells refer to these before anything has defined them.
(defvar cl-user::*icl-displayed* nil)
(defvar cl-user::*icl-widgets* nil)
(defvar cl-user::*icl-out* (make-hash-table))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Start
;;; ─────────────────────────────────────────────────────────────────────────────

(defun main ()
  "Serve the page for as long as it is open."
  (setf icl-web::*to-page* *standard-output*
        icl-web:*idle-hook* 'idle
        *standard-output* *error-output*
        ;; An interrupt can come between evaluations. Go back to the prompt.
        *debugger-hook* (lambda (condition hook)
                          (declare (ignore condition hook))
                          (abort))
        *interactive-debugger-enabled* nil
        *browser-terminal-active* t
        *random-state* (make-random-state t)
        *repl-resource* (make-instance 'repl-resource)
        icl-web::*resource* *repl-resource*)
  (egcl-ext:setenv "COLORTERM" "truecolor")
  ;; The page says which it prefers once it is connected.
  (apply-terminal-theme *default-dark-terminal-theme*)
  (auto-select-browser-theme t)
  (setup-highlight-colors)
  (let ((client (make-instance 'repl-client)))
    (setf (hunchensocket:clients *repl-resource*) (list client))
    (ensure-backend)
    (hunchensocket:client-connected *repl-resource* client)
    ;; The REPL runs as the first deferred thread. It ends at ,quit.
    (loop until (eq (icl-web:receive) :end)
          do (icl-web:run-deferred)
             (idle))))
