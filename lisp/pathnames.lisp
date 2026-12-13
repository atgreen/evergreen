;;; Physical Unix namestrings. Keep storage private so neither mutation
;;; of the input nor mutation of a returned namestring changes the path.
(defstruct (%path (:constructor %new-path (text split)) (:copier nil))
  text split)

(defun %pathnamep (object) (%path-p object))

(defun %pathname (designator)
  (cond ((%pathnamep designator) designator)
        ((stringp designator)
         (let ((text (copy-seq designator)) (split 0))
           (dotimes (i (length text))
             (when (eql (char text i) #\/) (setf split (1+ i))))
           (%new-path text split)))
        (t (error 'type-error :datum designator :expected-type '(or string pathname)))))

(defun %namestring (path)
  (copy-seq (%path-text (%pathname path))))

(defun %directory-namestring (designator)
  (let ((path (%pathname designator)))
    (subseq (%path-text path) 0 (%path-split path))))

(defun %file-namestring (designator)
  (let ((path (%pathname designator)))
    (subseq (%path-text path) (%path-split path))))
