;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; One object per canonical name. All aliases share the same identity.
(declaim (special *registry*))

;;; EGCL-EXT environment entry points share the package library's links.
(defun %%build-fingerprint () (%build-id))
(defun %lisp-implementation-version () (%runtime-version))

(defun %provide (module)
  (let ((name (string module)))
    (unless (member name *modules* :test #'string=)
      (push name *modules*)))
  t)

(defun %events-start () (%event-control "start") t)
(defun %events-stop () (%event-control "stop") nil)
(defun %events-reset () (%event-control "reset") nil)
(defun %events-count () (values (parse-integer (%event-control "count"))))
(defun %events-report () (write-string (%event-control "report") *trace-output*) nil)
(defun %events-summary () (write-string (%event-control "summary") *trace-output*) nil)
(defun %events-json (&optional (stream *trace-output*))
  (let ((text (%event-control "json")))
    (if stream (progn (write-line text stream) nil) text)))

;;; The runtime produces fixnums only. Keep names and formatting in Lisp.
(defun %memory-snapshot (&key histogram)
  (let ((v (%thread-op :memory histogram)))
    (loop for key in '(:allocated-bytes :arena-committed-bytes :arena-reserved-bytes
                       :live-at-last-major-bytes :collections :major-collections :gc-pause-us
                       :native-code-bytes :jit-metadata-bytes :code-bodies
                       :worker-stack-bytes :fiber-stack-bytes :workers :fibers
                       :old-cons-bytes :old-string-bytes :old-double-bytes
                       :old-packed-vector-bytes :old-vector-bytes :old-closure-bytes
                       :old-instance-bytes :old-other-bytes)
          for i from 0 below (length v)
          append (list key (svref v i)))))

(defun %memory-diff (baseline &optional (current (%memory-snapshot :histogram
                                                (getf baseline :old-cons-bytes))))
  (loop for (key value) on baseline by #'cddr
        for new = (getf current key)
        when new append (list key (- new value))))

(defun %watchdog-kick () (%event-control "kick") nil)
(defun %flight-json (&optional (stream *trace-output*) triggered)
  (let ((text (%event-control (if triggered "triggered" "flight"))))
    (if stream (progn (write-line text stream) nil) text)))

(defun %retaining-path (object &key (limit 250000) (from nil fromp))
  (unless (typep limit '(integer 1 250000))
    (error 'type-error :datum limit :expected-type '(integer 1 250000)))
  (if fromp
      (concatenate 'string (symbol-name from) " "
                   (%thread-op :retention object limit (symbol-value from)))
      (%thread-op :retention object limit)))

(defun %diagnostic-report (&optional condition (restarts (when condition (compute-restarts condition))))
  ;; Only the caller's explicit Lisp request can consult restart tests.
  (let* ((type (and condition (type-of condition)))
         (kind (and type (symbolp type) (symbol-name type)))
         (names (loop for r in restarts repeat 16
                      when (restart-name r) collect (symbol-name (restart-name r)))))
    (%diagnostic-snapshot t kind names)))

(defun %diagnostic-snapshot (json kind names)
  ;; Return to a poll between checks so we can answer our own request,
  ;; run other fibers and cooperate with a pending collection.
  (unwind-protect
       (progn
         (%thread-op :start-dump)
         (loop for text = (if json (%thread-op :read-json kind names) (%thread-op :read-dump))
               when text return text do (sleep 0.001)))
    (%thread-op :cancel-dump)))

(defun %dump-threads (&optional (stream *error-output*))
  (let ((text (%diagnostic-snapshot nil nil nil)))
    (if stream (progn (write-string text stream) nil) text)))

;;; EGCL-THREAD lifecycle. Handles are opaque runtime identities. A status
;;; of zero is live, one is a normal return and two is a failed worker.
(defstruct (%thread (:constructor %new-thread (key)) (:predicate %thread-handle-p) (:copier nil)) key)
;;; EGCL-THREAD:THREAD-P.
(defun %thread-p (x) (%thread-handle-p x))

(defun %thread-handle (key)
  ;; Installation returns the winner if another execution looked up
  ;; this thread while the descriptor was being allocated.
  (or (%thread-op :handle key) (%thread-op :handle key (%new-thread key))))

(defun %registered-key (thread)
  (when (%thread-p thread)
    (let ((key (%thread-key thread)))
      (when (eq thread (%thread-op :handle key)) key))))

(defun %current-thread () (%thread-handle (%thread-op :current)))
(defun %live-team-p () (%thread-op :busy))
;;; The initial thread is named as on SBCL. Other threads keep the name
;;; they were made with, which may be NIL.
(defun %thread-name (thread)
  (let ((key (%registered-key thread)))
    (if (eql key 0) "main thread" (%thread-op :name key))))
(defun %thread-alive-p (thread) (eq (%thread-op :status (%registered-key thread)) 0))
(defun %thread-yield () (%thread-op :yield))

;;; Native-stack continuations for a language frontend (eg2-zdjt). Each
;;; of these must run in a frame of its own: the runtime finds the frames
;;; to copy through this frame's saved frame pointer. A caller therefore
;;; never calls one in tail position.
;;; FRAME-MARK returns where the frames called by its caller end, or NIL.
;;; With DEPTH true it returns the saved-packet depth instead.
(defun %frame-mark (&optional depth)
  (if depth (%thread-op :frame-mark t) (%thread-op :frame-mark)))
;;; CAPTURE-FRAMES copies the frames from its caller up to the mark LIMIT.
;;; BELOW is the saved-packet depth at that mark.
;;; It returns a segment vector, or a fixnum that says why it refused.
;;; When REINSTATE-FRAMES puts the segment back, this call returns a
;;; second time with the value passed there.
(defun %capture-frames (limit below) (%thread-op :capture-frames limit below))
;;; REINSTATE-FRAMES puts back SEGMENTS, a simple vector with the innermost
;;; first, under the caller's current mark LIMIT. It returns only to
;;; refuse, with a fixnum.
(defun %reinstate-frames (segments limit value)
  (%thread-op :reinstate-frames segments limit value))

(defun %sleep (seconds)
  (%require (and (realp seconds) (>= seconds 0)))
  ;; Park in the runtime, not in a helper that holds the heap lock, so
  ;; other threads run and collect meanwhile. Waking early, for an
  ;; interrupt, resumes the wait.
  (let ((total (ceiling (* seconds 1000000))) (start (%thread-op :micros)))
    (loop
      (let ((left (- total (- (%thread-op :micros) start))))
        (when (<= left 0) (return))
        (%thread-op :sleep (min left 60000000)))))
  nil)

;;; Run FUNCTION in THREAD at its next safepoint, nested below whatever it
;;; was doing, which then resumes, as SBCL's INTERRUPT-THREAD does. A
;;; parked thread wakes to run it. Interrupts run one at a time, in the
;;; order queued. A THROW or RETURN-FROM cannot leave the interrupt: it
;;; stops at the interrupted code (eg2-ynwn.19).
;;; Print THREAD's Lisp frames, innermost first, as of its next poll.
;;; Like SBCL's (interrupt-thread th #'print-backtrace), it interrupts the
;;; thread to record them, then prints them here.
(defun %print-thread-backtrace (thread &key (stream *standard-output*) (count 20) timeout bindings)
  (unless (and (integerp count) (not (minusp count)))
    (error 'type-error :datum count :expected-type '(integer 0)))
  ;; A running fiber reports its carrier as CURRENT-THREAD. Interrupt
  ;; this execution instead. The carrier cannot run until we give back
  ;; control, and its suspended frames are not the fiber's frames.
  (when (and bindings (not (eq thread (%current-thread))))
    (error "Binding capture requires the current execution"))
  (let* ((fiber (and (eq thread (%current-thread)) (%current-fiber)))
         (key (if fiber (%fiber-id fiber) (%registered-key thread)))
         (limit (min count most-positive-fixnum))
         ;; A thread interrupt or FFI callback cannot wait for another
         ;; interrupt on this execution. Its caller is already suspended.
         (nested (%thread-op :nested key))
         (snapshot (and nested (%thread-op :bindings limit)))
         (done nested) (start (%timeout-start timeout)))
    ;; Avoid capturing an unrelated stack if the request is still queued
    ;; when the debugger stops waiting for a foreign call to return.
    (unless nested
      (when (eql (%thread-op :interrupt key
                             (lambda ()
                               (unless done
                                 (if bindings (setf snapshot (%thread-op :bindings limit)) (%thread-op :record-frames))
                                 (setf done t)))) 0)
        (error "Thread ~A has finished" (%thread-name thread))))
    (loop until (or done (not (%thread-alive-p thread))) do
      (when (and start (%expired start timeout))
        (setf done t)
        (error "Thread did not reach a safepoint within ~A seconds" timeout))
      (%thread-yield))
    (format stream "Thread ~A~%" (or (%thread-name thread) "<unnamed>"))
    (let ((frames (if (or nested bindings) (and snapshot (svref snapshot 0))
                      (and done (%thread-op :backtrace key limit)))))
      (when frames (write-string frames stream)))
    (if bindings snapshot (values))))

(defun %interrupt-thread (thread function)
  (when (eql (%thread-op :interrupt (%registered-key thread) (lambda () (funcall function))) 0)
    (error "Thread ~A has finished" (%thread-name thread)))
  thread)
;;; Read the team's event count before testing a wait condition, then
;;; park only if no release, notification or exit happened since.
(defun %thread-events () (%thread-op :events))
(defun %thread-wait (seen) (%thread-op :wait seen))
(defun %all-threads ()
  (let ((threads (list (%thread-handle 0))) (id 0))
    (loop while (setq id (%thread-op :next id)) do
      (let ((handle (%thread-handle id))) (when handle (push handle threads))))
    (nreverse threads)))

(defun %make-thread (function &key name)
  (unless (or (null name) (stringp name))
    (error 'type-error :datum name :expected-type '(or null string)))
  (let ((thunk (if (symbolp function) (symbol-function function) function)))
    (unless (functionp thunk)
      (error 'type-error :datum function :expected-type '(or function symbol)))
    ;; Only a normal return builds a result packet. Even NIL and the
    ;; catch tag itself are legitimate primary values.
    (let ((id (%thread-op :spawn (lambda () (catch :egcl-thread-unhandled (list (funcall thunk)))) name)))
      (unless id (error "Could not start native thread"))
      (%thread-handle id))))

(defun %timeout-start (timeout)
  (unless (or (null timeout) (and (realp timeout) (not (minusp timeout))))
    (error 'type-error :datum timeout :expected-type '(or null (real 0))))
  (%thread-op :micros))

(defun %expired (start timeout)
  (and timeout (>= (/ (- (%thread-op :micros) start) 1000000) timeout)))

(defun %join-thread (thread &key (default nil defaultp) timeout)
  ;; As on SBCL, DEFAULT is returned instead of signalling when THREAD
  ;; did not return normally.
  (when (eq thread (%current-thread)) (error "Cannot join the current thread"))
  (multiple-value-bind (packet success)
      (%join-execution (%registered-key thread) timeout default defaultp)
    (values (if success (car packet) packet) success)))

(defun %join-execution (thread timeout &optional default defaultp)
  (let ((start (%timeout-start timeout)))
    (loop
      (let* ((seen (%thread-events))
             (status (%thread-op :status thread)))
        (cond ((null status) (error "Unknown or already joined thread"))
              ((or (eq status 1) (eq status 2))
               ;; Both threads and fibers return a cons on normal exit.
               ;; Consume the native record exactly once, even on failure.
               (let ((packet (%thread-op :take-result thread)))
                 (cond ((and (eq status 1) (consp packet)) (return (values packet t)))
                       (defaultp (return (values default nil)))
                       (t (error "Native thread failed")))))
              ((%expired start timeout)
               (return (values nil nil)))
              (t (%thread-op :wait seen thread timeout start)))))))

;;; Keep durable metadata on the Lisp heap. Ownership and wait queues
;;; live only for this execution, so restored locks start unlocked.
(defstruct (%mutex (:constructor %new-mutex (name recursive)) (:copier nil))
  name recursive
  ;; A lightweight lock, as HotSpot's: the car holds the owner's token
  ;; (NIL when free) and the cdr counts parked waiters. Only the owner
  ;; touches DEPTH.
  (word (cons nil 0))
  (depth 0))
(defstruct (%condition-variable (:constructor %new-condition-variable (name)) (:copier nil))
  name)

;;; The EGCL-THREAD class of a mutex, condition variable or thread, or
;;; NIL. CLASS-OF reaches it through its symbol.
(defun %thread-type (x)
  (cond ((%mutex-p x) 'egcl-thread:mutex)
        ((%condition-variable-p x) 'egcl-thread:condition-variable)
        ((%thread-p x) 'egcl-thread:thread)))

(defun %make-mutex (&key name recursive)
  (unless (or (null name) (stringp name))
    (error 'type-error :datum name :expected-type '(or null string)))
  (%new-mutex name recursive))

(defun %make-condition-variable (&key name)
  (unless (or (null name) (stringp name))
    (error 'type-error :datum name :expected-type '(or null string)))
  (%new-condition-variable name))

(defun %check-mutex (mutex)
  (unless (%mutex-p mutex)
    (error 'type-error :datum mutex :expected-type 'egcl-thread:mutex)))

(defun %check-cv (cv)
  (unless (%condition-variable-p cv)
    (error 'type-error :datum cv :expected-type 'egcl-thread:condition-variable)))

;;; The current execution's mutex owner token. No team lock.
(defun %mutex-token () (%thread-op :mutex-token))

(defun %grab-mutex (mutex &key (waitp t) timeout)
  (%check-mutex mutex)
  (let ((word (%mutex-word mutex)) (me (%mutex-token)))
    (cond ((eq (car word) me)
           (unless (%mutex-recursive mutex)
             (error "Recursive acquisition of a nonrecursive mutex"))
           (setf (%mutex-depth mutex) (+ (%mutex-depth mutex) 1))
           t)
          ;; Uncontended: one compare-and-swap.
          ((null (egcl-prim:atomic-operation :car word 0 nil me))
           (setf (%mutex-depth mutex) 1)
           t)
          ;; Held by a thread of an earlier run, saved in an image.
          ((let ((owner (car word)))
             (and (%abandoned-p owner me)
                  (eq owner (egcl-prim:atomic-operation :car word 0 owner me))))
           (setf (%mutex-depth mutex) 1)
           t)
          ((not waitp) nil)
          (t (%grab-contended mutex word me (%timeout-start timeout) timeout)))))

;;; Tokens carry a per-run tag above bit 31 of the fixnum.
(defun %abandoned-p (owner me)
  (and owner (not (eql (ash owner -31) (ash me -31)))))

(defun %adjust-waiters (word delta)
  (loop
    (let ((n (cdr word)))
      (when (eq n (egcl-prim:atomic-operation :cdr word 0 n (+ n delta)))
        (return)))))

;;; Count in as a waiter before each attempt, so a release that misses
;;; the count finds the lock free for the next attempt, and one that sees
;;; it signals. The runtime checks the owner again before queuing.
(defun %grab-contended (mutex word me start timeout)
  ;; A native thread can spin briefly. A fiber may be keeping the
  ;; lock owner off the very same carrier.
  (dotimes (i (if (%thread-op :current-fiber) 0 50))
    (when (null (egcl-prim:atomic-operation :car word 0 nil me))
      (setf (%mutex-depth mutex) 1)
      (return-from %grab-contended t)))
  (%adjust-waiters word 1)
  (unwind-protect
       (loop
         (when (null (egcl-prim:atomic-operation :car word 0 nil me))
           (setf (%mutex-depth mutex) 1)
           (return t))
         (when (%expired start timeout) (return nil))
         (%thread-op :wait word timeout start))
    (%adjust-waiters word -1)
    ;; An interrupt can unwind the selected waiter before it retries.
    (when (and (null (car word)) (> (cdr word) 0)) (%thread-op :wake-lock word))))

(defun %unlock-word (word me)
  (egcl-prim:atomic-operation :car word 0 me nil)
  (when (> (cdr word) 0) (%thread-op :wake-lock word)))

(defun %release-mutex (mutex &key (if-not-owner :error))
  (%check-mutex mutex)
  (unless (member if-not-owner '(:error :warn :ignore))
    (error 'type-error :datum if-not-owner :expected-type '(member :error :warn :ignore)))
  (let ((word (%mutex-word mutex)) (me (%mutex-token)))
    (cond ((not (eq (car word) me))
           (case if-not-owner
             (:error (error "Current thread does not own the mutex"))
             (:warn (warn "Current thread does not own the mutex"))))
          ((> (%mutex-depth mutex) 1)
           (setf (%mutex-depth mutex) (- (%mutex-depth mutex) 1)))
          (t (setf (%mutex-depth mutex) 0)
             (%unlock-word word me))))
  nil)

(defun %condition-wait (cv mutex &key timeout)
  (%check-cv cv)
  (%check-mutex mutex)
  (let ((word (%mutex-word mutex)) (me (%mutex-token)))
    (unless (eq (car word) me) (error "Condition wait requires ownership of the mutex"))
    (let ((start (%timeout-start timeout)) (depth (%mutex-depth mutex)))
      ;; Queue first, then release the whole depth, so a notification
      ;; after the release cannot be missed.
      (%thread-op :enqueue-waiter cv)
      (setf (%mutex-depth mutex) 0)
      (%unlock-word word me)
      (unwind-protect
           (loop
             (let* ((seen (%thread-events))
                    (status (%thread-op :wait-status (%expired start timeout))))
               (when status (return (eq status 1)))
               (%thread-op :wait seen nil timeout start)))
        (%thread-op :wait-status t)
        (%grab-mutex mutex)
        (setf (%mutex-depth mutex) depth)))))

(defun %condition-notify (cv &optional (count 1))
  (%check-cv cv)
  (unless (and (integerp count) (not (minusp count)))
    (error 'type-error :datum count :expected-type '(integer 0)))
  (%thread-op :notify cv (min count most-positive-fixnum)))

(defun %condition-broadcast (cv)
  (%check-cv cv)
  (%thread-op :notify cv nil))

(defun %%raw-environment () (%env-read))
(defun %getenv (name) (%env-read name))

(defun %setenv (name value &optional (overwrite t))
  (if (and (not overwrite) (%getenv name)) value (%env-write name value)))

(defun %unsetenv (name) (%env-remove name))

(defun %raw-command-line-arguments ()
  ;; Scan backwards so PUSH builds the list in process order.
  (let* ((text (%process-argv)) (end (1- (length text))) (args nil))
    (loop for i downfrom (1- end) to -1 do
      (when (or (= i -1) (= (char-code (char text i)) 0))
        (push (subseq text (1+ i) end) args)
        (setf end i)))
    args))

(defun %run-program (command &key input output error-output)
  ;; Only string commands request shell parsing: the runtime runs them
  ;; with /bin/sh -c, or cmd.exe on Windows. Preserve empty argv entries.
  ;; :INTERACTIVE for INPUT, OUTPUT or ERROR-OUTPUT shares this process's
  ;; descriptor. Otherwise input is empty and output is captured.
  (let ((args (if (stringp command) (list #+windows "cmd.exe" #-windows "/bin/sh") command))
        (inherit (vector (eq input :interactive) (eq output :interactive)
                         (eq error-output :interactive))))
    (unless (and (consp args) (list-length args))
      (error "Expected a command string or nonempty list of strings"))
    (let ((argv (if (stringp command) command (make-array (length args)))) (i 0))
      (unless (stringp command)
        (dolist (arg args)
          (unless (stringp arg) (error 'type-error :datum arg :expected-type 'string))
          (setf (svref argv i) arg)
          (incf i)))
      (when (or (svref inherit 1) (svref inherit 2))
        (finish-output *standard-output*)
        (finish-output *error-output*))
      (let ((result (%capture-process argv inherit)))
        (unless result (error 'file-error :pathname (pathname (car args))))
        (values (svref result 0) (svref result 1) (svref result 2))))))

(defun %save-lisp-and-die (filename &key executable application toplevel strip-docstrings report)
  (when (and application (not toplevel))
    (error "An application needs a toplevel"))
  (when strip-docstrings
    (%strip-docstrings)
    (unless (member :egcl-no-docstrings *features*)
      (push :egcl-no-docstrings *features*)))
  (egcl::%save-image (if (stringp filename) filename (namestring filename))
                     executable toplevel
                     (and report (if (stringp report) report (namestring report)))))

(defun %getcwd () (%current-directory))

(defun %chdir (namestring)
  (unless (stringp namestring)
    (error 'type-error :datum namestring :expected-type 'string))
  (if (%change-directory namestring)
      t
      (error 'file-error :pathname (pathname namestring))))

(defun %real-directory (path)
  ;; The canonical name of the directory PATH, or NIL when PATH names no
  ;; directory or is itself a symlink.
  (let* ((end (if (and (> (length path) 1) (eql (char path (1- (length path))) #\/))
                  (1- (length path))
                  (length path)))
         (slash (position #\/ path :end end :from-end t))
         (parent (cond ((null slash) ".") ((zerop slash) "/") (t (subseq path 0 slash))))
         (above (%canonical-path parent))
         (here (%canonical-path path)))
    (and (stringp above) (stringp here)
         (equal here (concatenate 'string above
                                  (if (eql (char above (1- (length above))) #\/) "" "/")
                                  (subseq path (if slash (1+ slash) 0) end) "/"))
         here)))

(defun %delete-contents (dir)
  ;; DIR is canonical. An entry is a real subdirectory only when its
  ;; canonical name is its own; any other entry, including a symlink to
  ;; a directory, is unlinked and never followed.
  (let ((entries (%directory-entries dir)) (start 0))
    (and (stringp entries)
         (dotimes (i (length entries) t)
           (when (zerop (char-code (char entries i)))
             (let* ((flagged (eql (char entries (1- i)) #\/))
                    (child (concatenate 'string dir (subseq entries start (if flagged (1- i) i))))
                    (subdirectory (concatenate 'string child "/")))
               (setf start (1+ i))
               (unless (if (and flagged (equal (%canonical-path child) subdirectory))
                           (and (%delete-contents subdirectory) (%remove-directory child))
                           (%unlink child))
                 (return nil))))))))

(defun %delete-directory (directory &key recursive)
  ;; A string is a native namestring. A pathname is translated and merged.
  (let ((name (cond ((stringp directory) directory)
                    ((pathnamep directory) (%physical-filename directory))
                    (t (error 'type-error :datum directory
                                          :expected-type '(or string pathname))))))
    (if (if recursive
            (let ((dir (%real-directory name)))
              (and dir (%delete-contents dir) (%remove-directory dir)))
            (%remove-directory name))
        t
        (error 'file-error :pathname (pathname directory)))))

(defstruct (%package (:constructor %new (canonical aliases uses index shadows)) (:copier nil))
  canonical aliases uses index shadows users present-snapshot locals local-users)

(defstruct (%registry (:constructor %new-registry (names home-index packages docs pending)) (:copier nil))
  names home-index packages docs pending macro-query standard-macros adopted-keyword-p
  keyword-package keyword-edited-p
  ;; Replacing a definition must not pin the old closure.
  (function-docs (make-hash-table :test 'eq :weakness :key :synchronized t)))

;; A fresh script needs package identities immediately. Retain the immutable
;; descriptor lists until a lookup or mutation needs the corresponding index.
(defun %descriptor-package (row)
  (%new (first row) (second row) nil (fourth row) (fifth row)))

(defun %call-with-registry-lock (fn)
  ;; A recursive runtime lock keyed by the shared registry's identity.
  (loop
    (let ((seen (%thread-op :events)))
      (when (%thread-op :try-lock *registry* t) (return))
      (%thread-op :wait seen)))
  (unwind-protect (funcall fn)
    (%thread-op :unlock *registry*)))

;;; Changes to the package graph lock the registry while other threads
;;; run, like SBCL's package graph lock. Package tables are synchronized,
;;; so readers such as FIND-SYMBOL need no lock.
(defun %package-entries (pkg)
  (let ((entries (%package-index pkg)))
    (cond ((hash-table-p entries) entries)
          ((%thread-op :busy)
           ;; Two threads must not each build and publish a table.
           (%build-package-entries-locked pkg))
          (t (%build-package-entries pkg)))))

(defun %build-package-entries-locked (pkg)
  (%call-with-registry-lock (lambda () (%build-package-entries pkg))))

(defun %build-package-entries (pkg)
  (let ((entries (%package-index pkg)))
    (if (hash-table-p entries) entries
        (let ((symbols (make-hash-table :test 'equal :size (length entries) :synchronized t)))
          (dolist (entry entries)
            (setf (gethash (first entry) symbols) (cddr entry)))
          (setf (%package-index pkg) symbols)))))

(defun %install-homes (entries pkg homes)
  (dolist (entry entries)
    (when (second entry)
      (setf (gethash (cdddr entry) homes) pkg))))

(defun %registry-homes (registry)
  ;; Keep the original entries independently of name-index materialization.
  ;; Imported symbols have only one home, even if several packages list them.
  (let ((rows (%registry-home-index registry)))
    (if (or (hash-table-p rows) (not (%thread-op :busy)))
        (%build-registry-homes registry)
        (%build-registry-homes-locked registry))))

(defun %build-registry-homes-locked (registry)
  (%call-with-registry-lock (lambda () (%build-registry-homes registry))))

(defun %build-registry-homes (registry)
  (let ((rows (%registry-home-index registry)))
    (if (hash-table-p rows) rows
        (let ((homes (make-hash-table :test 'eq :synchronized t)))
          (dolist (row rows)
            (%install-homes (cdr row) (car row) homes))
          (setf (%registry-home-index registry) homes)))))

(defun %load (descriptors &optional startup constants)
  (dolist (binding constants) (%write-cell (car binding) (cdr binding)))
  (let ((table (make-hash-table :test 'equal :synchronized t)) (homes nil)
        (pending (make-hash-table :test 'equal :synchronized t)))
    (let ((packages nil) (docs (make-hash-table :test 'equal :synchronized t)))
      (dolist (row descriptors)
        (let ((name (first row)))
          (if (and startup (not (member name startup :test #'equal)))
              (setf (gethash name pending) row)
              (let ((pkg (%descriptor-package row)))
                (when (fourth row) (push (cons pkg (fourth row)) homes))
                (when (sixth row) (setf (gethash (cons pkg t) docs) (sixth row)))
                (setf (%package-uses pkg) (third row))
                (push pkg packages)
                (setf (gethash name table) pkg)
                (dolist (alias (second row)) (setf (gethash alias table) pkg))))))
      ;; Resolve both directions only after all aliases are registered.
      (loop for pkg in packages do
        (let ((parents nil))
          (loop for name in (%package-uses pkg) do
            (let ((parent (gethash name table)))
              (push parent parents)
              (push pkg (%package-users parent))))
          (setf (%package-uses pkg) parents)))
      (let ((registry (%new-registry table homes packages docs pending)))
        ;; %REGISTER and %DELETE-PACKAGE reject changes to KEYWORD.
        ;; Cache its identity per registry. Symbol homes can still change.
        (setf (%registry-keyword-package registry) (gethash "KEYWORD" table))
        registry))))

;;; A function and its current name share documentation. Retaining an
;;; old function across redefinition preserves its own documentation.
(defun %documentation-key (object kind)
  (let ((fn (cond ((and (functionp object) (or (eq kind t) (eq kind 'function))) object)
                  ((and (eq kind 'function) (symbolp object)) (%read-function object nil))
                  ((and (eq kind 'function) (consp object) (eq (car object) 'setf)
                        (consp (cdr object)) (symbolp (second object)) (null (cddr object)))
                   (%read-function (second object) t)))))
    (if fn (values fn (%registry-function-docs *registry*))
        (values (cons object kind) (%registry-docs *registry*)))))

(defun %documentation-table () (%registry-docs *registry*))

(defun %standard-documentation (next object kind)
  (declare (ignore next))
  (multiple-value-bind (key docs) (%documentation-key object kind)
    (values (gethash key docs))))

(defun %store-documentation (object kind value)
  (unless (or (null value) (stringp value))
    (error 'type-error :datum value :expected-type '(or string null)))
  (multiple-value-bind (key docs) (%documentation-key object kind)
    (if value (setf (gethash key docs) value) (remhash key docs)))
  value)

;;; Every docstring lives in the registry's tables, or in the sixth field
;;; of a package descriptor that no lookup has materialized yet. Saving
;;; discards this process, so clearing them in place is safe.
(defun %strip-docstrings ()
  (let ((registry *registry*))
    (%call-with-registry-lock
     (lambda ()
       (clrhash (%registry-docs registry))
       (clrhash (%registry-function-docs registry))
       (let ((pending (%registry-pending registry)))
         (maphash (lambda (name row)
                    (when (sixth row)
                      (let ((copy (copy-list row)))
                        (setf (sixth copy) nil)
                        (setf (gethash name pending) copy))))
                  pending))))))

(defun %list-all-packages ()
  ;; Descriptors arrive in canonical name order. Copy the reverse list
  ;; so callers can mutate the returned spine without changing the registry.
  (let ((result nil))
    (loop for pkg in (%registry-packages *registry*) do (push pkg result))
    result))

(defun %symbol-package (symbol)
  (%require (symbolp symbol))
  (let ((pkg (gethash symbol (%registry-homes *registry*)))) pkg))

(defun %packagep (x) (%package-p x))

(defun %global-package (name)
  (values (gethash name (%registry-names *registry*))))

(defun %local-package (name owner)
  (when (%package-p owner)
    (cdr (assoc name (%package-locals owner) :test #'equal))))

(defun %find-package (designator)
  (if (%package-p designator) designator
      (let ((name (string designator)))
        ;; The initial *PACKAGE* itself is looked up before its first binding.
        (or (%local-package name (%read-cell '*package* nil))
            (%global-package name)))))

(defun %package-prefix (home)
  ;; Prefer a local spelling. If the current package shadows the
  ;; canonical name, try a global nickname that still denotes HOME.
  (dolist (pair (%package-locals *package*))
    (when (eq home (cdr pair)) (return-from %package-prefix (car pair))))
  (let ((name (%package-canonical home)))
    (unless (%local-package name *package*) (return-from %package-prefix name))
    (dolist (alias (%package-aliases home))
      (when (eq home (find-package alias)) (return-from %package-prefix alias)))
    (when *print-readably* (error 'print-not-readable :object home))
    name))

(defun %resolve (designator)
  (let ((pkg (find-package designator)))
    (if (and pkg (%package-canonical pkg)) pkg (error 'package-error :package designator))))

(defun %package-name (designator)
  (%package-canonical (if (packagep designator) designator (%resolve designator))))
(defun %package-nicknames (designator) (%package-aliases (%resolve designator)))

(defun %find-symbol (name &optional (designator *package*))
  (%require (stringp name))
  (let* ((pkg (%resolve designator)) (entry (gethash name (%package-entries pkg)))
         (uses (%package-uses pkg)))
    (when entry (return-from %find-symbol (values (cdr entry) (car entry))))
    (loop while uses do
      (let ((item (gethash name (%package-entries (car uses)))))
        (when (eq (car item) :external)
          (return-from %find-symbol (values (cdr item) :inherited)))
        (setf uses (cdr uses))))
    (values nil nil)))

(defun %symbol-name (symbol)
  (%require (symbolp symbol))
  (string symbol))

(defun %keywordp (object)
  (and (symbolp object)
       (eq (symbol-package object)
           (or (%registry-keyword-package *registry*) (find-package "KEYWORD")))))

;;; The decimal suffix of a gensym never widens its prefix.
(defun %name-buffer (prefix size)
  (dotimes (i (length prefix))
    (unless (typep (char prefix i) 'base-char)
      (return-from %name-buffer (make-string size))))
  (egcl-prim:make-base-string size 0))

(defun %copy-name (name)
  (%require (stringp name))
  (let* ((n (length name)) (result (%name-buffer name n)))
    (dotimes (i n) (setf (char result i) (char name i)))
    result))

(defun %make-symbol (name)
  (%new-symbol (%copy-name name) nil))

(defun %intern (name &optional (designator *package*))
  (if (%thread-op :busy)
      (%intern-locked name designator)
      (%intern-unlocked name designator)))

(defun %intern-locked (name &optional (designator *package*))
  (%call-with-registry-lock (lambda () (%intern-unlocked name designator))))

(defun %intern-unlocked (name &optional (designator *package*))
  (let ((pkg (%resolve designator)))
    (multiple-value-bind (symbol status) (find-symbol name pkg)
      (when status (return-from %intern-unlocked (values symbol status))))
    (let* ((key (%copy-name name))
           (symbol (%new-symbol key (%package-canonical pkg)))
           (status (if (eq pkg (find-package "KEYWORD")) :external :internal)))
      (setf (gethash symbol (%registry-homes *registry*)) pkg)
      (setf (%package-present-snapshot pkg) nil)
      (setf (gethash key (%package-entries pkg)) (cons status symbol))
      (values symbol nil))))

(defun %self-valued-p (symbol)
  ;; As in %CURRENT-VALUE, a bound cell rules out a fresh keyword.
  ;; Once a symbol has been adopted, always consult the live home.
  (or (eq symbol nil) (eq symbol t)
      (and (or (%registry-adopted-keyword-p *registry*)
               (eq (%read-cell symbol '%unbound) '%unbound))
           (keywordp symbol))))

;;; Validate before installing any bindings. The leading count of supplied
;;; values distinguishes missing entries from an explicit NIL.
(defun %progv-bindings (symbols values)
  (%require (and (listp symbols) (listp values)))
  ;; The runtime only reads the packet. With no symbols its sole
  ;; element is the supplied count, even when extra values were given.
  (unless symbols (return-from %progv-bindings #(0)))
  (let* ((n (length symbols))
         (packet (make-array (+ 1 (+ n n))))
         (i 1) (supplied 0))
    (dolist (symbol symbols)
      (%require (and (symbolp symbol) (not (%self-valued-p symbol))))
      (setf (aref packet i) symbol)
      (when values
        (setf (aref packet (+ 1 i)) (car values)
              supplied (+ supplied 1)
              values (cdr values)))
      (setf i (+ 2 i)))
    (setf (aref packet 0) supplied)
    packet))

;;; Short scopes can use the original lists. Validate before the first
;;; binding and bound the runtime traversal between safepoints.
(defun %progv-names (symbols values)
  (%require (and (listp symbols) (listp values)))
  (let ((n 0))
    (dolist (symbol symbols)
      (when (eq n 32) (return-from %progv-names (%progv-bindings symbols values)))
      (%require (and (symbolp symbol) (not (%self-valued-p symbol))))
      (incf n)))
  symbols)

(defun %current-value (symbol)
  (%require (symbolp symbol))
  ;; Ordinary reads must observe the current dynamic binding. A fresh
  ;; keyword has no writable cell. Only package adoption can give an
  ;; already bound symbol a keyword home.
  (if (or (eq symbol nil) (eq symbol t)) symbol
      (let ((value (%read-cell symbol '%unbound)))
        (if (and (or (eq value '%unbound) (%registry-adopted-keyword-p *registry*))
                 (keywordp symbol))
            symbol value))))

(defun %boundp (symbol)
  (if (eq (%current-value symbol) '%unbound) nil t))

(defun %function-base (name)
  (let ((writer (consp name)))
    (unless (or (symbolp name)
                (and writer (eq (car name) 'setf) (consp (cdr name))
                     (symbolp (second name)) (null (cddr name))))
      (error 'type-error :datum name :expected-type '(or symbol (cons (eql setf) (cons symbol null)))))
    (if writer (second name) name)))

(defun %diagnostic-body (name)
  (if (functionp name) name
      (%read-function (%function-base name) (consp name))))

(defun %float-traps ()
  (let ((mask (egcl-prim:float-control)) traps)
    (unless (zerop (logand mask 16)) (push :underflow traps))
    (unless (zerop (logand mask 8)) (push :overflow traps))
    (unless (zerop (logand mask 4)) (push :divide-by-zero traps))
    (unless (zerop (logand mask 1)) (push :invalid traps))
    traps))

(defun %set-float-traps (traps)
  (let ((mask 0))
    (dolist (trap traps)
      (setq mask (logior mask
                         (ecase trap (:invalid 1) (:divide-by-zero 4) (:overflow 8) (:underflow 16)))))
    (egcl-prim:float-control 0 mask)
    (%float-traps)))

(defun %function-tier (name)
  (%native-body (%diagnostic-body name) 0))

(defun %function-invoke-count (name)
  (%native-body (%diagnostic-body name) 1))

(defun %explain-optimization (name)
  (let* ((body (%diagnostic-body name))
         (tier (%native-body body 0))
         (calls (%native-body body 1)))
    (list :tier tier :invocations calls :code-bytes (%native-body body 2)
          :reason (cond ((not body) :undefined)
                        ((not tier) :untracked-callable)
                        ((eq tier 2) :optimized)
                        ((eq (%native-body body 3) 1) :resident-baseline)
                        ((not calls) :entry-counter-disabled)
                        (t :baseline-installed))
          ;; (REQUIRED . MAXIMUM), with NIL for &REST or &KEY.
          :arity (let ((arity (%native-body body 5)))
                   (and (integerp arity)
                        (let ((max (ash arity -20)))
                          (cons (logand arity 1048575) (if (eql max 1048575) nil max))))))))

;;; Source forms of code compiled in this session, by the function the
;;; compiler installed: (OPERATION . FORM) pairs in ascending order.
;;; Each operation from OPERATION on came from FORM.
(defvar *function-sources* (make-hash-table :test 'eq :weakness :key :synchronized t))

(defun %record-function-sources (fn sources positions)
  (setf (gethash fn *function-sources*) (cons sources positions))
  fn)

(defun %source-form-at (sources operation)
  (let ((form nil))
    (loop while (and sources (<= (car (car sources)) operation)) do
      (setf form (cdr (car sources)) sources (cdr sources)))
    form))

(defun %operation-source (fn definition operation)
  ;; Reject a newer definition even if its name and operation match.
  (when (eql definition (%native-body fn 9))
    (let* ((info (gethash (%native-body fn 8) *function-sources*))
           (form (%source-form-at (car info) operation))
           (position (assoc form (cdr info))))
      (values form (second position) (third position) t))))

;;; The last operation a listing line names as a resume point, which
;;; is the one that runs next, or NIL.
(defun %listing-operation (line)
  (let ((start (search "resume " line)) (last nil))
    (loop while start do
      (let* ((space (position #\Space line :start (+ start 7)))
             (operation (and space (parse-integer line :start (+ space 1) :junk-allowed t))))
        (when (and operation (or (null last) (> operation last)))
          (setf last operation))
        (setf start (search "resume " line :start2 (+ start 7)))))
    last))

(defun %source-text (form)
  (let ((text (let ((*print-length* 4) (*print-level* 3) (*print-pretty* nil))
                (prin1-to-string form))))
    (if (> (length text) 76) (concatenate 'string (subseq text 0 73) "...") text)))

;;; The runtime supplies one little-endian word per line with map notes.
;;; Preserve the header and any encoding the decoder does not recognize.
#+arm64
(defun %decode-arm64-line (line)
  (let ((mark (and (eql 0 (search "  +" line)) (search ":  .inst 0x" line))))
    (if mark
        (let* ((end (+ mark 11 8))
               (pc (parse-integer line :radix 16 :start 3 :end mark))
               (word (parse-integer line :radix 16 :start (+ mark 11) :end end))
               (instruction (a64-decode word pc)))
          (if instruction
              (concatenate 'string (subseq line 0 (+ mark 3)) instruction (subseq line end))
              line))
        line)))

;;; Write TEXT, putting each source form above the first instruction
;;; that resumes in it.
(defun %write-annotated-listing (text sources)
  (let ((start 0) (shown nil))
    (loop while (< start (length text)) do
      (let* ((end (or (position #\Newline text :start start) (length text)))
             (line (subseq text start end))
             (operation (and sources (%listing-operation line)))
             (form (and operation (%source-form-at sources operation))))
        (when (and form (not (eq form shown)))
          (setf shown form)
          (write-string "; ")
          (write-string (%source-text form))
          (terpri))
        (write-string #+arm64 (%decode-arm64-line line) #-arm64 line)
        (terpri)
        (setf start (+ end 1))))))

;;; CL:DISASSEMBLE lists the native code that calls to FN enter now,
;;; T1 or T2, with its polls, returns and recovery points, and the
;;; source forms of code compiled in this session. A lambda expression
;;; is compiled first, and a macro name lists its expander.
(defun %disassemble (fn)
  (let* ((function-name-p (or (symbolp fn)
                              (and (consp fn) (eq (car fn) 'setf) (consp (cdr fn))
                                   (symbolp (cadr fn)) (null (cddr fn)))))
         (function
           (cond ((functionp fn) fn)
                 ;; COMPILE is published after this library is built.
                 ((and (consp fn) (eq (car fn) 'lambda))
                  (funcall (fdefinition 'compile) nil fn))
                 ((not function-name-p)
                  (error 'type-error :datum fn
                                     :expected-type '(or function symbol (cons (eql setf))
                                                      (cons (eql lambda)))))
                 ((%read-function (%function-base fn) (consp fn)))
                 ((and (symbolp fn) (%registry-macro-query *registry*)
                       (funcall (%registry-macro-query *registry*) fn)))
                 ((special-operator-p fn) fn)
                 (t (error 'undefined-function :name fn))))
         (text (and (functionp function) (%native-body function 7))))
    (cond ((stringp text)
           (%write-annotated-listing
            text (car (gethash (%native-body function 8) *function-sources*))))
          ((functionp function)
           (format t "; No native listing of ~S is available on this platform.~%" fn))
          ((special-operator-p fn) (format t "; ~S is a special operator and has no code of its own.~%" fn))
          (t (format t "; ~S is expanded inside the compiler and has no code of its own.~%" fn)))
    nil))

;;; Compiler diagnostics (compiler/bootstrap/diagnostics.lisp). The
;;; compiler describes each problem as data: the condition class, the
;;; variable or function concerned, where it is (CONTEXT, a plist of
;;; :DEFINITION :FILE :LINE :COLUMN :TEXT :FORM :NOTES) and a message.
;;; %COMPILER-DIAGNOSTIC signals it as WARN does, so handlers, ASDF and
;;; COMPILE-FILE's values see it, and prints it with its place when no
;;; handler muffles it. The message is formatted at once, so names print
;;; as they would in the package being compiled.
(defun egcl-ext:compiler-diagnostic-name (condition)
  "The variable or function that the compiler diagnostic CONDITION concerns."
  (slot-value condition :name))

(defun egcl-ext:compiler-diagnostic-context (condition)
  "Where the compiler diagnostic CONDITION was found: a plist with :DEFINITION,
:FILE, :LINE, :COLUMN, :TEXT (the source line), :FORM and :NOTES when known."
  (slot-value condition :context))

(defun %known-lambda-list (name)
  ;; The lambda list of the global function NAME, for the compiler's
  ;; argument count check, or NIL for a macro, a special operator or an
  ;; undefined or unknown function.
  ;; The compiler asks only for names it does not know as macros.
  (when (and (symbolp name) (fboundp name))
    ;; Defined in the REPL's libraries, after this file.
    (let ((query (find-symbol "FUNCTION-LAMBDA-LIST" "EGCL-EXT")))
      (when (and query (fboundp query))
        (multiple-value-bind (list known) (ignore-errors (funcall query (fdefinition name)))
          (and known (listp list) list))))))

(defun %diagnostic-output ()
  (let ((out (find-symbol "*ERROR-OUTPUT*" "COMMON-LISP")))
    (and out (boundp out) (symbol-value out))))

(defun %diagnostic-paint (style text)
  ;; Coloured as the REPL colours warnings (EGCL-EXT::%REPL-PAINT, which
  ;; the bundle defines later), or TEXT itself.
  (let ((paint (find-symbol "%REPL-PAINT" "EGCL-EXT")))
    (if (and paint (fboundp paint)) (funcall paint style text) text)))

(defun %print-compiler-diagnostic (condition kind stream)
  ;; ; in DEFUN FOO, bad.lisp line 4, column 22:
  ;; ;   4 | (defun foo () (cons 1 2 3))
  ;; ;     |               ^
  ;; ; caught WARNING:
  ;; ;   CONS is called with 3 arguments, but it takes exactly 2 arguments.
  (let* ((context (egcl-ext:compiler-diagnostic-context condition))
         (definition (getf context :definition))
         (file (getf context :file))
         (line (getf context :line))
         (column (getf context :column))
         (text (getf context :text))
         (form (getf context :form)))
    (fresh-line stream)
    (when (or definition file)
      (format stream "; ~@[in ~A~]~:[~;, ~]~@[~A~]~@[ line ~D~]~@[, column ~D~]:~%"
              definition (and definition file)
              (and file (ignore-errors (enough-namestring file))) line column))
    (cond ((and text line column)
           (let ((gutter (princ-to-string line))
                 (shown (substitute #\Space #\Tab text)))
             (format stream ";   ~A | ~A~%" gutter shown)
             (format stream ";   ~A | ~A~A~%" (make-string (length gutter) :initial-element #\Space)
                     (make-string (max 0 (1- column)) :initial-element #\Space)
                     (%diagnostic-paint :alarm "^"))))
          (form (format stream ";   ~A~%" form)))
    (format stream "; caught ~A~%;   ~A~%" (%diagnostic-paint :warning (format nil "~A:" kind))
            (princ-to-string condition))
    (dolist (note (getf context :notes))
      (format stream ";   note: ~A~%" note))))

(defun %compiler-diagnostic (class name context control arguments &optional unit)
  (let* ((text (apply #'format nil control arguments))
         (condition (make-condition class :name name :context context
                                          :format-control "~A" :format-arguments (list text)))
         (style (typep condition 'style-warning)))
    (restart-case (signal condition)
      (muffle-warning () :report "Skip this warning." (return-from %compiler-diagnostic nil)))
    (let ((stream (%diagnostic-output)))
      (when stream
        (%print-compiler-diagnostic condition (if style "STYLE-WARNING" "WARNING") stream)))
    ;; Count it for the summary at the end of the unit: the current one,
    ;; or UNIT when it is ending and no longer current.
    (let* ((var (find-symbol "*COMPILATION-UNIT*" "EGCL"))
           (unit (or unit (and var (boundp var) (symbol-value var))))
           (stats (and (consp unit) (cdddr unit) (fourth unit))))
      (when (consp stats)
        (if style (incf (second stats)) (incf (first stats)))))
    nil))

(defun %edit-distance (a b)
  (let ((row (make-array (1+ (length b)))))
    (dotimes (j (length row)) (setf (aref row j) j))
    (dotimes (i (length a) (aref row (length b)))
      (let ((prev (aref row 0)))
        (setf (aref row 0) (1+ i))
        (dotimes (j (length b))
          (let ((here (aref row (1+ j))))
            (setf (aref row (1+ j))
                  (min (1+ here) (1+ (aref row j))
                       (+ prev (if (char-equal (char a i) (char b j)) 0 1))))
            (setf prev here)))))))

(defun %similar-function (name)
  ;; A defined function in NAME's package whose name is one edit away, or
  ;; two for a name of more than five letters, as a hint for a misspelling.
  (when (and (symbolp name) (symbol-package name) (> (length (symbol-name name)) 3))
    ;; One edit for a short name, two for a longer one.
    (let* ((target (symbol-name name)) (best nil) (distance (if (> (length target) 5) 3 2)))
      (do-symbols (s (symbol-package name))
        (when (and (not (eq s name)) (fboundp s)
                   ;; A function, not a macro.
                   (not (and (%registry-macro-query *registry*)
                             (funcall (%registry-macro-query *registry*) s)))
                   (<= (abs (- (length (symbol-name s)) (length target))) 2))
          (let ((d (%edit-distance target (symbol-name s))))
            (when (< d distance) (setf best s distance d)))))
      best)))

;;; The end of an outermost compilation unit (WITH-COMPILATION-UNIT,
;;; COMPILE, COMPILE-FILE or LOAD of a source file). As in SBCL, the
;;; warnings deferred to UNIT are signaled here: undefined variables, one
;;; per top-level form that used each, grouped by variable in first-use
;;; order; then each function called but defined neither in the unit nor
;;; in the image, once, at its first call. A summary follows when any
;;; warning was printed.
(defun %finish-compilation-unit (unit)
  (let ((names (reverse (car unit)))
        (places (reverse (and (cddddr unit) (fifth unit))))
        (calls (reverse (and (cdr unit) (second unit))))
        (defined (and (cddr unit) (third unit)))
        (undefined-variables nil) (undefined-functions nil))
    (setf (car unit) nil)
    (loop while names do
      (let ((name (car names)) (kept nil))
        (pushnew name undefined-variables)
        (loop while names do
          (if (eq (car names) name)
              (let ((place (assoc name places)))
                (when place (setf places (remove place places :count 1)))
                (%compiler-diagnostic 'egcl-ext:undefined-variable-warning name
                                      (append (cdr place)
                                              (list :notes (list "DEFVAR or DEFPARAMETER defines a global variable.")))
                                      "undefined variable: ~A" (list (prin1-to-string name)) unit))
              (setf kept (cons (car names) kept)))
          (setf names (cdr names)))
        (loop while kept do (setf names (cons (car kept) names) kept (cdr kept)))))
    (let ((seen nil))
      (dolist (call calls)
        (destructuring-bind (name context printed) call
          (unless (or (member name seen :test #'equal)
                      (assoc name defined :test #'equal)
                      (and (or (symbolp name) (consp name)) (fboundp name)))
            (push name seen)
            (push printed undefined-functions)
            (let* ((more (count name calls :key #'car :test #'equal))
                   (similar (%similar-function name))
                   (notes (append (when similar
                                    (list (format nil "A function with a similar name exists: ~A."
                                                  (prin1-to-string similar))))
                                  (when (> more 1)
                                    (list (format nil "It is called in ~D places." more))))))
              (%compiler-diagnostic 'egcl-ext:undefined-function-warning name
                                    (append context (when notes (list :notes notes)))
                                    "undefined function: ~A" (list printed) unit))))))
    (let ((stats (and (cdddr unit) (fourth unit))) (stream (%diagnostic-output)))
      (when (and stream (consp stats) (plusp (+ (first stats) (second stats))))
        (format stream "~&; compilation unit finished~%")
        (when undefined-functions
          (format stream ";   undefined function~P: ~{~A~^, ~}~%"
                  (length undefined-functions) (reverse undefined-functions)))
        (when undefined-variables
          (format stream ";   undefined variable~P: ~{~S~^, ~}~%"
                  (length undefined-variables) (reverse undefined-variables)))
        (when (plusp (first stats))
          (format stream ";   caught ~D WARNING condition~:P~%" (first stats)))
        (when (plusp (second stats))
          (format stream ";   caught ~D STYLE-WARNING condition~:P~%" (second stats))))))
  nil)

;;; Threads may define the same function at once, for example by loading
;;; one file together. Installing and confirming a body is atomic, so a
;;; definition is never mistaken for a failure because another thread's
;;; won. The last definition wins, as it would in one thread.
(defvar *publish-lock* (%make-mutex :name "function publication" :recursive t))

;;; COMMON-LISP functions code has redefined inside WITHOUT-PACKAGE-LOCKS.
;;; The compiler calls them through the symbol from then on, as ACL2
;;; needs for its ASCII-only CHAR-UPCASE (EXPAND-FOR-CORE).
(defvar *redefined-standard-functions* (make-hash-table :test 'eq))

(defun %standard-redefined-p (name)
  (and (gethash name *redefined-standard-functions*) t))

(defun %publish-function (name body)
  (let ((symbol (%function-base name)) (writer (consp name)))
    (when (and (not writer) (eq (symbol-package symbol) (find-package "COMMON-LISP"))
               (boundp 'egcl-ext:*ignore-package-locks*)
               (symbol-value 'egcl-ext:*ignore-package-locks*))
      (setf (gethash symbol *redefined-standard-functions*) t))
    (let* ((home (symbol-package symbol))
           (package (if home (package-name home) "#")))
      (%native-body body (if (%native-body body 10)
                             (vector package (symbol-name symbol) writer)
                             (concatenate 'string (if writer "SETF-" "") package "::" (symbol-name symbol)))))
    (%grab-mutex *publish-lock*)
    (unwind-protect
         (progn
           (%restore-function symbol writer body)
           (unless (eq body (%read-function symbol writer))
             (error "Cannot publish function ~S" name)))
      (%release-mutex *publish-lock*)))
  name)

(defun %operator-definition-p (name)
  (and (symbolp name)
       (or (special-operator-p name)
           (and (%registry-macro-query *registry*)
                (funcall (%registry-macro-query *registry*) name)))))

(defun %fdefinition (name)
  (or (%read-function (%function-base name) (consp name))
      ;; FDEFINITION and SYMBOL-FUNCTION may inspect these bindings.
      ;; Never expose a macro expander as an ordinary callable.
      (and (%operator-definition-p name)
           (lambda (&rest args)
             (declare (ignore args))
             (error 'undefined-function :name name)))
      (error 'undefined-function :name name)))

(defun %publish-symbol-macro (name expansion)
  (funcall (%registry-macro-query *registry*) name expansion t))

(defun %publish-macro (name expander)
  (funcall (%registry-macro-query *registry*) name expander)
  name)

(defun %install-macro-query (query)
  (setf (%registry-macro-query *registry*) query))

(defun %fboundp (name)
  (let ((base (%function-base name)) (writer (consp name)))
    (if (or (%read-function base writer) (%operator-definition-p name))
        t nil)))

(defun %fmakunbound (name)
  (let ((base (%function-base name)) (writer (consp name)))
    (when (%read-function base writer)
      (%clear-function base writer
                       (lambda (&rest args)
                         (declare (ignore args))
                         (error 'undefined-function :name name))))
    name))

(defun %symbol-function (name)
  (unless (symbolp name) (error 'type-error :datum name :expected-type 'symbol))
  (%fdefinition name))

(defun %symbol-value (symbol)
  (let ((value (%current-value symbol)))
    (if (eq value '%unbound)
        (error 'unbound-variable :name symbol)
        value)))

;; Resident variable references supply a known symbol. Keep the common
;; read in a single frame. The full reader handles unbound cells and
;; symbols whose previous binding might be hidden by keyword adoption.
(defun %resident-value (symbol)
  (let ((value (%read-cell symbol '%unbound)))
    (if (or (eq value '%unbound) (%registry-adopted-keyword-p *registry*))
        (%symbol-value symbol)
        value)))

(defun %set (symbol value)
  (%require (and (symbolp symbol) (not (%self-valued-p symbol))))
  (%check-value-lock symbol "Assigning")
  (%write-cell symbol value))

(defun %makunbound (symbol)
  (%require (and (symbolp symbol) (not (%self-valued-p symbol))))
  (%check-value-lock symbol "Unbinding")
  (%clear-cell symbol))

;;; COMMON-LISP is locked (CLHS 11.1.2.1.2): only its variables, the
;;; *EARMUFFED* symbols and the REPL history, take values.
(defun %check-value-lock (symbol what)
  (when (and (eq (symbol-package symbol) (find-package "COMMON-LISP"))
             (not (and (boundp 'egcl-ext:*ignore-package-locks*)
                       (symbol-value 'egcl-ext:*ignore-package-locks*))))
    (let* ((name (symbol-name symbol)) (n (length name)))
      (unless (or (and (> n 1) (eql (char name 0) #\*) (eql (char name (- n 1)) #\*))
                  (%member-test name '("+" "++" "+++" "-" "*" "**" "***" "/" "//" "///")
                                (lambda (a b) (string= a b))))
        (error 'egcl-ext:package-locked-error
               :package (symbol-package symbol)
               :format-control "~A ~S violates the lock on package COMMON-LISP."
               :format-arguments (list what symbol))))))

(defun %symbol-plist (symbol)
  (%require (symbolp symbol))
  (%read-plist symbol))

(defun %set-plist (symbol plist)
  (%require (and (symbolp symbol) (listp plist)))
  (%write-plist symbol plist))

(defun %property-cell (plist key)
  (loop while plist do
    (progn
      (when (eq (car plist) key) (return-from %property-cell (cdr plist)))
      (setf plist (cdr (cdr plist)))))
  nil)

(defun %getf (plist key &optional default)
  (let ((cell (%property-cell plist key)))
    (if cell (car cell) default)))

(defun %putf (plist key value)
  (let ((cell (%property-cell plist key)))
    (if cell
        (progn (%write-car cell value) plist)
        (cons key (cons value plist)))))

(defun %get (symbol key &optional default)
  (%getf (symbol-plist symbol) key default))

(defun %putprop (symbol key default value)
  (declare (ignore default))
  (let* ((plist (symbol-plist symbol)) (cell (%property-cell plist key)))
    (if cell (%write-car cell value)
        (%write-plist symbol (cons key (cons value plist))))
    value))

(defun %remprop (symbol key)
  (let ((tail (symbol-plist symbol)) (previous nil))
    (loop while tail do
      (let ((next (cdr (cdr tail))))
        (when (eq (car tail) key)
          (if previous (%write-cdr previous next) (%write-plist symbol next))
          (return-from %remprop t))
        (setf previous (cdr tail))
        (setf tail next)))
    nil))

(defun %copy-symbol (symbol &optional copy-properties)
  (unless (symbolp symbol)
    (error 'type-error :datum symbol :expected-type 'symbol))
  (let ((copy (make-symbol (symbol-name symbol))))
    (when copy-properties
      (when (boundp symbol) (set copy (symbol-value symbol)))
      (setf (symbol-plist copy) (copy-list (symbol-plist symbol)))
      (let ((fn (%read-function symbol nil))
            (query (%registry-macro-query *registry*)))
        (cond (fn (%publish-function copy fn))
              (query (let ((macro (funcall query symbol)))
                       (when (functionp macro) (%publish-macro copy macro)))))))
    copy))

(defun %package-shadowing-symbols (designator)
  (%package-shadows (%resolve designator)))

(defun %conflict (pkg) (error 'package-error :package pkg))

;; The registry is in reverse canonical order. Match the host even after
;; edges have been removed and re-added in a different order.
(defun %ordered-packages (items)
  (if (cdr items)
      (let ((result nil))
        (loop for pkg in (%registry-packages *registry*) do
          (when (member pkg items) (push pkg result)))
        result)
      (if items (list (car items)) nil)))

(defun %package-use-list (pkg) (%ordered-packages (%package-uses (%resolve pkg))))
(defun %package-used-by-list (pkg) (%ordered-packages (%package-users (%resolve pkg))))

(defun %parents (names)
  (let ((parents nil))
    (loop for name in (if (listp names) names (list names)) do
      (let ((parent (%resolve name)))
        (unless (member parent parents) (push parent parents))))
    parents))

(defun %without (item items)
  ;; Keep canonical registry order without mutating a published spine.
  (let* ((head (cons nil nil)) (tail head))
    (loop for x in items do
      (unless (eq item x)
        (%write-cdr tail (list x))
        (setf tail (cdr tail))))
    (cdr head)))

;;; Publish new list spines so readers may finish with an old snapshot.
;;; Several names can lead to the same target, with a single reverse edge.
(defun %package-local-nicknames (designator)
  (let ((result nil))
    (dolist (pair (%package-locals (%resolve designator)))
      (push (cons (%copy-name (car pair)) (cdr pair)) result))
    (nreverse result)))

(defun %package-locally-nicknamed-by-list (designator)
  (copy-list (%package-local-users (%resolve designator))))

(defun %add-package-local-nickname (nickname target &optional (owner *package*))
  (%call-with-registry-lock
   (lambda ()
     (let* ((pkg (%resolve owner)) (other (%resolve target))
            (key (string nickname)) (old (%local-package key pkg)))
       (cond ((eq old other) pkg)
             ((or old (member key '("CL" "COMMON-LISP" "KEYWORD") :test #'equal)
                  (eq pkg (%global-package key)))
              (%conflict pkg))
             (t
              (let ((global (%global-package key)))
                (when (and global (not (eq global other)))
                  (warn "Local nickname ~A in ~A hides a global package" key (package-name pkg))))
              (unless (member pkg (%package-local-users other))
                (push pkg (%package-local-users other)))
              (push (cons (%copy-name key) other) (%package-locals pkg))
              pkg))))))

(defun %unlink-local (pkg pair)
  (let ((other (cdr pair)) (remaining (%without pair (%package-locals pkg))))
    (setf (%package-locals pkg) remaining)
    (unless (rassoc other remaining)
      (setf (%package-local-users other) (%without pkg (%package-local-users other))))
    t))

(defun %remove-package-local-nickname (nickname &optional (owner *package*))
  (%call-with-registry-lock
   (lambda ()
     (let* ((pkg (%resolve owner))
            (pair (assoc (string nickname) (%package-locals pkg) :test #'equal)))
       (and pair (%unlink-local pkg pair))))))

(defun %unuse-package (names &optional (designator *package*))
  (if (%thread-op :busy)
      (%unuse-package-locked names designator)
      (%unuse-package-unlocked names designator)))

(defun %unuse-package-locked (names &optional (designator *package*))
  (%call-with-registry-lock (lambda () (%unuse-package-unlocked names designator))))

(defun %unuse-package-unlocked (names &optional (designator *package*))
  (let ((pkg (%resolve designator)))
    (loop for parent in (%parents names) do
      (when (member parent (%package-uses pkg))
        (let ((uses (%without parent (%package-uses pkg)))
              (users (%without pkg (%package-users parent))))
          (setf (%package-uses pkg) uses)
          (setf (%package-users parent) users)))))
  t)

(defun %check-use (pkg parent proposed)
  (let ((entries (%table-values (%package-entries parent))))
    (dotimes (i (length entries))
      (let ((entry (svref entries i)))
        (when (eq (car entry) :external)
          (let* ((symbol (cdr entry)) (name (symbol-name symbol)))
            (multiple-value-bind (visible status) (find-symbol name pkg)
              (cond
                (status
                 (unless (or (eq symbol visible) (member visible (%package-shadows pkg)))
                   (%conflict pkg)))
                (t
                 ;; Store the pair so exported NIL is distinct from absence.
                 (let ((prior (gethash name proposed)))
                   (when (and prior (not (eq symbol (cdr prior)))) (%conflict pkg))
                   (setf (gethash name proposed) entry)))))))))))

(defun %use-package (names &optional (designator *package*))
  (if (%thread-op :busy)
      (%use-package-locked names designator)
      (%use-package-unlocked names designator)))

(defun %use-package-locked (names &optional (designator *package*))
  (%call-with-registry-lock (lambda () (%use-package-unlocked names designator))))

;; The initial KEYWORD entries and those added by INTERN are external.
;; Invalidate before publishing any other change to lookup or visibility.
;; Each registry tracks edits independently.
(defun %original-keywords-p (pkg)
  (and (eq pkg (%registry-keyword-package *registry*))
       (not (%registry-keyword-edited-p *registry*))))

(defun %note-keyword-edit (pkg)
  (when (eq pkg (%registry-keyword-package *registry*))
    (setf (%registry-keyword-edited-p *registry*) t)))

(defun %use-package-unlocked (names &optional (designator *package*))
  (let* ((pkg (%resolve designator)) (parents (%parents names)) (additions nil))
    ;; A single parent cannot introduce a conflict into an empty package.
    ;; Resolve and deduplicate first. Two new parents may conflict with
    ;; each other even when no symbol is present or inherited yet.
    (if (and parents (null (cdr parents)) (null (%package-uses pkg))
             (zerop (hash-table-count (%package-entries pkg))))
        (setf additions parents)
        (let ((proposed (make-hash-table :test 'equal)))
          (dolist (parent parents)
            (unless (member parent (%package-uses pkg))
              (%check-use pkg parent proposed)
              (push parent additions)))))
    (%note-keyword-edit pkg)
    (loop for parent in additions do
      (push parent (%package-uses pkg))
      (push pkg (%package-users parent))))
  t)

(defun %adopt (pkg symbol)
  (unless (symbol-package symbol)
    (let ((keyword (eq pkg (find-package "KEYWORD"))))
      (when keyword (setf (%registry-adopted-keyword-p *registry*) t))
      ;; Disable compiled ordinary reads before publishing a keyword home.
      (%change-home symbol (%package-canonical pkg) keyword))
    (setf (gethash symbol (%registry-homes *registry*)) pkg)))

(defun %detach (pkg symbol)
  (when (eq pkg (symbol-package symbol))
    (%change-home symbol nil)
    (remhash symbol (%registry-homes *registry*)))
  (let ((items (%package-shadows pkg)) (keep nil))
    (loop while items do
      (progn
        (unless (eq symbol (car items)) (setf keep (cons (car items) keep)))
        (setf items (cdr items))))
    (setf (%package-shadows pkg) keep)))

(defun %unintern (symbol &optional (designator *package*))
  (if (%thread-op :busy)
      (%unintern-locked symbol designator)
      (%unintern-unlocked symbol designator)))

(defun %unintern-locked (symbol &optional (designator *package*))
  (%call-with-registry-lock (lambda () (%unintern-unlocked symbol designator))))

(defun %unintern-unlocked (symbol &optional (designator *package*))
  (let* ((pkg (%resolve designator)) (name (symbol-name symbol))
         (entry (gethash name (%package-entries pkg)))
         (uses (%package-uses pkg)) (prior nil))
    (unless (and entry (eq symbol (cdr entry))) (return-from %unintern-unlocked nil))
    ;; Removing a shadow can expose two distinct inherited symbols.
    (loop while uses do
      (let ((other (gethash name (%package-entries (car uses)))))
        (when (eq (car other) :external)
          (when (and prior (not (eq (cdr prior) (cdr other)))) (%conflict pkg))
          (setf prior other))
        (setf uses (cdr uses))))
    (%note-keyword-edit pkg)
    (%detach pkg symbol)
    (setf (%package-present-snapshot pkg) nil)
    (remhash name (%package-entries pkg))))

(defun %check-users (pkg name symbol)
  (let ((users (%package-users pkg)))
    (loop while users do
      (let ((user (car users)))
        (multiple-value-bind (visible status) (find-symbol name user)
          (when (and status (not (eq visible symbol))
                     (not (member visible (%package-shadows user))))
            (%conflict user)))
        (setf users (cdr users))))))

(defun %install (pkg mode item)
  (let* ((name (if (eq mode :shadow) (string item) (symbol-name item)))
         (entries (%package-entries pkg)) (local (gethash name entries))
         (symbol item) (status :internal))
    (%note-keyword-edit pkg)
    (cond
      ((eq mode :shadow)
       (if local (setf symbol (cdr local))
           (setf symbol (make-symbol name))))
      ((eq mode :shadowing-import)
       (when (and local (not (eq (cdr local) symbol))) (%detach pkg (cdr local))))
      ((eq mode :import)
       (multiple-value-bind (visible found) (find-symbol name pkg)
         (when (and found (not (eq visible symbol)))
           (cerror "Import the new symbol as a shadowing symbol." 'package-error :package pkg)
           (return-from %install (%install pkg :shadowing-import symbol)))))
      (t
       (multiple-value-bind (visible found) (find-symbol name pkg)
         (unless (and found (eq visible symbol)) (%conflict pkg)))
       (%check-users pkg name symbol)
       (setf status :external)))
    (when (and local (eq (cdr local) symbol) (eq (car local) :external))
      (setf status :external))
    (%adopt pkg symbol)
    (setf (%package-present-snapshot pkg) nil)
    (setf (gethash (symbol-name symbol) entries) (cons status symbol))
    (when (or (eq mode :shadow) (eq mode :shadowing-import))
      (unless (member symbol (%package-shadows pkg))
        (setf (%package-shadows pkg) (cons symbol (%package-shadows pkg)))))))

(defun %mutate (mode items designator)
  (if (%thread-op :busy)
      (%mutate-locked mode items designator)
      (%mutate-unlocked mode items designator)))

(defun %mutate-locked (mode items designator)
  (%call-with-registry-lock (lambda () (%mutate-unlocked mode items designator))))

(defun %mutate-unlocked (mode items designator)
  (let ((pkg (%resolve designator)))
    (unless (listp items) (setf items (list items)))
    (loop while items do
      (progn (%install pkg mode (car items)) (setf items (cdr items)))))
  t)

(defun %import (symbols &optional (pkg *package*)) (%mutate :import symbols pkg))
(defun %export (symbols &optional (pkg *package*)) (%mutate :export symbols pkg))
(defun %unexport (symbols &optional (designator *package*))
  (if (%thread-op :busy)
      (%unexport-locked symbols designator)
      (%unexport-unlocked symbols designator)))

(defun %unexport-locked (symbols &optional (designator *package*))
  (%call-with-registry-lock (lambda () (%unexport-unlocked symbols designator))))

(defun %unexport-unlocked (symbols &optional (designator *package*))
  (let ((pkg (%resolve designator)) (pending nil))
    (dolist (symbol (if (listp symbols) symbols (list symbols)))
      (let ((name (symbol-name symbol)))
        (multiple-value-bind (visible status) (find-symbol name pkg)
          (unless (and status (eq visible symbol)) (%conflict pkg))
          (when (eq status :external) (push (gethash name (%package-entries pkg)) pending)))))
    ;; A local entry stays present. Users consult its status on every lookup.
    (%note-keyword-edit pkg)
    (setf (%package-present-snapshot pkg) nil)
    (dolist (entry pending) (%write-car entry :internal)))
  t)

(defun %shadow (names &optional (pkg *package*)) (%mutate :shadow names pkg))
(defun %shadowing-import (symbols &optional (pkg *package*))
  (%mutate :shadowing-import symbols pkg))

(defun %delete-package (designator)
  (if (%thread-op :busy)
      (%delete-package-locked designator)
      (%delete-package-unlocked designator)))

(defun %delete-package-locked (designator)
  (%call-with-registry-lock (lambda () (%delete-package-unlocked designator))))

(defun %delete-package-unlocked (designator)
  (when (and (packagep designator) (not (%package-canonical designator)))
    (return-from %delete-package-unlocked nil))
  (let* ((pkg (%resolve designator)) (names (%registry-names *registry*))
         (entries (%package-entries pkg)))
    (when (or (%package-users pkg) (eq pkg (find-package "COMMON-LISP"))
              (eq pkg (find-package "KEYWORD")))
      (%conflict pkg))
    (dolist (pair (%package-locals pkg)) (%unlink-local pkg pair))
    (dolist (user (%package-local-users pkg))
      (dolist (pair (%package-locals user))
        (when (eq pkg (cdr pair)) (%unlink-local user pair))))
    (let ((items (%table-values entries)))
      (unuse-package (%package-uses pkg) pkg)
      ;; Removing an import never detaches the symbol from its actual home.
      (dotimes (i (length items))
        (let ((symbol (cdr (svref items i))))
          (when (eq pkg (symbol-package symbol))
            (%change-home symbol nil)
            (remhash symbol (%registry-homes *registry*))))))
    (setf (%package-present-snapshot pkg) nil)
    (clrhash entries)
    (loop for alias in (%package-aliases pkg) do (remhash alias names))
    (remhash (%package-canonical pkg) names)
    (setf (%registry-packages *registry*) (%without pkg (%registry-packages *registry*)))
    (setf (%package-shadows pkg) nil)
    (setf (%package-aliases pkg) nil)
    (setf (%package-canonical pkg) nil)
    t))

(defun %name-before (a b)
  (let ((i 0))
    (loop while (not (eq i (length a))) do
      (progn
        (when (eq i (length b)) (return-from %name-before nil))
        (let ((x (char-code (char a i))) (y (char-code (char b i))))
          (unless (eq x y)
            (return-from %name-before (typep (- y x) '(integer 1 1114111)))))
        (setf i (+ i 1))))
    (not (eq i (length b)))))

(defun %make-package (name &key nicknames use)
  (if (%thread-op :busy)
      (%make-package-locked name :nicknames nicknames :use use)
      (%make-package-unlocked name :nicknames nicknames :use use)))

(defun %make-package-locked (name &key nicknames use)
  (%call-with-registry-lock (lambda () (%make-package-unlocked name :nicknames nicknames :use use))))

(defun %make-package-unlocked (name &key nicknames use)
  (let* ((canonical (string name))
         (pending (%registry-pending *registry*))
         (row (gethash canonical pending))
         (pkg (if row (%descriptor-package row)
                  (%new canonical nil nil (make-hash-table :test 'equal :synchronized t) nil))))
    (%register pkg name nicknames use t)
    (when row
      (when (sixth row) (setf (gethash (cons pkg t) (%registry-docs *registry*)) (sixth row)))
      (%install-homes (fourth row) pkg (%registry-homes *registry*))
      (remhash canonical pending))
    pkg))

(defun %publish-package (name &optional locals)
  (let ((pkg (if (%thread-op :busy)
                 (%publish-package-locked name)
                 (%publish-package-unlocked name))))
    (dolist (pair locals)
      (%add-package-local-nickname (first pair) (%global-package (second pair)) pkg))
    pkg))

(defun %publish-package-locked (name)
  (%call-with-registry-lock (lambda () (%publish-package-unlocked name))))

(defun %publish-package-unlocked (name)
  (let ((row (gethash name (%registry-pending *registry*))))
    (if row
        (%make-package name :nicknames (second row) :use (third row))
        (or (%global-package name) (error 'package-error :package name)))))

(defun %rename-package (designator new-name &optional nicknames)
  (if (%thread-op :busy)
      (%rename-package-locked designator new-name nicknames)
      (%rename-package-unlocked designator new-name nicknames)))

(defun %rename-package-locked (designator new-name &optional nicknames)
  (%call-with-registry-lock (lambda () (%rename-package-unlocked designator new-name nicknames))))

(defun %rename-package-unlocked (designator new-name &optional nicknames)
  (%register (%resolve designator) new-name nicknames nil nil))

(defun %register (pkg new-name nicknames use creating)
  (let* ((names (%registry-names *registry*))
         (canonical (concatenate 'string (string new-name)))
         (aliases nil))
    (when (or (eq pkg (find-package "COMMON-LISP")) (eq pkg (find-package "KEYWORD")))
      (%conflict pkg))
    ;; Copy mutable designators and check all names before dropping any
    ;; registration. A package may reuse its own name as a nickname.
    (loop for x in (cons canonical nicknames) do
      (let* ((key (concatenate 'string (string x))) (owner (gethash key names)))
        (when (or (%local-package key pkg) (and owner (not (eq owner pkg)))) (%conflict pkg))
        (unless (or (equal key canonical) (member key aliases :test #'equal))
          (push key aliases))))
    ;; USE-PACKAGE validates all inherited names before installing any
    ;; user edges. At this point every requested registry key is free.
    (when creating (%use-package use pkg))
    (let* ((tail (%without pkg (%registry-packages *registry*))) (prefix nil))
      (loop while (and tail (%name-before canonical (%package-canonical (car tail)))) do
        (progn (push (car tail) prefix) (setf tail (cdr tail))))
      (push pkg tail)
      (loop for item in prefix do (push item tail))
      (setf (%registry-packages *registry*) tail))
    (unless creating
      (loop for alias in (%package-aliases pkg) do (remhash alias names))
      (remhash (%package-canonical pkg) names))
    (setf (%package-canonical pkg) canonical)
    (setf (%package-aliases pkg) aliases)
    (setf (gethash canonical names) pkg)
    (loop for alias in aliases do (setf (gethash alias names) pkg))
    pkg))

(defun %package-symbols (designator external &optional present)
  (%collect-symbols (%resolve designator) (not external) t (not (or external present)) nil nil))

(defun %package-iterator (designators internal external inherited)
  ;; Flat triples retain the status observed before the body runs.
  ;; Each iterator owns its cursor. The list cells are never modified.
  (let ((result nil))
    (dolist (pkg (if (listp designators) (reverse designators) (list designators)) result)
      (setf result (%iterator-entries (%resolve pkg) internal external inherited result)))))

(defun %iterator-entries (pkg internal external inherited result)
  (if (%thread-op :busy)
      (%call-with-registry-lock
       (lambda () (%collect-symbols pkg internal external inherited t result)))
      (%collect-symbols pkg internal external inherited t result)))

(defun %collect-symbols (pkg internal external inherited triples result)
  ;; Iteration order is unspecified. Keep a private list so the loop body
  ;; can unintern the current symbol without disturbing the traversal.
  (let* ((entries (%package-entries pkg))
         ;; Reuse only an immutable tail containing all present entries.
         ;; Inherited names always consult the live package graph.
         (cache (and triples internal external (null result)))
         (saved (and cache (%package-present-snapshot pkg)))
         (local (when (and (not saved) (or internal external)) (%table-values entries))))
    ;; Each present name occurs exactly once, including imported symbols.
    (dotimes (i (length local))
      (let ((entry (svref local i)))
        (when (if (eq (car entry) :external) external internal)
          (when triples (push pkg result) (push (car entry) result))
          (push (cdr entry) result))))
    (cond (saved (setf result saved))
          (cache (setf (%package-present-snapshot pkg) result)))
    (let ((uses (when inherited (%package-uses pkg))))
      ;; A present name masks every inherited binding of that name.
      ;; Multiple parents may re-export the same symbol.
      (when uses
        (let ((seen (when (cdr uses) (make-hash-table :test 'eq))))
          (loop for parent in uses do
            (let ((items (%table-values (%package-entries parent))))
              (dotimes (i (length items))
                (let* ((entry (svref items i)) (symbol (cdr entry)))
                  (when (and (eq (car entry) :external)
                             (not (and seen (gethash symbol seen)))
                             (not (gethash (symbol-name symbol) entries)))
                    (when seen (setf (gethash symbol seen) t))
                    (when triples (push pkg result) (push :inherited result))
                    (push symbol result)))))))))
    result))

(defun %gensym-name (prefix number)
  ;; The general decimal printer handles suffixes wider than a fixnum.
  (when (typep number 'bignum)
    (return-from %gensym-name (%copy-name (format nil "~A~D" prefix number))))
  ;; Every nonnegative target fixnum has at most 19 decimal digits.
  ;; Walk from the highest required place to the units, including zeros.
  (let* ((powers #(1 10 100 1000 10000 100000 1000000 10000000 100000000
                   1000000000 10000000000 100000000000 1000000000000
                   10000000000000 100000000000000 1000000000000000
                   10000000000000000 100000000000000000 1000000000000000000))
         (place 0) (at (length prefix)))
    (loop while (and (not (eq place 18))
                     (typep (- number (svref powers (1+ place))) '(integer 0 4611686018427387903)))
          do (incf place))
    (let ((name (%name-buffer prefix (+ at (1+ place)))))
      (dotimes (i at) (setf (char name i) (char prefix i)))
      (loop
        (let ((step (svref powers place)) (digit 0))
          (loop while (typep (- number step) '(integer 0 4611686018427387903))
                do (progn (decf number step) (incf digit)))
          (setf (char name at) (char "0123456789" digit)))
        (when (eq place 0) (return name))
        (decf place)
        (incf at)))))

(defun %gensym (&optional (prefix "G"))
  (let* ((explicit (typep prefix '(integer 0 *)))
         (number (if explicit prefix *gensym-counter*)))
    (unless (or explicit (stringp prefix))
      (error 'type-error :datum prefix :expected-type '(or string unsigned-byte)))
    (unless explicit
      (unless (typep number '(integer 0 *))
        (error 'type-error :datum number :expected-type 'unsigned-byte))
      (incf *gensym-counter*))
    (%new-symbol (%gensym-name (if explicit "G" prefix) number) nil)))

;;; Classify the representations available to the cold literal reader.
#+egcl
(defun %instance-type (x)
  ;; A name denotes this class only while FIND-CLASS still maps it
  ;; to this exact object. Anonymous and detached classes name themselves.
  (let* ((class (class-of x)) (name (class-name class)))
    (if (and name (eq class (find-class name nil))) name class)))

#+egcl
(defun %type-of (x)
  (cond ((null x) 'null)
        ((%path-p x) (if (%path-host x) 'logical-pathname 'pathname))
        ((%stream-type x))
        ((%readtable-p x) 'readtable)
        ((eq x t) 'boolean)
        ((symbolp x) (if (keywordp x) 'keyword 'symbol))
        ((consp x) 'cons)
        ;; Preserve membership in both the representation type and
        ;; the standard numeric types BIT and UNSIGNED-BYTE.
        ((typep x 'fixnum)
         (cond ((or (eq x 0) (eq x 1)) 'bit)
               ((minusp x) 'fixnum)
               (t (list 'integer 0 most-positive-fixnum))))
        ((typep x 'bignum)
         (if (minusp x) 'bignum (list 'integer (list most-positive-fixnum) '*)))
        ((typep x 'ratio) 'ratio)
        ((typep x 'single-float) 'single-float)
        ((typep x 'double-float) 'double-float)
        ((complexp x) 'complex)
        ((characterp x)
         (cond ((standard-char-p x) 'standard-char)
               ((typep x 'base-char) 'base-char)
               (t 'extended-char)))
        ((functionp x) (%instance-type x))
        ((typep x 'method) (%instance-type x))
        ((stringp x)
         (let ((element (array-element-type x)))
           (if (eq element 'base-char)
               (list (if (simple-string-p x) 'simple-base-string 'base-string) (array-total-size x))
               (list (if (simple-string-p x) 'simple-array 'array)
                     element (list (array-total-size x))))))
        ((simple-bit-vector-p x) (list 'simple-bit-vector (length x)))
        ((bit-vector-p x) (list 'bit-vector (array-total-size x)))
        ((simple-vector-p x) (list 'simple-vector (length x)))
        ((vectorp x)
         (if (or (adjustable-array-p x) (array-has-fill-pointer-p x) (array-displacement x))
             (list 'vector (array-element-type x) (array-total-size x))
             (list 'simple-array (array-element-type x) (list (length x)))))
        ((hash-table-p x) 'hash-table)
        ((packagep x) 'package)
        ((random-state-p x) 'random-state)
        ((typep x 'restart) 'restart)
        ((%thread-type x))
        ;; Standard instances name their class, registered structures
        ;; their most specific type.
        ((%array-p x)
         (list (if (or (adjustable-array-p x) (array-displacement x)) 'array 'simple-array)
               (array-element-type x) (array-dimensions x)))
        ((%instance-p x) (%instance-type x))
        ((%structure-lineage x) (car (%structure-lineage x)))
        ((typep x 'condition) (%instance-type x))
        (t t)))

;;; The most specific standard stream class of X, or NIL when X is not
;;; a native stream. Standard input and output are plain STREAMs.
(defun %stream-type (x)
  ;; Partial units can omit either library. Resolve each optional
  ;; classifier once so the call uses the binding we just checked.
  (cond ((%output-p x)
         (let ((fn (%read-function '%output-stream-type nil)))
           (if fn (funcall fn x) 'stream)))
        ((%input-p x)
         (let ((fn (%read-function '%input-stream-type nil)))
           (if fn (funcall fn x) 'stream)))
        ((%concatenated-stream-p x) 'concatenated-stream)
        ((%broadcast-stream-p x) 'broadcast-stream)
        ((%two-way-stream-p x) 'two-way-stream)
        ((%echo-stream-p x) 'echo-stream)
        ((%synonym-stream-p x) 'synonym-stream)))

;;; Register the wrong-argument-count signaller and the foreign callback
;;; dispatcher with the runtime for this invocation. Program entries and
;;; the REPL call this first.
(declaim (special egcl-ffi::*callback-dispatch*))
(defun %install-arity-signaller ()
  ;; Through the symbol: units without the conditions library keep the
  ;; runtime's fatal arity error.
  (when (fboundp '%signal-runtime-error)
    (%thread-op :arity-signaller (fdefinition '%signal-runtime-error)))
  ;; EGCL-FFI, loaded later, sets this to the function callbacks enter.
  (let ((dispatch (%read-cell 'egcl-ffi::*callback-dispatch* nil)))
    (when dispatch (%thread-op :callback-dispatcher dispatch))))

(defun %user-homedir-pathname (&optional host)
  (%home-path (or #+windows (%getenv "USERPROFILE") (%getenv "HOME")) host))

;;; Gray streams live in user code loaded into the image. It installs a
;;; dispatcher taking an operation keyword, the stream and arguments.
;;; Native streams never reach it: each operation tries them first.
(declaim (special egcl-ext:*gray-stream-dispatch*))
(defun %gray-stream-p (x)
  (let ((dispatch (%read-cell 'egcl-ext:*gray-stream-dispatch* nil)))
    (and dispatch (funcall dispatch :streamp x))))

(defun %gray (operation stream &rest args)
  (apply (%read-cell 'egcl-ext:*gray-stream-dispatch* nil) operation stream args))

(defun %streamp (x)
  (or (%input-p x) (%output-p x) (%two-way-stream-p x) (%synonym-stream-p x) (%echo-stream-p x)
      (%concatenated-stream-p x) (%broadcast-stream-p x) (%gray-stream-p x)))

(defstruct (%concatenated-stream (:constructor %join-inputs (streams)) (:copier nil))
  streams closed)

(defstruct (%broadcast-stream (:constructor %join-outputs (streams)) (:copier nil))
  streams closed)

(defun %make-concatenated-stream (&rest streams)
  (dolist (input streams)
    (unless (input-stream-p input) (error 'stream-error :stream input)))
  (%join-inputs (copy-list streams)))

(defun %make-broadcast-stream (&rest streams)
  (dolist (output streams)
    (unless (output-stream-p output)
      (error 'type-error :datum output :expected-type '(and stream (satisfies output-stream-p)))))
  (%join-outputs (copy-list streams)))

(defun %advance-input (stream)
  (setf (%concatenated-stream-streams stream) (cdr (%concatenated-stream-streams stream))))


(defstruct (%two-way-stream (:constructor %pair-streams (input-stream output-stream)) (:copier nil))
  input-stream output-stream closed)

;;; Input operations on an echo stream copy what they read to its output.
(defstruct (%echo-stream (:constructor %pair-echo (input-stream output-stream)) (:copier nil))
  input-stream output-stream closed unread)

(defun %echo-replay (stream unread)
  (prog1 (%echo-stream-unread stream)
    (setf (%echo-stream-unread stream) unread)))

(defstruct (%synonym-stream (:constructor %alias-stream (symbol)) (:copier nil))
  symbol closed)

(defun %make-synonym-stream (symbol)
  (unless (symbolp symbol) (error 'type-error :datum symbol :expected-type 'symbol))
  (%alias-stream symbol))

(defun %open-stream-p (stream)
  (not (cond ((%input-p stream) (%input-closed stream))
             ((%output-p stream) (%output-closed stream))
             ((%synonym-stream-p stream) (%synonym-stream-closed stream))
             ((%two-way-stream-p stream) (%two-way-stream-closed stream))
             ((%echo-stream-p stream) (%echo-stream-closed stream))
             ((%concatenated-stream-p stream) (%concatenated-stream-closed stream))
             ((%broadcast-stream-p stream) (%broadcast-stream-closed stream))
             ((%gray-stream-p stream) (not (%gray :open-stream-p stream)))
             (t (error 'type-error :datum stream :expected-type 'stream)))))

(defun %stream-endpoint (stream input &optional probe)
  ;; Resolve synonyms on each operation, including dynamic rebinding.
  (let ((seen nil))
    (loop
      (when (member stream seen) (error 'stream-error :stream stream))
      ;; A built-in output stream is already an endpoint. Its closed
      ;; flag also covers string streams reached through a synonym.
      (cond ((and (not input) (%output-p stream))
             (when (and (not probe) (%output-closed stream))
               (error 'stream-error :stream stream))
             (return stream))
            ((%synonym-stream-p stream)
             (when (%synonym-stream-closed stream) (error 'stream-error :stream stream))
             (push stream seen)
             (setf stream (symbol-value (%synonym-stream-symbol stream))))
            ((%two-way-stream-p stream)
             (when (%two-way-stream-closed stream) (error 'stream-error :stream stream))
             (push stream seen)
             (setf stream (if input (%two-way-stream-input-stream stream)
                              (%two-way-stream-output-stream stream))))
            ((and (%echo-stream-p stream) (not input))
             (when (%echo-stream-closed stream) (error 'stream-error :stream stream))
             (push stream seen)
             (setf stream (%echo-stream-output-stream stream)))
            ((if (%input-p stream)
                 (not (eq (%input-direction stream) (if input :output :input)))
                 (if input (or (%concatenated-stream-p stream) (%echo-stream-p stream))
                     (%broadcast-stream-p stream)))
             (unless (or probe (%open-stream-p stream)) (error 'stream-error :stream stream))
             (return stream))
            ((%gray-stream-p stream)
             (cond ((%gray (if input :input-stream-p :output-stream-p) stream) (return stream))
                   (probe (return nil))
                   (t (error 'stream-error :stream stream))))
            ((not (%streamp stream)) (error 'type-error :datum stream :expected-type 'stream))
            (probe (return nil))
            (t (error 'stream-error :stream stream))))))

(defun %input-stream-p (stream) (not (null (%stream-endpoint stream t t))))
(defun %output-stream-p (stream) (not (null (%stream-endpoint stream nil t))))

(defun %make-two-way-stream (input output)
  (unless (%input-stream-p input)
    (error 'type-error :datum input :expected-type '(and stream (satisfies input-stream-p))))
  (unless (%output-stream-p output)
    (error 'type-error :datum output :expected-type '(and stream (satisfies output-stream-p))))
  (%pair-streams input output))

(defun %make-echo-stream (input output)
  (unless (%input-stream-p input) (error 'stream-error :stream input))
  (unless (%output-stream-p output) (error 'stream-error :stream output))
  (%pair-echo input output))

(defun %close-wrapper (stream)
  ;; Composite streams do not own their constituents.
  (cond ((%output-p stream) (%close-output stream))
        ((%two-way-stream-p stream) (setf (%two-way-stream-closed stream) t))
        ((%echo-stream-p stream) (setf (%echo-stream-closed stream) t))
        ((%synonym-stream-p stream) (setf (%synonym-stream-closed stream) t))
        ((%broadcast-stream-p stream) (setf (%broadcast-stream-closed stream) t))
        ((%concatenated-stream-p stream) (setf (%concatenated-stream-closed stream) t))
        ((%gray-stream-p stream) (return-from %close-wrapper (%gray :close stream)))
        (t (error 'type-error :datum stream :expected-type 'stream)))
  t)

;; Native output transfers are synchronous and flush before returning.
;; Resolve each destination so closed and rebound streams still signal.
(defun %flush-output (stream operation)
  (let ((out (%stream-endpoint (if (eq stream t) *terminal-io* (or stream *standard-output*)) nil)))
    (cond ((%broadcast-stream-p out)
           (dolist (child (%broadcast-stream-streams out)) (%flush-output child operation)))
          ((%gray-stream-p out) (%gray operation out))))
  nil)

(defun %finish-output (&optional stream) (%flush-output stream :finish-output))
(defun %force-output (&optional stream) (%flush-output stream :force-output))

(defstruct (%readtable (:constructor %new-readtable ()) (:copier nil))
  (mode :upcase)
  ;; User macro characters as (CHAR . %MACRO-ENTRY). The shared reader
  ;; handles standard syntax itself and asks for these first.
  (macros nil)
  ;; User sub-characters of the standard # dispatch, as (SUB . FUNCTION).
  (sharp nil)
  ;; The (CHAR . SUB) syntax a standard macro function is rereading.
  ;; Its next lookup answers standard syntax, then the bypass clears.
  (bypass nil)
  (base-preference :symbols))

;;; A dispatching entry keeps its sub-characters, upcased, in TABLE.
(defstruct (%macro-entry (:constructor %macro-entry (function non-terminating dispatching table))
                         (:copier nil))
  function non-terminating dispatching table
  ;; The standard syntax copied by SET-SYNTAX-FROM-CHAR. Keep the
  ;; function for GET-MACRO-CHARACTER, but parse it in the current reader.
  syntax)

(defun %readtablep (x) (%readtable-p x))

(defun %readtable-case (table)
  (unless (%readtable-p table)
    (error 'type-error :datum table :expected-type 'readtable))
  (%readtable-mode table))

(defun %set-readtable-case (table mode)
  (%readtable-case table)
  (unless (member mode '(:upcase :downcase :preserve :invert))
    (error 'type-error :datum mode :expected-type '(member :upcase :downcase :preserve :invert)))
  (setf (%readtable-mode table) mode))

(defun %readtable-base-char-preference (table)
  (%readtable-case table)
  (%readtable-base-preference table))

(defun (setf egcl-ext:readtable-base-char-preference) (preference table)
  (%readtable-case table)
  (unless (member preference '(:symbols :strings :both nil))
    (error 'type-error :datum preference :expected-type '(member :symbols :strings :both nil)))
  (setf (%readtable-base-preference table) preference))

(defun %copy-alist-cells (alist)
  (loop for (key . value) in alist collect (cons key value)))

(defun %copy-macro-entry (entry)
  (let ((copy (%macro-entry (%macro-entry-function entry) (%macro-entry-non-terminating entry)
                            (%macro-entry-dispatching entry) (%copy-alist-cells (%macro-entry-table entry)))))
    (setf (%macro-entry-syntax copy) (%macro-entry-syntax entry))
    copy))

(defun %copy-readtable (&optional (source *readtable*) destination)
  (let ((result (or destination (%new-readtable))))
    (%set-readtable-case result (if source (%readtable-case source) :upcase))
    (setf (%readtable-base-preference result)
          (if source (%readtable-base-preference source) :symbols)
          (%readtable-macros result)
          (and source (loop for (char . entry) in (%readtable-macros source)
                            collect (cons char (%copy-macro-entry entry))))
          (%readtable-sharp result)
          (and source (%copy-alist-cells (%readtable-sharp source))))
    result))

;;; A NIL readtable designator names the standard syntax.
(defun %designated-readtable (table)
  (cond ((null table) (%new-readtable))
        ((%readtable-p table) table)
        (t (error 'type-error :datum table :expected-type 'readtable))))

(defun %check-character (char)
  (unless (characterp char)
    (error 'type-error :datum char :expected-type 'character)))

(defun %alist-cell (key alist)
  (loop for cell in alist when (eq (car cell) key) return cell))

(defun %macro-entry-of (char table)
  (cdr (%alist-cell char (%readtable-macros table))))

(defun %set-macro-entry (char entry table)
  (setf (%readtable-macros table)
        (loop for cell in (%readtable-macros table)
              unless (eq (car cell) char) collect cell))
  (when entry (push (cons char entry) (%readtable-macros table))))

(defun %standard-macro-character-p (char)
  (loop for c across "()'\";`,#" thereis (eq c char)))

;;; Standard macro functions reread their own syntax through the shared
;;; reader. Only the first lookup of that syntax skips the user entry, so
;;; a wrapper can call the standard function it shadows and still see
;;; its own definition in nested forms.
(defun %read-standard-syntax (prefix stream &optional char sub)
  (let* ((table *readtable*)
         (saved (and (%readtable-p table) (%readtable-bypass table))))
    (when (%readtable-p table) (setf (%readtable-bypass table) (cons char sub)))
    (unwind-protect
         ;; Preview links the reader library only into programs that read.
         (funcall (fdefinition 'read)
                  (make-concatenated-stream (make-string-input-stream prefix) stream) t nil t)
      (when (%readtable-p table) (setf (%readtable-bypass table) saved)))))

(defun %bypassed-p (table char sub)
  (let ((bypass (%readtable-bypass table)))
    (when (and bypass (if sub (and (eq char #\#) (eq (cdr bypass) (char-upcase sub)))
                          (eq (car bypass) char)))
      (setf (%readtable-bypass table) nil)
      t)))

(defun %feature-true-p (x)
  (cond ((symbolp x)
         (dolist (f *features* nil) (when (eq f x) (return t))))
        ((and (consp x) (eq (car x) :not)) (not (%feature-true-p (second x))))
        ((and (consp x) (eq (car x) :and))
         (dolist (y (cdr x) t) (unless (%feature-true-p y) (return nil))))
        ((and (consp x) (eq (car x) :or))
         (dolist (y (cdr x) nil) (when (%feature-true-p y) (return t))))
        (t (error "Invalid feature expression ~S" x))))

(defun %read-feature-conditional (stream sub)
  ;; #+ and #- for readtables that copy the standard dispatch functions,
  ;; such as cl-interpol's: a skipped form gives no values, so a list
  ;; reader sees the closing character after it. READ is called through
  ;; its symbol, as in %READ-STANDARD-SYNTAX.
  (flet ((next () (funcall (fdefinition 'read) stream t nil t)))
    (let* ((expression (let ((*package* (find-package "KEYWORD")) (*read-suppress* nil))
                         (next)))
           (wanted (eq (%feature-true-p expression) (eq sub #\+))))
      (if (and wanted (not *read-suppress*))
          (next)
          (let ((*read-suppress* t)) (next) (values))))))

(defun %make-standard-macro-function (char)
  (cond ((eq char #\;)
         (lambda (stream c) (declare (ignore c)) (read-line stream nil nil) (values)))
        ((eq char #\#)
         (lambda (stream c)
           (declare (ignore c))
           (let ((sub (peek-char nil stream t nil t)))
             (if (or (eq sub #\+) (eq sub #\-))
                 (%read-feature-conditional stream (read-char stream))
                 (%read-standard-syntax "#" stream #\#)))))
        ;; CHAR, not C, names the syntax when another character copies it.
        (t (lambda (stream c) (declare (ignore c)) (%read-standard-syntax (string char) stream char)))))

(defun %standard-macro-function (char)
  ;; A readtable merge can copy a standard handler back onto its own
  ;; character. Keep its identity so that READ stays in the current
  ;; parser, including the enclosing backquote and label scope.
  (unless (%registry-standard-macros *registry*)
    (setf (%registry-standard-macros *registry*)
          (loop for c across "()'\";`,#" collect (cons c (%make-standard-macro-function c)))))
  (cdr (%alist-cell char (%registry-standard-macros *registry*))))

(defun %standard-dispatch-function ()
  (lambda (stream sub arg)
    (if (and (null arg) (or (eq sub #\+) (eq sub #\-)))
        (%read-feature-conditional stream sub)
        (%read-standard-syntax (with-output-to-string (out)
                                 (write-char #\# out)
                                 (when arg (princ arg out))
                                 (write-char sub out))
                               stream nil (char-upcase sub)))))

(defun %set-macro-character (char function &optional non-terminating (table *readtable*))
  (%check-character char)
  ;; A NIL function leaves CHAR a constituent.
  (%set-macro-entry
   char
   (cond ((and (not non-terminating) (not (eq char #\#))
               (%standard-macro-character-p char)
               (eq function (%standard-macro-function char))) nil)
         (function (%macro-entry function non-terminating nil nil))
         ((%standard-macro-character-p char) (%macro-entry nil nil nil nil)))
   (%designated-readtable table))
  t)

(defun %get-macro-character (char &optional (table *readtable*))
  (%check-character char)
  (let ((entry (%macro-entry-of char (%designated-readtable table))))
    (cond (entry (values (%macro-entry-function entry) (%macro-entry-non-terminating entry)))
          ((%standard-macro-character-p char)
           (values (%standard-macro-function char) (eq char #\#)))
          (t (values nil nil)))))

(defun %make-dispatch-macro-character (char &optional non-terminating (table *readtable*))
  (%check-character char)
  (%set-macro-entry char (%macro-entry (lambda (stream c) (%read-dispatch stream c))
                                       non-terminating t nil)
                    (%designated-readtable table))
  t)

;;; Return the cell holding CHAR's sub-character alist, or signal.
(defun %dispatch-owner (char table)
  (let ((entry (%macro-entry-of char table)))
    (cond ((and entry (%macro-entry-dispatching entry)) entry)
          ((and (null entry) (eq char #\#)) nil)
          (t (error "~S is not a dispatching macro character" char)))))

(defun %dispatch-function (char sub table)
  (let ((owner (%dispatch-owner char table)) (key (char-upcase sub)))
    (cdr (%alist-cell key (if owner (%macro-entry-table owner) (%readtable-sharp table))))))

(defun %set-dispatch-macro-character (char sub function &optional (table *readtable*))
  (%check-character char)
  (%check-character sub)
  (when (digit-char-p sub) (error "Digit ~S cannot be a dispatch sub-character" sub))
  (let* ((table (%designated-readtable table))
         (owner (%dispatch-owner char table))
         (key (char-upcase sub))
         (alist (loop for cell in (if owner (%macro-entry-table owner) (%readtable-sharp table))
                      unless (eq (car cell) key) collect cell)))
    (push (cons key function) alist)
    (if owner (setf (%macro-entry-table owner) alist) (setf (%readtable-sharp table) alist)))
  t)

(defun %get-dispatch-macro-character (char sub &optional (table *readtable*))
  (%check-character char)
  (%check-character sub)
  (let ((table (%designated-readtable table)))
    (or (%dispatch-function char sub table)
        (and (let ((entry (%macro-entry-of char table)))
               (eq (if entry (%macro-entry-syntax entry) char) #\#))
             (not (digit-char-p sub))
             (loop for c across "\\'(:|*+-.BCOXRP" thereis (eq c (char-upcase sub)))
             (%standard-dispatch-function)))))

;;; Enumerate installed syntax in character-code order without probing
;;; every Unicode code point. Never give the callback the internal alist.
(defun %map-readtable-macro-characters (function readtable)
  (let* ((table (%designated-readtable readtable))
         (chars (loop for pair in (%readtable-macros table) collect (car pair))))
    (loop for c across "()'\";`,#" do (unless (member c chars) (push c chars)))
    (dolist (c (sort chars (lambda (a b) (< (char-code a) (char-code b)))) nil)
      (multiple-value-bind (fn nonterm) (%get-macro-character c table)
        (when fn
          (let* ((entry (%macro-entry-of c table))
                 (dispatch (if entry (%macro-entry-dispatching entry) (eq c #\#)))
                 (subs (when dispatch
                         (loop for pair in (if entry (%macro-entry-table entry) (%readtable-sharp table))
                               collect (car pair))))
                 (alist nil))
            (when (and dispatch (eq (if entry (%macro-entry-syntax entry) c) #\#))
              (loop for sub across "\\'(:|*+-.BCOXRP" do
                (unless (member sub subs) (push sub subs))))
            (dolist (sub (sort subs (lambda (a b) (< (char-code a) (char-code b)))))
              (let ((reader (%get-dispatch-macro-character c sub table)))
                (when reader (push (cons sub reader) alist))))
            (funcall function c fn nonterm (nreverse alist))))))))

(defun %read-dispatch (stream char)
  (let ((arg nil) (sub nil))
    (loop (setf sub (read-char stream t nil t))
          (let ((digit (digit-char-p sub)))
            (unless digit (return))
            (setf arg (+ (* 10 (or arg 0)) digit))))
    (let ((function (%dispatch-function char sub *readtable*)))
      (cond (function (funcall function stream sub arg))
            ((eq char #\#) (funcall (%standard-dispatch-function) stream sub arg))
            (t (error 'reader-error :stream stream))))))

(defun %set-syntax-from-char (to from &optional (to-table *readtable*) from-table)
  (%check-character to)
  (%check-character from)
  (let* ((source (%designated-readtable from-table))
         (entry (%macro-entry-of from source)))
    (%set-macro-entry
     to
     (if entry
         (%copy-macro-entry entry)
         (let* ((sharp (eq from #\#))
                (macro (%standard-macro-character-p from))
                (copy (%macro-entry (and macro (%standard-macro-function from))
                                    sharp sharp (and sharp (%copy-alist-cells (%readtable-sharp source))))))
           (setf (%macro-entry-syntax copy)
                 (if (or macro (member from '(#\\ #\| #\Space #\Tab #\Page #\Return #\Newline)))
                     from :constituent))
           copy))
     (%designated-readtable to-table)))
  t)

;;; Adapters for the shared reader. The empty case stays cheap because
;;; tokens ask about every constituent character.
(defun %user-reader-macro (char &optional sub)
  (let ((table *readtable*))
    (when (and (%readtable-p table) (not (%bypassed-p table char sub)))
      (if sub
          (and (or (%readtable-sharp table) (%readtable-macros table))
               (%dispatch-function char sub table))
          (and (%readtable-macros table)
               (let ((entry (%macro-entry-of char table)))
                 (and entry (not (%macro-entry-syntax entry))
                      ;; The shared reader dispatches sharp subcharacters itself.
                      ;; Calling %READ-DISPATCH here would re-enter a copied
                      ;; standard handler before its subcharacter bypass.
                      (not (and (eq char #\#) (%macro-entry-dispatching entry)))
                      (%macro-entry-function entry))))))))

(defun %user-terminator-p (char)
  (let ((table *readtable*))
    (and (%readtable-p table) (%readtable-macros table)
         (let ((entry (%macro-entry-of char table)))
           (cond ((null entry) nil)
                 ((%macro-entry-syntax entry))
                 ((null (%macro-entry-function entry)) :constituent)
                 ((%macro-entry-non-terminating entry) :non-terminating)
                 (t t))))))
