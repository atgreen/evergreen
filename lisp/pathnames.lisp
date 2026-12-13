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

(defun %parse-namestring (thing &optional host defaults &key (start 0) end junk-allowed)
  ;; Every character in a physical Unix namestring belongs to the path.
  ;; Defaults select a host, never directory or filename components.
  (declare (ignore defaults junk-allowed))
  (when (and host (not (eq host :unspecific)))
    (error 'parse-error))
  (if (%pathnamep thing)
      (values thing start)
      (progn
        (unless (stringp thing)
          (error 'type-error :datum thing :expected-type '(or string pathname)))
        (let ((limit (or end (length thing))))
          (unless (and (integerp start) (<= 0 start) (<= start (length thing)))
            (error 'type-error :datum start :expected-type (list 'integer 0 (length thing))))
          (unless (and (integerp limit) (<= start limit) (<= limit (length thing)))
            (error 'type-error :datum limit :expected-type (list 'integer start (length thing))))
          (values (%pathname (subseq thing start limit)) limit)))))
