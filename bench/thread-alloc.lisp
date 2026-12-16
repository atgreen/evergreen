(defstruct pt x y)
(defun now () (get-internal-real-time))
(defun ms (t0) (round (* 1000 (- (now) t0)) internal-time-units-per-second))
(defun churn (kind n)
  (let ((keep nil))
    (dotimes (i n)
      (let ((o (ecase kind
                 (:vector (make-array 4 :initial-element i))
                 (:string (make-string 8 :initial-element #\a))
                 (:struct (make-pt :x i :y i))
                 (:closure (let ((j i)) (lambda () j))))))
        (when (zerop (mod i 1000)) (setf keep o))))
    keep))
(defun run (kind threads n)
  (let ((t0 (now)))
    (if (= threads 1) (churn kind n)
        (mapc #'egcl-thread:join-thread
              (loop repeat threads collect
                (let ((k kind)) (egcl-thread:make-thread (lambda () (churn k n)))))))
    (ms t0)))
(dolist (kind '(:vector :string :struct :closure))
  (run kind 1 20000)
  (format t "~8a 1 thread: ~5d ms   8 threads: ~5d ms  (200k objects each)~%"
          kind (run kind 1 200000) (run kind 8 200000)))
