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

(defun %slot (object name)
  (let ((fields (%condition-fields object)))
    (loop while fields do
      (if (eq (car fields) name) (return-from %slot (car (cdr fields)))
          (setf fields (cdr (cdr fields)))))
    (%require nil)))

(defun %type-error-datum (c) (%slot c :datum))
(defun %type-error-expected-type (c) (%slot c :expected-type))
(defun %simple-condition-format-control (c) (%slot c :format-control))
(defun %simple-condition-format-arguments (c) (%slot c :format-arguments))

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
