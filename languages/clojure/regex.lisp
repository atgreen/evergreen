;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Patterns are immutable. A matcher owns the current input and captures,
;; so concurrent searches can share a pattern without sharing a cursor.
(defstruct (regex (:constructor regex (source body groups))) source body groups)
(defstruct (rx-reader (:constructor rx-reader (source)))
  source (offset 0) (groups 0) flags)

(defun rx-peek (r)
  (when (< (rx-reader-offset r) (length (rx-reader-source r)))
    (char (rx-reader-source r) (rx-reader-offset r))))

(defun rx-error (r message)
  (error 'invalid-argument :format-control "invalid regex at offset ~D: ~A"
         :format-arguments (list (rx-reader-offset r) message)))

(defun rx-take (r)
  (prog1 (or (rx-peek r) (rx-error r "unexpected end of pattern"))
    (incf (rx-reader-offset r))))

(defun rx-eat (r ch)
  (when (eql ch (rx-peek r)) (rx-take r)))

(defun rx-escape (r)
  (let ((c (rx-take r)))
    (case c
      (#\d :digit) (#\D :non-digit)
      (#\s :space) (#\S :non-space)
      (#\w :word) (#\W :non-word)
      (#\t #\Tab) (#\n #\Newline) (#\r #\Return) (#\f #\Page)
      ((#\x #\u)
       (let ((n 0))
         (dotimes (i (if (char= c #\x) 2 4))
           (setf n (+ (* n 16) (or (digit-char-p (rx-take r) 16)
                                   (rx-error r "expected a hexadecimal digit")))))
         (or (code-char n) (rx-error r "invalid character"))))
      (t (if (alphanumericp c) (rx-error r "unsupported escape") c)))))

(defun rx-class-char (r)
  (if (rx-eat r #\\) (rx-escape r) (rx-take r)))

(defun rx-class (r)
  (let ((negative (rx-eat r #\^)) (parts nil))
    (loop until (and parts (rx-eat r #\])) do
      (when (eql (rx-peek r) #\[) (rx-error r "nested character classes are unsupported"))
      (let ((start (rx-class-char r)))
        (when (and (eql start #\&) (eql (rx-peek r) #\&))
          (rx-error r "character class intersection is unsupported"))
        (cond ((not (rx-eat r #\-)) (push start parts))
              ((eql (rx-peek r) #\]) (push start parts) (push #\- parts))
              (t (let ((end (rx-class-char r)))
                   (unless (and (characterp start) (characterp end) (char<= start end))
                     (rx-error r "invalid character range"))
                   (push (cons start end) parts))))))
    (list :class negative parts)))

(defun rx-group (r)
  (let ((flags (rx-reader-flags r)) (kind :capture) (index nil))
    (when (rx-eat r #\?)
      (cond ((rx-eat r #\:) (setf kind :plain))
            ((rx-eat r #\=) (setf kind :positive))
            ((rx-eat r #\!) (setf kind :negative))
            (t
             (unless (and (rx-peek r) (find (rx-peek r) "ims"))
               (rx-error r "unsupported group"))
             (loop while (and (rx-peek r) (find (rx-peek r) "ims"))
                   do (push (rx-take r) (rx-reader-flags r)))
             (when (rx-eat r #\)) (return-from rx-group '(:sequence)))
             (unless (rx-eat r #\:) (rx-error r "expected : or ) after flags"))
             (setf kind :plain))))
    (when (eq kind :capture) (setf index (incf (rx-reader-groups r))))
    (let ((body (rx-expression r)))
      (unless (rx-eat r #\)) (rx-error r "unterminated group"))
      (setf (rx-reader-flags r) flags)
      (case kind
        (:plain body)
        (:capture (list :capture index body))
        (t (list kind body))))))

(defun rx-atom (r)
  (let ((c (rx-take r)) (flags (rx-reader-flags r)))
    (case c
      (#\( (rx-group r))
      (#\^ (list :start (member #\m flags)))
      (#\$ (list :end (member #\m flags)))
      (#\. (list :test (if (member #\s flags) :any :dot)))
      ((#\* #\? #\+ #\{) (rx-error r "missing operand"))
      (#\\ (case (rx-peek r)
             (#\b (rx-take r) '(:boundary))
             (#\B (rx-take r) '(:non-boundary))
             (#\A (rx-take r) '(:start))
             (#\z (rx-take r) '(:absolute-end))
             (t (list :test (rx-escape r) (member #\i flags)))))
      (t (list :test (if (char= c #\[) (rx-class r) c) (member #\i flags))))))

(defun rx-number (r)
  (let ((n nil))
    (loop for d = (and (rx-peek r) (digit-char-p (rx-peek r))) while d do
      (rx-take r)
      (setf n (+ d (* 10 (or n 0))))
      (when (> n 2147483647) (rx-error r "repeat count too large")))
    n))

(defun rx-term (r)
  (let ((node (rx-atom r)) (low 0) (high nil))
    (cond ((rx-eat r #\*))
          ((rx-eat r #\+) (setf low 1))
          ((rx-eat r #\?) (setf high 1))
          ((rx-eat r #\{)
           (setf low (or (rx-number r) (rx-error r "missing repeat count"))
                 high (if (rx-eat r #\,) (rx-number r) low))
           (unless (and (rx-eat r #\}) (or (null high) (<= low high)))
             (rx-error r "invalid repeat bounds")))
          (t (return-from rx-term node)))
    (list :repeat node low high (rx-eat r #\?))))

(defun rx-expression (r)
  (let ((branches nil))
    (loop
      (push (cons :sequence
                  (loop while (and (rx-peek r) (not (find (rx-peek r) "|)")))
                        collect (rx-term r)))
            branches)
      (unless (rx-eat r #\|) (return)))
    (if (cdr branches) (cons :choice (nreverse branches)) (first branches))))

(defun re-pattern (source)
  (if (regex-p source)
      source
      (let* ((r (rx-reader (require-text source))) (body (rx-expression r)))
        (when (rx-peek r) (rx-error r "unmatched closing parenthesis"))
        (regex source body (rx-reader-groups r)))))

(defun rx-newline-p (ch)
  (and ch (member (char-code ch) '(10 13 133 8232 8233))))

(defun rx-word-p (ch)
  (and ch (or (char= ch #\_) (and (< (char-code ch) 128) (alphanumericp ch)))))

(defun rx-test (test ch insensitive)
  (cond ((characterp test)
         (if (and insensitive (< (char-code ch) 128) (< (char-code test) 128))
             (char-equal test ch) (char= test ch)))
        ((consp test)
         (if (eq (first test) :class)
             (let ((hit (some (lambda (x) (rx-test x ch insensitive)) (third test))))
               (if (second test) (not hit) hit))
             (or (char<= (car test) ch (cdr test))
                 (and insensitive (< (char-code ch) 128)
                      (char<= (car test) (if (upper-case-p ch) (char-downcase ch) (char-upcase ch))
                              (cdr test))))))
        (t
         (ecase test
           (:any t)
           (:dot (not (rx-newline-p ch)))
           (:word (rx-word-p ch))
           (:digit (char<= #\0 ch #\9))
           (:space (or (char= ch #\Space) (<= 9 (char-code ch) 13)))
           (:non-word (not (rx-word-p ch)))
           (:non-digit (not (rx-test :digit ch nil)))
           (:non-space (not (rx-test :space ch nil)))))))

(defun rx-anchor-p (node text pos)
  (let* ((size (length text))
         (before (and (plusp pos) (char text (1- pos))))
         (after (and (< pos size) (char text pos)))
         (between (and (eql before #\Return) (eql after #\Newline))))
    (ecase (first node)
      (:start (if (second node)
                  (and after (not between) (or (zerop pos) (rx-newline-p before)))
                  (zerop pos)))
      (:absolute-end (= pos size))
      (:end (or (= pos size)
                (and (not between) (rx-newline-p after)
                     (or (second node) (= (1+ pos) size)
                         (and (eql after #\Return) (= (+ pos 2) size)
                              (char= (char text (1+ pos)) #\Newline))))))
      ((:boundary :non-boundary)
       (let ((same (eq (not (rx-word-p before)) (not (rx-word-p after)))))
         (if (eq (first node) :boundary) (not same) same))))))

;; At a top-level unbounded repeat, two paths that reach the same offset
;; have the same possible suffixes. Only the first can win. Nested repeats
;; also depend on their enclosing count, so leave those paths distinct.
(defun rx-visited-p (seen child pos)
  (let ((positions (or (gethash child seen)
                       (setf (gethash child seen) (make-hash-table)))))
    (prog1 (gethash pos positions) (setf (gethash pos positions) t))))

;; Each pending path holds its remaining operations, input offset and
;; capture history. They share immutable tails. Backtracking restores all
;; three together, including the captures from earlier repetitions.
(defun rx-run (body text start full &optional (seen (make-hash-table :test #'eq)))
  (let ((pending (list (list (list body) start nil))))
    (loop while pending do
      (destructuring-bind (ops pos groups) (pop pending)
        (loop
          (unless ops
            (when (or (not full) (= pos (length text)))
              (return-from rx-run (values pos groups)))
            (return))
          (let ((op (pop ops)))
            (case (first op)
              (:sequence (setf ops (append (rest op) ops)))
              (:choice
               (dolist (branch (reverse (cddr op)))
                 (push (list (cons branch ops) pos groups) pending))
               (push (second op) ops))
              (:test
               (unless (and (< pos (length text))
                            (rx-test (second op) (char text pos) (third op)))
                 (return))
               (incf pos))
              (:capture
               (push (list :close (second op) pos) ops)
               (push (third op) ops))
              (:close (push (list (second op) (third op) pos) groups))
              ((:positive :negative)
               (multiple-value-bind (end captures) (rx-run (second op) text pos nil)
                 (if (eq (first op) :positive)
                     (if end (setf groups (append captures groups)) (return))
                     (when end (return)))))
              (:repeat
               ;; A zero-width iteration cannot advance the next search.
               ;; After the minimum, try the longer path first for greedy
               ;; repetition and the shorter one first for reluctant.
               (destructuring-bind (kind child low high lazy &optional previous) op
                 (declare (ignore kind))
                 (unless (or (eql high 0) (and (zerop low) (eql previous pos)))
                   (when (and (null high) (zerop low) (not (find :repeat ops :key #'first))
                              (rx-visited-p seen child pos))
                     (return))
                   (let* ((again (list :repeat child (max 0 (1- low))
                                       (and high (1- high)) lazy pos))
                          (more (list* child again ops)))
                     (cond ((plusp low) (setf ops more))
                           (lazy (push (list more pos groups) pending))
                           (t (push (list ops pos groups) pending) (setf ops more)))))))
              (otherwise (unless (rx-anchor-p op text pos) (return))))))))))

(defstruct (regex-matcher (:constructor regex-matcher (pattern text)))
  pattern text (cursor 0) start end captures)

(defun re-matcher (pattern text)
  (unless (regex-p pattern) (error "expected a regular expression"))
  (regex-matcher pattern (require-text text)))

(defun rx-advance (matcher full)
  (let* ((text (regex-matcher-text matcher))
         (body (regex-body (regex-matcher-pattern matcher)))
         (limit (length text))
         (seen (make-hash-table :test #'eq)))
    (setf (regex-matcher-start matcher) nil)
    (loop for start from (regex-matcher-cursor matcher) to (if full 0 limit) do
      (multiple-value-bind (end captures) (rx-run body text start full seen)
        (when end
          (setf (regex-matcher-start matcher) start
                (regex-matcher-end matcher) end
                (regex-matcher-captures matcher) captures
                (regex-matcher-cursor matcher) (if (= start end) (1+ end) end))
          (return-from rx-advance t))))
    (setf (regex-matcher-cursor matcher) (1+ limit))
    nil))

(defun rx-group-text (matcher index)
  (unless (regex-matcher-start matcher) (error "no current regex match"))
  (let ((text (regex-matcher-text matcher)))
    (if (zerop index)
        (subseq text (regex-matcher-start matcher) (regex-matcher-end matcher))
        (let ((span (assoc index (regex-matcher-captures matcher))))
          (when span (subseq text (second span) (third span)))))))

(defun re-groups (matcher)
  (unless (and (regex-matcher-p matcher) (regex-matcher-start matcher))
    (error "no current regex match"))
  (let ((count (regex-groups (regex-matcher-pattern matcher))))
    (if (zerop count)
        (rx-group-text matcher 0)
        (let ((out (make-vec)))
          (dotimes (i (1+ count) out)
            (setf out (conj-one out (rx-group-text matcher i))))))))

(defun re-find (pattern &optional (text nil supplied))
  (let ((matcher (if supplied (re-matcher pattern text) pattern)))
    (unless (regex-matcher-p matcher) (error "expected a regex matcher"))
    (when (rx-advance matcher nil) (re-groups matcher))))

(defun re-matches (pattern text)
  (let ((matcher (re-matcher pattern text)))
    (when (rx-advance matcher t) (re-groups matcher))))

(defun re-seq (pattern text)
  (let ((matcher (re-matcher pattern text)))
    (labels ((more ()
               (let ((match (re-find matcher)))
                 (when match (seq-pair match (deferred #'more))))))
      (more))))

(defun regex-procedures (bind)
  (funcall bind "re-pattern" #'re-pattern)
  (funcall bind "re-matcher" #'re-matcher)
  (funcall bind "re-groups" #'re-groups)
  (funcall bind "re-find" #'re-find)
  (funcall bind "re-matches" #'re-matches)
  (funcall bind "re-seq" #'re-seq))
