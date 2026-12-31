;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Character.isWhitespace excludes nonbreaking spaces even though they
;; are Unicode separators. The reader has different delimiter rules.
(defun string-space-p (ch)
  (let ((n (char-code ch)))
    (or (<= 9 n 13) (<= 28 n 32) (= n #x1680)
        (<= #x2000 n #x2006) (<= #x2008 n #x200a)
        (= n #x2028) (= n #x2029) (= n #x205f) (= n #x3000))))

(defun require-text (x)
  (unless (stringp x) (error "expected a string"))
  x)

(defun utf16-index (s offset)
  (loop for i from 0 to (length s) do
    (when (zerop offset) (return-from utf16-index i))
    (when (= i (length s)) (error "substring index out of bounds"))
    (decf offset (if (> (char-code (char s i)) #xffff) 2 1))
    (when (minusp offset) (error "substring would split a surrogate pair"))))

(defun substring (s start &optional (end nil supplied))
  (require-text s)
  (let ((left (checked-integer (require-number start) -2147483648 2147483647))
        (right (when supplied (checked-integer (require-number end) -2147483648 2147483647))))
    (when (or (minusp left) (and right (> left right))) (error "invalid substring bounds"))
    ;; Even between the two units of a supplementary character, a
    ;; zero-length slice contains no unpaired surrogate.
    (if (and (eql left right) (<= left (utf16-size s)))
        ""
        (subseq s (utf16-index s left) (when right (utf16-index s right))))))

(defun object-text (x)
  ;; The JVM calls .toString here. Unlike clojure.core/str, it rejects nil.
  (unless x (error "cannot convert nil to text"))
  (if (stringp x) x (str x)))

(defun trim-text (s left right)
  (require-text s)
  (let ((start 0) (end (length s)))
    (when left
      (loop while (and (< start end) (string-space-p (char s start))) do (incf start)))
    (when right
      (loop while (and (< start end) (string-space-p (char s (1- end)))) do (decf end)))
    (subseq s start end)))

(defun join-text (separator &optional (xs nil supplied))
  (let ((sep (if supplied (str separator) "")))
    (with-output-to-string (out)
      (loop for s = (as-seq (if supplied xs separator)) then (seq-next s)
            for i from 0 while s do
        (unless (zerop i) (write-string sep out))
        (write-string (str (seq-head s)) out)))))

(defun text-index (s value &optional (from 0))
  (search (string value) s :start2 (min (length s) (max 0 from))))

(defun last-text-index (s value &optional (from (length s)))
  ;; The limit applies to the beginning of a match, not its end.
  (let ((needle (string value)))
    (when (>= from 0)
      (search needle s :from-end t :end2 (min (length s) (+ from (length needle)))))))

(defun split-text (s pattern &optional (limit 0))
  (let ((m (re-matcher pattern s))
        (limit (checked-integer (require-number limit) -2147483648 2147483647))
        (start 0) (fields nil) (count 0) (result (make-vec)))
    (loop while (and (or (<= limit 0) (< count (1- limit))) (rx-advance m nil)) do
      ;; A zero-width match at the start doesn't create a leading field.
      (unless (zerop (regex-matcher-end m))
        (push (subseq s start (regex-matcher-start m)) fields)
        (incf count)
        (setf start (regex-matcher-end m))))
    (push (subseq s start) fields)
    (when (and (zerop limit) (plusp count))
      (loop while (equal (first fields) "") do (pop fields)))
    (dolist (field (nreverse fields) result)
      (setf result (conj-one result field)))))

(defun split-lines (s)
  (require-text s)
  ;; Drop trailing empty fields only when the delimiter matched.
  (let ((start 0) (lines nil))
    (loop for end = (position #\Newline s :start start) while end do
      (push (subseq s start (if (and (> end start) (char= (char s (1- end)) #\Return))
                                (1- end) end)) lines)
      (setf start (1+ end)))
    (when (or (zerop start) (< start (length s))) (push (subseq s start) lines))
    (when (plusp start)
      (loop while (and lines (equal "" (car lines))) do (pop lines)))
    (apply #'make-vec (nreverse lines))))

(defun escape-text (s mapping)
  (require-text s)
  (with-output-to-string (out)
    (loop for ch across s for replacement = (funcall (call-target mapping) ch) do
      (if (member replacement '(nil :false))
          (write-char ch out)
          (write-string (str replacement) out)))))

(defun quote-replacement (s)
  (with-output-to-string (out)
    (loop for ch across s do
      (when (member ch '(#\$ #\\)) (write-char #\\ out))
      (write-char ch out))))

(defun write-replacement (m template out)
  (let ((i 0) (size (length template))
        (groups (regex-groups (regex-matcher-pattern m))))
    (labels ((take-char ()
               (when (= i size) (error "incomplete regex replacement"))
               (prog1 (char template i) (incf i))))
      (loop while (< i size) for ch = (take-char) do
        (case ch
          (#\\ (write-char (take-char) out))
          (#\$
           (let ((index (digit-char-p (take-char))))
             (unless (and index (<= index groups)) (error "invalid capture reference"))
             ;; Consume only digits that still name an existing capture.
             (loop for digit = (and (< i size) (digit-char-p (char template i)))
                   while (and digit (<= (+ (* 10 index) digit) groups)) do
                     (setf index (+ (* 10 index) digit))
                     (incf i))
             (write-string (or (rx-group-text m index) "") out)))
          (otherwise (write-char ch out)))))))

(defun replace-regex (s pattern replacement first-only)
  (let ((m (re-matcher pattern s)) (start 0))
    (with-output-to-string (out)
      (loop while (rx-advance m nil) do
        (write-string s out :start start :end (regex-matcher-start m))
        (if (stringp replacement)
            (write-replacement m replacement out)
            (write-string (require-text (funcall (call-target replacement) (re-groups m))) out))
        (setf start (regex-matcher-end m))
        (when first-only (return)))
      (write-string s out :start start))))

(defun replace-text (input match replacement &optional first-only)
  (when (regex-p match)
    (return-from replace-text (replace-regex (object-text input) match replacement first-only)))
  (unless (or (and (characterp match) (characterp replacement))
              (and (stringp match) (stringp replacement)))
    (error "expected a string or character match and replacement of the same type"))
  (let* ((s (object-text input)) (needle (string match)) (value (string replacement))
         (n (length needle)))
    (with-output-to-string (out)
      (if (and (zerop n) (not first-only))
          (progn
            (write-string value out)
            (loop for ch across s do (write-char ch out) (write-string value out)))
          (let ((start 0))
            (loop for pos = (search needle s :start2 start) while pos do
              (write-string s out :start start :end pos)
              (write-string value out)
              (setf start (+ pos n))
              (when first-only (return)))
            (write-string s out :start start))))))

(defun string-procedures (bind)
  (funcall bind "escape" #'escape-text)
  (funcall bind "re-quote-replacement" #'quote-replacement)
  (funcall bind "replace" (lambda (s match replacement) (replace-text s match replacement)))
  (funcall bind "replace-first" (lambda (s match replacement) (replace-text s match replacement t)))
  (funcall bind "blank?" (lambda (s) (if (or (null s) (every #'string-space-p s)) :true :false)))
  (funcall bind "trim" (lambda (s) (trim-text s t t)))
  (funcall bind "triml" (lambda (s) (trim-text s t nil)))
  (funcall bind "trimr" (lambda (s) (trim-text s nil t)))
  (funcall bind "trim-newline" (lambda (s) (string-right-trim '(#\Return #\Newline) s)))
  (funcall bind "join" #'join-text)
  (funcall bind "reverse" (lambda (s) (reverse (require-text s))))
  (funcall bind "upper-case" (lambda (s) (string-upcase (object-text s))))
  (funcall bind "lower-case" (lambda (s) (string-downcase (object-text s))))
  (funcall bind "capitalize"
           (lambda (value)
             (let ((s (object-text value)))
               (if (zerop (length s)) s (string-upcase (string-downcase s) :end 1)))))
  (funcall bind "index-of" #'text-index)
  (funcall bind "last-index-of" #'last-text-index)
  (funcall bind "includes?" (lambda (s needle)
                              (if (search (require-text needle) (object-text s)) :true :false)))
  (funcall bind "starts-with?" (lambda (s prefix)
                                 (if (eql 0 (search (require-text prefix) (object-text s)))
                                     :true :false)))
  (funcall bind "ends-with?"
           (lambda (value suffix)
             (let* ((s (object-text value))
                    (start (- (length s) (length (require-text suffix)))))
               (if (and (>= start 0) (string= suffix s :start2 start)) :true :false))))
  (funcall bind "split" #'split-text)
  (funcall bind "split-lines" #'split-lines))
