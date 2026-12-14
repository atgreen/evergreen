(declaim (special *class-table* *generic-states*))

;; The resident compiler installs one immutable callable per generic.
;; Look up by callable identity so saved functions survive FMAKUNBOUND.
(defun %register-generic (fn state)
  (unless (%read-cell '*generic-states* nil)
    (setf *generic-states* (make-hash-table :test 'eq)))
  ;; Linked rows have function names and no host method objects.
  ;; Materialize each target method once so FIND-METHOD has stable identity.
  (when (car state)
    (setf (car state)
          (mapcar (lambda (row)
                    (if (fifth row) row
                        (append row (list (%method-object (first row) (second row)
                                                         (third row) (fourth row))))))
                  (car state))))
  (setf (gethash fn *generic-states*) state)
  fn)

(defun %generic-state (fn)
  (let ((table (%read-cell '*generic-states* nil)))
    (when table (gethash fn table))))

(defun %method-object (qualifier body specs signature)
  (%new-instance (find-class 'standard-method) (vector qualifier body specs signature)))

(defun %method-qualifiers (method)
  (unless (%class-instance-p method 'standard-method)
    (error 'type-error :datum method :expected-type 'standard-method))
  (let ((qualifier (svref (%instance-fields method) 0)))
    (unless (eq qualifier :primary) (list qualifier))))

(defun %find-method (generic qualifiers specializers &optional (errorp t))
  (let ((state (%generic-state generic)))
    (unless state (error 'type-error :datum generic :expected-type 'generic-function))
    (unless (= (length specializers) (length (cddr state)))
      (error "Wrong number of specializers"))
    (let ((specs (mapcar #'class-name specializers)))
      (dolist (row (car state))
        (when (and (equal specs (third row))
                   (equal qualifiers (method-qualifiers (fifth row))))
          (return-from %find-method (fifth row)))))
    (when errorp (error "No matching method"))))

(defun %classes-table ()
  (or (%read-cell '*class-table* nil)
      (let ((table (%make-class-table (lambda (x) x))))
        (dolist (row (%condition-hierarchy))
          (%install-class table 'standard-class (first row) (or (second row) '(t))
                          (third row) nil))
        (setf *class-table* table))))

(defun %find-class (name &optional (errorp t) environment)
  (%require (and (symbolp name) (null environment)))
  (%lookup-class (%classes-table) name errorp))

(defun %define-class (name bases order slots)
  (%install-class (%classes-table) 'standard-class name bases order slots))

(defun %standard-initialize (next object &rest args)
  (declare (ignore next))
  (dolist (slot (%meta-slots (%instance-class object)))
    (let* ((name (first slot))
           (supplied (loop for tail on args by #'cddr
                           when (member (car tail) (second slot)) return (cdr tail))))
      (cond (supplied (%write-slot object name (car supplied)))
            ((and (third slot) (not (fourth slot)) (not (%slot-boundp object name)))
             (%write-slot object name (funcall (third slot)))))))
  object)

(defun %initialize-instance (object &rest args)
  (let ((state (%initialization-state)))
    (%dispatch 'initialize-instance (car state) (cdr state) (cons object args))))

(defun %make-instance (class &rest args)
  ;; Validate before any user methods or instance initforms run. Use the
  ;; same applicable methods for validation and standard combination.
  (let* ((meta (if (%meta-p class) class (find-class class)))
         (object (%new-instance meta (%initialize-fields meta nil nil t)))
         (state (%initialization-state))
         (actual (cons object args))
         (sorted (%applicable-methods (car state) actual (cdr state))))
    (%check-initargs (%meta-slots meta) args sorted)
    (%invoke-chain 'initialize-instance (car state) (cdr state) sorted
                   (%select sorted :around) t actual)
    object))

(defun %change-class (object class &rest args)
  (%change-instance-class object (if (%meta-p class) class (find-class class)) args))

(defun %typep (object type &optional environment)
  (cond ((eq type t) t)
        ((%meta-p type) (%subclass-p (class-of object) type))
        ((and (symbolp type) (find-class type nil)
              (or (%instance-p object) (%meta-p object)
                  (member type '(method standard-method generic-function standard-generic-function standard-object))
                  (%meta-precedence (find-class type))))
         (%class-instance-p object type))
        (t (%basic-typep object type environment))))

(defun %class-of (object)
  (cond ((%instance-p object) (%instance-class object))
        ((%meta-p object) (%meta-metaclass object))
        ((bit-vector-p object) (find-class 'bit-vector))
        ((or (simple-vector-p object) (typep object '(vector (unsigned-byte 8))))
         (find-class 'vector))
        ((hash-table-p object) (find-class 'hash-table))
        ((typep object 'ratio) (find-class 'ratio))
        ((typep object 'single-float) (find-class 'single-float))
        ((typep object 'double-float) (find-class 'double-float))
        ((typep object 'complex) (find-class 'complex))
        (t (let ((names (%classes object)))
             (if names (find-class (car names)) (error "No bootstrap class for object"))))))

;;; Bootstrap standard method combination. Method rows are immutable
;;; (qualifier function-name specializers signature) in declaration argument order.
(defun %at (items index)
  (dotimes (i index) (setf items (cdr items)))
  (car items))

(defun %classes (object)
  (when (%instance-p object)
    (return-from %classes
      (or (%meta-precedence (%instance-class object))
          (when (%class-instance-p object 'standard-method)
            '(standard-method method standard-object)))))
  (when (and (functionp object) (%generic-state object))
    (return-from %classes '(standard-generic-function generic-function function standard-object)))
  (when (streamp object) (return-from %classes '(stream)))
  (when (pathnamep object) (return-from %classes '(pathname)))
  (if (%condition-p object) (%condition-classes object)
      (if (null object) '(null symbol list)
          (if (symbolp object) '(symbol)
              (if (consp object) '(cons list)
                  (if (stringp object) '(string vector)
                      (if (simple-vector-p object) '(simple-vector vector)
                          (if (characterp object) '(character)
                              (if (functionp object) '(function)
                                  (if (typep object 'fixnum) '(integer)
                                      nil))))))))))

(defun %matches (spec object)
  (if (eq spec t) t
      (if (consp spec) (eql object (car (cdr spec)))
          (let ((classes (%classes object)))
            (loop while classes do
              (if (eq spec (car classes)) (return-from %matches t)
                  (setf classes (cdr classes))))
            nil))))

(defun %applicable (method args)
  (let ((specs (third method)))
    (loop while specs do
      (progn
        (if (not args) (error "Too few method arguments"))
        (if (not (%matches (car specs) (car args))) (return-from %applicable nil))
        (setf specs (cdr specs))
        (setf args (cdr args))))
    t))

(defun %earlier (left right args order)
  ;; Both methods apply. Compare the first differing specializers in
  ;; argument precedence order, using the actual object's class order.
  (loop while order do
    (let* ((i (car order)) (a (%at (third left) i)) (b (%at (third right) i)))
      (if (not (eq a b))
          (if (consp a)
              (if (not (consp b)) (return-from %earlier t))
              (if (consp b) (return-from %earlier nil)
                  (let ((classes (%classes (%at args i))))
                    (loop while classes do
                      (progn
                        (if (eq (car classes) a) (return-from %earlier t))
                        (if (eq (car classes) b) (return-from %earlier nil))
                        (setf classes (cdr classes))))))))
      (setf order (cdr order))))
  nil)

(defun %insert (method sorted args order)
  (if sorted
      (if (%earlier method (car sorted) args order)
          (cons method sorted)
          (cons (car sorted) (%insert method (cdr sorted) args order)))
      (list method)))

(defun %check-arguments (signature sorted tail)
  (dotimes (i (first signature)) (setf tail (cdr tail)))
  (when tail
    (unless (second signature) (error "Too many method arguments"))
    (let ((keywords (not (eq (second signature) :rest)))
          (allow (eq (second signature) :allow))
          (override nil) (unknown nil))
      (dolist (method sorted)
        (case (second (fourth method))
          (:key (setf keywords t))
          (:allow (setf keywords t allow t))))
      (when keywords
        (loop while tail do
          (unless (cdr tail) (error "Missing method keyword value"))
          (let ((key (car tail)))
            (cond ((eq key :allow-other-keys)
                   (unless override (setf override (cdr tail))))
                  ((not (or allow (member key (third signature))
                            (some (lambda (method) (member key (third (fourth method)))) sorted)))
                   (setf unknown tail))))
          (setf tail (cddr tail)))
        (when (and unknown (not (car override)))
          (error "Unknown method keyword ~S" (car unknown)))))))

(defun %applicable-methods (methods args descriptor)
  (let ((sorted nil) (order (cdr descriptor)))
    (loop while methods do
      (progn
        (when (%applicable (car methods) args)
          ;; The last row is already a singleton list. Consumers only
          ;; traverse the result, so it can share the method list's tail.
          (setf sorted (if (or sorted (cdr methods))
                           (%insert (car methods) sorted args order)
                           methods)))
        (setf methods (cdr methods))))
    (when sorted (%check-arguments (car descriptor) sorted (nthcdr (length order) args)))
    sorted))

(defun %select (methods qualifier)
  (let ((result nil))
    (loop while methods do
      (let ((m (car methods)))
        (if (eq (car m) qualifier) (setf result (cons (car (cdr m)) result)))
        (setf methods (cdr methods))))
    (if (eq qualifier :after) result
        (let ((forward nil))
          (loop while result do
            (progn (setf forward (cons (car result) forward)) (setf result (cdr result))))
          forward))))

(defun %run-auxiliary (methods args)
  (loop while methods do
    (progn (apply (car methods) nil args)
           (setf methods (cdr methods)))))

(defun %call-next (next &rest replacement)
  (if next (funcall next replacement) (error "No next method")))

(defun %check-replacement (methods descriptor sorted replacement)
  (let ((new (%applicable-methods methods replacement descriptor)))
    (loop while sorted do
      (progn
        (if (not (eq (car sorted) (car new))) (error "Changed applicable methods"))
        (setf sorted (cdr sorted))
        (setf new (cdr new))))
    (if new (error "Changed applicable methods")))
  replacement)

(defun %invoke-chain (name methods descriptor sorted chain around args)
  (if chain
      (let ((next
              (if (if around t (cdr chain))
                  (lambda (replacement)
                    (%invoke-chain name methods descriptor sorted (cdr chain) around
                                   (if replacement
                                       (%check-replacement methods descriptor sorted replacement)
                                       args))))))
        (apply (car chain) next args))
      (let ((primary (%select sorted :primary)))
        (if (not primary) (error "No primary method for ~A" name))
        (%run-auxiliary (%select sorted :before) args)
        (multiple-value-prog1
            (%invoke-chain name methods descriptor sorted primary nil args)
          (%run-auxiliary (%select sorted :after) args)))))

(defun %dispatch (name methods descriptor args)
  (let ((sorted (%applicable-methods methods args descriptor)))
    (if (not sorted) (error "No applicable method for ~A" name))
    ;; Applicability and keyword checks are complete. A lone primary
    ;; has no next method and no auxiliary lists to construct.
    (if (and (null (cdr sorted)) (eq (caar sorted) :primary))
        (apply (second (car sorted)) nil args)
        (%invoke-chain name methods descriptor sorted (%select sorted :around) t args))))
