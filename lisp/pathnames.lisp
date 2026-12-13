;;; Unix physical pathnames own both the original spelling and their
;;; components. A constructed pathname can distinguish NIL from :NEWEST
;;; even though that distinction has no Unix namestring syntax.
(defstruct (%path (:constructor %new-path (text split directory name type version)) (:copier nil))
  text split directory name type version)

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
              ((member ch '(#\* #\? #\[))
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

(defun %parse-part (text start end directoryp)
  (let ((part (subseq text start end)))
    (cond ((equal part "*") :wild)
          ((and directoryp (equal part "**")) :wild-inferiors)
          ((and directoryp (equal part "..")) :up)
          (t (%parse-pattern part)))))

(defun %pathname (designator)
  (cond ((%pathnamep designator) designator)
        ((stringp designator)
         (let* ((text (copy-seq designator)) (n (length text))
                (split 0) (dot nil) (parts nil) (root nil))
           (dotimes (i n)
             (let ((ch (char text i)))
               (cond ((eql ch #\/)
                      (unless root (setf root (if (zerop i) :absolute :relative)))
                      (when (< split i) (push (%parse-part text split i t) parts))
                      (setf split (1+ i) dot nil))
                     ((and (eql ch #\.) (< split i)) (setf dot i)))))
           (%new-path text split (when root (cons root (nreverse parts)))
                      (when (< split n) (%parse-part text split (or dot n) nil))
                      (when dot (%parse-part text (1+ dot) n nil))
                      (when (< split n) :newest))))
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
  (%pathname path)
  :unspecific)

(defun %pathname-device (path &key (case :local))
  (%require (member case '(:common :local)))
  (%pathname path)
  nil)

(defun %pathname-directory (path &key (case :local))
  (%require (eq case :local))
  (mapcar #'%copy-part (%path-directory (%pathname path))))

(defun %pathname-name (path &key (case :local))
  (%require (eq case :local))
  (%copy-part (%path-name (%pathname path))))

(defun %pathname-type (path &key (case :local))
  (%require (eq case :local))
  (%copy-part (%path-type (%pathname path))))

(defun %pathname-version (path)
  (%path-version (%pathname path)))

(defun %directory-parts (directory)
  (cond ((null directory) nil)
        ((stringp directory) (list :absolute (copy-seq directory)))
        ((eq directory :wild) '(:absolute :wild-inferiors))
        (t
         (%require (and (consp directory) (member (car directory) '(:absolute :relative))))
         (let ((parts nil))
           (dolist (part (cdr directory))
             (if (and (eq part :back) (or (stringp (car parts)) (%pattern-p (car parts)) (eq (car parts) :wild)))
                 (pop parts)
                 (progn
                   (%require (or (stringp part) (%pattern-p part) (member part '(:up :back :wild :wild-inferiors))))
                   (push (%copy-part part) parts))))
           (cons (car directory) (nreverse parts))))))

(defun %write-part (part stream)
  (if (stringp part)
      (progn
        (%require (null (position #\/ part)))
        (dotimes (i (length part))
          (let ((ch (char part i)))
            (when (member ch '(#\\ #\* #\? #\[)) (write-char #\\ stream))
            (write-char ch stream))))
      (write-string (case part
                      (:wild "*") (:wild-inferiors "**") ((:up :back) "..")
                      (otherwise (%require (%pattern-p part)) (%pattern-text part)))
                    stream)))

(defun %make-pathname (&key host device (directory nil dirp) (name nil namep)
                            (type nil typep) (version nil versionp) defaults (case :local))
  (%require (and (member host '(nil :unspecific)) (member device '(nil :unspecific))
                 (eq case :local)))
  (let* ((base (when defaults (%pathname defaults)))
         (dir (%directory-parts (if (or dirp (null base)) directory (%path-directory base))))
         (stem (%copy-part (if (or namep (null base)) name (%path-name base))))
         (ext (%copy-part (if (or typep (null base)) type (%path-type base))))
         (ver (if (or versionp (null base)) version (%path-version base)))
         ;; As in Evergreen lib/boot.lisp, an absolute root contributes
         ;; exactly one slash, followed by a slash after each component.
         (prefix (with-output-to-string (out)
                   (when (eq (car dir) :absolute) (write-char #\/ out))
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
    (%new-path text (length prefix) dir stem ext ver)))

(defun %compilation-path (defaults input &key (output-file nil supplied) &allow-other-keys)
  ;; A bare output name inherits the source directory. An explicit
  ;; relative directory is based on the caller's pathname defaults.
  (let* ((base (%pathname defaults))
         (source (%pathname input))
         (output (and supplied (%pathname output-file)))
         (dir (or (and output (%path-directory output)) (%path-directory source)))
         (parent (%path-directory base)))
    (%make-pathname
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
             (eql (char home 0) #\/))
    (%pathname (if (eql (char home (1- (length home))) #\/)
                   home (concatenate 'string home "/")))))

(defun %translate-logical-pathname (designator)
  ;; Unix physical designators require no translation.
  (%pathname designator))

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
  (if (position #\\ text)
      (with-output-to-string (out)
        (let ((i 0))
          (loop while (< i (length text)) do
            (when (and (eql (char text i) #\\) (< (1+ i) (length text))) (incf i))
            (write-char (char text i) out)
            (incf i))))
      text))

(defun %resolve-file (designator operation)
  (let* ((path (%pathname designator))
         (defaults *default-pathname-defaults*)
         (prefix (if (or (eq (car (%path-directory path)) :absolute) (null defaults))
                     "" (%directory-namestring defaults))))
    (when (%wild-pathname-p path) (error 'file-error :pathname path))
    (let* ((file (%unix-filename (concatenate 'string prefix (%path-text path))))
           (resolved (if (eq operation :date) (%modified-seconds file) (%canonical-path file))))
      (cond ((stringp resolved)
             (%pathname
              (with-output-to-string (out)
                (dotimes (i (length resolved))
                  (let ((ch (char resolved i)))
                    (when (member ch '(#\\ #\* #\? #\[)) (write-char #\\ out))
                    (write-char ch out))))))
            ((and (eq operation :probe) (eql resolved -1)) nil)
            ;; Universal time counts from 1900, Unix time from 1970.
            ((and (eq operation :date) resolved) (+ resolved 2208988800))
            (t (error 'file-error :pathname path))))))

(defun %truename (path) (%resolve-file path nil))
(defun %probe-file (path) (%resolve-file path :probe))
(defun %file-write-date (path) (%resolve-file path :date))
