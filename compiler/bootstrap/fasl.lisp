;;; Resident binary units. The envelope contains a sequence of metadata
;;; graphs, each followed by its T1 objects in dependency order.
(in-package #:egcl.xc)

(defvar *loaded-core* nil)

(defun fasl-header ()
  (list 0 69 71 70 1 egcl.abi::+linux-x64+ egcl.abi::+abi-version+
        egcl.abi::+tag-version+ egcl.abi::+call-version+ egcl.abi::+map-version+
        egcl.abi::+primitive-version+ 1)) ; Core schema

(defun fasl-word (out n)
  (unless (typep n '(unsigned-byte 32)) (error "FASL field overflow"))
  (dotimes (i 4) (vector-push-extend (ldb (byte 8 (* 8 i)) n) out)))

(defun fasl-checksum (data)
  ;; Adler-32 over the complete framed payload, including all lengths.
  (let ((a 1) (b 0))
    ;; Each sum stays below twice the modulus. T1 can test a closed
    ;; fixnum interval directly without constructing comparison rest lists.
    (dotimes (i (length data))
      (incf a (aref data i))
      (unless (typep a '(integer 0 65520)) (decf a 65521))
      (incf b a)
      (unless (typep b '(integer 0 65520)) (decf b 65521)))
    (+ a (ash b 16))))

(defun fasl-section (out bytes)
  (fasl-word out (length bytes))
  (dotimes (i (length bytes)) (vector-push-extend (aref bytes i) out)))

(defun write-native-file (path data)
  (let ((header (make-array 64 :adjustable t :fill-pointer 0)))
    (dolist (x (fasl-header)) (vector-push-extend x header))
    (loop for c across (egcl-ext::%build-fingerprint) do
      (vector-push-extend (char-code c) header))
    (fasl-word header (length data))
    (fasl-word header (fasl-checksum data))
    (with-open-file (out path :direction :output :element-type '(unsigned-byte 8)
                              :if-exists :supersede :if-does-not-exist :create)
      (write-sequence header out)
      ;; Pack the adjustable builder once for a single binary write.
      (let ((packed (make-array (length data) :element-type '(unsigned-byte 8))))
        (dotimes (i (length data)) (setf (aref packed i) (aref data i)))
        (write-sequence packed out)))))

(defun fasl-action (s form out)
  (let ((op (car form)) (name (second form)) (bodies nil) (objects nil) (next 0))
    (labels ((collect-body (bytes pools core)
               (push bytes objects)
               (push (vector pools (fasl-core core)) bodies)
               (prog1 (list :local next) (incf next)))
             (emit-body (kind key lambda-form)
               (install-cold-helper s lambda-form *source-environment* #'collect-body)
               (list kind key (coerce (nreverse bodies) 'simple-vector))))
      (let ((action
              (cond ((eq op 'defun)
                     (emit-body :function name
                                (list* 'lambda (third form)
                                       (named-function-body name (cdddr form) 'block))))
                    ((eq op 'define-modify-macro)
                     (emit-body :modify (list name (fourth form))
                                (modify-binder-lambda s (cddr form))))
                    ((member op '(defmacro define-compiler-macro deftype define-setf-expander))
                     (emit-body (cond ((eq op 'defmacro) :macro)
                                      ((eq op 'deftype) :type)
                                      ((eq op 'define-setf-expander) :place)
                                      (t :compiler-macro))
                                name (expander-lambda s (third form) (cdddr form)
                                                      (eq op 'define-compiler-macro))))
                    ((eq op :method) (emit-body :method name (third form)))
                    ((eq op :condition) (emit-body :condition name (third form)))
                    ((eq op :generic) (list :generic name nil))
                    ((eq op :initialize) (emit-body :execute nil (list 'lambda nil name)))
                    ((eq op 'defconstant)
                     (list :constant (list name (gethash name (session-constants s))) nil))
                    ((eq op 'declaim) (list :declaim (cdr form) nil))
                    ((eq op 'defpackage) (list :package (cdr form) nil))
                    ((eq op 'in-package) (list :select (string name) nil))
                    ((special-definition-p s op)
                     (emit-body :special name
                                `(lambda ()
                                   ,(when (cddr form)
                                      (let ((store `(set ',name ,(third form))))
                                        (if (eq op 'defvar)
                                            `(unless (boundp ',name) ,store) store))))))
                    (t (error "Unsupported native file action ~S" op)))))
        (fasl-section out (encode-metadata (session-world s) action))
        (fasl-word out next)
        (dolist (obj (nreverse objects)) (fasl-section out obj))))))

(defun fasl-table (table)
  (let ((copy (make-hash-table :test (hash-table-test table))))
    (maphash (lambda (key value) (setf (gethash key copy) value)) table)
    copy))

(defun compile-source (input &key (output-file nil supplied) (verbose *compile-verbose*)
                             (print *compile-print*) (external-format :default))
  (unless (member external-format '(:default :utf-8)) (error "Unsupported source encoding"))
  (let* ((parent (resident-session)) (s (copy-session parent))
         (*compile-file-pathname* (pathname input)) (*compile-file-truename* (truename input))
         (*package* *package*) (*readtable* *readtable*) (*active-compile-session* s)
         (*compile-print* print) (*compile-verbose* verbose)
         (path (if supplied (compile-file-pathname input :output-file output-file)
                   (compile-file-pathname input)))
         (data (make-array 1024 :adjustable t :fill-pointer 0))
         (root (copy-environment (session-root s))))
    (when (and (probe-file path)
               (equal (namestring *compile-file-truename*) (namestring (truename path))))
      (error "Output would replace the input"))
    (setf (session-root s) root (environment-session root) s
          (session-function-publisher s) nil
          (session-native-file-p s) t
          (session-functions s) (make-hash-table :test #'equal)
          (session-constants s) (fasl-table (session-constants parent))
          (session-helper-links s) (make-hash-table :test #'equal)
          (session-helpers s) (fasl-table (session-helpers parent))
          (session-macros s) (fasl-table (session-macros parent))
          (session-compiler-macros s) (fasl-table (session-compiler-macros parent))
          (session-place-expanders s) (fasl-table (session-place-expanders parent))
          (session-types s) (fasl-table (session-types parent))
          (session-source-macros s) nil
          (session-actions s) (make-array 16 :adjustable t :fill-pointer 0)
          (session-load-initializer s) (lambda (body id) (declare (ignore id)) (list :initialize body))
          (session-on-action s) (lambda (form id) (declare (ignore id)) (fasl-action s form data)))
    (install-constant-query s)
    ;; Inherit known names, including (SETF name), for place resolution.
    ;; :LOADED tracks earlier definitions within this output file only.
    ;; Importing that marker would redirect a first DEFUN to a replacement.
    (maphash (lambda (name state)
               (when state (setf (gethash name (session-functions s)) t)))
             (session-functions parent))
    (call-with-source-reader
     s (lambda ()
         (with-open-file (file input :element-type '(unsigned-byte 8))
           (dolist (definition (reverse *pending-macros*)) (install-resident-macro s definition))
           (with-input-from-string (in (source-text file)) (process-source s in)))))
    (write-native-file path data)
    (values (truename path) nil nil)))

(defun fasl-link (s link installed)
  (case link
    (:read #'symbol-value)
    (:bind #'helper-binding)
    (:resolve (lambda (fn) (helper-designator s fn)))
    (t (ecase (first link)
         (:name (or (helper-callable s (second link)) (error "Missing FASL import")))
         (:local (or (aref installed (second link)) (error "Invalid local reference")))))))

(defun apply-fasl-action (s action objects data)
  (destructuring-bind (kind name bodies) action
    (let* ((w (session-world s)) (n (length objects))
           (installed (make-array n :initial-element nil)))
      (unless (= n (length bodies)) (error "Missing FASL body"))
      (dotimes (i n)
        (let* ((body (aref bodies i)) (pools (aref body 0)) (links (aref pools 0)))
          (let ((core (aref body 1)))
            (loop for (nil op . args) in (aref core 4) do
              (egcl.abi::decode-operands (egcl.abi::core-contract op) args (aref core 3))))
          (let ((symbols (aref pools 1)))
            (dotimes (j (length symbols))
              (let ((sym (aref symbols j)))
                (when (stringp sym)
                  (setf (aref symbols j)
                        (cond ((equal sym "%UNBOUND") (egcl-prim::library-helper "%UNBOUND"))
                              ((equal sym "*HANDLERS*") (egcl-prim::library-helper "*HANDLERS*"))
                              ((equal sym "*RESTARTS*") (egcl-prim::library-helper "*RESTARTS*"))
                              ((equal sym "*ASSOCIATIONS*") (egcl-prim::library-helper "*ASSOCIATIONS*"))
                              (t (error "Invalid FASL symbol import ~S" sym))))))))
          (dotimes (j (length links))
            (setf (aref links j) (fasl-link s (aref links j) installed)))
          (let* ((span (aref objects i))
                 (fn (egcl-prim:install-code data pools (car span) (cdr span))))
            (setf (aref installed i) fn)
            (unless *loaded-core* (setf *loaded-core* (make-hash-table :test #'eq)))
            (setf (gethash fn *loaded-core*) (aref body 1)))))
      (let ((fn (when (plusp n) (aref installed (1- n)))))
        (ecase kind
          (:package (unless (find-package (string (car name)))
                      (process-top-level s (cons 'defpackage name) t nil)))
          (:declaim (setf (session-root s) (apply-declarations (session-root s) name)))
          (:select (setf *package* (select-package w name)))
          (:execute (funcall fn))
          (:condition
           (destructuring-bind (class parents order slots defaults report) name
             (let ((plan (make-condition-plan :parents parents :precedence order :slots slots
                                              :defaults defaults :report report)))
               (setf (world-condition-plans w)
                     (acons class plan (remove class (world-condition-plans w) :key #'car))
                     (gethash class (session-condition-constructors s)) fn))))
          (:generic
           (destructuring-bind (generic signature order) name
             (let ((plan (ensure-generic-plan s generic order signature t t)))
               (setf (cddr (generic-plan-state plan)) order))))
          (:method
           (destructuring-bind (generic qualifier specs signature) name
             (let ((plan (ensure-generic-plan s generic specs signature nil t)))
               (install-method-row s plan qualifier fn specs signature t))))
          (:constant (install-target-constant s (first name) (second name)))
          (:special (declare-target-special s name) (funcall fn))
          (:function (publish-loaded-function s name fn))
          (:modify (setf (gethash (first name) (session-macros s))
                         (wrap-modify-expander s (second name) fn)))
          (:place (setf (gethash name (session-place-expanders s)) fn))
          (:macro (setf (gethash name (session-macros s)) fn))
          (:compiler-macro (setf (gethash name (session-compiler-macros s)) fn))
          (:type (setf (gethash name (session-types s)) fn)))))))

(defun load-native-file (s file)
  ;; LOAD consumed the distinguishing NUL byte. Reject a different image
  ;; and check all section boundaries before performing any load actions.
  (dolist (x (cdr (fasl-header)))
    (unless (eql (read-byte file nil) x) (error "Incompatible FASL")))
  (loop for c across (egcl-ext::%build-fingerprint) do
    (unless (eql (read-byte file nil) (char-code c)) (error "Wrong FASL build")))
  (flet ((word () (loop for i from 0 below 4 sum (ash (read-byte file) (* 8 i)))))
    (let ((size (word)) (digest (word)) (start (file-position file)))
      (file-position file :end)
      (unless (= (+ start size) (file-position file)) (error "Wrong FASL size"))
      (file-position file start)
      (let ((data (make-array size :element-type '(unsigned-byte 8))) (at 0) (actions nil)
            (w (session-world s)) (*active-compile-session* s))
        (unless (and (= size (read-sequence data file)) (= digest (fasl-checksum data)))
          (error "Corrupt FASL"))
        (labels ((uint ()
                   (unless (<= (+ at 4) size) (error "Short FASL field"))
                   (loop for i from 0 below 4 sum (ash (prog1 (aref data at) (incf at)) (* 8 i))))
                 (section ()
                   (let* ((n (uint)) (end (+ at n)))
                     (unless (<= end size) (error "Short FASL section"))
                     (prog1 (cons at end) (setf at end)))))
          (loop while (< at size) do
            (let* ((metadata (section)) (count (uint)))
              (unless (<= (* 4 count) (- size at)) (error "Invalid FASL count"))
              (let ((objects (make-array count)))
                (dotimes (i count)
                  (let ((span (section)))
                    (unless (egcl-prim:install-code data nil (car span) (cdr span))
                      (error "Invalid FASL object"))
                    (setf (aref objects i) span)))
                (push (cons (decode-metadata nil data (car metadata) (cdr metadata)) objects) actions)))))
        (let ((previous (world-current w)))
          (unwind-protect
               (progn
                 (setf (world-current w) *package*)
                 (dolist (action (nreverse actions))
                   (apply-fasl-action s (materialize-literal w (car action) t) (cdr action) data)))
            (setf (world-current w) previous))))))
  t)
