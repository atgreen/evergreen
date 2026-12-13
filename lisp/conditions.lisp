;;; All handler state belongs to the current dynamic environment.
(declaim (special *handlers*))

(defstruct (%condition (:constructor %new (classes fields report)) (:copier nil))
  classes fields report)

(defun %match (object type)
  (if (eq type t) t
      (if (%condition-p object)
          (let ((classes (%condition-classes object)))
            (loop while classes do
              (if (eq (car classes) type) (return-from %match t)
                  (setf classes (cdr classes))))
            nil)
          nil)))

(defun %argument (args keys)
  (loop while args do
    (let ((names keys))
      (loop while names do
        (if (eq (car args) (car names)) (return-from %argument (cdr args))
            (setf names (cdr names))))
      (setf args (cdr (cdr args)))))
  nil)

(defun %index (fields name)
  (let ((i 0))
    (loop while (not (eq i (length fields))) do
      (if (eq name (svref fields i)) (return-from %index (+ i 1))
          (setf i (+ i 2))))
    (%require nil)))

(defun %raw-slot (object name)
  (let ((fields (%condition-fields object)))
    (svref fields (%index fields name))))

(defun %slot-boundp (object name)
  (not (eq (%raw-slot object name) '%unbound)))

(defun %slot-value (object name)
  (let ((value (%raw-slot object name)))
    (%require (not (eq value '%unbound)))
    value))

(defun %set-slot (object name value)
  (let ((fields (%condition-fields object)))
    (setf (svref fields (%index fields name)) value)))

(defun %slot-makunbound (object name)
  (%set-slot object name '%unbound)
  object)

(defun %cell-error-name (c) (%slot-value c :name))
(defun %package-error-package (c) (%slot-value c :package))
(defun %type-error-datum (c) (%slot-value c :datum))
(defun %type-error-expected-type (c) (%slot-value c :expected-type))
(defun %simple-condition-format-control (c) (%slot-value c :format-control))
(defun %simple-condition-format-arguments (c) (%slot-value c :format-arguments))

(defun %handlers () *handlers*)

(defun %dispatch (condition)
  (let ((clusters *handlers*))
    (loop while clusters do
      (let ((handlers (car clusters)) (*handlers* (cdr clusters)))
        (loop while handlers do
          (let ((pair (car handlers)))
            (if (%match condition (car pair)) (funcall (cdr pair) condition))
            (setf handlers (cdr handlers))))
        (setf clusters (cdr clusters))))
    nil))

(defun %coerce-condition (datum args default)
  (if (%condition-p datum)
      (progn (%require (not args)) datum)
      (if (symbolp datum)
          (apply #'%make-condition datum args)
          (%make-condition default :format-control datum :format-arguments args))))

(defun %signal (datum &rest args)
  (%dispatch (%coerce-condition datum args 'simple-condition)))

(defun %report (condition)
  (let ((report (%condition-report condition)))
    (if report
        (if (stringp report) report
            (let ((stream (make-string-output-stream)))
              (funcall report condition stream)
              (get-output-stream-string stream)))
        (if (%match condition 'simple-condition)
            (let ((control (%simple-condition-format-control condition)))
              (if control
                  (apply #'format nil control (%simple-condition-format-arguments condition))))))))

(defun %error (datum &rest args)
  (let ((condition (%coerce-condition datum args 'simple-error)))
    (%dispatch condition)
    (throw '%unhandled
      (values '%unhandled (car (%condition-classes condition)) (%report condition)))))
