(in-package #:egcl.abi)

(defun read-enabled () *read-eval*)

(defmacro host-input ()
  (with-input-from-string (s "abc")
    (list 'quote (list *read-eval* (let ((*read-eval* nil)) *read-eval*)
                       (peek-char nil s) (read-char s) (read-line s)))))

(defun main ()
  (let ((index 99) (events nil))
    (values
     (multiple-value-list
      (with-input-from-string (s (progn (push :source events) "?! abc!")
                                 :end (progn (push :end events) 6)
                                 :start (progn (push :start events) 2) :index index)
        (values (peek-char t s) (file-position s) (read-char s) (peek-char #\c s))))
     index events
     (let ((s (make-string-input-stream "abc

λ")))
       (list (multiple-value-list (read-line s)) (multiple-value-list (read-line s))
             (multiple-value-list (read-line s)) (multiple-value-list (read-line s nil :end))
             (peek-char nil s nil :done)
             (handler-case (read-char s) (end-of-file (c) (eq s (stream-error-stream c))))))
     (let ((s (make-string-input-stream "ABC")))
       (file-position s :end)
       (let ((c (read-char s nil :done)))
         (file-position s :start)
         (list c (read-char s) (peek-char nil s))))
     (catch 'escape
       (with-input-from-string (s "q" :index index) (throw 'escape (read-char s))))
     index
     (with-input-from-string (s " ; first
; second
   q; final")
       (list (egcl.xc::next-char s) (read-char s) (egcl.xc::next-char s)))
     (host-input) (read-enabled) (let ((*read-eval* nil)) (read-enabled)) (read-enabled))))
