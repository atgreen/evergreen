(in-package :cl-user)

(defun main ()
  (let ((saved nil) (v (list 9 9 9 9)))
    (values
     (with-open-file (s "missing" :element-type '(unsigned-byte 8)
                                 :if-does-not-exist nil)
       s)
     (catch 'exit
       (with-open-file (s "octets" :element-type '(unsigned-byte 8))
         (setf saved s)
         (throw 'exit (list (file-position s)
                            (read-sequence v s :start 1 :end 3) v
                            (file-position s :end) (file-position s)
                            (read-byte s nil :eof)
                            (file-position s :start) (read-byte s)))))
     (handler-case (read-byte saved)
       (stream-error (c) (eq saved (stream-error-stream c))))
     (close saved)
     (multiple-value-list
       (with-open-file (s "octets" :element-type '(unsigned-byte 8))
         (values (read-byte s) (read-byte s)))))))
