(define-condition trouble (type-error)
  ((code :initarg :code :reader trouble-code :initform 1))
  (:default-initargs :expected-type 'integer))

(defun main ()
  (let ((log nil) (c (make-condition 'trouble :datum 7)))
    (handler-bind ((error (lambda (x) (setf log (cons (type-error-datum x) log)))))
      (handler-bind ((trouble (lambda (x)
                                (setf log (cons (trouble-code x) log))
                                (signal 'trouble :datum 2)))
                     (condition (lambda (x) (setf log (cons 3 log)))))
        (signal c)))
    (values log (typep c 'serious-condition) (typep c 'warning)
            (eq (type-error-expected-type c) 'integer) (signal c))))

(defun transfer ()
  (let ((log nil))
    (values
     (multiple-value-list
      (handler-case
          (unwind-protect (error 'trouble :code 42)
            (setf log (cons 1 log)))
        (warning () nil)
        (type-error (c) (values (trouble-code c) log))))
     (multiple-value-list
      (handler-case (values 2 3)
        (error () nil)
        (:no-error (a b) (values b a))))
     (multiple-value-bind (result c) (ignore-errors (error "bad ~A" 17))
       (list result (typep c 'simple-condition)
             (simple-condition-format-control c)
             (simple-condition-format-arguments c)))
     (signal 'trouble))))

(define-condition child-trouble (trouble) ()
  (:default-initargs :code 55)
  (:report (lambda (c stream) (format stream "Code ~D" (trouble-code c)))))

(defun unhandled ()
  (error 'child-trouble))

(defun replaced ()
  (catch 'stop
    (unwind-protect (error 'child-trouble)
      (throw 'stop 8))))

(define-condition multi-write (trouble) ()
  (:report (lambda (c stream)
             (write-string "Code " stream)
             (format stream "~D" (trouble-code c))
             (write-char #\! stream)
             93)))

(defun report-writes () (error 'multi-write :code 19))
(defun simple-report () (error "Bad ~A at ~D" :result 34))

(defun read-head (x) (car x))

(defun svref-failures ()
  (let ((calls 0) (bad (list 17)) (v (vector 42)))
    (values
     (handler-case (svref (progn (incf calls) bad) (incf calls))
       (type-error (c)
         (list (eq bad (type-error-datum c)) (type-error-expected-type c) calls)))
     (mapcar (lambda (i)
               (handler-case (svref v i)
                 (type-error (c)
                   (list (type-error-datum c) (type-error-expected-type c)))))
             '(-1 0 1 :bad))
     (handler-case (svref (vector) 0)
       (type-error (c) (type-error-expected-type c)))
     (handler-case (svref v bad)
       (type-error (c) (eq bad (type-error-datum c)))))))

(defun character-failures ()
  (let ((bad (vector 17)) (calls 0))
    (values
     (handler-case (char-code (progn (incf calls) bad))
       (type-error (c)
         (list (eq bad (type-error-datum c)) (type-error-expected-type c) calls)))
     (mapcar (lambda (x)
               (handler-case (code-char x)
                 (type-error (c)
                   (list (type-error-datum c) (type-error-expected-type c)))))
             '(-1 #x110000 :bad))
     (handler-case (apply #'char-code (list 17))
       (type-error (c) (type-error-datum c)))
     (list (char-code (code-char 0)) (code-char #xd800) (code-char #xdfff)
           (char-code (code-char #x10ffff))))))

(defun list-failures ()
  (let ((bad (vector 42)) (log nil) (calls 0))
    (values
     (handler-case (car 42)
       (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
     (handler-case
         (handler-bind
             ((type-error
                (lambda (c)
                  (push (eq (type-error-datum c) bad) log))))
           (unwind-protect (cdr (progn (incf calls) bad))
             (push :cleanup log)))
       (type-error (c)
         (list (eq bad (type-error-datum c)) (type-error-expected-type c) log calls)))
     (handler-case (read-head (cdr (cons nil :bad)))
       ((or type-error simple-error) (c) (type-error-datum c)))
     (handler-case (apply #'car (list :invalid))
       (type-error (c) (type-error-datum c)))
     (list (car nil) (cdr nil) (car (cons 1 2)) (cdr (cons 1 2))))))

(deftype recoverable () '(and error (not simple-error)))

(defun matching-trouble (c)
  (signal 'simple-warning :format-control "nested")
  (= (trouble-code c) 7))

(defun compound-handlers ()
  (let ((log nil) (bindings 0))
    (handler-bind ((warning (lambda (c) (push :outer log))))
      (handler-bind ((warning (lambda (c) (push :wrong-cluster log)))
                     ((and trouble (satisfies matching-trouble))
                      (progn (incf bindings) (lambda (c) (push :predicate log))))
                     ((or simple-error type-error) (lambda (c) (push :either log))))
        (signal 'trouble :code 7)
        (signal 'trouble :code 8)))
    (values log bindings
            (handler-case (error 'trouble :code 42)
              ((and error warning) () :never)
              (recoverable (c) (trouble-code c))))))

(defun handler-pressure ()
  (let ((n 0))
    (handler-bind ((trouble (lambda (c) (setf n (+ n (trouble-code c))))))
      (dotimes (i 200)
        (handler-case (error 'trouble :code 3)
          (trouble (c) (signal c))))
      (signal 'trouble))
    (values n (signal 'trouble) n)))
