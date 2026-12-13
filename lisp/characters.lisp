;;; Shared by the cross-compiler and the native image. Each bit denotes
;;; one disjoint region: standard, remaining Latin-1, extended, other.
(defun %character-type-mask (name)
  (cond ((null name) 0)
        ((eq name 'standard-char) 1)
        ((eq name 'base-char) 3)
        ((eq name 'extended-char) 4)
        ((eq name 'character) 7)
        ((eq name t) 15)))

(defun %subtypep (left right &optional environment)
  (%require (null environment))
  (when (and (%meta-p left) (%meta-p right))
    (return-from %subtypep (values (%subclass-p left right) t)))
  (let ((a (%character-type-mask left)) (b (%character-type-mask right)))
    (if (and a b)
        (values (eq (logand a b) a) t)
        (values nil nil))))
