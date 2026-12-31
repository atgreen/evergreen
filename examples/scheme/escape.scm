(import (scheme base) (scheme write))

;; Give the loop a way to return early, even from inside its callback.
(define-syntax find-first
  (syntax-rules ()
    ((_ predicate items)
     (call/cc
       (lambda (found)
         (for-each (lambda (item)
                     (if (predicate item) (found item)))
                   items)
         #f)))))

(let ((found 100))
  (write (list (find-first even? '(5 7 42 6)) found))
  (newline))
