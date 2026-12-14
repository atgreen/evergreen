(in-package #:egcl.xc)

(defvar *resident-session* nil)
(defvar *pending-macros* nil)

(defun publish-loaded-function (s name body)
  ;; Keep calls through previously installed helpers late-bound too.
  ;; Their fallback is FDEFINITION in the running image.
  (let ((publish (private-helper-symbol (session-world s) "%PUBLISH-FUNCTION"))
        (link (gethash name (session-helper-links s))))
    (funcall (gethash publish (session-helpers s)) name body)
    (remhash name (session-helpers s))
    (when link (setf (car link) nil)))
  name)

(defun resident-session ()
  (or *resident-session*
      (let* ((s (cold-session)) (w (session-world s)))
        (setup-cold-world s)
        (dolist (pkg (list-all-packages))
          (setf (gethash pkg (world-names w)) (package-name pkg))
          (dolist (name (cons (package-name pkg) (package-nicknames pkg)))
            (setf (gethash name (world-packages w)) pkg)))
        (setf (session-function-publisher s) #'publish-loaded-function
              (world-resident w) t
              (world-feature-reader w) (lambda () *features*)
              *resident-session* s))))

(defun load-forms (s input)
  (let* ((w (session-world s))
         (previous (world-current w)) (*active-compile-session* s)
         (end (gensym)))
    (unwind-protect
         (progn
           (when (world-resident w)
             (dolist (definition (reverse *pending-macros*))
               (install-resident-macro s definition))
             (setf *pending-macros* nil (world-current w) *package*))
           (loop for form = (read-target w input nil end)
                 until (eq form end) do
                   (process-top-level s form t nil)
                   (setf *package* (world-current w))))
      (setf (world-current w) previous)))
  t)

(defun load-source (source &rest keys)
  (apply #'load-in-session (resident-session) source keys))

(defun load-in-session (s source &key (verbose *load-verbose*) (print *load-print*)
                                (if-does-not-exist t) (external-format :default))
  (let ((*package* *package*) (*readtable* *readtable*)
        (*load-print* print) (*load-verbose* verbose)
        (*load-pathname* nil) (*load-truename* nil))
    (when (streamp source) (return-from load-in-session (load-forms s source)))
    (unless (member external-format '(:default :utf-8))
      (error "Unsupported source encoding ~S" external-format))
    (setf *load-pathname* (pathname source))
    (with-open-file (file *load-pathname* :element-type '(unsigned-byte 8)
                          :if-does-not-exist (and if-does-not-exist :error))
      (unless file (return-from load-in-session nil))
      (setf *load-truename* (truename *load-pathname*))
      (when verbose (format t "~&Loading ~A~%" *load-truename*))
      (when (eql (read-byte file nil) 0)
        (return-from load-in-session (load-native-file s file)))
      (file-position file :start)
      (with-input-from-string (input (source-text file))
        (load-forms s input)))))

(defun source-text (file)
  (with-output-to-string (out)
    (flet ((continuation (prefix)
             (let ((b (read-byte file nil)))
               (unless (and b (<= 128 b 191)) (error "Invalid UTF-8 continuation"))
               (+ (* prefix 64) (- b 128)))))
      (loop for b = (read-byte file nil) while b do
        (let ((n (cond ((< b 128) b)
                       ((<= 194 b 223) (continuation (- b 192)))
                       ((<= 224 b 239) (continuation (continuation (- b 224))))
                       ((<= 240 b 244) (continuation (continuation (continuation (- b 240)))))
                       (t (error "Invalid UTF-8 leading byte")))))
          (when (or (and (>= b 224) (< n 2048))
                    (and (>= b 240) (< n 65536))
                    (<= 55296 n 57343) (> n 1114111))
            (error "Invalid UTF-8 scalar"))
          (write-char (code-char n) out))))))

(defun register-source-macro (definition)
  (push definition *pending-macros*))

(defun install-resident-macro (s definition)
  ;; Compile an expander only on its first use by loaded source. Replace
  ;; the thunk in the session so subsequent uses call the native body.
  (let* ((name (second definition))
         (macros (session-macros s)))
    (setf (gethash name macros)
          (lambda (form env)
            (install-definition s definition t nil)
            (funcall (gethash name macros) form env)))))
