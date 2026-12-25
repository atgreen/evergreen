;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Unix physical pathnames own both the original spelling and their
;;; components. A constructed pathname can distinguish NIL from :NEWEST
;;; even though that distinction has no Unix namestring syntax.
(defstruct (%path (:constructor %new-path (text split directory name type version &optional host))
                  (:copier nil))
  text split directory name type version host)

(defun %pathnamep (object) (%path-p object))

;; Only the namestring parser interprets wildcard syntax. A string
;; supplied to MAKE-PATHNAME is always a literal component.
(defstruct (%pattern (:constructor %new-pattern (text)) (:copier nil)) text)

(defun %parse-pattern (part)
  (let ((escaped nil) (literal nil))
    (dotimes (i (length part))
      (let ((ch (char part i)))
        (cond (escaped (setf escaped nil))
              ((eql ch #\\) (setf escaped t literal t))
              ((or (eql ch #\*) (eql ch #\?) (eql ch #\[))
               (return-from %parse-pattern (%new-pattern part))))))
    (if literal
        (with-output-to-string (out)
          (let ((i 0))
            (loop while (< i (length part)) do
              (when (and (eql (char part i) #\\) (< (1+ i) (length part))) (incf i))
              (write-char (char part i) out)
              (incf i))))
        part)))

(defun %wild-part-p (part)
  (or (eq part :wild) (eq part :wild-inferiors) (%pattern-p part)))

(defun %wild-pathname-p (designator &optional field)
  (let ((p (%pathname designator)))
    (unless (member field '(nil :host :device :directory :name :type :version))
      (error 'type-error :datum field
             :expected-type '(member nil :host :device :directory :name :type :version)))
    (or (and (or (null field) (eq field :directory))
             (dolist (part (%path-directory p))
               (when (%wild-part-p part) (return-from %wild-pathname-p t))))
        (and (or (null field) (eq field :name)) (%wild-part-p (%path-name p)))
        (and (or (null field) (eq field :type)) (%wild-part-p (%path-type p)))
        (and (or (null field) (eq field :version)) (eq (%path-version p) :wild)))))

(defun %plain-filename-p (text)
  (dotimes (i (length text) t)
    (let ((ch (char text i)))
      (when (or (eql ch #\\) (eql ch #\*) (eql ch #\?) (eql ch #\[))
        (return nil)))))

(defun %parse-part (text start end directoryp plain)
  (let ((part (subseq text start end)))
    (cond ((and directoryp (= (- end start) 2) (equal part "..")) :up)
          (plain part)
          ((equal part "*") :wild)
          ((and directoryp (equal part "**")) :wild-inferiors)
          (t (%parse-pattern part)))))

#+windows
(defun %drive-prefix-p (text)
  (and (>= (length text) 2) (alpha-char-p (char text 0)) (eql #\: (char text 1))))

(defun %parse-physical-path (text plain)
  ;; TEXT is private. A canonical filename with no syntax characters
  ;; needs neither another copy nor a wildcard scan of every component.
  (let ((n (length text)) (split 0) (dot nil) (parts nil) (root nil))
    (dotimes (i n)
      (let ((ch (char text i)))
        (cond ((eql ch #\/)
               (unless root
                 (setf root (if (or (zerop i)
                                    #+windows (and (= i 2) (%drive-prefix-p text)))
                                :absolute :relative)))
               (when (< split i)
                 (push (%parse-part text split i t plain) parts))
               (setf split (1+ i) dot nil))
              ((and (eql ch #\.) (< split i)) (setf dot i)))))
    (%new-path text split (when root (cons root (nreverse parts)))
               (when (< split n)
                 (%parse-part text split (or dot n) nil plain))
               (when dot
                 (%parse-part text (1+ dot) n nil plain))
               (when (< split n) :newest))))

(defun %pathname (designator)
  (cond ((%pathnamep designator) designator)
        ;; ASDF normalizes stamp keys to absolute namestrings. A leading
        ;; slash rules out a logical host. Scan for quoting once per path.
        #-windows
        ((and (stringp designator) (plusp (length designator))
              (eql (char designator 0) #\/))
         (let ((text (copy-seq designator)))
           (%parse-physical-path text (%plain-filename-p text))))
        ((and (stringp designator) (%logical-prefix designator))
         (%parse-logical (%logical-prefix designator) designator
                         (1+ (position #\: designator))))
        ((stringp designator)
         (%parse-physical-path #+windows (substitute #\/ #\\ designator)
                               #-windows (copy-seq designator) nil))
        ;; A file stream designates the pathname it was opened with.
        ((let ((f (find-symbol "FILE-STREAM-PATHNAME" "EGCL")))
           (and f (fboundp f) (funcall f designator))))
        (t (error 'type-error :datum designator :expected-type '(or string pathname)))))

(defun %namestring (path)
  (copy-seq (%path-text (%pathname path))))

(defun %directory-namestring (designator)
  (let ((path (%pathname designator)))
    (subseq (%path-text path) 0 (%path-split path))))

(defun %file-namestring (designator)
  (let ((path (%pathname designator)))
    (subseq (%path-text path) (%path-split path))))

(defun %copy-part (part)
  (cond ((stringp part) (copy-seq part))
        ((%pattern-p part) (%new-pattern (copy-seq (%pattern-text part))))
        (t part)))

(defun %pathname-host (path &key (case :local))
  (%require (member case '(:common :local)))
  (or (%path-host (%pathname path)) :unspecific))

(defun %pathname-device (path &key (case :local))
  (%require (member case '(:common :local)))
  (when (%path-host (%pathname path)) :unspecific))

;; Unix conventionally uses lowercase. Interchange uniform case in both
;; directions, leaving mixed case and non-alphabetic characters alone.
(defun %convert-part (part common)
  (cond ((and common (stringp part))
         (cond ((every (lambda (c) (not (lower-case-p c))) part) (string-downcase part))
               ((every (lambda (c) (not (upper-case-p c))) part) (string-upcase part))
               (t (copy-seq part))))
        ((and common (%pattern-p part))
         (%new-pattern (%convert-part (%pattern-text part) t)))
        (t (%copy-part part))))

(defun %common-case-p (path case)
  (%require (member case '(:local :common)))
  (and (eq case :common) (null (%path-host path))))

(defun %pathname-directory (path &key (case :local))
  (let* ((p (%pathname path)) (common (%common-case-p p case)))
    (mapcar (lambda (part) (%convert-part part common)) (%path-directory p))))

(defun %pathname-name (path &key (case :local))
  (let ((p (%pathname path)))
    (%convert-part (%path-name p) (%common-case-p p case))))

(defun %pathname-type (path &key (case :local))
  (let ((p (%pathname path)))
    (%convert-part (%path-type p) (%common-case-p p case))))

(defun %pathname-version (path)
  (%path-version (%pathname path)))

(defun %directory-parts (directory &optional common)
  (cond ((null directory) nil)
        ((stringp directory) (list :absolute (%convert-part directory common)))
        ((eq directory :wild) '(:absolute :wild-inferiors))
        (t
         (%require (and (consp directory) (member (car directory) '(:absolute :relative))))
         (let ((parts nil))
           (dolist (part (cdr directory))
             (if (and (eq part :back) (or (stringp (car parts)) (%pattern-p (car parts)) (eq (car parts) :wild)))
                 (pop parts)
                 (progn
                   (%require (or (stringp part) (%pattern-p part) (member part '(:up :back :wild :wild-inferiors))))
                   (push (%convert-part part common) parts))))
           (cons (car directory) (nreverse parts))))))

(defun %escaped-filename (text)
  (if (%plain-filename-p text) text
      (with-output-to-string (out)
        (dotimes (i (length text))
          (let ((ch (char text i)))
            (when (member ch '(#\\ #\* #\? #\[)) (write-char #\\ out))
            (write-char ch out))))))

(defun %write-part (part stream)
  (if (stringp part)
      (progn
        (%require (null (position #\/ part)))
        (write-string (%escaped-filename part) stream))
      (write-string (case part
                      (:wild "*") (:wild-inferiors "**") ((:up :back) "..")
                      (otherwise (%require (%pattern-p part)) (%pattern-text part)))
                    stream)))

(defun %make-pathname (&key host device (directory nil dirp) (name nil namep)
                            (type nil typep) (version nil versionp) defaults (case :local))
  (%require (member case '(:common :local)))
  (let* ((base (when defaults (%pathname defaults)))
         (logical (cond ((%logical-host-p host) (string-upcase host))
                        ((and (null host) base) (%path-host base)))))
    (when logical
      (return-from %make-pathname
        (%make-logical logical
                       (%directory-parts (if (or dirp (null base)) directory (%path-directory base)))
                       (if (or namep (null base)) name (%path-name base))
                       (if (or typep (null base)) type (%path-type base))
                       (if (or versionp (null base)) version (%path-version base))))))
  (%require (and (member host '(nil :unspecific)) (member device '(nil :unspecific))))
  (let* ((base (when defaults (%pathname defaults)))
         (common (eq case :common))
         ;; Physical path components are private. Accessors copy them.
         (dir (if (and base (not dirp)) (%path-directory base)
                  (%directory-parts directory common)))
         (stem (if (and base (not namep)) (%copy-part (%path-name base))
                   (%convert-part name common)))
         (ext (if (and base (not typep)) (%copy-part (%path-type base))
                  (%convert-part type common)))
         (ver (if (or versionp (null base)) version (%path-version base)))
         ;; As in Evergreen lib/boot.lisp, an absolute root contributes
         ;; exactly one slash, followed by a slash after each component.
         (prefix (with-output-to-string (out)
                   (when (and (eq (car dir) :absolute)
                              #+windows (not (and (stringp (second dir))
                                                  (%drive-prefix-p (second dir)))))
                     (write-char #\/ out))
                   (dolist (part (cdr dir))
                     (%write-part part out)
                     (write-char #\/ out))))
         (text (with-output-to-string (out)
                 (write-string prefix out)
                 (when stem (%write-part stem out))
                 (when (and ext (not (eq ext :unspecific)))
                   (write-char #\. out)
                   (%write-part ext out)))))
    (%require (or (null ver) (member ver '(:newest :wild :unspecific))
                  (and (integerp ver) (plusp ver))))
    (let ((path (%new-path text (length prefix) dir stem ext ver)))
      ;; Validate after construction so FILE-ERROR retains the offending path.
      (loop for tail on dir
            when (and (member (car tail) '(:absolute :wild-inferiors))
                      (member (cadr tail) '(:up :back)))
              do (error 'file-error :pathname path))
      path)))

;;; Keep directory runs separate from filename captures, as in
;;; Evergreen's pathnames.rs. A string passed to MAKE-PATHNAME is literal.
(defun %pattern-tokens (pattern)
  (let* ((text (%pattern-text pattern)) (n (length text)) (i 0) (tokens nil))
    (loop while (< i n) do
      (let ((ch (char text i)))
        (incf i)
        (push (cond ((eql ch #\*) :wild-inferiors)
                    ((eql ch #\?) :wild)
                    ((and (eql ch #\\) (< i n)) (prog1 (char text i) (incf i)))
                    ((eql ch #\[)
                     (let ((end (position #\] text :start i)))
                       (unless end (error "Unclosed pathname character set"))
                       (prog1 (subseq text i end) (setf i (1+ end)))))
                    (t ch))
              tokens)))
    (nreverse tokens)))

(defun %match-path-parts (source tokens directoryp)
  ;; Try a variable-length run empty first. Only the most recent run
  ;; needs to grow on a mismatch. Save ranges until a match succeeds.
  (let ((i 0) (n (length source)) (captures nil)
        (retry nil) (start nil) (stop nil) (saved nil))
    (loop
      (let ((token (car tokens)) (fragments nil))
        (cond
          ((and (= i n) (null tokens))
           (return-from %match-path-parts
             (values t (loop for range in (reverse captures)
                             collect (if (consp range)
                                         (subseq source (car range) (cdr range))
                                         range)))))
          ((eq token :wild-inferiors)
           (setf retry (cdr tokens) start i stop i saved captures tokens retry)
           (push (cons i i) captures))
          ((and tokens (< i n)
                (let ((item (aref source i)))
                  (cond ((eq token :wild) t)
                        ((and directoryp (%pattern-p token))
                         (and (stringp item)
                              (multiple-value-bind (ok parts)
                                  (%match-path-parts item (%pattern-tokens token) nil)
                                (when ok (setf fragments (coerce parts 'vector))))))
                        ((and (not directoryp) (stringp token))
                         (position item token))
                        (t (equal token item)))))
           (when (%wild-part-p token) (push (or fragments (cons i (1+ i))) captures))
           (incf i)
           (setf tokens (cdr tokens)))
          ((and start (< stop n))
           (incf stop)
           (setf i stop tokens retry captures (cons (cons start stop) saved)))
          (t (return-from %match-path-parts nil)))))))

(defun %match-path-component (part pattern)
  (cond ((or (null pattern) (eq pattern :wild)) (values t (list part)))
        ((and (%pattern-p pattern) (stringp part))
         (%match-path-parts part (%pattern-tokens pattern) nil))
        (t (equal part pattern))))

(defun %path-captures (source from)
  (let ((actual (%path-directory source)) (dir (%path-directory from))
        (version (%path-version from)))
    (when (and (or (null dir) (eq (car dir) (or (car actual) :relative)))
               (or (member version '(nil :wild :newest)) (eql version (%path-version source))))
      (multiple-value-bind (ok dirs)
          (if dir (%match-path-parts (coerce (cdr actual) 'vector) (cdr dir) t) t)
        (when ok
          (multiple-value-bind (matched names)
              (%match-path-component (%path-name source) (%path-name from))
            (when matched
              (multiple-value-bind (matched-type types)
                  (%match-path-component (%path-type source) (%path-type from))
                (when matched-type (list dirs names types))))))))))

(defun %pathname-match-p (source wildcard)
  (not (null (%path-captures (%pathname source) (%pathname wildcard)))))

(defun %translated-part (source part captures)
  (cond ((or (null part) (eq part :wild)) source)
        ((%pattern-p part)
         (with-output-to-string (out)
           (dolist (token (%pattern-tokens part))
             (cond ((characterp token) (write-char token out))
                   ((and captures (stringp (car captures))) (write-string (pop captures) out))
                   (t (error "Missing pathname capture"))))))
        (t part)))

(defun %translated-directory (source target captures)
  (unless target (return-from %translated-directory source))
  (let ((parts nil))
    (dolist (part (cdr target))
      (if (%wild-part-p part)
          (let ((run (pop captures)))
            (if (eq part :wild-inferiors)
                (when run (dotimes (i (length run)) (push (aref run i) parts)))
                (progn
                  (unless (and run (plusp (length run))) (error "Missing directory capture"))
                  (push (%translated-part (aref run 0) part (coerce run 'list)) parts))))
          (push part parts)))
    (cons (if (eq (car source) :absolute) :absolute (car target)) (nreverse parts))))

(defun %translate-pathname (source from to)
  (let* ((path (%pathname source)) (target (%pathname to))
         (captures (%path-captures path (%pathname from))))
    (unless captures (error "Source does not match translation pattern"))
    (%make-pathname
     :directory (%translated-directory (%path-directory path) (%path-directory target) (first captures))
     :name (%translated-part (%path-name path) (%path-name target) (second captures))
     :type (%translated-part (%path-type path) (%path-type target) (third captures))
     :version (if (member (%path-version target) '(nil :wild))
                  (%path-version path) (%path-version target)))))

(defun %compilation-path (defaults input &key (output-file nil supplied) &allow-other-keys)
  ;; A bare output name inherits the source directory. An explicit
  ;; relative directory is based on the caller's pathname defaults.
  (let* ((base (%pathname defaults))
         (source (%pathname input))
         (output (and supplied (%pathname output-file)))
         (host (%path-host (or output source)))
         (dir (or (and output (%path-directory output)) (%path-directory source)))
         (parent (when (equal host (%path-host base)) (%path-directory base))))
    (%make-pathname
     :host host
     :directory (cond ((null dir) parent)
                      ((and parent (eq (car dir) :relative)) (append parent (cdr dir)))
                      (t dir))
     :name (or (and output (%path-name output)) (%path-name source) (%path-name base))
     :type (or (and output (%path-type output)) "fasl")
     :version (or (and output (%path-version output)) :newest))))

#+egcl
(defun %compile-file-pathname (input &rest keys)
  (apply #'%compilation-path *default-pathname-defaults* input keys))

(defun %parse-namestring (thing &optional host defaults &key (start 0) end junk-allowed)
  ;; Every character in a physical Unix namestring belongs to the path.
  ;; Defaults select a host, never directory or filename components.
  (declare (ignore defaults junk-allowed))
  (when (and (%logical-host-p host) (stringp thing))
    (let* ((limit (or end (length thing)))
           (text (subseq thing start limit))
           (colon (and (%logical-prefix text) (position #\: text))))
      (return-from %parse-namestring
        (values (%parse-logical (string-upcase host) text (if colon (1+ colon) 0)) limit))))
  (when (and host (not (eq host :unspecific)))
    (error 'parse-error))
  (if (%pathnamep thing)
      (values thing start)
      (progn
        (unless (stringp thing)
          (error 'type-error :datum thing :expected-type '(or string pathname)))
        (let ((limit (or end (length thing))))
          (unless (and (integerp start) (<= 0 start) (<= start (length thing)))
            (error 'type-error :datum start :expected-type (list 'integer 0 (length thing))))
          (unless (and (integerp limit) (<= start limit) (<= limit (length thing)))
            (error 'type-error :datum limit :expected-type (list 'integer start (length thing))))
          (values (%pathname (subseq thing start limit)) limit)))))

(defun %home-path (home host)
  (when (and (member host '(nil :unspecific)) home (plusp (length home))
             (or (eql (char home 0) #\/) #+windows (%drive-prefix-p home)))
    (%pathname (if (eql (char home (1- (length home))) #\/)
                   home (concatenate 'string home "/")))))


(defun %realize-paths (plan)
  ;; One namestring cell per reader object, shared across all literal
  ;; roots. Replace each edge before exposing the graph to user code.
  (dolist (patch (cdr plan))
    (let* ((parent (car patch)) (key (cdr patch))
           (cell (case key (:car (car parent)) (:cdr (cdr parent))
                       (otherwise (svref parent key)))))
      (unless (pathnamep cell)
        (when (stringp (car cell)) (%write-car cell (pathname (car cell))))
        (case key
          (:car (%write-car parent (car cell)))
          (:cdr (%write-cdr parent (car cell)))
          (otherwise (setf (svref parent key) (car cell)))))))
  (%write-cdr plan nil)
  (car plan))

;; Resolve parent links in the kernel, before processing any following
;; "..". Lisp namestring escapes are not part of the Unix filename.
(defun %unix-filename (text)
  (if (loop for i below (length text) thereis (eql (char text i) #\\))
      (with-output-to-string (out)
        (let ((i 0))
          (loop while (< i (length text)) do
            (when (and (eql (char text i) #\\) (< (1+ i) (length text))) (incf i))
            (write-char (char text i) out)
            (incf i))))
      text))

(defun %physical-filename (designator)
  (let* ((path (%translate-logical-pathname designator))
         (defaults *default-pathname-defaults*)
         (prefix (if (or (eq (car (%path-directory path)) :absolute) (null defaults))
                     "" (%directory-namestring defaults))))
    (when (%wild-pathname-p path) (error 'file-error :pathname path))
    ;; Only internal filesystem operations borrow the stored spelling.
    ;; NAMESTRING still returns a private copy.
    (%unix-filename (if (zerop (length prefix)) (%path-text path)
                        (concatenate 'string prefix (%path-text path))))))

;; The private symbol value is part of the image's traced root set.
(defun %embedded-entries () (%read-cell '%embedded-data nil))
(defun %embedded-entry (name)
  (assoc name (%embedded-entries) :test #'string=))
(defun %embedded-files () (mapcar (lambda (e) (copy-seq (car e))) (%embedded-entries)))
(defun %embedded-file-p (path) (not (null (%embedded-entry (%physical-filename path)))))
(defun %read-embedded-bytes (in source)
  (let* ((size (file-length in))
         (bytes (make-array size :element-type '(unsigned-byte 8))))
    (unless (= size (read-sequence bytes in))
      (error 'file-error :pathname (pathname source)))
    bytes))

(defun %read-embedded-file (source)
  (let ((in (open source :element-type '(unsigned-byte 8))))
    (unwind-protect (%read-embedded-bytes in source) (close in))))

(defun %embed-file (path &optional (source path))
  (let* ((name (%physical-filename path))
         (date (file-write-date source)))
    (unless (and (plusp (length name)) (char= (char name 0) #\/))
      (error 'file-error :pathname (pathname path)))
    (let ((data (list (%read-embedded-file source) date))
          (entry (%embedded-entry name)))
      (if entry (%write-cdr entry data)
          (%write-cell '%embedded-data
                       (cons (cons (copy-seq name) data) (%embedded-entries))))))
  t)

;; Saved records contain only ordinary Lisp values. Native handles stay
;; inside the loading process, including when a later image is saved.
(defun %library-reply (text)
  (unless (char= (char text 0) #\+) (error "~A" (subseq text 1)))
  (subseq text 1))

(defun %library-fields (text)
  (let ((start 0) (fields nil))
    (dotimes (i (length text))
      (when (zerop (char-code (char text i)))
        (push (subseq text start i) fields)
        (setf start (1+ i))))
    (nreverse (cons (subseq text start) fields))))

(defun %embedded-libraries () (%read-cell '%foreign-libraries nil))

(defun %embedded-foreign-libraries ()
  (mapcar (lambda (row) (copy-seq (first row))) (%embedded-libraries)))

(defun %find-library (name)
  (dolist (row (%embedded-libraries))
    (when (member name (second row) :test #'string=)
      (return-from %find-library row))))

(defun %embed-foreign-library (path &key names)
  (let* ((bytes (%read-embedded-file path))
         (fields (%library-fields (%library-reply (%embedded-library bytes))))
         (base (file-namestring path))
         (key (if (zerop (length (car fields))) base (car fields)))
         (aliases (list* key base (mapcar #'copy-seq names))))
    (dolist (alias aliases)
      (unless (and (stringp alias) (plusp (length alias)))
        (error "Invalid library alias ~S" alias))
      (when (%find-library alias)
        (error "Embedded library name already in use: ~A" alias)))
    (%write-cell '%foreign-libraries
                 (cons (list key aliases (cdr fields) bytes) (%embedded-libraries)))
    (copy-seq key)))

(defun %load-library-row (row chain)
  (let ((name (first row)))
    (when (member row chain) (error "Circular embedded dependency at ~A" name))
    (dolist (needed (third row))
      (let ((dependency (%find-library needed)))
        (when dependency (%load-library-row dependency (cons row chain)))))
    (%library-reply (%embedded-library (fourth row) name))
    (copy-seq name)))

(defun %embedded-foreign-library-p (name)
  (if (%find-library name) t nil))

;; EGCL-FFI:LOAD-FOREIGN-LIBRARY tries the image first. Return the name
;; the runtime knows the loaded library by, or NIL when none is embedded.
(defun %load-embedded-library (name)
  (let ((row (%find-library name)))
    (when row (%load-library-row row nil))))

;;; Raw file operations on physical names, for the stream library: no
;;; pathname merging, which would give a typeless name the source's type.
#+egcl
(defun %unlink-physical (name) (%unlink name))
#+egcl
(defun %rename-physical (from to) (%rename from to))

#+egcl
(defun %delete-file (designator)
  (let ((path (%pathname designator)))
    (when (%embedded-file-p path) (error 'file-error :pathname path))
    (unless (%unlink (%physical-filename path)) (error 'file-error :pathname path))
    t))

#+egcl
(defun %rename-file (source target)
  (let* ((old (%pathname source)) (new (%pathname target))
         (from (%truename old))
         (dir (%path-directory new))
         (base (%path-directory old))
         (merged (%make-pathname
                  :defaults old
                  :directory (cond ((null dir) base)
                                   ((and base (eq (car dir) :relative)) (append base (cdr dir)))
                                   (t dir))
                  :name (or (%path-name new) (%path-name old))
                  :type (or (%path-type new) (%path-type old))
                  :version :newest)))
    (when (or (%embedded-file-p old) (%embedded-file-p merged))
      (error 'file-error :pathname old))
    (unless (%rename (%physical-filename old) (%physical-filename merged))
      (error 'file-error :pathname merged))
    (values merged from (%truename merged))))

(defun %resolve-file (designator operation)
  (let ((path (%pathname designator)))
    (let* ((file (%physical-filename path))
           (entry (%embedded-entry file))
           (resolved (unless entry (if (eq operation :date) (%modified-seconds file) (%canonical-path file)))))
      (when entry (return-from %resolve-file (if (eq operation :date) (third entry) path)))
      (cond ((stringp resolved)
             (let ((text (%escaped-filename resolved)))
               (%parse-physical-path text (eq text resolved))))
            ((and (eq operation :probe) (eql resolved -1)) nil)
            ;; Universal time counts from 1900, Unix time from 1970.
            ((and (eq operation :date) resolved) (+ resolved 2208988800))
            (t (error 'file-error :pathname path))))))

(defun %truename (path) (%resolve-file path nil))
(defun %probe-file (path) (%resolve-file path :probe))
(defun %file-write-date (path) (%resolve-file path :date))

#+egcl
(defun %matching-entries (base text component pattern)
  ;; A non-NIL directory component requests only subdirectories. A name
  ;; or type pattern matches files and subdirectories, as on SBCL, and a
  ;; NIL type matches only names without one. Entries extend TEXT.
  (let ((entries (%directory-entries (%physical-filename base)))
        (start 0) (matches nil))
    (unless entries (error 'file-error :pathname base))
    (when (stringp entries)
      (dotimes (i (length entries))
        (when (zerop (char-code (char entries i)))
          (let* ((dir (eql (char entries (1- i)) #\/))
                 (name (subseq entries start (if dir (1- i) i))))
            (setf start (1+ i))
            (when (if component
                      (and dir (or (eq component :wild-inferiors)
                                   (%match-path-component name component)))
                      (let ((file (%pathname (%escaped-filename name)))
                            (type (%path-type pattern)))
                        (and (%match-path-component (%path-name file) (%path-name pattern))
                             (if type
                                 (%match-path-component (%path-type file) type)
                                 (null (%path-type file))))))
              (push (concatenate 'string text (%escaped-filename name)
                                 (if dir "/" ""))
                    matches))))))
    matches))

#+egcl
(defun %directory (designator &key (resolve-symlinks t))
  (let* ((pattern (%translate-logical-pathname designator))
         (parts (%path-directory pattern))
         (drive #+windows (and (eq (car parts) :absolute) (stringp (second parts))
                              (%drive-prefix-p (second parts)) (second parts))
                #-windows nil)
         (root (cond (drive (concatenate 'string drive "/"))
                     ((eq (car parts) :absolute) "/")
                     (t (%directory-namestring *default-pathname-defaults*))))
         (pending (list (cons root (if drive (cddr parts) (cdr parts)))))
         (seen (make-hash-table :test 'equal))
         (found (make-hash-table :test 'equal))
         (results nil))
    ;; A state pairs a directory with the unconsumed pattern. Canonicalize
    ;; before expanding ** so a symlink cannot restart a walk. Without
    ;; RESOLVE-SYMLINKS, results keep the spelling of the walk instead of
    ;; their truenames, and a dangling symlink is left out, as on SBCL.
    (labels ((record-path (path)
               (when (and path (not (gethash (%path-text path) found)))
                 (setf (gethash (%path-text path) found) t)
                 (push path results)))
             (collect (path)
               (record-path (if resolve-symlinks
                                (%probe-file path)
                                (and (%modified-seconds (%physical-filename path))
                                     (%pathname path))))))
      ;; A saved image may have no corresponding directories on disk.
      ;; Match its absolute file names independently of the host walk.
      (when (and (%embedded-entries) (or (%path-name pattern) (%path-type pattern)))
        (let ((absolute (%merge-pathnames pattern root)))
          (dolist (entry (%embedded-entries))
            (let ((file (%pathname (%escaped-filename (car entry)))))
              ;; DIRECTORY with no type matches only untyped files.
              (when (and (or (%path-type pattern) (null (%path-type file)))
                         (%pathname-match-p file absolute))
                (record-path file))))))
      (loop while pending do
        (let* ((state (pop pending)) (prefix (car state)) (tail (cdr state)))
          (loop while (and tail (not (%wild-part-p (car tail)))) do
            (setf prefix (concatenate 'string prefix
                                      (%directory-namestring
                                       (%make-pathname :directory (list :relative (pop tail)))))))
          (let* ((base (%probe-file prefix))
                 (text (and base (if resolve-symlinks (%path-text base) prefix)))
                 (key (and base (cons (%path-text base) tail))))
            (when (and base (not (gethash key seen)))
              (setf (gethash key seen) t)
              (cond
                (tail
                 (let ((recursive (eq (car tail) :wild-inferiors)))
                   (when recursive (push (cons text (cdr tail)) pending))
                   (dolist (child (%matching-entries base text (car tail) pattern))
                     (push (cons child (if recursive tail (cdr tail))) pending))))
                ((or (%path-name pattern) (%path-type pattern))
                 (dolist (file (%matching-entries base text nil pattern))
                   (collect file)))
                (t (collect text))))))))
    (sort results #'string< :key #'%path-text)))

#+egcl
(defun %ensure-directories-exist (designator &key verbose)
  (let* ((path (%pathname designator))
         (defaults *default-pathname-defaults*)
         (relative (not (eq (car (%path-directory path)) :absolute)))
         (prefix (if (and relative defaults) (%directory-namestring defaults) ""))
         (dir (%unix-filename (concatenate 'string prefix (%directory-namestring path))))
         (created nil))
    (when (or (%wild-pathname-p path)
              (and relative defaults (%wild-pathname-p defaults :directory)))
      (error 'file-error :pathname path))
    ;; Walk only the directory portion. The kernel resolves symlinks
    ;; and parent components in order, including newly created parents.
    (dotimes (i (length dir))
      (when (and (plusp i) (eql (char dir i) #\/)
                 #+windows (not (and (= i 2) (%drive-prefix-p dir)))
                 (not (eql (char dir (1- i)) #\/)))
        (let* ((name (subseq dir 0 i)) (status (%create-directory name)))
          (unless status (error 'file-error :pathname path))
          (when (plusp status)
            (setf created t)
            (when verbose (format t "Created directory ~A~%" name))))))
    (values designator created)))

;;; Unix has no hosts or devices. A relative directory extends the
;;; default directory, and a version is defaulted only with a name.
(defun %merge-pathnames (pathname &optional (defaults *default-pathname-defaults*)
                                    (default-version :newest))
  (let* ((p (%pathname pathname)) (d (%pathname defaults))
         (pdir (%path-directory p)) (ddir (%path-directory d))
         (dir (cond ((null pdir) ddir)
                    ((and (eq (car pdir) :relative) ddir)
                     (append ddir (cdr pdir)))
                    (t pdir)))
         (name (or (%path-name p) (%path-name d)))
         (version (cond ((%path-name p) (or (%path-version p) default-version))
                        (t (or (%path-version p) (%path-version d) default-version)))))
    ;; A logical host comes from the pathname, or else from the defaults.
    (%make-pathname :host (or (%path-host p) (%path-host d))
                    :directory dir :name name
                    :type (or (%path-type p) (%path-type d))
                    :version version)))

(defun %enough-namestring (pathname &optional (defaults *default-pathname-defaults*))
  (let* ((text (%namestring pathname))
         (prefix (%directory-namestring defaults))
         (n (length prefix)))
    (if (and (< 0 n) (or (eql (char prefix 0) #\/) #+windows (%drive-prefix-p prefix))
             (<= n (length text))
             (string= prefix text :end2 n))
        (subseq text n)
        text)))

(defun %host-namestring (pathname) (or (%path-host (%pathname pathname)) ""))

;;; Logical pathnames. A logical pathname is a %PATH whose HOST is the
;;; upcased host name. Its components are upcased words, and its text
;;; is the canonical HOST:DIR;DIR;NAME.TYPE.VERSION namestring.
;;; Library units cannot own global variables, so the hosts and their
;;; translations live on this private symbol's property list.
(defun %logical-hosts () (get '%logical-pathnames 'hosts))

(defun %logical-entry (host)
  (loop for entry in (%logical-hosts)
        when (string= (car entry) host) return entry))

(defun %logical-host-p (host)
  (and (stringp host) (%logical-entry (string-upcase host)) t))

(defun %word-char-p (ch)
  (or (alphanumericp ch) (eql ch #\-) (eql ch #\*)))

;;; The host prefix of TEXT when it names a defined logical host.
(defun %logical-prefix (text)
  (let ((colon (position #\: text)))
    (when (and colon (plusp colon)
               (loop for i below colon always (%word-char-p (char text i))))
      (let ((host (string-upcase (subseq text 0 colon))))
        (when (%logical-entry host) host)))))

(defun %logical-word (text directoryp)
  (let ((word (string-upcase text)))
    (unless (loop for i below (length word) always (%word-char-p (char word i)))
      (error 'parse-error))
    (cond ((equal word "*") :wild)
          ((and directoryp (equal word "**")) :wild-inferiors)
          ((position #\* word) (%new-pattern word))
          (t word))))

(defun %logical-part-text (part)
  (cond ((stringp part) part)
        ((eq part :wild) "*")
        ((eq part :wild-inferiors) "**")
        ((%pattern-p part) (%pattern-text part))
        (t (error 'type-error :datum part :expected-type 'string))))

;;; Canonical text and the offset where the file part begins.
(defun %logical-text (host directory name type version)
  (let* ((prefix (with-output-to-string (out)
                   (write-string host out)
                   (write-char #\: out)
                   (when (eq (car directory) :relative) (write-char #\; out))
                   (dolist (part (cdr directory))
                     (write-string (%logical-part-text part) out)
                     (write-char #\; out))))
         (text (with-output-to-string (out)
                 (write-string prefix out)
                 (when name (write-string (%logical-part-text name) out))
                 (when (and type (not (eq type :unspecific)))
                   (write-char #\. out)
                   (write-string (%logical-part-text type) out)
                   (when (and version (not (eq version :unspecific)))
                     (write-char #\. out)
                     (cond ((eq version :wild) (write-char #\* out))
                           ((eq version :newest) (write-string "NEWEST" out))
                           (t (princ version out))))))))
    (values text (length prefix))))

(defun %logical-component (part)
  (cond ((stringp part) (string-upcase part))
        ((%pattern-p part) (%new-pattern (string-upcase (%pattern-text part))))
        (t part)))

(defun %make-logical (host directory name type version)
  (let ((directory (cons (or (car directory) :absolute)
                         (mapcar (lambda (part) (%logical-component part)) (cdr directory))))
        (name (%logical-component name)) (type (%logical-component type)))
    (multiple-value-bind (text split) (%logical-text host directory name type version)
      (%new-path text split directory name type version host))))

;;; Parse TEXT from START as a logical namestring on HOST.
(defun %parse-logical (host text start)
  (let* ((end (length text)) (relative (and (< start end) (eql (char text start) #\;)))
         (i (if relative (1+ start) start)) (parts nil))
    (loop for semi = (position #\; text :start i)
          while semi do
            (push (%logical-word (subseq text i semi) t) parts)
            (setf i (1+ semi)))
    (let* ((file (subseq text i))
           (dot1 (position #\. file))
           (dot2 (and dot1 (position #\. file :start (1+ dot1))))
           (name (when (plusp (or dot1 (length file)))
                   (%logical-word (subseq file 0 (or dot1 (length file))) nil)))
           (type (when dot1 (%logical-word (subseq file (1+ dot1) (or dot2 (length file))) nil)))
           (version (when dot2
                      (let ((v (string-upcase (subseq file (1+ dot2)))))
                        (cond ((equal v "*") :wild)
                              ((equal v "NEWEST") :newest)
                              ((and (plusp (length v)) (loop for c across v always (digit-char-p c)))
                               (parse-integer v))
                              (t (error 'parse-error)))))))
      (%make-logical host (cons (if relative :relative :absolute) (nreverse parts))
                     name type version))))

(defun %logical-pathname (designator)
  (let ((path (if (stringp designator)
                  (let ((host (%logical-prefix designator)))
                    (unless host (error 'type-error :datum designator :expected-type 'logical-pathname))
                    (%parse-logical host designator (1+ (position #\: designator))))
                  (%pathname designator))))
    (unless (%path-host path)
      (error 'type-error :datum designator :expected-type 'logical-pathname))
    path))

(defun %logical-pathname-translations (host)
  (let ((entry (%logical-entry (string-upcase (if (%pathnamep host) (%path-host host) host)))))
    (unless entry (error "~S is not a defined logical host" host))
    (copy-list (cdr entry))))

;;; Each translation is (FROM TO). FROM may omit the host, and TO is a
;;; physical or logical pathname designator.
(defun %set-logical-pathname-translations (host translations)
  (let* ((name (string-upcase host))
         (entry (or (%logical-entry name)
                    (let ((fresh (list name)))
                      (setf (get '%logical-pathnames 'hosts) (cons fresh (%logical-hosts)))
                      fresh))))
    (setf (cdr entry)
          (loop for (from to) in translations
                collect (list (if (stringp from)
                                  (let ((colon (position #\: from)))
                                    (%parse-logical name from (if (and colon (%logical-prefix from))
                                                                  (1+ colon) 0)))
                                  from)
                              (%pathname to))))
    translations))

(defun %load-logical-pathname-translations (host)
  (if (%logical-entry (string-upcase host)) nil
      (error "No translations are known for logical host ~S" host)))

(defun %downcased-part (part)
  (cond ((stringp part) (string-downcase part))
        ((%pattern-p part) (%new-pattern (string-downcase (%pattern-text part))))
        (t part)))

;;; Logical names are case-insensitive and Unix spells them in lower
;;; case, as SBCL does. Match and translate a lower-case copy.
(defun %downcased-path (path)
  (%make-pathname :directory (cons (car (%path-directory path))
                                   (mapcar (lambda (part) (%downcased-part part))
                                           (cdr (%path-directory path))))
                  :name (%downcased-part (%path-name path))
                  :type (%downcased-part (%path-type path))
                  :version (%path-version path)))

(defun %translate-logical-pathname (designator &key)
  (let ((path (if (stringp designator)
                  (let ((host (%logical-prefix designator)))
                    (if host (%parse-logical host designator (1+ (position #\: designator)))
                        (%pathname designator)))
                  (%pathname designator))))
    (unless (%path-host path) (return-from %translate-logical-pathname path))
    (let ((source (%downcased-path path)))
      (loop for (from to) in (cdr (%logical-entry (%path-host path))) do
        (let ((pattern (%downcased-path from)))
          (when (%pathname-match-p source pattern)
            (let ((result (%translate-pathname source pattern
                                               (if (%path-host to) (%downcased-path to) to))))
              (return-from %translate-logical-pathname
                (if (%path-host to)
                    (%translate-logical-pathname
                     (%make-logical (%path-host to) (%path-directory result) (%path-name result)
                                    (%path-type result) (%path-version result)))
                    result))))))
      (error 'file-error :pathname path))))
