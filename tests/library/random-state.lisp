(random-state-p (make-random-state t))
(let ((a (make-random-state t)) (b (make-random-state t))) (equal (loop repeat 4 collect (random 1000000000 a)) (loop repeat 4 collect (random 1000000000 b))))
(let* ((a (make-random-state t)) (b (make-random-state a))) (equal (loop repeat 4 collect (random 1000000000 a)) (loop repeat 4 collect (random 1000000000 b))))
(let ((s (make-random-state t))) (< -1 (random 10 s) 10))
