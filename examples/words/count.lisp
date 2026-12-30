;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun word-counts (stream)
  (let ((counts (make-hash-table :test 'equal))
        (word (make-string-output-stream)))
    (labels ((finish-word ()
               (let ((key (get-output-stream-string word)))
                 (when (plusp (length key)) (incf (gethash key counts 0))))))
      (loop for ch = (read-char stream nil) while ch do
        (if (member ch '(#\Space #\Tab #\Newline #\Return))
            (finish-word)
            (write-char ch word)))
      (finish-word))
    counts))

(let* ((counts (word-counts *standard-input*))
       (words (loop for word being the hash-keys of counts collect word)))
  (dolist (word (sort words #'string<))
    (format t "~A ~D~%" word (gethash word counts))))
