;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bootstrap FORMAT. Literal controls use the same operation list, supplied
;;; by the front end. No stream writes occur until the whole control succeeds.

(defun %invalid-format (control)
  (%text-op 3 control))

(defun %parse-control (control)
  (%text-op 2 control)
  (unless (stringp control) (%invalid-format control))
  (let ((ops nil) (stack nil) (i 0) (n (length control)))
    (labels ((bad () (%invalid-format control))
             (take ()
               (when (= i n) (bad))
               (prog1 (char control i) (incf i)))
             (begin (kind)
               (let ((op (list kind))) (push op stack) op))
             (end (kind alternate result)
               (let ((op (pop stack)))
                 (unless (and op (or (eq (car op) kind) (eq (car op) alternate))) (bad))
                 (setf (cdr op) (position op ops))
                 result))
             (block-end (ch)
               (unless (eql ch #\>) (bad))
               (end :block nil :end-block)))
      (loop while (< i n) do
        (let ((start i))
          (loop while (and (< i n) (not (eql (char control i) #\~))) do (incf i))
          (when (> i start) (push (subseq control start i) ops)))
        (when (< i n)
          (incf i)
          (let ((ch (take)))
            (push
             (case ch
               (#\~ "~") (#\% (string #\Newline)) (#\& :fresh)
               ((#\A #\a) :a) ((#\S #\s) :s) ((#\D #\d) :d)
               ((#\X #\x) 16)
               (#\@ (case (take)
                      (#\[ (begin :optional))
                      (#\{ (begin :remaining))
                      (#\< (begin :block))
                      (#\: (block-end (take)))
                      (otherwise (bad))))
               (#\: (let ((c (take))) (block-end (if (eql c #\@) (take) c))))
               (#\] (end :optional nil :end))
               (#\{ (begin :iterate))
               (#\} (end :iterate :remaining :repeat))
               (#\( (begin :lower))
               (#\) (end :lower nil :upper-end))
               (#\^ :escape)
               (otherwise
                (let ((base 0))
                  (loop while (digit-char-p ch) do
                    (setf base (+ (* base 10) (digit-char-p ch)))
                    (when (> base 36) (bad))
                    (setf ch (take)))
                  (unless (and (>= base 2) (or (eql ch #\R) (eql ch #\r))) (bad))
                  base)))
             ops))))
      (when stack (bad))
      (nreverse ops))))

(defun %integer-text (value base)
  ;; The runtime accepts both integer representations and returns fresh digits.
  (%bignum-text value base))

(defun %quoted-text (text)
  (let ((out (%open-buffered)))
    (%write-char #\" out)
    (dotimes (i (length text))
      (let ((c (char text i)))
        (when (or (eql c #\") (eql c #\\)) (%write-char #\\ out))
        (%write-char c out)))
    (%write-char #\" out)
    (%get-output-stream-string out)))

(defun %float-significand (m e narrower)
  ;; Search for the shortest decimal that rounds back to M * 2^E.
  ;; Work in quarter ulps. A normal power of two has half the usual
  ;; distance to its predecessor. Even mantissas own both midpoints.
  (let* ((even (evenp m))
         (power (- e 2))
         ;; Estimate the decimal position from an upper binary exponent
         ;; using log10(2) approximated by 78913 / 2^18. For fractional
         ;; spacing we can take all integer digits in one division.
         (scale (if (and (minusp e) (>= power -61)) 0
                    (ash (* (+ e (integer-length m)) 78913) -18)))
         (unit (ash (if (minusp scale) (expt 10 (- scale)) 1) (max 0 power)))
         (den (ash (if (plusp scale) (expt 10 scale) 1) (max 0 (- power))))
         (num (* (* 4 m) unit))
         (lower (if narrower unit (* 2 unit)))
         (upper (* 2 unit))
         (prefix 0))
    (loop
      (multiple-value-bind (q r) (truncate num den)
        (let* ((next (- den r))
               (down (or (< r lower) (and even (= r lower))))
               (up (or (< next upper) (and even (= next upper)))))
          (setf prefix (+ (* prefix 10) q))
          (when (or down up)
            ;; Both candidates fit at a decimal tie. Prefer even.
            (when (and up (or (not down) (< next r) (and (= r next) (oddp prefix))))
              (incf prefix))
            (let* ((digits (%integer-text prefix 10)) (end (length digits)))
              (loop while (and (> end 1) (eql (char digits (1- end)) #\0))
                    do (decf end) (incf scale))
              (return-from %float-significand
                (values (if (= end (length digits)) digits (subseq digits 0 end)) scale))))
          (setf num (* r 10) lower (* lower 10) upper (* upper 10))
          (decf scale))))))

(declaim (special *print-readably*))
(defun %float-text (x wide escape)
  (let* ((hi (if wide (egcl-prim:double-high x) (egcl-prim:single-bits x)))
         (width (if wide 20 23)) (bias (if wide 1023 127))
         (field (ldb (byte (if wide 11 8) width) hi))
         (top (ldb (byte width 0) hi))
         (fraction (if wide (+ (ash top 32) (egcl-prim:double-low x)) top))
         (hidden (if wide 4503599627370496 8388608))
         (m (if (zerop field) fraction (+ hidden fraction)))
         (e (- (max field 1) bias (if wide 52 23)))
         (default-wide (member *read-default-float-format* '(double-float long-float)))
         (marker (if wide (unless default-wide "d") (when default-wide "f")))
         (out (%open-buffered)))
    (when (= field (1+ (* bias 2)))
      (when (and escape *print-readably*)
        (error 'print-not-readable :object x))
      (return-from %float-text
        (concatenate 'string (if wide "#<DOUBLE-FLOAT " "#<SINGLE-FLOAT ")
                     (cond ((plusp fraction) "NaN>")
                           ((logbitp 31 hi) "-Infinity>")
                           (t "+Infinity>")))))
    (when (logbitp 31 hi) (%write-char #\- out))
    (multiple-value-bind (digits scale)
        (if (zerop m) (values "0" 0)
            (%float-significand m e (and (> field 1) (zerop fraction))))
      (let* ((n (length digits)) (point (+ n scale))
             (scientific (or (< point -2) (> point 7)))
             (pos (if scientific 1 point)))
        (if (plusp pos)
            (dotimes (i pos) (%write-char (if (< i n) (char digits i) #\0) out))
            (%write-char #\0 out))
        (%write-char #\. out)
        (loop for i from pos below (max n (1+ pos)) do
          (%write-char (if (and (>= i 0) (< i n)) (char digits i) #\0) out))
        (when (or marker scientific)
          (%send out (or marker "e"))
          (%send out (%integer-text (if scientific (1- point) 0) 10)))))
    (%get-output-stream-string out)))

;;; A namestring prints readably only when it parses back to the same
;;; components. A pathname with only a type, for example, rereads as a
;;; name that starts with a dot.
(defun %reparses-p (text path)
  (let ((back (pathname text)))
    (and (equal (pathname-directory back) (pathname-directory path))
         (equal (pathname-name back) (pathname-name path))
         (equal (pathname-type back) (pathname-type path))
         ;; A namestring without a version parses as :NEWEST.
         (let ((a (pathname-version back)) (b (pathname-version path)))
           (or (equal a b) (and (member a '(nil :newest)) (member b '(nil :newest))))))))

;;; Symbol printing. With escapes, a name is barred when it would not
;;; read back as the same symbol, and a package prefix is added when the
;;; symbol is not accessible in *PACKAGE*.
(declaim (special *print-case* *print-gensym* *print-base* *print-radix*))

(defun %plain-constituent-p (c)
  (not (or (eql c #\Space) (eql c #\Tab) (eql c #\Newline) (eql c #\Return) (eql c #\Page)
           (eql c #\() (eql c #\)) (eql c #\') (eql c #\") (eql c #\;) (eql c #\`)
           (eql c #\,) (eql c #\|) (eql c #\\) (eql c #\:))))

;;; A name that the reader could take as a number in BASE.
(defun %potential-number-p (name base)
  (let ((n (length name)) (digit nil))
    (and (plusp n)
         (loop for i below n
               for c = (char name i)
               always (cond ((digit-char-p c base) (setf digit t))
                            ((find c "+-./^_") t)
                            ((find (char-upcase c) "DEFLS") (plusp i))
                            (t nil)))
         digit
         (not (find (char name (- n 1)) "+-")))))

;;; Letters whose case the reader would change under the readtable case.
(defun %case-escape-p (c mode)
  (case mode
    (:upcase (char/= c (char-upcase c)))
    (:downcase (char/= c (char-downcase c)))
    (otherwise nil)))

(defun %name-needs-bars-p (name base)
  (let ((mode (readtable-case *readtable*)))
    (or (zerop (length name))
        (eql (char name 0) #\#)
        ;; Readable output must also round-trip with a standard readtable.
        ;; Protect case in both package and symbol names when modes differ.
        (and *print-readably* (not (eq mode :upcase))
             (loop for c across name thereis (both-case-p c)))
        (loop for c across name thereis (or (not (%plain-constituent-p c)) (%case-escape-p c mode)))
        (loop for c across name always (eql c #\.))
        (%potential-number-p name base))))

;;; *PRINT-CASE* only changes letters that the reader folds back to
;;; their original case. :INVERT acts on the whole name instead.
(defun %cased-name (name)
  (let ((mode (readtable-case *readtable*)))
    (cond ((or (eq mode :preserve) (eq mode *print-case*)) name)
          ((eq mode :invert)
           (let ((upper nil) (lower nil))
             (loop for c across name do
               (when (upper-case-p c) (setf upper t))
               (when (lower-case-p c) (setf lower t))
               (when (and upper lower) (return-from %cased-name name)))
             (cond (upper (string-downcase name))
                   (lower (string-upcase name))
                   (t name))))
          ((eq *print-case* :downcase) (string-downcase name))
          ((eq *print-case* :upcase) (string-upcase name))
          (t
           (let ((out (copy-seq name)) (start t))
             (dotimes (i (length out))
               (let ((c (char out i)))
                 (cond ((and start (eq mode :downcase)) (setf (char out i) (char-upcase c)))
                       ((and (not start) (eq mode :upcase)) (setf (char out i) (char-downcase c))))
                 (setf start (not (alphanumericp c)))))
             out)))))

(defun %name-text (name escape base)
  (if (and escape (%name-needs-bars-p name base))
      (with-output-to-string (out)
        (write-char #\| out)
        (loop for c across name do
          (when (or (eql c #\|) (eql c #\\)) (write-char #\\ out))
          (write-char c out))
        (write-char #\| out))
      (%cased-name name)))

(defun %symbol-text (symbol escape base)
  (let* ((name (symbol-name symbol)) (home (symbol-package symbol))
         (text (%name-text name escape base)))
    (cond ((not escape) text)
          ((eq home (find-package "KEYWORD")) (concatenate 'string ":" text))
          ((null home) (if (or *print-gensym* *print-readably*) (concatenate 'string "#:" text) text))
          ((multiple-value-bind (found status) (find-symbol name *package*)
             (and status (eq found symbol)))
           text)
          (t (concatenate 'string (%name-text (%package-prefix home) t 10)
                          (if (eq (nth-value 1 (find-symbol name home)) :external) ":" "::")
                          text)))))

;;; *PRINT-RADIX* marks a decimal integer with a trailing point and
;;; every other rational with its #B, #O, #X or #nR prefix.
(defun %radix-text (text base ratio)
  (cond ((and (eql base 10) (not ratio)) (concatenate 'string text "."))
        (t (concatenate 'string
                        (case base (2 "#b") (8 "#o") (16 "#x")
                          (otherwise (concatenate 'string "#" (%integer-text base 10) "r")))
                        text))))

;;; A function prints with its name when it has one. Kept out of line:
;;; %ATOM-TEXT is near the frame home limit.
(defun %function-text (value)
  (let ((name (nth-value 2 (function-lambda-expression value))))
    (if name
        (concatenate 'string "#<FUNCTION " (%object-text name t 10 nil nil) ">")
        "#<FUNCTION>")))

(defun %atom-text (value escape base control &optional radix)
  (cond ((symbolp value) (%symbol-text value escape base))
        ((stringp value) (if escape (%quoted-text value) value))
        ((integerp value)
         (if radix
             (%radix-text (%integer-text value base) base nil)
             (%integer-text value base)))
        ((pathnamep value)
         (let ((text (namestring value)))
           (when (and escape *print-readably* (not (%reparses-p text value)))
             (error 'print-not-readable :object value))
           (if escape (concatenate 'string "#P" (%quoted-text text)) text)))
        ((characterp value)
         (if escape
             (concatenate 'string "#\\"
               ;; Space is graphic. Prefer its name in readable output.
               (let ((code (char-code value)))
                 (cond ((and (= code 32) (not *print-readably*)) (string value))
                       ((typep code '(integer 33 126)) (string value))
                       ((and (> code 160) (graphic-char-p value)) (string value))
                       ((char-name value))
                       (t (concatenate 'string "U" (%integer-text code 16))))))
             (string value)))
        ((typep value 'single-float) (%float-text value nil escape))
        ((typep value 'double-float) (%float-text value t escape))
        ((typep value 'ratio)
         (let ((text (concatenate 'string (%integer-text (numerator value) base) "/"
                                  (%integer-text (denominator value) base))))
           (if radix (%radix-text text base t) text)))
        ((complexp value)
         (concatenate 'string "#C(" (%atom-text (realpart value) escape base control radix) " "
                      (%atom-text (imagpart value) escape base control radix) ")"))
        ((%array-p value)
         ;; #nA followed by the nested rows. Write each of the N list
         ;; levels here, so an empty one prints as () rather than NIL.
         (let ((out (%open)))
           (%send out "#")
           (%send out (%integer-text (array-rank value) 10))
           (%send out "A")
           (labels ((level (x depth)
                      (if (eql depth 0)
                          (%send out (%object-text x escape base control radix))
                          (progn
                            (%send out "(")
                            (do ((tail x (cdr tail))) ((null tail))
                              (level (car tail) (- depth 1))
                              (when (cdr tail) (%send out " ")))
                            (%send out ")")))))
             (level (%md-rows value) (array-rank value)))
           (%get-output-stream-string out)))
        ((bit-vector-p value)
         (let ((out (%open)))
           (%send out "#*")
           (dotimes (i (length value)) (%send out (if (eql (aref value i) 1) "1" "0")))
           (%get-output-stream-string out)))
        ((vectorp value) (%object-text value escape base control radix))
        ;; A user PRINT-OBJECT method on a condition class comes first.
        ((and (%condition-p value) (fboundp '%user-print-method-p)
              (funcall '%user-print-method-p value))
         (%standard-object-text value escape base control radix))
        ;; The built-in presentations below all use #<...>, which has
        ;; no reader syntax. Report the actual object even when nested.
        ((and escape *print-readably*
              (or (hash-table-p value) (packagep value) (%condition-p value)
                  (functionp value) (streamp value)))
         (error 'print-not-readable :object value))
        ((hash-table-p value)
         (concatenate 'string "#<HASH-TABLE :TEST " (%text-op 1 (hash-table-test value) nil)
                      " :COUNT " (%integer-text (hash-table-count value) 10) ">"))
        ((packagep value)
         (concatenate 'string "#<PACKAGE " (%quoted-text (package-name value)) ">"))
        ((%condition-p value)
         (let ((name (%text-op 1 (car (%condition-classes value)) nil)))
           (if escape (concatenate 'string "#<" name ">") (or (%report value) name))))
        ((and (not escape) (%restart-p value)) (%restart-text value))
        ((functionp value) (%function-text value))
        ((streamp value) "#<STREAM>")
        (t (%standard-object-text value escape base control radix))))

;;; A standard object, class, structure or other object the cases above
;;; do not cover: a user's PRINT-OBJECT method if one applies, else
;;; #S(NAME :SLOT VALUE ...) for a structure and #<TYPE [NAME] {ID}>
;;; otherwise. Never the unhandled runtime failure that ended the process.
(defun %standard-object-text (value escape base control radix)
  ;; Called through symbols: units built without the MOP library link
  ;; the printer but have no standard objects or structures to print.
  (unless (fboundp '%object-print-parts) (%invalid-format control))
  (let ((out (%open)))
    ;; A method sees the printer variables PRINC or PRIN1 bound.
    (unless (let ((*print-escape* escape) (*print-readably* (and escape *print-readably*)))
              (funcall '%run-user-print value out))
      (let ((parts (funcall '%object-print-parts value)))
        (if (eq (car parts) :structure)
            (progn
              (%send out "#S(")
              (%send out (%object-text (second parts) escape base control radix))
              (dolist (slot (third parts))
                (%send out " :")
                (%send out (%name-text (symbol-name (car slot)) escape base))
                (%send out " ")
                (%send out (%object-text (cdr slot) escape base control radix)))
              (%send out ")"))
            (progn
              (when *print-readably* (error 'print-not-readable :object value))
              (%send out "#<")
              (%send out (if (second parts) (%object-text (second parts) nil base control radix) "OBJECT"))
              (when (third parts)
                (%send out " ")
                (%send out (%object-text (third parts) escape base control radix)))
              (when (fourth parts)
                (%send out " {")
                (%send out (%integer-text (fourth parts) 16))
                (%send out "}"))
              (%send out ">")))))
    (%get-output-stream-string out)))

(declaim (special *print-circle* *print-level* *print-length* *print-array*))

;;; A structure printed as #S(...) is a container: *PRINT-LEVEL* cuts it to
;;; #, and each slot name and value counts as one *PRINT-LENGTH* element
;;; (CLHS 22.1.3.12, #796). Returns (NAME . SLOTS) or NIL.
(defun %printable-structure (v)
  (and (not (or (numberp v) (symbolp v) (characterp v) (stringp v) (functionp v)))
       (fboundp '%structure-print-parts)
       (funcall '%structure-print-parts v)))

;;; Arrays of rank other than one need the vector library, so the printer
;;; reaches its accessors through their symbols: a unit linked without it
;;; has no such arrays.

;;; Objects that *PRINT-CIRCLE* can label when they are reached twice.
(defun %labellable-p (v)
  (or (consp v) (vectorp v) (%array-p v) (and (symbolp v) (null (symbol-package v)))))

(defun %container-vector-p (v)
  (and (vectorp v) (not (stringp v)) (not (bit-vector-p v))))

;;; Count the references to every labellable object. Children are walked
;;; only on the first visit, so cycles terminate.
(defun %reference-counts (value)
  ;; Count only what the printer will reach: lists and vectors up to
  ;; *PRINT-LENGTH* elements, nothing below *PRINT-LEVEL*. A cycle or
  ;; shared tail the printer cuts off gets no label (#794). Entries are
  ;; (OBJECT DEPTH); the conses of one list share its depth.
  (let ((counts (make-hash-table :test 'eq)) (stack (list (list value 0)))
        (level (and (not *print-readably*) *print-level*))
        (length (and (not *print-readably*) *print-length*)))
    (loop while stack do
      (let* ((entry (pop stack)) (v (first entry)) (depth (second entry)))
        (when (%labellable-p v)
          (let ((n (gethash v counts 0)))
            (setf (gethash v counts) (1+ n))
            (when (and (eq n 0) (not (and level (>= depth level))))
              (cond ((consp v)
                     (let ((tail v) (i 0))
                       (loop
                         (push (list (car tail) (1+ depth)) stack)
                         (setf i (1+ i) tail (cdr tail))
                         (cond ((not (consp tail))
                                (push (list tail (1+ depth)) stack)
                                (return))
                               ((and length (>= i length)) (return))
                               (t
                                ;; A tail is referenced like any other cons.
                                (let ((m (gethash tail counts 0)))
                                  (setf (gethash tail counts) (1+ m))
                                  (unless (eq m 0) (return))))))))
                    ((%container-vector-p v)
                     (dotimes (i (if length (min length (length v)) (length v)))
                       (push (list (aref v i) (1+ depth)) stack)))
                    ;; Library code sees only rank-one arrays: use the storage.
                    ((%array-p v)
                     (let ((storage (funcall '%md-storage v)))
                       (dotimes (i (length storage))
                         (push (list (aref storage i) (1+ depth)) stack))))))))))
    counts))

;;; Print conses and vectors with an explicit stack, so deep nesting
;;; cannot exhaust the native stack. Under *PRINT-CIRCLE* an object
;;; reached twice prints as #n= the first time and #n# afterwards.
;;; Otherwise ancestors stay active until both edges are visited:
;;; shared structure is legal, but a back edge is an unprintable cycle.
;;; A container at depth *PRINT-LEVEL* or deeper prints as #, and only
;;; the first *PRINT-LENGTH* elements of each one print, then "...".
;;; Steps are (KIND OBJECT DEPTH COUNT): DEPTH is the nesting of OBJECT's
;;; container and COUNT the elements already printed from it. An array of
;;; rank other than one prints as #nA with one (:ROW STORAGE DEPTH COUNT AXIS
;;; START DIMENSIONS) step per row over its row-major storage; the array and
;;; its first row share a level, as in SBCL, and each further row adds one.
;;; Inside a pretty-printing logical block the outermost block's reference
;;; counts and labels are shared by every nested print, so #n= and #n#
;;; agree across them; *%PP-LEVEL* is that block's nesting.
(defvar *%circle-counts* nil)
(defvar *%circle-labels* nil)
(defvar *%circle-next* nil)
(defvar *%pp-level* 0)

;;; Library initial values may not exist in a standalone unit: read these
;;; with defaults, or reporting the unbound variable would recurse here.
(defun %circle-counts () (and (boundp '*%circle-counts*) *%circle-counts*))
(defun %circle-labels () (and (boundp '*%circle-labels*) *%circle-labels*))
(defun %circle-next () (and (boundp '*%circle-next*) *%circle-next*))
(defun %pp-level () (if (boundp '*%pp-level*) *%pp-level* 0))

(defun %object-text (value escape base control &optional radix)
  ;; Integer conversion produces fresh digits and cannot encounter a cycle.
  (when (integerp value)
    (return-from %object-text (%atom-text value escape base control radix)))
  (let* ((counts (and *print-circle* (or (%circle-counts) (%reference-counts value))))
         (level (and (not *print-readably*) *print-level*))
         (length (and (not *print-readably*) *print-length*))
         (assigned (or (and *print-circle* (%circle-labels)) (make-hash-table :test 'eq)))
         (next (or (and *print-circle* (%circle-next)) (list 0)))
         (active (make-hash-table :test 'eq))
         (out (%open)) (stack (list (list :value value (%pp-level) 0))))
    (flet ((shared-p (v) (and counts (> (gethash v counts 0) 1)))
           (enter (v)
             (unless counts
               (when (gethash v active)
                 (error "Circular structure cannot print without *PRINT-CIRCLE*"))
               (setf (gethash v active) t)
               (push (list :leave v 0 0) stack)))
           (full-p (n) (and length (>= n length))))
      (loop while stack do
        (let* ((step (pop stack)) (kind (first step)) (v (second step))
               (depth (third step)) (n (fourth step)))
          (case kind
            (:leave (remhash v active))
            (:text (%send out v))
            (:tail
             (cond ((null v) (%send out ")"))
                   ((and (consp v) (not (shared-p v)))
                    (%send out " ")
                    (if (full-p n)
                        (%send out "...)")
                        (progn
                          (enter v)
                          (push (list :tail (cdr v) depth (1+ n)) stack)
                          (push (list :value (car v) depth 0) stack))))
                   (t (%send out " . ")
                      (push (list :text ")" 0 0) stack)
                      (push (list :value v depth 0) stack))))
            (:row
             (let* ((axis (fifth step)) (start (sixth step)) (dims (seventh step))
                    (inner (nthcdr (1+ axis) dims)))
               (cond ((eq n (nth axis dims)) (%send out ")"))
                     (t
                      (unless (eq n 0) (%send out " "))
                      (if (full-p n)
                          (%send out "...)")
                          (progn
                            (push (list :row v depth (1+ n) axis start dims) stack)
                            (if (null inner)
                                (push (list :value (aref v (+ start n)) depth 0) stack)
                                (let ((stride 1))
                                  (dolist (d inner) (setf stride (* stride d)))
                                  (if (and level (>= depth level))
                                      (%send out "#")
                                      (progn
                                        (%send out "(")
                                        (push (list :row v (1+ depth) 0 (1+ axis) (+ start (* n stride)) dims)
                                              stack)))))))))))
            (:slots
             (cond ((null v) (%send out ")"))
                   ((full-p n) (%send out " ...)"))
                   (t
                    (%send out " :")
                    (%send out (%name-text (symbol-name (car (car v))) escape base))
                    (%send out " ")
                    (push (list :slots (cdr v) depth (1+ n)) stack)
                    (push (list :value (cdr (car v)) depth 0) stack))))
            (:element
             (cond ((eq n (length v)) (%send out ")"))
                   (t
                    (unless (eq n 0) (%send out " "))
                    (if (full-p n)
                        (%send out "...)")
                        (progn
                          (push (list :element v depth (1+ n)) stack)
                          (push (list :value (aref v n) depth 0) stack))))))
            (otherwise
             (let* ((label (gethash v assigned))
                   (struct (and (not (consp v)) (not (vectorp v)) (not (%array-p v))
                                (%printable-structure v)))
                   (container (or (consp v) (%container-vector-p v) (%array-p v) struct)))
               (cond
                 (label (%send out "#") (%send out (%integer-text label 10)) (%send out "#"))
                 (t
                  ;; A shared object is labelled even when it prints as #.
                  (when (shared-p v)
                    (setf (car next) (+ (car next) 1))
                    (setf (gethash v assigned) (car next))
                    (%send out "#") (%send out (%integer-text (car next) 10)) (%send out "="))
                  (cond ((and container level (>= depth level)) (%send out "#"))
                        ((and (not *print-array*) (not *print-readably*)
                              (or (and (vectorp v) (not (stringp v))) (%array-p v)))
                         (%send out (%unreadable-array-text v)))
                        ((consp v)
                         (enter v)
                         (%send out "(")
                         (if (full-p 0)
                             (%send out "...)")
                             (progn
                               (push (list :tail (cdr v) (1+ depth) 1) stack)
                               (push (list :value (car v) (1+ depth) 0) stack))))
                        ((%container-vector-p v)
                         (enter v)
                         (%send out "#(")
                         (push (list :element v (1+ depth) 0) stack))
                        (struct
                         (%send out "#S(")
                         (%send out (%object-text (car struct) escape base control radix))
                         (push (list :slots (cdr struct) (1+ depth) 0) stack))
                        ((%array-p v)
                         (enter v)
                         (let ((dims (funcall '%md-dimensions v)) (storage (funcall '%md-storage v)))
                           ;; #nA carries neither a specialized element
                           ;; type nor dimensions following an empty axis.
                           (when (and *print-readably*
                                      (or (not (eq (array-element-type v) t))
                                          (cdr (member 0 dims))))
                             (error 'print-not-readable :object v))
                           (%send out "#")
                           (%send out (%integer-text (length dims) 10))
                           (%send out "A")
                           (if (null dims)
                               (push (list :value (aref storage 0) (1+ depth) 0) stack)
                               (progn
                                 (%send out "(")
                                 (push (list :row storage (1+ depth) 0 0 0 dims) stack)))))
                        (t (%send out (%atom-text v escape base control radix))))))))))))
    (%get-output-stream-string out)))

;;; *PRINT-ARRAY* NIL: an array prints as #<TYPE {ID}>, like SBCL.
(defun %unreadable-array-text (array)
  (let ((out (%open)) (*print-array* t))
    (%send out "#<")
    (%send out (%object-text (type-of array) t 10 nil))
    (when (fboundp '%identity-hash)
      (%send out " {")
      (%send out (%integer-text (funcall '%identity-hash array) 16))
      (%send out "}"))
    (%send out ">")
    (%get-output-stream-string out)))

(defun %plan-text (op value control)
  ;; Plain ~F has no width, rounding, scaling or explicit plus sign.
  ;; Leave the parameterized cases to the directive interpreter.
  (when (eq op :f)
    (let ((x (%fmt-float-arg value)))
      (unless x (return-from %plan-text (%object-text value nil 10 control)))
      (multiple-value-bind (digits point sign) (%fmt-float-digits x)
        (return-from %plan-text
          (%fmt-shortest-fixed digits point (if (minusp sign) "-" ""))))))
  (when (and (or (eq op :d) (typep op 'fixnum)) (integerp value))
    (return-from %plan-text (%integer-text value (if (eq op :d) 10 op))))
  ;; ~D and explicit radices never print a radix marker.
  (%object-text value (eq op :s)
                (cond ((typep op 'fixnum) op) ((eq op :d) 10) (t *print-base*))
                control (and *print-radix* (member op '(:s :a)) t)))

(defun %send-plan-pieces (dest pieces size)
  ;; Plans produce whole strings. Copy them directly into the final
  ;; result in reverse order, then dispatch to the destination once.
  (let ((result (make-string size)))
    (dolist (piece pieces)
      (let ((n (length piece)))
        (decf size n)
        (%copy-into-buffer result size piece 0 n)))
    (%send dest result)))

(defun %render-plan (dest plan args control)
  (let ((pieces nil) (size 0) (frames nil) (lower 0) (mid (%mid-line dest)))
    (labels ((bad () (%invalid-format control))
             (take ()
               (unless args (bad))
               (unless (consp args) (error 'type-error :datum args :expected-type 'list))
               (pop args))
             (emit (text)
               (when (plusp (length text))
                 (let ((piece (if (plusp lower) (string-downcase text) text)))
                   (push piece pieces)
                   (incf size (length piece)))
                 (setf mid (not (eql (char text (1- (length text))) #\Newline))))))
      (loop while plan do
        (let* ((op (pop plan)) (kind (if (consp op) (car op) op)))
          (case kind
            (:integer
             (let* ((value (take)) (base (second op)) (width (third op))
                    (integer (integerp value))
                    (text (if integer (%integer-text value base)
                              (let ((*print-base* base) (*print-radix* nil))
                                (%object-text value nil base control)))))
               (when (and integer (< (length text) width))
                 (emit (make-string (- width (length text)) :initial-element (fourth op))))
               (emit text)))
            (:fresh (when mid (emit (string #\Newline))))
            (:lower (incf lower))
            (:upper-end (decf lower))
            (:optional
             (unless (consp args) (bad))
             (unless (car args)
               (pop args)
               (setf plan (nthcdr (1+ (cdr op)) plan))))
            (:end nil)
            ((:iterate :remaining :block)
             (let ((inner (if (eq kind :iterate) (take) args))
                   (after (nthcdr (1+ (cdr op)) plan)))
               (unless (listp inner) (error 'type-error :datum inner :expected-type 'list))
               (if (and (null inner) (not (eq kind :block)))
                   (setf plan after)
                   (progn
                     (push (vector plan after (when (eq kind :iterate) args)
                                   lower inner 1 1) frames)
                     (setf args inner)))))
            ((:escape :repeat :end-block)
             (unless (and (eq kind :escape) args)
               (unless frames (return-from %render-plan (%send-plan-pieces dest pieces size)))
               (let ((frame (car frames)))
                 (setf lower (aref frame 3))
                 (if (and (eq kind :repeat) args)
                     (progn
                       ;; Brent's checkpoint also catches zero consumption.
                       (when (eq args (aref frame 4)) (bad))
                       (decf (aref frame 6))
                       (when (zerop (aref frame 6))
                         (setf (aref frame 4) args
                               (aref frame 5) (* 2 (aref frame 5))
                               (aref frame 6) (aref frame 5)))
                       (setf plan (aref frame 0)))
                     (progn (pop frames)
                            (setf plan (aref frame 1) args (aref frame 2)))))))
            (otherwise
             (if (stringp op) (emit op)
                 (emit (%plan-text op (take) control)))))))
      (%send-plan-pieces dest pieces size))))

(defun %check-format-destination (destination)
  ;; A single conversion cannot request a fresh line. Preserve the
  ;; early closed-stream error and the callbacks on indirect streams.
  (when destination
    (if (%output-p destination)
        (when (%output-closed destination)
          (error 'stream-error :stream destination))
        (%mid-line destination))))

(declaim (special *print-pretty* *%fmt-origin*))
(defun %format-one (destination value op prefix suffix)
  ;; Resolve the destination before printing, as in %RENDER-PLAN.
  ;; A constant control string can still select a dynamic pretty
  ;; printer. Lay it out after both the destination and literal prefix.
  (%check-format-destination destination)
  (when (and (member op '(:a :s)) *print-pretty*)
    (let ((function (%pp-dispatch-function value)))
      (when function
        (let* ((out (%fmt-buffer)) (*%fmt-origin* (cons out destination)))
          (when prefix (%fmt-write out prefix))
          (%pp-dispatch-into out value (eq op :s) out function)
          (when suffix (%fmt-write out suffix))
          (return-from %format-one (%send destination (coerce out 'simple-string)))))))
  (let ((text (%plan-text op value nil)))
    (unless (or prefix suffix) (return-from %format-one (%send destination text)))
    (let* ((start (if prefix (length prefix) 0))
           (end (+ start (length text)))
           (result (make-string (+ end (if suffix (length suffix) 0)))))
      (when prefix (%copy-into-buffer result 0 prefix 0 start))
      (%copy-into-buffer result start text 0 (length text))
      (when suffix (%copy-into-buffer result end suffix 0 (length suffix)))
      (%send destination result))))

(defun %run-fresh-plan (destination control plan &rest args)
  ;; Pretty streams are also %OUTPUTs. Only a private buffer can
  ;; decide line breaks without involving another stream or its layout.
  (cond ((and destination
              (not (and (%output-p destination) (null (%output-target destination)))))
         (%format-control destination control args))
        ;; Fold a leading fresh line into the single conversion's prefix.
        ;; Both pieces are still sent together after successful printing.
        ((and args (eq (car plan) :fresh) (member (second plan) '(:a :s :d :f))
              (null (cddr plan)))
         (%format-one destination (car args) (second plan)
                      (when (%mid-line destination) (string #\Newline)) nil))
        (t (%render-plan destination plan args control))))

(defun %run-plan (destination plan &rest args)
  ;; A single conversion already supplies fresh text. Resolve the
  ;; destination before printing, as in the multi-operation renderer.
  (if (and args plan (null (cdr plan)) (member (car plan) '(:d :f :a :s)))
      (%format-one destination (car args) (car plan) nil nil)
      (%render-plan destination plan args nil)))

(defun %format (destination control &rest args)
  (if (functionp control)
      (let ((stream (if destination destination (make-string-output-stream))))
        (apply control stream args)
        (if destination nil (get-output-stream-string stream)))
      (%format-control destination control args)))
