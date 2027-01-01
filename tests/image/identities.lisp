;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Cross the mapped heap threshold with EQ keys. The saved index must
;;; find each survivor after deleting alternate vectors and sweeping.
(defvar *keys* (make-array 65537))
(defvar *saved-index* (make-hash-table :test 'eq :size 70000))
(dotimes (i (length *keys*))
  (let ((key (vector i)))
    (setf (aref *keys* i) key)
    (setf (gethash key *saved-index*) i)))

(defun check-keys ()
  (dotimes (pass 3)
    (dotimes (i (length *keys*))
      (let ((key (aref *keys* i)))
        (when key
          (assert (eql (gethash key *saved-index*) i))
          (when (and (zerop pass) (evenp i))
            (remhash key *saved-index*)
            (setf (aref *keys* i) nil)))))
    (egcl-ext:gc :full t))
  (assert (= (hash-table-count *saved-index*) 32768))
  (format t "HASH-OK~%"))
