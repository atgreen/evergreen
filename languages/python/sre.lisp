;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; A matcher for the opcodes CPython 3.14's re module compiles patterns
;;; to (re/_compiler.py, format 20230612). The Pattern and Match objects
;;; are in lib/_sre.py, which calls SRE-RUN here.
;;;
;;; The matcher walks the code with an explicit continuation: MATCH
;;; returns true when the code from PC matches at POS and K accepts the
;;; position it ends at. Backtracking is K returning false. A group
;;; mark that is set is put back when what follows it fails, so marks
;;; never need to be saved wholesale except around lookarounds and
;;; atomic groups, whose inner matches are not re-entered.

(defconstant +sre-maxrepeat+ 1073741823)

(defstruct (sre-state (:conc-name sre-))
  code                                  ; simple-vector of integers
  text                                  ; a string, or a vector of octets
  textp                                 ; true for a string
  (end 0 :type fixnum)
  marks                                 ; positions, -1 when unset
  (lastindex -1))

;; A repeat that is open: MIN and MAX, the body, how many times the body
;; has matched, where the last one started, and the enclosing repeat.
(defstruct (sre-repeat (:constructor sre-repeat (min max body count last outer)))
  min max body count last outer)

(declaim (inline sre-char))
(defun sre-char (state i)
  (let ((text (sre-text state)))
    (if (sre-textp state) (char-code (char text i)) (aref text i))))

(defun sre-lower (c)
  (if (< c #x110000) (char-code (char-downcase (code-char c))) c))

(defun sre-upper (c)
  (if (< c #x110000) (char-code (char-upcase (code-char c))) c))

(defun sre-ascii-lower (c) (if (<= 65 c 90) (+ c 32) c))

(defun sre-space-p (c)
  (or (<= 9 c 13) (= c 32)))

(defun sre-unicode-space-p (c)
  (or (<= 9 c 13) (<= 28 c 32) (= c #x85) (= c #xA0) (= c #x1680) (<= #x2000 c #x200A)
      (= c #x2028) (= c #x2029) (= c #x202F) (= c #x205F) (= c #x3000)))

(defun sre-word-p (c)
  (or (<= 48 c 57) (<= 65 c 90) (<= 97 c 122) (= c 95)))

(defun sre-unicode-word-p (c)
  (or (sre-word-p c)
      (and (> c 127) (< c #x110000) (alphanumericp (code-char c)))))

(defun sre-unicode-digit-p (c)
  (or (<= 48 c 57)
      (and (> c 127) (< c #x110000) (digit-char-p (code-char c)) t)))

(defun sre-linebreak-p (c) (= c 10))

(defun sre-unicode-linebreak-p (c)
  (or (<= 10 c 13) (<= 28 c 30) (= c #x85) (= c #x2028) (= c #x2029)))

(defun sre-category (category c)
  (case category
    (0 (<= 48 c 57)) (1 (not (<= 48 c 57)))
    (2 (sre-space-p c)) (3 (not (sre-space-p c)))
    ((4 8) (sre-word-p c)) ((5 9) (not (sre-word-p c)))
    (6 (sre-linebreak-p c)) (7 (not (sre-linebreak-p c)))
    (10 (sre-unicode-digit-p c)) (11 (not (sre-unicode-digit-p c)))
    (12 (sre-unicode-space-p c)) (13 (not (sre-unicode-space-p c)))
    (14 (sre-unicode-word-p c)) (15 (not (sre-unicode-word-p c)))
    (16 (sre-unicode-linebreak-p c)) (17 (not (sre-unicode-linebreak-p c)))
    (t nil)))

(defun sre-charset (code pc c)
  "Whether C is in the set that starts at PC and ends with FAILURE."
  (let ((result t))
    (loop
      (case (svref code pc)
        (0 (return (not result)))                              ; FAILURE
        (16 (when (= c (svref code (1+ pc))) (return result))  ; LITERAL
         (incf pc 2))
        (8 (when (sre-category (svref code (1+ pc)) c) (return result)) ; CATEGORY
         (incf pc 2))
        (9 (when (and (< c 256)                                ; CHARSET: 256 bits
                      (logbitp (logand c 31) (svref code (+ pc 1 (ash c -5)))))
             (return result))
         (incf pc 9))
        (10 (let ((count (svref code (1+ pc))))                ; BIGCHARSET
              (when (< c 65536)
                ;; 256 block numbers, one per byte, then the blocks.
                (let* ((high (ash c -8))
                       (word (svref code (+ pc 2 (ash high -2))))
                       (block (ldb (byte 8 (* 8 (logand high 3))) word))
                       (base (+ pc 2 64 (* block 8))))
                  (when (logbitp (logand c 31) (svref code (+ base (ash (logand c 255) -5))))
                    (return result))))
              (incf pc (+ 2 64 (* count 8)))))
        (22 (when (<= (svref code (1+ pc)) c (svref code (+ pc 2))) (return result)) ; RANGE
         (incf pc 3))
        (42 (let ((lo (svref code (1+ pc))) (hi (svref code (+ pc 2)))) ; RANGE_UNI_IGNORE
              (when (or (<= lo c hi) (<= lo (sre-upper c) hi)) (return result)))
         (incf pc 3))
        (21 (setf result (not result)) (incf pc))              ; NEGATE
        (t (py-error "RuntimeError" "sre: bad set opcode ~D" (svref code pc)))))))

(defun sre-at (state kind pos)
  (let ((end (sre-end state)))
    (flet ((boundary (word-p)
             (and (plusp end)
                  (let ((before (and (plusp pos) (funcall word-p (sre-char state (1- pos)))))
                        (after (and (< pos end) (funcall word-p (sre-char state pos)))))
                    (not (eq (and before t) (and after t)))))))
      (case kind
        ((0 2) (zerop pos))
        (1 (or (zerop pos) (sre-linebreak-p (sre-char state (1- pos)))))
        (5 (or (= pos end) (and (= (1+ pos) end) (sre-linebreak-p (sre-char state pos)))))
        (6 (or (= pos end) (sre-linebreak-p (sre-char state pos))))
        (7 (= pos end))
        ((3 8) (boundary #'sre-word-p))
        ((4 9) (and (plusp end) (not (boundary #'sre-word-p))))
        (10 (boundary #'sre-unicode-word-p))
        (11 (and (plusp end) (not (boundary #'sre-unicode-word-p))))
        (t nil)))))

(defun sre-one (state pc pos)
  "Whether the single-character item at PC matches the character at POS."
  (let* ((code (sre-code state)) (c (sre-char state pos)))
    (case (svref code pc)
      (2 (not (sre-linebreak-p c)))
      (3 t)
      (16 (= c (svref code (1+ pc))))
      (20 (/= c (svref code (1+ pc))))
      (32 (= (sre-ascii-lower c) (svref code (1+ pc))))
      (33 (/= (sre-ascii-lower c) (svref code (1+ pc))))
      (40 (= (sre-lower c) (svref code (1+ pc))))
      (41 (/= (sre-lower c) (svref code (1+ pc))))
      (36 (let ((x (svref code (1+ pc)))) (or (= c x) (= (sre-ascii-lower c) x))))
      (37 (let ((x (svref code (1+ pc)))) (not (or (= c x) (= (sre-ascii-lower c) x)))))
      (8 (sre-category (svref code (1+ pc)) c))
      (13 (sre-charset code (+ pc 2) c))
      (31 (sre-charset code (+ pc 2) (sre-ascii-lower c)))
      (39 (sre-charset code (+ pc 2) (sre-lower c)))
      (35 (or (sre-charset code (+ pc 2) c) (sre-charset code (+ pc 2) (sre-ascii-lower c))
              (sre-charset code (+ pc 2) (char-code (char-upcase (code-char (logand c 127)))))))
      (t (py-error "RuntimeError" "sre: opcode ~D is not a single character" (svref code pc))))))

(defun sre-count (state pc pos limit)
  "How many characters from POS the item at PC matches, at most LIMIT."
  (let* ((end (min (sre-end state) (+ pos limit))) (i pos))
    (loop while (and (< i end) (sre-one state pc i)) do (incf i))
    (- i pos)))

(defun sre-save (state) (cons (copy-seq (sre-marks state)) (sre-lastindex state)))

(defun sre-restore (state saved)
  (replace (sre-marks state) (car saved))
  (setf (sre-lastindex state) (cdr saved)))

(defun sre-group-equal (state group pos fold)
  "The position after the text of GROUP repeated at POS, or NIL."
  (let* ((marks (sre-marks state))
         (start (if (< (1+ (* 2 group)) (length marks)) (svref marks (* 2 group)) -1))
         (stop (if (< (1+ (* 2 group)) (length marks)) (svref marks (1+ (* 2 group))) -1)))
    (when (and (>= start 0) (>= stop start) (<= (+ pos (- stop start)) (sre-end state)))
      (loop for i from start below stop
            for j from pos
            do (unless (= (funcall fold (sre-char state i)) (funcall fold (sre-char state j)))
                 (return-from sre-group-equal nil)))
      (+ pos (- stop start)))))

(defun sre-match (state pc pos repeat k)
  (declare (type fixnum pc pos) (type function k))
  (let ((code (sre-code state)) (end (sre-end state)))
    (declare (type simple-vector code) (type fixnum end))
    (macrolet ((arg (n) `(the fixnum (svref code (+ pc ,n))))
               (advance-if (test width)
                 `(if (and (< pos end) ,test)
                      (progn (incf pos) (incf pc ,width))
                      (return-from sre-match nil))))
      (loop
        (let ((op (svref code pc)))
          (case op
            (0 (return nil))                                   ; FAILURE
            (1 (return (funcall k pos)))                       ; SUCCESS
            (2 (advance-if (not (sre-linebreak-p (sre-char state pos))) 1)) ; ANY
            (3 (advance-if t 1))                               ; ANY_ALL
            (16 (advance-if (= (sre-char state pos) (arg 1)) 2)) ; LITERAL
            (20 (advance-if (/= (sre-char state pos) (arg 1)) 2)) ; NOT_LITERAL
            ((32 33 36 37 40 41 8) (advance-if (sre-one state pc pos) 2))
            ((13 31 35 39)                                     ; IN and its ignore forms
             (if (and (< pos end) (sre-one state pc pos))
                 (progn (incf pos) (setf pc (+ pc 1 (arg 1))))
                 (return nil)))
            (6 (if (sre-at state (arg 1) pos) (incf pc 2) (return nil))) ; AT
            (14 (setf pc (+ pc 1 (arg 1))))                    ; INFO
            (15 (setf pc (+ pc 1 (arg 1))))                    ; JUMP
            (17                                                ; MARK
             (let* ((i (arg 1)) (marks (sre-marks state))
                    (old (svref marks i)) (old-index (sre-lastindex state)))
               (setf (svref marks i) pos)
               (when (oddp i) (setf (sre-lastindex state) (1+ (ash i -1))))
               (return (or (sre-match state (+ pc 2) pos repeat k)
                           (progn (setf (svref marks i) old (sre-lastindex state) old-index) nil)))))
            (7                                                 ; BRANCH
             (let ((p (1+ pc)))
               (loop until (zerop (svref code p))
                     do (when (sre-match state (1+ p) pos repeat k) (return-from sre-match t))
                        (incf p (svref code p)))
               (return nil)))
            ((11 30 34 38)                                     ; GROUPREF and its ignore forms
             (let ((next (sre-group-equal state (arg 1) pos
                                          (case op (11 #'identity) (38 #'sre-lower) (t #'sre-ascii-lower)))))
               (if next (progn (setf pos next) (incf pc 2)) (return nil))))
            (12                                                ; GROUPREF_EXISTS
             (let* ((group (arg 1)) (marks (sre-marks state)))
               (if (and (< (1+ (* 2 group)) (length marks))
                        (>= (svref marks (* 2 group)) 0) (>= (svref marks (1+ (* 2 group))) 0))
                   (incf pc 3)
                   (setf pc (+ pc 1 (arg 2))))))
            ((4 5)                                             ; ASSERT, ASSERT_NOT
             (let* ((back (arg 2)) (start (- pos back)) (saved (sre-save state))
                    (inside (and (>= start 0)
                                 (sre-match state (+ pc 3) start nil (lambda (p) (declare (ignore p)) t)))))
               (cond ((eq (and inside t) (= op 4))
                      (when (= op 5) (sre-restore state saved))
                      (return (or (sre-match state (+ pc 1 (arg 1)) pos repeat k)
                                  (progn (sre-restore state saved) nil))))
                     (t (sre-restore state saved) (return nil)))))
            ((24 26 29)                                        ; single-character repeats
             (let* ((min (arg 2)) (max (arg 3)) (item (+ pc 4)) (tail (+ pc 1 (arg 1))))
               (when (> min (- end pos)) (return nil))
               (case op
                 (24                                           ; REPEAT_ONE: longest first
                  (let ((count (sre-count state item pos max)))
                    (when (< count min) (return nil))
                    ;; When a literal follows, skip counts it cannot follow.
                    (let ((next (and (= (svref code tail) 16) (svref code (1+ tail)))))
                      (loop for n from count downto min
                            do (when (and (or (null next)
                                              (and (< (+ pos n) end) (= (sre-char state (+ pos n)) next)))
                                          (sre-match state tail (+ pos n) repeat k))
                                 (return-from sre-match t))))
                    (return nil)))
                 (26                                           ; MIN_REPEAT_ONE: shortest first
                  (let ((count (if (zerop min) 0 (sre-count state item pos min))))
                    (when (< count min) (return nil))
                    (loop
                      (when (sre-match state tail (+ pos count) repeat k) (return-from sre-match t))
                      (unless (and (or (= max +sre-maxrepeat+) (< count max))
                                   (< (+ pos count) end) (sre-one state item (+ pos count)))
                        (return-from sre-match nil))
                      (incf count))))
                 (t                                            ; POSSESSIVE_REPEAT_ONE
                  (let ((count (sre-count state item pos max)))
                    (when (< count min) (return nil))
                    (incf pos count)
                    (setf pc tail))))))
            (23                                                ; REPEAT: to its UNTIL
             (let ((until (+ pc 1 (arg 1))))
               (return (sre-match state until pos
                                  (sre-repeat (arg 2) (arg 3) (+ pc 4) 0 -1 repeat)
                                  k))))
            ((18 19)                                           ; MAX_UNTIL, MIN_UNTIL
             (let* ((min (sre-repeat-min repeat)) (max (sre-repeat-max repeat))
                    (count (sre-repeat-count repeat)) (body (sre-repeat-body repeat)))
               (flet ((again ()
                        (sre-match state body pos
                                   (sre-repeat min max body (1+ count) pos (sre-repeat-outer repeat))
                                   k))
                      (leave () (sre-match state (1+ pc) pos (sre-repeat-outer repeat) k))
                      (more-p ()
                        ;; A body that matched nothing would match nothing forever.
                        (and (or (= max +sre-maxrepeat+) (< count max))
                             (/= pos (sre-repeat-last repeat)))))
                 (return (cond ((< count min) (again))
                               ((= op 18) (or (and (more-p) (again)) (leave)))
                               (t (or (leave) (and (more-p) (again)))))))))
            (27                                                ; ATOMIC_GROUP
             (let* ((saved (sre-save state)) (after nil))
               (if (sre-match state (+ pc 2) pos nil (lambda (p) (setf after p) t))
                   (return (or (sre-match state (+ pc 1 (arg 1)) after repeat k)
                               (progn (sre-restore state saved) nil)))
                   (return nil))))
            (28                                                ; POSSESSIVE_REPEAT
             (let* ((min (arg 2)) (max (arg 3)) (body (+ pc 4)) (saved (sre-save state))
                    (count 0) (at pos))
               (loop
                 (unless (or (= max +sre-maxrepeat+) (< count max)) (return))
                 (let ((after nil))
                   (unless (sre-match state body at nil (lambda (p) (setf after p) t)) (return))
                   (incf count)
                   (when (and (= after at) (>= count min)) (return))
                   (setf at after)))
               (return (if (< count min)
                           (progn (sre-restore state saved) nil)
                           (or (sre-match state (+ pc 1 (arg 1)) at repeat k)
                               (progn (sre-restore state saved) nil))))))
            (t (py-error "RuntimeError" "sre: unsupported opcode ~D" op))))))))

(defun sre-prefix-literal (code)
  "The first character every match starts with, when the code begins
with a literal after its INFO block. A search skips to it."
  (let ((pc 0))
    (when (= (svref code 0) 14) (setf pc (+ 1 (svref code 1))))
    (and (< (1+ pc) (length code)) (= (svref code pc) 16) (svref code (1+ pc)))))

(defun sre-run (code text start end mode groups)
  "Match CODE against TEXT between START and END. MODE is 0 to match at
START, 1 for a match that must reach END, 2 to search from START on.
Adding 4 refuses an empty match at START itself.
Return NIL, or a tuple: the last group that matched, then the start and
end of group 0 and of each group, -1 for a group that did not take part."
  (let* ((text (native-value text))
         (textp (stringp text))
         (text (cond (textp text)
                     ((typep text '(vector (unsigned-byte 8))) text)
                     (t (type-fail "expected string or bytes-like object, got '~A'" (type-name text)))))
         (state (make-sre-state :code code :text text :textp textp :end end
                                :marks (make-array (* 2 (1+ groups)) :initial-element -1)))
         (marks (sre-marks state))
         (stop -1)
         (advance (logbitp 2 mode))
         (mode (logand mode 3))
         (first (and (= mode 2) (sre-prefix-literal code))))
    (flet ((try (at)
             (fill marks -1)
             (setf (sre-lastindex state) -1)
             (when (sre-match state 0 at nil
                              (lambda (p)
                                (when (and (or (/= mode 1) (= p end))
                                           (not (and advance (= at start) (= p start))))
                                  (setf stop p)
                                  t)))
               (let ((result (make-array (+ 3 (length marks)))))
                 (setf (svref result 0) (sre-lastindex state)
                       (svref result 1) at
                       (svref result 2) stop)
                 (replace result marks :start1 3)
                 result))))
      (if (/= mode 2)
          (and (<= start end) (try start))
          (loop for at from start to end
                do (when (or (null first) (and (< at end) (= (sre-char state at) first)))
                     (let ((result (try at)))
                       (when result (return result)))))))))

(defun define-sre-module ()
  (setf (gethash "_sre_engine" *native-modules*)
        (lambda ()
          (let ((m (make-module "_sre_engine")))
            (define-module-functions m
              ("run" (code text start end mode groups) (sre-run code text start end mode groups))
              ;; The compiler's opcodes are instances of a subclass of int.
              ("code" (items) (map 'simple-vector #'native-value (iterate-list items)))
              ("lower" (c) (sre-lower c))
              ("upper" (c) (sre-upper c))
              ("cased" (c) (bool (or (/= c (sre-lower c)) (/= c (sre-upper c))))))
            m))))
