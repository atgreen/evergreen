(in-package #:egcl.abi)

(defun main ()
  (let ((code (make-body-code)))
    (octets code #x48 #x83 #xc0 #x02)
    (little code #x1234abcd 4)
    (little code -2 8)
    ;; Use host bignums as an independent oracle for the tagged bytes.
    (dolist (pair '((-4611686018427387904 0) (4611686018427387903 0)
                    (4611686018427387903 -4611686018427387904)
                    (2147483648 1) (0 -1)))
      #+sbcl (little code (* 2 (- (car pair) (second pair))) 8)
      #+egcl (little-tagged-difference code (car pair) (second pair)))
    ;; Share one stub across both sites. The buffer must grow twice.
    (emit-profile code +profile-call+ 7)
    (emit-profile code +profile-call+ 8)
    (emit-profile-stubs code)
    (values
     (pc code)
     (loop for i from 0 below (pc code) collect (aref (body-code-bytes code) i))
     ;; Normalize uninterned labels by their bound offsets.
     (loop for (offset kind value) in (body-code-fixups code)
           collect (list offset kind
                         (if (typep value 'fixnum) value
                             (cdr (assoc value (body-code-labels code))))))
     (length (body-code-profile-stubs code))
     (list (*) (* 2 3 -4) (* -3 -7) (* -4611686018427387904 1)
           (ldb (byte 8 60) -1) (ldb (byte 8 64) 1)
           (ldb (byte 0 2) -1) (ldb (byte 8 56) -4611686018427387904))
     (let ((x 5)) (list (+) (+ 3) (- 4) (+ x (setf x 6) x) (- x 1 2)))
     (let ((*gensym-counter* 17))
       (list (symbol-name (gensym "L")) (symbol-name (gensym 8))
             (symbol-name (gensym)) *gensym-counter*)))))
