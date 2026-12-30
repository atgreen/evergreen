;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Each bucket holds NIL or a global slot offset. Entry pages contain
;;; 256 records of four traced slots (hash, key, value, next). Bucket
;;; pages contain 1024 heads. Both pages and directories are simple
;;; vectors of T. Growth reuses full entry pages and rebuilds bucket pages.
(defstruct (%table (:constructor %new-table (test capacity buckets entries lookup)) (:copier nil))
  test capacity buckets entries (count 0) free shared symbol-miss weakness synchronized
  ;; Odd while a locked writer changes a synchronized table. Readers
  ;; retry when it is odd or has changed across their probe.
  (version 0)
  ;; Test, weakness and synchronization are fixed at creation.
  lookup
  ;; Keep caller hints for the accessors. The directory doubles at full
  ;; capacity, independently of these hints (CLHS MAKE-HASH-TABLE).
  (rehash-size 1.5) (rehash-threshold 1.0))

;;; A :SYNCHRONIZED table serializes every operation while other threads
;;; run, as in SBCL. The runtime keys the recursive lock by the table's
;;; identity. Waiters park on the team event count.
(defun %table-locked-p (table)
  (and (%table-synchronized table) (%thread-op :busy)))

(defun %call-with-lock (key fn)
  ;; A recursive runtime lock keyed by KEY's identity. Callers take it
  ;; only while other threads run.
  (loop
    (let ((seen (%thread-op :events)))
      (when (%thread-op :try-lock key t) (return))
      (%thread-op :wait seen)))
  (unwind-protect (funcall fn)
    (%thread-op :unlock key)))

(defun %call-with-table-lock (table fn) (%call-with-lock table fn))

(defun %designator-helper (table fn)
  ;; This EQUAL table also contains compound names, but only an EQ
  ;; key can match a symbol. Avoid general hash and test dispatch.
  (let* ((index (logand (%key-hash fn) (- (%table-capacity table) 1)))
         (heads (svref (%table-buckets table) (ash index -10)))
         (pages (%table-entries table))
         (entry (if heads (svref heads (logand index 1023)))))
    (loop while entry do
      (let ((page (svref pages (ash entry -10))) (at (logand entry 1023)))
        (when (eq fn (svref page (+ at 1)))
          (return-from %designator-helper (svref page (+ at 2))))
        (setf entry (svref page (+ at 3)))))))

(defun %cache-designator (state fn ticket)
  (unless ticket
    (let ((entries (make-array 25 :initial-element nil)))
      (setf (svref entries 24) 0
            ticket (cons nil entries)
            (car state) ticket)))
  (let ((helper (%designator-helper (cdr state) fn)) (entries (cdr ticket)))
    ;; Twelve keys, twelve helper overrides and a replacement cursor.
    ;; Ordinary functions always come from the current linkage cell.
    (when fn
      (unless helper (setf (car ticket) fn))
      (let ((i (svref entries 24)))
        (setf (svref entries i) nil
              (svref entries (+ i 12)) helper
              (svref entries i) fn
              (svref entries 24) (if (= i 11) 0 (1+ i)))))
    helper))

(defun %lookup-designator (state fn ticket)
  (unless (symbolp fn) (return-from %lookup-designator fn))
  (or (%cache-designator state fn ticket)
      (%callable-binding fn) (error 'undefined-function :name fn)))

;; FDEFINITION needs the actual binding. Reuse the session's helper
;; overrides and negative lookups, leaving the live cell to the caller.
(defun %named-helper (table fn)
  (let* ((state (or (%table-symbol-miss table)
                    (setf (%table-symbol-miss table) (cons nil table))))
         (ticket (car state)))
    (when (and ticket (eq table (cdr state)))
      (when (eq (car ticket) fn) (return-from %named-helper nil))
      (let ((entries (cdr ticket)))
        (dotimes (i 12)
          (when (eq fn (svref entries i))
            (return-from %named-helper (svref entries (+ i 12)))))))
    (if (eq table (cdr state))
        (%cache-designator state fn ticket)
        (gethash fn table))))

(defun %designator-resolver (table)
  ;; Keep exactly one capture for the checked SYMBOL-CELL 14 probe.
  (let ((state (or (%table-symbol-miss table)
                   (setf (%table-symbol-miss table) (cons nil table)))))
    (lambda (fn)
      (let ((ticket (car state)))
        (or (and ticket fn
                 (or (and (eq fn (car ticket)) (%callable-binding fn))
                     (let ((entries (cdr ticket)))
                       (loop for i below 12
                             when (eq fn (svref entries i))
                               return (or (svref entries (+ i 12)) (%callable-binding fn))))))
            (%lookup-designator state fn ticket))))))

(defun %forward-designators (table successor)
  ;; A released COMPILE-FILE session: its resolvers read SUCCESSOR now.
  (let ((state (%table-symbol-miss table)))
    (when state (setf (car state) nil (cdr state) successor))))

(defun %retire-designators (table)
  ;; In-flight lookups may finish writing the old ticket. Only the
  ;; current ticket can be reached through the session's resolver.
  (when (%table-symbol-miss table)
    (setf (car (%table-symbol-miss table)) nil)))

(defun %copy-slots (slots)
  (let ((out (make-array (length slots))))
    (dotimes (i (length slots) out)
      (setf (svref out i) (svref slots i)))))

(defun %copy-table-directory (pages)
  (let ((out (make-array (length pages) :initial-element nil)))
    (dotimes (i (length pages) out)
      (let ((page (svref pages i)))
        (when page (setf (svref out i) (%copy-slots page)))))))

(defun %copy-compiler-table (table)
  ;; Both sides may keep writing, including during nested COMPILE-FILE.
  ;; A stale shared flag costs one copy when the last owner writes.
  (let ((copy (%new-table (%table-test table) (%table-capacity table)
                          (%table-buckets table) (%table-entries table)
                          (%table-lookup table))))
    (setf (%table-rehash-size copy) (%table-rehash-size table)
          (%table-rehash-threshold copy) (%table-rehash-threshold table)
          (%table-count copy) (%table-count table)
          (%table-free copy) (%table-free table)
          (%table-shared table) t (%table-shared copy) t)
    copy))

(defun %detach-table (table)
  ;; Preserve slot offsets, including bucket chains and the free list.
  ;; Allocate both copies before publishing either one.
  (let ((buckets (%copy-table-directory (%table-buckets table)))
        (entries (%copy-table-directory (%table-entries table))))
    (setf (%table-buckets table) buckets (%table-entries table) entries
          (%table-shared table) nil)))

(defun %directory (words)
  (make-array (ash (+ words 1023) -10) :initial-element nil))

(defun %page (directory index size)
  (let ((i (ash index -10)))
    (or (svref directory i)
        (setf (svref directory i)
              (make-array (if (typep size '(integer 0 1024)) size 1024)
                          :initial-element nil)))))

(defun %entry-directory (size)
  (let ((n (+ size size))) (%directory (+ n n))))

(defun %hash-table-weakness (table)
  (unless (%table-p table) (error 'type-error :datum table :expected-type 'hash-table))
  (%table-weakness table))

(defun %make-hash-table (&key (test 'eql) (size 8) weakness synchronized
                              (rehash-size 1.5 size-p) (rehash-threshold 1.0 threshold-p))
  (when (functionp test)
    (dolist (name '(eq eql equal equalp))
      (when (eq test (symbol-function name))
        (setf test name)
        (return))))
  (when size-p
    (unless (or (and (integerp rehash-size) (plusp rehash-size))
                (and (floatp rehash-size) (> rehash-size 1)))
      (error 'type-error :datum rehash-size :expected-type '(or (integer 1 *) (float (1.0) *)))))
  (when threshold-p
    (unless (and (realp rehash-threshold) (<= 0 rehash-threshold 1))
      (error 'type-error :datum rehash-threshold :expected-type '(real 0 1))))
  (unless (member weakness '(nil :key :value :key-and-value))
    (error 'type-error :datum weakness :expected-type '(member nil :key :value :key-and-value)))
  (%require (member test '(eq eql equal equalp)))
  (%require (typep size '(integer 0 2147483648)))
  (let ((capacity 8))
    (loop while (typep (- size capacity) '(integer 1 2147483648))
          do (setf capacity (+ capacity capacity)))
    ;; A synchronized table can acquire other readers after construction.
    ;; Keep its dynamic thread check even when the creator runs alone.
    (let* ((lookup (cond (synchronized #'%gethash-synchronized)
                         ((or weakness (eq test 'equal) (eq test 'equalp)) #'%gethash-unlocked)
                         (t #'%gethash-simple)))
           (table (%new-table test capacity (%directory capacity) (%entry-directory capacity)
                              lookup)))
      (when size-p (setf (%table-rehash-size table) rehash-size))
      (when threshold-p (setf (%table-rehash-threshold table) rehash-threshold))
      (when weakness (setf (%table-weakness table) weakness))
      (when synchronized (setf (%table-synchronized table) t))
      table)))

(defun %eql (a b)
  (if (%same-number-or-object a b) t nil))

(defun %equal-string-blocks (a b n)
  (let ((start 0))
    (loop while (< start n) do
      (let* ((left (- n start)) (count (if (< left 4096) left 4096))
             (result (and (> n 4096) (egcl-prim:equal-characters a start b start count))))
        ;; A different character width or an array view needs CHAR.
        (if result
            (unless (eq result 1) (return-from %equal-string-blocks nil))
            (dotimes (i count)
              (let ((at (+ start i)))
                (unless (eq (char a at) (char b at)) (return-from %equal-string-blocks nil)))))
        (incf start count)))
    t))

(defun %equal (a b)
  (let ((same t))
    (loop while (if same (if (eq a b) nil (if (consp a) (consp b)))) do
      (progn
        (setf same (%equal (car a) (car b)))
        (setf a (cdr a))
        (setf b (cdr b))))
    (when same
      (cond ((eq a b) t)
            ((stringp a)
             (when (stringp b)
               (let ((n (length a)))
                 (when (eq n (length b))
                   (let ((result (egcl-prim:equal-characters a 0 b 0 n)))
                     (if result (eq result 1) (%equal-string-blocks a b n)))))))
            ;; Distinct symbols and packages compare by identity.
            ((or (symbolp a) (packagep a)) nil)
            ;; Only structured objects can be pathnames.
            ((%atomic-key-p a) (%eql a b))
            ((bit-vector-p a)
             (and (bit-vector-p b) (= (length a) (length b))
                  (loop for i below (length a) always (eq (aref a i) (aref b i)))))
            (t (or (%eql a b) (%equal-pathnames a b)))))))

;;; Keys that EQUAL compares as EQL and that are never pathnames.
(defun %atomic-key-p (x)
  (or (typep x 'fixnum) (symbolp x) (characterp x) (numberp x)))

;;; Pathnames are EQUAL when their components are (CLHS EQUAL). The
;;; pathname library is reached through its symbols, so units without it
;;; still link; without it there are no pathnames to compare.
(defun %equal-pathnames (a b)
  (let ((pathnamep (find-symbol "PATHNAMEP" "COMMON-LISP")))
    (and pathnamep (fboundp pathnamep)
         (funcall pathnamep a) (funcall pathnamep b)
         (let ((part (lambda (name x) (funcall (find-symbol name "COMMON-LISP") x))))
           (and (every (lambda (name) (equal (funcall part name a) (funcall part name b)))
                       '("PATHNAME-HOST" "PATHNAME-DEVICE" "PATHNAME-DIRECTORY"
                         "PATHNAME-NAME" "PATHNAME-TYPE"))
                ;; On Unix, an omitted version and :NEWEST denote the
                ;; same file. Logical namestrings can distinguish them.
                (let ((x (funcall part "PATHNAME-VERSION" a))
                      (y (funcall part "PATHNAME-VERSION" b)))
                  (or (equal x y)
                      (and (eq (funcall part "PATHNAME-HOST" a) :unspecific)
                           (member x '(nil :newest)) (member y '(nil :newest)))))))
         t)))

(defun %mix (a b)
  (let* ((x (+ a a)) (y (+ x x)) (z (+ y y)))
    (logand (+ (+ z a) b) 4294967295)))

(defun %equal-hash (key depth)
  (if (consp key)
      (if (eq depth 0) 17
          (%mix (%equal-hash (car key) (- depth 1))
                (%equal-hash (cdr key) (- depth 1))))
      (if (stringp key)
          ;; Keep this in sync with HASH-CHARACTERS. A multiplier larger
          ;; than the ASCII alphabet avoids adjacent digit collisions
          ;; such as "19" and "20" under the old multiplier of nine.
          (let* ((n (length key)) (encoded (egcl-prim:hash-characters key n))
                 (hash (logand n 4294967295)))
            (when encoded (return-from %equal-hash (- encoded 1)))
            (dotimes (i n hash)
              (setf hash (logand (+ (* hash 137) (char-code (char key i))) 4294967295))))
          ;; Package documentation keys contain both a package and a symbol.
          ;; Hash them without consulting the registry that owns the table.
          (cond ((or (%atomic-key-p key) (packagep key)) (%key-hash key))
                ((bit-vector-p key)
                 (let ((hash (length key)))
                   (dotimes (i (length key) hash)
                     (setf hash (%mix hash (aref key i))))))
                ;; EQUAL pathnames hash alike, by their namestrings.
                (t (let ((pathnamep (find-symbol "PATHNAMEP" "COMMON-LISP")))
                     (if (and pathnamep (fboundp pathnamep) (funcall pathnamep key))
                         (%equal-hash (funcall (find-symbol "NAMESTRING" "COMMON-LISP") key) depth)
                         (%key-hash key))))))))

;;; Numbers that are = hash alike, as EQUALP compares them: a float as its
;;; exact rational (CLHS 12.1.4.1), a ratio by its parts, a complex with a
;;; zero imaginary part as its real part. The number library is reached
;;; through symbols, so units without it still link.
(defun %number-equalp-hash (x)
  (cond ((typep x 'fixnum) (%key-hash x))
        ((not (fboundp 'rational)) (%key-hash x))
        ((complexp x)
         (let ((re (funcall 'realpart x)) (im (funcall 'imagpart x)))
           (if (funcall 'zerop im)
               (%number-equalp-hash re)
               (%mix (%number-equalp-hash re) (%number-equalp-hash im)))))
        ((floatp x) (%number-equalp-hash (funcall 'rational x)))
        ((integerp x) (%key-hash (funcall 'logand x most-positive-fixnum)))
        (t (%mix (%number-equalp-hash (funcall 'numerator x))
                 (%number-equalp-hash (funcall 'denominator x))))))

(defun %equalp-hash (key depth)
  (cond ((zerop depth) 17)
        ((numberp key) (%number-equalp-hash key))
        ((characterp key) (char-code (char-upcase key)))
        ((symbolp key) (%key-hash key))
        ;; EQUALP pathnames hash alike, by their namestrings.
        ((let ((pathnamep (find-symbol "PATHNAMEP" "COMMON-LISP")))
           (and pathnamep (fboundp pathnamep) (funcall pathnamep key)))
         (%equalp-hash (funcall (find-symbol "NAMESTRING" "COMMON-LISP") key) depth))
        ;; Table equality ignores insertion order and storage identity.
        ((%table-p key) (%table-count key))
        ((consp key) (%mix (%equalp-hash (car key) (1- depth))
                           (%equalp-hash (cdr key) (1- depth))))
        ;; Compare the same dimensions and flat elements as %EQUALP.
        ;; Adjustability and displacement are irrelevant.
        ((%array-p key)
         (%mix (%equalp-hash (%md-dimensions key) (1- depth))
               (%equalp-hash (%md-storage key) (1- depth))))
        ;; Strings and vectors of characters can be EQUALP.
        ((vectorp key)
         (let ((hash (length key)))
           (dotimes (i (min 4 (length key)) hash)
             (setf hash (%mix hash (%equalp-hash (aref key (- (length key) i 1))
                                                 (1- depth)))))))
        ;; Keep the MOP optional just as in %EQUALP. Bound the work
        ;; even for wide structures and self-referential slots.
        (t (let* ((reader (find-symbol "STRUCTURE-PARTS" "EGCL-MOP"))
                  (parts (and reader (fboundp reader) (funcall reader key 4))))
             (if parts (%equalp-hash parts (1- depth)) (%key-hash key))))))

;;; The identity hash as a function, for libraries that cannot assume
;;; the hash key operation is linked. Stable when a young object moves.
(defun %identity-hash (object) (%key-hash object))

(defun %hash (table key)
  (case (%table-test table)
    (equal (%equal-hash key 6))
    (equalp (%equalp-hash key 6))
    (otherwise (%key-hash key))))

(defun %same-key (test a b)
  (if (eq test 'eq) (eq a b)
      (if (eq test 'eql) (%eql a b)
          (if (eq test 'equal) (%equal a b) (equalp a b)))))

;; A weak slot holds an opaque token. Immediates and pinned objects
;; (including NIL) use a tagged strong box so NIL never means "dead".
(defun %weak-box (value)
  (or (egcl-prim:weak-reference (cons nil nil) value) (cons t value)))

(defun %weak-read (box)
  (if (car box) (values (cdr box) t)
      (let ((value (egcl-prim:weak-reference box)))
        (values value value))))

(defun %weak-entry (mode page at)
  (let ((key (svref page (+ at 1))) (value (svref page (+ at 2))))
    (multiple-value-bind (k live) (if (eq mode :value) (values key t) (%weak-read key))
      (when live
        (multiple-value-bind (v alive) (if (eq mode :key) (values value t) (%weak-read value))
          (when alive (values t k v)))))))

;; Sweep without hashing dead keys. While enumerating, root each returned
;; element immediately, since building a snapshot can itself trigger GC.
(defun %weak-scan (table collect keys)
  (let ((buckets (%table-buckets table)) (entries (%table-entries table))
        (mode (%table-weakness table)) (out nil))
    (dotimes (i (length buckets))
      (let ((heads (svref buckets i)))
        (when heads
          (dotimes (j (length heads))
            (let ((links heads) (slot j) (entry (svref heads j)))
              (loop while entry do
                (let* ((page (svref entries (ash entry -10))) (at (logand entry 1023))
                       (next (svref page (+ at 3))))
                  (multiple-value-bind (alive key value) (%weak-entry mode page at)
                    (if alive
                        (progn (when collect
                                 (if (eq keys :pairs)
                                     (progn (push key out) (push value out))
                                     (push (if keys key value) out)))
                               (setf links page slot (+ at 3)))
                        (setf (svref links slot) next
                              (svref page at) nil (svref page (+ at 1)) nil
                              (svref page (+ at 2)) nil
                              (svref page (+ at 3)) (%table-free table)
                              (%table-free table) entry
                              (%table-count table) (- (%table-count table) 1))))
                  (setf entry next))))))))
    (when collect (coerce (nreverse out) 'vector))))

(defmacro %do-bucket ((entry page at candidate table hash) body)
  ;; Walk a chain without allocating a closure. The caller chooses which
  ;; values to return and whether to keep track of the preceding entry.
  `(let* ((index (logand ,hash (- (%table-capacity ,table) 1)))
          (heads (svref (%table-buckets ,table) (ash index -10)))
          (pages (%table-entries ,table))
          (,entry (if heads (svref heads (logand index 1023)))))
     (loop while ,entry do
       (let* ((,page (svref pages (ash ,entry -10))) (,at (logand ,entry 1023))
              (,candidate (svref ,page (+ ,at 1))))
         ,body
         (setf ,entry (svref ,page (+ ,at 3)))))))

(defmacro %strong-match (key candidate hash page at table)
  `(or (eq ,key ,candidate)
       (and (eq ,hash (svref ,page ,at))
            (%same-key (%table-test ,table) ,key ,candidate))))

(defun %find-entry (table key hash)
  (let ((previous nil))
    (%do-bucket (entry page at candidate table hash)
      (progn
        (if (%table-weakness table)
            (multiple-value-bind (live k v) (%weak-entry (%table-weakness table) page at)
              (when (and live (%same-key (%table-test table) key k))
                (return-from %find-entry (values page entry previous v))))
            (when (%strong-match key candidate hash page at table)
              (return-from %find-entry (values page entry previous))))
        (setf previous entry)))
    (values nil nil previous)))

(defun %gethash (key table &optional default)
  (funcall (%table-lookup table) key table default))

(defmacro %probe-strong (name key table hash default)
  `(progn
     (%do-bucket (entry page at candidate ,table ,hash)
       (when (%strong-match ,key candidate ,hash page at ,table)
         (return-from ,name (values (svref page (+ at 2)) t))))
     (values ,default nil)))

(defun %gethash-simple (key table default)
  ;; Strong, unsynchronized EQ and EQL share the primitive hash.
  (let ((hash (%key-hash key)))
    (%probe-strong %gethash-simple key table hash default)))

(defun %gethash-synchronized (key table default)
  ;; The seqlock relies on x86-64 load and store ordering. Elsewhere
  ;; readers take the lock until Lisp can issue barriers.
  (if (%thread-op :busy)
      #+x86-64 (%gethash-optimistic key table default)
      #-x86-64 (%gethash-locked key table default)
      (%gethash-unlocked key table default)))

;;; Lock-free read of a synchronized table while other threads run, as a
;;; seqlock: accept a probe only if the version was even and unchanged
;;; across it. On x86-64 loads are not reordered with loads, nor stores
;;; with stores, so the writer's version stores bracket its changes.
;;; Weak tables, and readers that keep losing to writers, take the lock.
(defun %gethash-optimistic (key table default)
  (if (%table-weakness table)
      (%gethash-locked key table default)
      (let ((hash (%hash table key)))
        (dotimes (i 64)
          (let ((before (%table-version table)))
            (when (evenp before)
              (multiple-value-bind (value found complete) (%probe table key hash)
                (when (and complete (eq before (%table-version table)))
                  (return-from %gethash-optimistic
                    (if found (values value t) (values default nil))))))))
        (%gethash-locked key table default))))

;;; Find KEY without trusting the table to stay consistent: check every
;;; index before use and bound the chain walk. The third value is NIL if
;;; the probe saw an inconsistent table and must be retried.
(defun %probe (table key hash)
  (let ((capacity (%table-capacity table))
        (buckets (%table-buckets table))
        (pages (%table-entries table))
        (test (%table-test table)))
    (unless (and (typep capacity 'fixnum) (> capacity 0)
                 (simple-vector-p buckets) (simple-vector-p pages))
      (return-from %probe (values nil nil nil)))
    (let* ((index (logand hash (- capacity 1)))
           (row (ash index -10)))
      (unless (< row (length buckets)) (return-from %probe (values nil nil nil)))
      (let ((heads (svref buckets row)) (column (logand index 1023)) (steps 0) (entry nil))
        (when heads
          (unless (and (simple-vector-p heads) (< column (length heads)))
            (return-from %probe (values nil nil nil)))
          (setf entry (svref heads column)))
        (loop while entry do
          (unless (and (typep entry 'fixnum) (>= entry 0) (< (ash entry -10) (length pages)))
            (return-from %probe (values nil nil nil)))
          (let ((page (svref pages (ash entry -10))) (at (logand entry 1023)))
            (unless (and (simple-vector-p page) (< (+ at 3) (length page)))
              (return-from %probe (values nil nil nil)))
            (let ((candidate (svref page (+ at 1))))
              (when (or (eq key candidate)
                        (and (eq hash (svref page at)) (%same-key test key candidate)))
                (return-from %probe (values (svref page (+ at 2)) t t)))
              (setf entry (svref page (+ at 3)))
              (when (> (setf steps (+ steps 1)) (+ capacity 1))
                (return-from %probe (values nil nil nil))))))
        (values nil nil t)))))

;;; Bracket a locked change to a synchronized table for optimistic readers.
(defun %call-changing-table (table fn)
  (setf (%table-version table) (+ (%table-version table) 1))
  (unwind-protect (funcall fn)
    (setf (%table-version table) (+ (%table-version table) 1))))

;;; Keep closures out of the unlocked paths, which allocate none.
(defun %gethash-locked (key table default)
  (%call-with-table-lock table (lambda () (%gethash-unlocked key table default))))

(defun %gethash-unlocked (key table default)
  (let ((hash (%hash table key)))
    ;; Return the value retained by the weak probe while testing the key.
    (when (%table-weakness table)
      (multiple-value-bind (page entry previous value) (%find-entry table key hash)
        (declare (ignore entry previous))
        (return-from %gethash-unlocked (if page (values value t) (values default nil)))))
    (%probe-strong %gethash-unlocked key table hash default)))

(defun %grow (table)
  ;; All slots are occupied. Keep full pages and copy just the directory.
  (let* ((size (%table-capacity table)) (capacity (+ size size))
         (old (%table-entries table)) (entries (%entry-directory capacity))
         (buckets (%directory capacity)))
    (if (typep size '(integer 0 255))
        (let* ((src (svref old 0)) (n (length src)) (out (%page entries 0 (+ n n))))
          (dotimes (i n) (setf (svref out i) (svref src i))))
        (dotimes (i (length old)) (setf (svref entries i) (svref old i))))
    ;; Allocate before changing any links shared with the old table.
    ;; Grow only full tables, so the new head pages can be dense.
    (dotimes (i (length buckets))
      (setf (svref buckets i)
            (make-array (if (typep capacity '(integer 0 1024)) capacity 1024)
                        :initial-element nil)))
    (let ((old-heads (%table-buckets table)))
      (dotimes (i (length old-heads))
        (let ((heads (svref old-heads i)))
          (when heads
            (dotimes (j (length heads))
              (let ((entry (svref heads j)))
                (loop while entry do
                  (let* ((page (svref entries (ash entry -10)))
                         (at (logand entry 1023)) (next (svref page (+ at 3)))
                         (index (logand (svref page at) (- capacity 1)))
                         (out (svref buckets (ash index -10))) (k (logand index 1023)))
                    (setf (svref page (+ at 3)) (svref out k)
                          (svref out k) entry entry next)))))))))
    (setf (%table-entries table) entries (%table-buckets table) buckets
          (%table-capacity table) capacity)))

(defun %put (key table default value)
  (if (and (%table-synchronized table) (%thread-op :busy))
      (%put-locked key table default value)
      (%put-unlocked key table default value)))

(defun %put-locked (key table default value)
  (%call-with-table-lock table (lambda () (%call-changing-table table (lambda () (%put-unlocked key table default value))))))

(defun %put-unlocked (key table default value)
  (declare (ignore default))
  (when (and (%table-weakness table) (eq (%table-count table) (%table-capacity table)))
    (%weak-scan table nil nil))
  (let ((hash (%hash table key)))
    (multiple-value-bind (current entry) (%find-entry table key hash)
      ;; COMPILE-FILE replaces CONSTANTP in every helper snapshot.
      ;; The first replacement changes just one page and no chains.
      ;; On another write detach fully to avoid repeated page copies.
      (when (%table-shared table)
        (if (and current (eq (%table-shared table) t))
            (let* ((pages (%copy-slots (%table-entries table)))
                   (page (%copy-slots current)))
              (setf (svref pages (ash entry -10)) page
                    (%table-entries table) pages
                    (%table-shared table) :partial
                    current page))
            (progn
              (%detach-table table)
              (when current
                (setf current (svref (%table-entries table) (ash entry -10)))))))
      (let* ((mode (%table-weakness table))
             (stored (if (and mode (not (eq mode :key))) (%weak-box value) value))
             (stored-key (if (and mode (not (eq mode :value))) (%weak-box key) key)))
        (if current
          (progn
            (when mode (setf (svref current (+ (logand entry 1023) 1)) stored-key))
            (setf (svref current (+ (logand entry 1023) 2)) stored))
          (let* ((count (%table-count table)) (old (%table-capacity table))
                 (size (if (eq count old) (%grow table) old))
                 (index (logand hash (- size 1))) (j (logand index 1023))
                 (heads (%page (%table-buckets table) index size))
                 (free (%table-free table)) (n (+ count count))
                 (offset (if free free (+ n n))) (at (logand offset 1023))
                 (twice (+ size size))
                 (page (%page (%table-entries table) offset (+ twice twice))))
            (if free (setf (%table-free table) (svref page (+ at 3))))
            (setf (svref page at) hash
                  (svref page (+ at 1)) stored-key
                  (svref page (+ at 2)) stored
                  (svref page (+ at 3)) (svref heads j)
                  (svref heads j) offset
                  (%table-count table) (+ count 1)))))
      (when (symbolp key) (%retire-designators table)))
    value))

(defun %fill-literal-table (table objects edges)
  ;; NIL objects selects inline unsigned words. Otherwise EMG1 has
  ;; allocated all shells and checked the edge indices. Keys
  ;; must be strictly increasing fixnums, so every insertion is new
  ;; and all four tests use %KEY-HASH. Values may point back to TABLE.
  (when (%table-shared table) (%detach-table table))
  (let* ((size (%table-capacity table)) (mask (- size 1))
         (buckets (%table-buckets table)) (entries (%table-entries table))
         (words (+ size size)) (limit (length edges)) (previous nil)
         (page nil))
    (%require (and (eq 0 (%table-count table)) (null (%table-free table))
                   (<= limit words) (evenp limit)))
    (loop for j from 0 below limit by 2 do
      (let* ((word (aref edges j)) (key (if objects (aref objects word) word)))
        (unless (and (typep key 'fixnum) (or (not previous) (< previous key)))
          (error "Invalid literal hash key order"))
        (let* ((hash (%key-hash key)) (index (logand hash mask))
               (heads (%page buckets index size)) (slot (logand index 1023))
               (offset (+ j j)) (at (logand offset 1023)))
          (when (eq at 0) (setf page (%page entries offset (+ words words))))
          (setf (svref page at) hash
                (svref page (+ at 1)) key
                (svref page (+ at 2)) (let ((v (aref edges (+ j 1))))
                                       (if objects (aref objects v) v))
                (svref page (+ at 3)) (svref heads slot)
                (svref heads slot) offset
                previous key))))
    (setf (%table-count table) (ash limit -1))))

(defun %remhash (key table)
  (if (%table-locked-p table)
      (%remhash-locked key table)
      (%remhash-unlocked key table)))

(defun %remhash-locked (key table)
  (%call-with-table-lock table (lambda () (%call-changing-table table (lambda () (%remhash-unlocked key table))))))

(defun %remhash-unlocked (key table)
  (when (%table-shared table) (%detach-table table))
  (let ((hash (%hash table key)) (entries (%table-entries table)))
    (multiple-value-bind (page entry previous) (%find-entry table key hash)
      (if page
          (let* ((at (logand entry 1023))
                 (next (svref page (+ at 3))))
            (if previous
                (setf (svref (svref entries (ash previous -10))
                            (+ (logand previous 1023) 3)) next)
                (let ((index (logand hash (- (%table-capacity table) 1))))
                  (setf (svref (svref (%table-buckets table) (ash index -10))
                              (logand index 1023)) next)))
            (setf (svref page at) nil
                  (svref page (+ at 1)) nil
                  (svref page (+ at 2)) nil
                  (svref page (+ at 3)) (%table-free table)
                  (%table-free table) entry
                  (%table-count table) (- (%table-count table) 1))
            (when (symbolp key) (%retire-designators table))
            t)))))

(defun %table-values (table &optional keys)
  (if (%table-locked-p table)
      (%table-values-locked table keys)
      (%table-values-unlocked table keys)))

(defun %table-values-locked (table &optional keys)
  (%call-with-table-lock table (lambda () (%table-values-unlocked table keys))))

(defun %table-values-unlocked (table &optional keys)
  (when (%table-weakness table) (return-from %table-values-unlocked (%weak-scan table t keys)))
  (let ((buckets (%table-buckets table)) (entries (%table-entries table))
        (offset (if keys 1 2))
        (result (make-array (%table-count table))) (index 0))
    (dotimes (i (length buckets) result)
      (let ((heads (svref buckets i)))
        (when heads
          (dotimes (j (length heads))
            (let ((entry (svref heads j)))
              (loop while entry do
                (let ((page (svref entries (ash entry -10))) (at (logand entry 1023)))
                  (setf (svref result index) (svref page (+ at offset)))
                  (setf index (+ index 1) entry (svref page (+ at 3))))))))))))

(defun %table-pairs (table)
  ;; One pass collects every key and its value as a fresh list
  ;; K1 V1 K2 V2 ..., so an iteration needs no lookup per entry.
  (if (%table-locked-p table)
      (%call-with-table-lock table (lambda () (%table-pairs-unlocked table)))
      (%table-pairs-unlocked table)))

(defun %table-pairs-unlocked (table)
  (when (%table-weakness table)
    (return-from %table-pairs-unlocked
      (coerce (%weak-scan table t :pairs) 'list)))
  (let ((buckets (%table-buckets table)) (entries (%table-entries table)) (result nil))
    (dotimes (i (length buckets) (nreverse result))
      (let ((heads (svref buckets i)))
        (when heads
          (dotimes (j (length heads))
            (let ((entry (svref heads j)))
              (loop while entry do
                (let ((page (svref entries (ash entry -10))) (at (logand entry 1023)))
                  (push (svref page (+ at 1)) result)
                  (push (svref page (+ at 2)) result)
                  (setf entry (svref page (+ at 3))))))))))))

(defun %hash-table-count (table)
  (if (%table-locked-p table)
      (%hash-table-count-locked table)
      (%hash-table-count-unlocked table)))

(defun %hash-table-count-locked (table)
  (%call-with-table-lock table (lambda () (%hash-table-count-unlocked table))))

(defun %hash-table-count-unlocked (table)
  (when (%table-weakness table) (%weak-scan table nil nil))
  (%table-count table))
(defun %checked-table (table)
  (unless (%table-p table)
    (error 'type-error :datum table :expected-type 'hash-table))
  table)

(defun %hash-table-size (table) (%table-capacity (%checked-table table)))
(defun %hash-table-test (table) (%table-test (%checked-table table)))
(defun %hash-table-rehash-size (table) (%table-rehash-size (%checked-table table)))
(defun %hash-table-rehash-threshold (table) (%table-rehash-threshold (%checked-table table)))
(defun %hash-table-p (obj) (%table-p obj))
(defun %clrhash (table)
  (if (%table-locked-p table)
      (%clrhash-locked table)
      (%clrhash-unlocked table)))

(defun %clrhash-locked (table)
  (%call-with-table-lock table (lambda () (%call-changing-table table (lambda () (%clrhash-unlocked table))))))

(defun %clrhash-unlocked (table)
  (%retire-designators table)
  (let ((buckets (%table-buckets table)) (entries (%table-entries table)))
    (if (%table-shared table)
        (let ((size (%table-capacity table)))
          (setf (%table-buckets table) (%directory size)
                (%table-entries table) (%entry-directory size)
                (%table-shared table) nil))
        (progn
          (dotimes (i (length buckets)) (setf (svref buckets i) nil))
          (dotimes (i (length entries)) (setf (svref entries i) nil))))
    (setf (%table-free table) nil (%table-count table) 0)
    table))

;;; SXHASH also covers similar objects in different images. Keep symbol
;;; identity hashes in EQUAL tables, and use the stable name here.
(defun %similar-hash (object depth)
  (cond ((consp object)
         (if (zerop depth) 17
             (%mix (%similar-hash (car object) (1- depth))
                   (%similar-hash (cdr object) (1- depth)))))
        ((symbolp object) (%equal-hash (symbol-name object) depth))
        ((complexp object)
         (%mix (%similar-hash (realpart object) depth)
               (%similar-hash (imagpart object) depth)))
        ;; Ignore the sign of zero without comparing a NaN numerically.
        ((and (typep object 'single-float)
              (zerop (logand (egcl-prim:single-bits object) #x7fffffff)))
         (%key-hash 0))
        ((and (typep object 'double-float)
              (zerop (logand (egcl-prim:double-high object) #x7fffffff))
              (zerop (egcl-prim:double-low object)))
         (%key-hash 0))
        (t (%equal-hash object depth))))

(defun %sxhash (object) (logand (%similar-hash object 4) 4611686018427387903))
