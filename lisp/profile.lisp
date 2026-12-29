;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; EGCL-PROFILE: a statistical profiler. A sampler thread asks running
;;;; threads for their Lisp call stacks at a fixed interval. The runtime
;;;; records them without allocating, interned by definition, so a profile
;;;; keeps no code alive (runtime/src/code/sampler.rs, reached through
;;;; EGCL-PRIM:FOREIGN-OPERATION 23). See docs/user/runtime-tools.md.
(defpackage #:egcl-profile
  (:use #:cl)
  (:export #:start-profiling #:stop-profiling #:profiling-p #:with-profiling #:*profile*
           #:profile #:profile-p #:profile-elapsed #:profile-interval #:profile-sample-count
           #:profile-samples #:profile-functions #:profile-threads #:profile-requests #:profile-dropped #:profile-failed
           #:sample-time #:sample-thread #:sample-tier #:sample-truncated-p #:sample-frames
           #:sample-observed
           #:function-info #:function-info-name #:function-info-definition
           #:function-info-revision #:function-info-tier
           #:entry #:entry-name #:entry-self #:entry-corrected-self #:entry-observed-self
           #:entry-total #:entry-t1 #:entry-t2
           #:flat #:report #:call-tree #:print-call-tree #:callers #:callees
           #:save-profile #:load-profile #:invalid-profile #:write-speedscope
           #:compare #:print-comparison #:change-name #:change-before-share
           #:change-after-share #:change-delta))
(in-package #:egcl-profile)

(defvar *profile* nil
  "The profile WITH-PROFILING recorded last.")

(defmacro %record (name (constructor &rest lambda-list) documentation &rest slots)
  "A class NAME with an accessor NAME-SLOT for each of SLOTS, a SLOT or
(SLOT DEFAULT), and a CONSTRUCTOR taking LAMBDA-LIST. Classes keep their
identity in the bundled image, where structure types do not."
  (flet ((slot (s) (if (consp s) (first s) s))
         (default (s) (if (consp s) (second s) nil)))
    `(progn
       (defclass ,name ()
         ,(loop for s in slots
                collect `(,(slot s) :initarg ,(intern (string (slot s)) :keyword)
                          :initform ,(default s)
                          :accessor ,(intern (format nil "~A-~A" name (slot s)))))
         (:documentation ,documentation))
       (defun ,constructor ,lambda-list
         (make-instance ',name ,@(loop for a in lambda-list
                                       unless (member a lambda-list-keywords)
                                         append (let ((a (if (consp a) (first a) a)))
                                                  (list (intern (string a) :keyword) a))))))))

(%record function-info (%function-info name definition revision tier)
  "A sampled code body: its Lisp name, definition, revision and tier (1 or 2)."
  name definition revision tier)

;;; TIME is in microseconds from the start. NODE indexes the profile's
;;; stack nodes. OBSERVED-ID is the function the thread was running when
;;; asked, -1 when not known and -2 for runtime or foreign code.
(%record sample (%sample time thread node observed-id tier truncated)
  "One sampled stack."
  time thread node observed-id tier truncated)

(%record profile (%profile &key interval elapsed requests dropped failed
                           functions parents nodes samples)
  "A finished recording."
  (interval 0) (elapsed 0) (requests 0) (dropped 0) (failed 0)
  (functions #()) (parents #()) (nodes #()) (samples #()))

(defun profile-p (x) (typep x 'profile))

(defmethod print-object ((p profile) stream)
  (print-unreadable-object (p stream :type t)
    (format stream "~D samples, ~,3F s" (length (profile-samples p)) (profile-elapsed p))))

(defmethod print-object ((f function-info) stream)
  (print-unreadable-object (f stream :type t)
    (format stream "~A T~D" (function-info-name f) (function-info-tier f))))

(define-condition invalid-profile (error)
  ((reason :initarg :reason :reader invalid-profile-reason))
  (:report (lambda (c s) (format s "Invalid profile: ~A" (invalid-profile-reason c)))))

;;; Runtime operations.
(defmacro %op (&rest args) `(egcl-prim:foreign-operation 23 ,@args))

(defun %sleep-micros (micros)
  ;; Deferred to this thread's next park, so collections need not wait.
  (loop (unless (eql (%op 3 micros) -65538) (return))
        (egcl-thread:thread-yield)))

(defun %thread-id (thread)
  "The runtime's ID for THREAD, which runs Lisp to report it."
  (if (eq thread (egcl-thread:current-thread))
      (%op 7)
      (let ((box (list nil)))
        (egcl-thread:interrupt-thread thread (lambda () (setf (car box) (%op 7))))
        (loop until (or (car box) (not (egcl-thread:thread-alive-p thread)))
              do (egcl-thread:thread-yield))
        (car box))))

;;; The running recording: (stop-cell thread interval).
(defvar *recording* nil)

(defun profiling-p ()
  "True while a recording runs."
  (and (%op 6) t))

(defun start-profiling (&key (interval 0.01) (max-samples 100000) (max-depth 128)
                             threads (observe t))
  "Start sampling every INTERVAL seconds the Lisp stacks of the running
threads, or of THREADS when given, keeping at most MAX-SAMPLES samples of
at most MAX-DEPTH frames. With OBSERVE, also note the function each thread
was running when asked (Linux x86-64). STOP-PROFILING returns the profile."
  ;; Threads take turns there, so no other one runs while the sampler does.
  #+wasm64 (error "The profiler needs threads that run in parallel")
  (check-type interval (real (0)))
  (check-type max-samples (integer 1))
  (check-type max-depth (integer 1))
  (let ((ids (mapcar #'%thread-id (if (listp threads) threads (list threads)))))
    (unless (%op 0 (min max-samples (expt 2 22)) (min max-depth 512) (and observe t))
      (error "The profiler is already recording"))
    (dolist (id ids) (when id (%op 1 id)))
    (let* ((micros (max 100 (round (* interval 1000000))))
           (stop (list nil))
           (thread (egcl-thread:make-thread
                    (lambda ()
                      (loop until (car stop) do
                        (%sleep-micros micros)
                        (unless (car stop) (%op 2))))
                    :name "egcl-profile sampler")))
      (setf *recording* (list stop thread (/ micros 1000000)))
      t)))

(defun stop-profiling ()
  "Stop the recording and return its profile."
  (let ((recording *recording*))
    (unless recording (error "The profiler is not recording"))
    (setf *recording* nil)
    (destructuring-bind (stop thread interval) recording
      (setf (car stop) t)
      (egcl-thread:join-thread thread)
      (%op 4)
      (let ((text (%op 5)))
        (%parse (let ((*read-eval* nil))
                  (with-standard-io-syntax (read-from-string text)))
                interval)))))

(defmacro with-profiling ((&rest options &key report &allow-other-keys) &body body)
  "Run BODY while profiling with START-PROFILING's OPTIONS. Set *PROFILE*
to the profile, print a REPORT of type :FLAT or :GRAPH if asked, and
return BODY's values."
  `(%call-with-profiling (lambda () ,@body) ,report
                         (list ,@(loop for (k v) on options by #'cddr
                                       unless (eq k :report) append (list k v)))))

(defun %call-with-profiling (thunk report options)
  (apply #'start-profiling options)
  (multiple-value-prog1
      (unwind-protect (funcall thunk)
        (setf *profile* (stop-profiling)))
    (when report (report *profile* :type report))))

;;; Reading the runtime's text and saved profiles.
(defun %invalid (format &rest args)
  (error 'invalid-profile :reason (apply #'format nil format args)))

(defun %parse (plist interval)
  (unless (and (listp plist) (eql (getf plist :version) 1))
    (%invalid "unknown format"))
  (let* ((fs (getf plist :functions))
         (ns (getf plist :nodes))
         (ss (getf plist :samples)))
    (unless (and (vectorp fs) (vectorp ns) (vectorp ss)
                 (zerop (mod (length ns) 2)) (zerop (mod (length ss) 6)))
      (%invalid "malformed tables"))
    (let* ((nf (length fs)) (nn (floor (length ns) 2))
           (functions (make-array nf)) (parents (make-array nn)) (nodes (make-array nn))
           (samples (make-array (floor (length ss) 6))))
      (flet ((index (x limit &optional extra)
               (if (or (and (integerp x) (< -1 x limit)) (member x extra)) x
                   (%invalid "reference ~S out of range" x))))
        (dotimes (i nf)
          (let ((f (aref fs i)))
            (unless (and (listp f) (= (length f) 4) (stringp (first f))
                         (every #'integerp (rest f)))
              (%invalid "malformed function ~S" f))
            (setf (aref functions i) (apply #'%function-info f))))
        (dotimes (i nn)
          ;; A parent precedes its child.
          (setf (aref parents i) (index (aref ns (* 2 i)) i '(-1))
                (aref nodes i) (index (aref ns (1+ (* 2 i))) nf)))
        (dotimes (i (length samples))
          (let ((k (* 6 i)))
            (setf (aref samples i)
                  (%sample (index (aref ss k) most-positive-fixnum)
                           (index (aref ss (+ k 1)) most-positive-fixnum)
                           (index (aref ss (+ k 2)) nn)
                           (index (aref ss (+ k 3)) nf '(-1 -2))
                           (index (aref ss (+ k 4)) 3)
                           (eql 1 (index (aref ss (+ k 5)) 2)))))))
      (%profile :interval (or (getf plist :interval) interval)
                :elapsed (/ (or (getf plist :elapsed) 0) 1000000)
                :requests (or (getf plist :requests) 0)
                :dropped (or (getf plist :dropped) 0)
                :failed (or (getf plist :failed) 0)
                :functions functions :parents parents :nodes nodes :samples samples))))

(defun save-profile (profile pathname)
  "Write PROFILE to PATHNAME for LOAD-PROFILE, in this or another process.
Return the pathname."
  (with-open-file (out pathname :direction :output :if-exists :supersede)
    (with-standard-io-syntax
      (let ((*print-readably* nil))
        (format out "(:egcl-profile 1 :version 1 :interval ~S :elapsed ~D :requests ~D :dropped ~D :failed ~D~%"
                (profile-interval profile) (round (* 1000000 (profile-elapsed profile)))
                (profile-requests profile) (profile-dropped profile) (profile-failed profile))
        (write-string " :functions #(" out)
        (loop for f across (profile-functions profile)
              do (format out "~%  (~S ~D ~D ~D)" (function-info-name f) (function-info-definition f)
                         (function-info-revision f) (function-info-tier f)))
        (write-string ")" out)
        (write-string (format nil "~% :nodes #(") out)
        (loop for p across (profile-parents profile) for f across (profile-nodes profile)
              do (format out "~D ~D " p f))
        (write-string (format nil ")~% :samples #(") out)
        (loop for s across (profile-samples profile)
              do (format out "~%  ~D ~D ~D ~D ~D ~D" (sample-time s) (sample-thread s) (sample-node s)
                         (sample-observed-id s) (sample-tier s) (if (sample-truncated s) 1 0)))
        (format out "))~%"))))
  pathname)

(defun load-profile (pathname)
  "Read a profile SAVE-PROFILE wrote. Signal INVALID-PROFILE if malformed."
  (let ((plist (handler-case
                   (with-open-file (in pathname)
                     (with-standard-io-syntax
                       (let ((*read-eval* nil))
                         (prog1 (read in)
                           (unless (eq (read in nil :eof) :eof)
                             (%invalid "trailing data"))))))
                 (invalid-profile (c) (error c))
                 (error (c) (%invalid "~A" c)))))
    (unless (and (consp plist) (eq (first plist) :egcl-profile) (eql (second plist) 1))
      (%invalid "not an EGCL profile"))
    (%parse (cddr plist) 0)))

;;; Queries.
(defun profile-sample-count (profile) (length (profile-samples profile)))

(defun profile-threads (profile)
  "The IDs of the sampled threads, ascending. The main thread is 0."
  (sort (remove-duplicates (map 'list #'sample-thread (profile-samples profile))) #'<))

(defun sample-truncated-p (sample) (sample-truncated sample))

(defun %name (profile id)
  (let ((f (aref (profile-functions profile) id)))
    (if (string= (function-info-name f) "")
        (format nil "<anonymous ~D>" (function-info-definition f))
        (function-info-name f))))

(defun %frames (profile sample)
  "Function IDs of SAMPLE's frames, innermost first."
  (let ((parents (profile-parents profile)) (nodes (profile-nodes profile)))
    (loop for n = (sample-node sample) then (aref parents n)
          until (eql n -1) collect (aref nodes n))))

(defun sample-frames (profile sample)
  "SAMPLE's frames as FUNCTION-INFO objects, innermost first."
  (mapcar (lambda (id) (aref (profile-functions profile) id)) (%frames profile sample)))

(defun sample-observed (profile sample)
  "The function SAMPLE's thread was running when asked: a FUNCTION-INFO,
:RUNTIME for runtime or foreign code, or NIL when not observed."
  (let ((o (sample-observed-id sample)))
    (case o (-1 nil) (-2 :runtime) (t (aref (profile-functions profile) o)))))

(defun %selected (profile thread)
  (remove-if-not (lambda (s) (or (null thread) (eql thread (sample-thread s))))
                 (profile-samples profile)))

(%record entry (%entry name)
  "A function's samples. SELF counts samples it ran in, as corrected by
the observed PC (CORRECTED-SELF) or as polled (OBSERVED-SELF); TOTAL counts
samples it was anywhere on the stack. T1 and T2 split SELF by tier."
  name (self 0) (corrected-self 0) (observed-self 0) (total 0) (t1 0) (t2 0))

(defun flat (profile &key (attribution :corrected) thread)
  "Entries for every sampled function, by decreasing self count. With
ATTRIBUTION :CORRECTED, self time goes to the function observed running
when the sample was asked for, when known; with :OBSERVED, to the frame
that answered at its poll."
  (check-type attribution (member :corrected :observed))
  (let ((table (make-hash-table :test 'equal)))
    (labels ((named (name) (or (gethash name table) (setf (gethash name table) (%entry name))))
             (entry (id) (named (%name profile id))))
      (loop for s across (%selected profile thread)
            do (let* ((frames (%frames profile s))
                      (leaf (first frames))
                      (observed (sample-observed-id s))
                      (corrected (if (>= observed 0) observed leaf)))
                 (incf (entry-observed-self (entry leaf)))
                 (incf (entry-corrected-self (entry corrected)))
                 (let* ((self (if (eq attribution :corrected) corrected leaf))
                        (e (entry self)))
                   (incf (entry-self e))
                   (if (eql 2 (function-info-tier (aref (profile-functions profile) self)))
                       (incf (entry-t2 e))
                       (incf (entry-t1 e))))
                 ;; The corrected function counts as on the stack too.
                 (dolist (name (remove-duplicates (mapcar (lambda (id) (%name profile id))
                                                          (cons corrected frames))
                                                  :test #'string=))
                   (incf (entry-total (named name))))))
      (sort (loop for e being the hash-values of table collect e)
            (lambda (a b) (or (> (entry-self a) (entry-self b))
                              (and (= (entry-self a) (entry-self b))
                                   (> (entry-total a) (entry-total b)))))))))

(defun %percent (n total) (if (zerop total) 0.0 (/ (* 100.0 n) total)))

(defun report (profile &key (type :flat) (stream *standard-output*) (limit 30)
                            (attribution :corrected) thread)
  "Print a :FLAT report of the LIMIT hottest functions, or a :GRAPH call tree."
  (ecase type
    (:graph (print-call-tree profile :stream stream :thread thread))
    (:flat
     (let* ((entries (flat profile :attribution attribution :thread thread))
            (n (length (%selected profile thread))))
       (format stream "~&~D samples over ~,3F s, every ~,4F s (~D asked, ~D dropped, ~D unwalkable)~%"
               n (profile-elapsed profile) (profile-interval profile)
               (profile-requests profile) (profile-dropped profile) (profile-failed profile))
       (format stream "~&~6@A ~6@A ~8@A ~6@A ~6@A ~6@A  ~A~%"
               "Self" "Self%" "Observed" "Total" "Total%" "T2%" "Function")
       (loop for e in entries repeat limit
             do (format stream "~6D ~6,1F ~8D ~6D ~6,1F ~6,1F  ~A~%"
                        (entry-self e) (%percent (entry-self e) n) (entry-observed-self e)
                        (entry-total e) (%percent (entry-total e) n)
                        (%percent (entry-t2 e) (entry-self e)) (entry-name e)))
       (values)))))

;;; Call trees, merged by name.
(defun call-tree (profile &key thread)
  "The sampled call tree: a node is (name count . children), the root's
name NIL. Children are sorted by decreasing count."
  (let ((root (list nil 0)))
    (loop for s across (%selected profile thread)
          do (let ((node root))
               (incf (second node))
               (dolist (id (reverse (%frames profile s)))
                 (let* ((name (%name profile id))
                        (child (find name (cddr node) :key #'first :test #'equal)))
                   (unless child
                     (setf child (list name 0))
                     (setf (cddr node) (cons child (cddr node))))
                   (incf (second child))
                   (setf node child)))))
    (labels ((order (node)
               (setf (cddr node) (sort (cddr node) #'> :key #'second))
               (mapc #'order (cddr node))
               node))
      (order root))))

(defun print-call-tree (profile &key (stream *standard-output*) (min-percent 1) thread
                                     (max-depth 64))
  "Print the call tree, hiding branches under MIN-PERCENT of the samples."
  (let* ((tree (call-tree profile :thread thread))
         (total (second tree)))
    (labels ((walk (node depth)
               (dolist (child (cddr node))
                 (when (and (< depth max-depth) (>= (%percent (second child) total) min-percent))
                   (format stream "~&~6,1F% ~6D ~vT~A~%"
                           (%percent (second child) total) (second child) (+ 15 (* 2 depth))
                           (first child))
                   (walk child (1+ depth))))))
      (format stream "~&~D samples~%" total)
      (walk tree 0))
    (values)))

(defun %neighbours (profile name offset thread)
  (let ((table (make-hash-table :test 'equal)) (name (string name)))
    (loop for s across (%selected profile thread)
          do (let ((names (mapcar (lambda (id) (%name profile id)) (%frames profile s)))
                   (seen '()))
               (loop for rest on names for i from 0
                     when (string= (first rest) name)
                       do (let ((j (+ i offset)))
                            (when (< -1 j (length names))
                              (pushnew (nth j names) seen :test #'string=))))
               (dolist (n seen) (incf (gethash n table 0)))))
    (sort (loop for k being the hash-keys of table using (hash-value v) collect (cons k v))
          #'> :key #'cdr)))

(defun %function-name (designator)
  (if (stringp designator) designator
      (let ((*package* (find-package :keyword))) (prin1-to-string designator))))

(defun callers (profile function &key thread)
  "An alist of the functions that called FUNCTION (a symbol or the name a
report prints) to sample counts, counting each sample once per caller."
  (%neighbours profile (%function-name function) 1 thread))

(defun callees (profile function &key thread)
  "An alist of the functions FUNCTION called, as for CALLERS."
  (%neighbours profile (%function-name function) -1 thread))

;;; Speedscope (https://www.speedscope.app/file-format-schema.json).
(defun %json-string (string stream)
  (write-char #\" stream)
  (loop for c across string
        do (case c
             (#\" (write-string "\\\"" stream))
             (#\\ (write-string "\\\\" stream))
             (t (if (< (char-code c) 32)
                    (format stream "\\u~4,'0X" (char-code c))
                    (write-char c stream)))))
  (write-char #\" stream))

(defun write-speedscope (profile pathname)
  "Write PROFILE as a Speedscope sampled profile, one per thread, with
unit weight per sample. Return the pathname."
  (let ((frames (make-hash-table :test 'equal)) (names '()))
    (flet ((frame (id)
             (let ((name (%name profile id)))
               (or (gethash name frames)
                   (progn (push name names)
                          (setf (gethash name frames) (1- (length names))))))))
      (let ((stacks (loop for thread in (profile-threads profile)
                          collect (cons thread
                                        (loop for s across (%selected profile thread)
                                              collect (mapcar #'frame (reverse (%frames profile s))))))))
        (with-open-file (out pathname :direction :output :if-exists :supersede)
          (write-string "{\"$schema\":\"https://www.speedscope.app/file-format-schema.json\",\"exporter\":\"EGCL-PROFILE\",\"name\":\"EGCL profile\",\"activeProfileIndex\":0,\"shared\":{\"frames\":[" out)
          (loop for name in (reverse names) for first = t then nil
                do (unless first (write-char #\, out))
                   (write-string "{\"name\":" out) (%json-string name out) (write-char #\} out))
          (write-string "]},\"profiles\":[" out)
          (loop for (thread . samples) in stacks for first = t then nil
                do (unless first (write-char #\, out))
                   (format out "{\"type\":\"sampled\",\"name\":\"Thread ~D\",\"unit\":\"none\",\"startValue\":0,\"endValue\":~D,\"samples\":["
                           thread (length samples))
                   (loop for stack in samples for f = t then nil
                         do (unless f (write-char #\, out))
                            (format out "[~{~D~^,~}]" stack))
                   (write-string "],\"weights\":[" out)
                   (format out "~{~D~^,~}" (make-list (length samples) :initial-element 1))
                   (write-string "]}" out))
          (write-string "]}" out)
          (terpri out)))))
  pathname)

;;; Comparing recordings by each function's share of the self samples.
(%record change (%change name before-share after-share delta)
  "A function's self share before and after, as fractions, and the change."
  name before-share after-share delta)

(defun compare (before after &key (attribution :corrected) thread)
  "Changes in each function's share of self samples from profile BEFORE to
AFTER, by decreasing magnitude. A share is NIL when a profile has no samples."
  (flet ((shares (profile)
           (let ((n (length (%selected profile thread)))
                 (table (make-hash-table :test 'equal)))
             (dolist (e (flat profile :attribution attribution :thread thread))
               (setf (gethash (entry-name e) table) (if (zerop n) nil (/ (entry-self e) n))))
             (values table n))))
    (multiple-value-bind (b nb) (shares before)
      (multiple-value-bind (a na) (shares after)
        (let ((names (remove-duplicates
                      (append (loop for k being the hash-keys of b collect k)
                              (loop for k being the hash-keys of a collect k))
                      :test #'string=)))
          (sort (loop for name in names
                      collect (let ((x (if (zerop nb) nil (gethash name b 0)))
                                    (y (if (zerop na) nil (gethash name a 0))))
                                (%change name x y (and x y (- y x)))))
                #'> :key (lambda (c) (abs (or (change-delta c) 0)))))))))

(defun print-comparison (changes &key (stream *standard-output*) (limit 20))
  "Print COMPARE's CHANGES as percentage points."
  (format stream "~&~8@A ~8@A ~8@A  ~A~%" "Before%" "After%" "Change" "Function")
  (loop for c in changes repeat limit
        do (flet ((pct (x) (if x (format nil "~8,1F" (* 100.0 x)) "       -")))
             (format stream "~A ~A ~A  ~A~%" (pct (change-before-share c)) (pct (change-after-share c))
                     (pct (change-delta c)) (change-name c))))
  (values))

(in-package :cl-user)
