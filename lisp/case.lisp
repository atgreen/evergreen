;;; Loaded into both the bootstrap world and the target sequence library.
(defun %size (n)
  (%require (typep n '(integer 0 4294967293)))
  n)

(defun %char-upcase (c)
  (let ((code (char-code c)))
    (cond ((typep code '(integer 97 122))
           (char "ABCDEFGHIJKLMNOPQRSTUVWXYZ" (- code 97)))
          ((typep code '(integer 0 127)) c)
          (t
           ;; Each pair contains the lowercase key and its uppercase value.
           ;; Probe a descending power of two at a time. This avoids
           ;; loading the numeric library just to halve a search range.
           (let ((pairs (%uppercase-pairs)) (low -2))
             (dolist (step (%case-steps))
               (let ((i (+ low step)))
                 (when (typep (- (length pairs) i) '(integer 1 1114111))
                   (let ((key (char-code (char pairs i))))
                     (when (eq key code) (return-from %char-upcase (char pairs (+ i 1))))
                     (when (typep (- code key) '(integer 1 1114111)) (setf low i))))))
             c)))))

(defun %string-equal (left right &key (start1 0) end1 (start2 0) end2)
  (let* ((a (string left)) (b (string right))
         (stop1 (or end1 (length a))) (stop2 (or end2 (length b))))
    (%size (- (length a) (%size stop1)))
    (%size (- (length b) (%size stop2)))
    (unless (eq (%size (- stop1 (%size start1))) (%size (- stop2 (%size start2))))
      (return-from %string-equal nil))
    (loop while (not (eq start1 stop1)) do
      (progn
        (unless (eq (%char-upcase (char a start1)) (%char-upcase (char b start2)))
          (return-from %string-equal nil))
        (setf start1 (+ start1 1) start2 (+ start2 1))))
    t))

(defun %string-upcase (designator &key (start 0) end)
  (let* ((text (string designator)) (n (length text)) (stop (or end n)))
    (%size (- n (%size stop)))
    (%size (- stop (%size start)))
    (let ((result (copy-seq text)))
      (loop while (not (eq start stop)) do
        (setf (char result start) (%char-upcase (char text start))
              start (+ start 1)))
      result)))
