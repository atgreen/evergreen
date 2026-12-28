;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; WebAssembly assembler. Load after template.lisp.
;;;
;;; Templates branch to labels in any direction, as on the other ports.
;;; WASM-ASSEMBLE then nests the code: a forward branch leaves a block and
;;; a backward one restarts a loop. A branch into the middle of a loop
;;; sets $KEY and goes through the loop's header, which dispatches on it.
(in-package #:egcl.abi)

(defconstant +wasm-locals+ 21)

(defstruct (wasm-code (:include body-code))
  (frame 0)
  ;; Open :WHEN and :IF forms. No label may be bound inside one.
  (nest 0)
  ;; Control items in reverse order: (KIND POSITION . DETAILS), either
  ;; (:LABEL P NAME), (:BRANCH P NAME NEST OPCODE), (:MARK P) or
  ;; (:RESUME P), which stands for a (:SITE P NAME NEST N) for each resume
  ;; point N. The operand stack is empty at every mark and label.
  (items nil)
  ;; Labels of the resume points, last first.
  (sites nil)
  (locals +wasm-locals+)
  ;; T2 keeps an operation's homes elsewhere for a while. Each row is
  ;; (HOME . LOCATION). See WASM-LOCATION.
  (reads nil) (writes nil)
  ;; Where a T2 comparison goes if an operand is not a fixnum.
  (miss nil)
  ;; New names for the labels of a second copy of the operations.
  (names nil))

(defmacro wasm (c &body forms)
  "Emit FORMS. An operand is a local, an integer or a nested form."
  ;; Hosts link few functions into a macro of the compiler's own source,
  ;; and not recursive ones, so everything is in here. CASE needs none.
  (labels ((local (name)
             ;; Parameters 0 to 8, then the locals every body declares.
             ;; $BASE is SP-16, where a call links its frame, so every
             ;; offset from it is positive. FP is $BASE+16+frame.
             (case name
               ($exec 0) ($callable 1) ($count 2)
               ($a0 3) ($a1 4) ($a2 5) ($a3 6) ($a4 7) ($a5 8)
               ($base 9) ($val 10) ($rhs 11) ($index 12) ($t1 13) ($t2 14)
               ($t3 15) ($callee 16) ($n 17) ($key 18) ($landing 19)
               ($polls 20)))
           (operator (name)
             (case name
               (:i32-eqz #x45) (:i32-and #x71) (:i32-or #x72)
               (:eqz #x50) (:eq #x51) (:ne #x52) (:lt-s #x53) (:lt-u #x54)
               (:gt-s #x55) (:gt-u #x56) (:le-s #x57) (:le-u #x58)
               (:ge-s #x59) (:ge-u #x5a)
               (:add #x7c) (:sub #x7d) (:mul #x7e) (:and #x83) (:or #x84)
               (:xor #x85) (:shl #x86) (:shr-s #x87) (:shr-u #x88)
               (:wrap #xa7) (:extend-u #xad) (:extend32-s #xc4)
               (:f32-add #x92) (:f32-mul #x94) (:f32-bits #xbc) (:bits-f32 #xbe)))
           (memory (name)
             ;; Opcode and alignment hint.
             (case name
               (:load '(#x29 3)) (:load8 '(#x31 0)) (:load16-s '(#x32 1))
               (:load16 '(#x33 1)) (:load32 '(#x35 2)) (:store '(#x37 3))
               (:store8 '(#x3c 0)) (:store16 '(#x3d 1)) (:store32 '(#x3e 2))))
           (emit (form)
             (flet ((all (forms) (loop for f in forms collect (emit f))))
               (cond
                 ((local form) `(octets-2 ,c #x20 ,(local form)))
                 ;; A number, or the name of a Lisp constant or variable.
                 ((atom form) `(wasm-const ,c ,form))
                 (t
                  (destructuring-bind (op &rest args) form
                    (let ((operator (operator op))
                          (memory (memory op)))
                      (cond
                        (operator `(progn ,@(all args) (octets ,c ,operator)))
                        (memory
                         (destructuring-bind (base offset &optional value) args
                           `(progn ,(emit base) ,@(when value (all (list value)))
                                   (octets-2 ,c ,(first memory) ,(second memory))
                                   (wasm-uleb ,c ,offset))))
                        (t
                         (case op
                           (:const `(wasm-const ,c ,(first args)))
                           (:i32 `(progn (octets ,c #x41) (wasm-sleb ,c ,(first args))))
                           ;; Any Lisp that emits code itself.
                           (:lisp `(progn ,@args))
                           (:set `(progn ,(emit (second args))
                                         (octets-2 ,c #x21 ,(local (first args)))))
                           (:tee `(progn ,(emit (second args))
                                         (octets-2 ,c #x22 ,(local (first args)))))
                           (:drop `(progn ,@(all args) (octets ,c #x1a)))
                           (:home `(wasm-home ,c ,(first args)))
                           (:set-home `(progn (wasm-begin-store ,c ,(first args))
                                              ,(emit (second args))
                                              (wasm-end-store ,c ,(first args))))
                           (:frame-pointer (emit `(:add $base (:const (+ 16 (wasm-code-frame ,c))))))
                           (:nil (emit '(:load $exec +exec-nil+)))
                           (:nonzero `(progn ,@(all args) (octets-3 ,c #x42 0 #x52)))
                           ;; Any bit of a constant mask.
                           (:test (emit `(:nonzero (:and ,@args))))
                           (:tag= (emit `(:eq (:and ,(first args) 15) (:const ,(second args)))))
                           (:tag/= (emit `(:ne (:and ,(first args) 15) (:const ,(second args)))))
                           ;; A function in the execution, passed it as first argument.
                           (:helper `(progn (octets-2 ,c #x20 0) ,@(all (cddr args))
                                            (octets-3 ,c #x20 0 #x29) (octets ,c 3)
                                            (wasm-uleb ,c ,(first args))
                                            (octets-3 ,c #x11 ,(second args) 0)))
                           (:pc `(progn (octets-3 ,c #x23 0 #x42)
                                        (reference-wasm ,c 3 ,(first args))
                                        (octets ,c #x7c)))
                           (:window `(progn (octets-3 ,c #x23 0 #x29) (octets ,c 3)
                                            (reference-wasm ,c ,(first args) ,(second args))))
                           (:label `(wasm-label ,c ,(first args)))
                           (:br `(progn (wasm-mark ,c) (wasm-branch ,c ,(first args) #x0c)))
                           (:br-if `(progn (wasm-mark ,c) ,(emit (second args))
                                           (wasm-branch ,c ,(first args) #x0d)))
                           (:when `(progn (wasm-mark ,c) ,(emit (first args))
                                          (wasm-open ,c) ,@(all (rest args)) (wasm-close ,c)))
                           (:if `(progn (wasm-mark ,c) ,(emit (first args))
                                        (wasm-open ,c) ,@(all (second args))
                                        (octets ,c #x05) ,@(all (third args)) (wasm-close ,c)))
                           (:return `(progn ,@(all args) (octets ,c #x0f)))
                           (:select `(progn ,@(all args) (octets ,c #x1b)))
                           (t (error "Unknown WebAssembly form ~S" op))))))))))))
    `(progn ,@(loop for form in forms collect (emit form)))))

(defun wasm-uleb (c n)
  (check-type n (unsigned-byte 32))
  (loop (let ((low (logand n 127)))
          (setf n (ash n -7))
          (when (zerop n) (octets c low) (return))
          (octets c (logior 128 low)))))

(defun wasm-sleb (c n)
  (check-type n (signed-byte 64))
  (loop (let ((low (logand n 127)))
          (setf n (ash n -7))
          (when (or (and (zerop n) (not (logbitp 6 low)))
                    (and (eql n -1) (logbitp 6 low)))
            (octets c low)
            (return))
          (octets c (logior 128 low)))))

(defun wasm-const (c n) (octets c #x42) (wasm-sleb c n))

(defun reference-wasm (c kind target)
  ;; A LEB128 field that the loader fills with a window offset. Five
  ;; octets always hold it, whatever its value.
  (push (list (pc c) kind target) (body-code-fixups c))
  (octets-5 c 128 128 128 128 0))

(defun wasm-home-offset (c home)
  (assert (< -1 (* 8 home) (wasm-code-frame c)))
  (- (+ 8 (wasm-code-frame c)) (* 8 home)))

;;; T2 locations: (:SLOT HOME), (:REG N), (:SCRATCH) or (:IMMEDIATE N), a
;;; fixnum's value. The driver turns spills into slots. Registers 1 to 6
;;; are the argument parameters and the rest follow the usual locals.
(defun wasm-register (location)
  (case (first location)
    (:scratch 14)                                       ; $T2
    (:reg (let ((n (second location))) (+ n (if (<= n 6) 2 14))))))

(defun wasm-load-slot (c home)
  (octets-4 c #x20 9 #x29 3)                            ; $BASE, i64.load
  (wasm-uleb c (wasm-home-offset c home)))

(defun wasm-load-location (c location)
  (let ((local (wasm-register location)))
    (cond (local (octets-2 c #x20 local))
          ((eq (first location) :immediate) (wasm-const c (* 2 (second location))))
          (t (wasm-load-slot c (second location))))))

(defun wasm-begin-location (c location)
  ;; A store takes its address first.
  (unless (wasm-register location) (octets-2 c #x20 9)))
(defun wasm-end-location (c location)
  (let ((local (wasm-register location)))
    (cond (local (octets-2 c #x21 local))
          (t (octets-2 c #x37 3)
             (wasm-uleb c (wasm-home-offset c (second location)))))))

(defun wasm-move (c to from)
  (unless (equal to from)
    (wasm-begin-location c to)
    (wasm-load-location c from)
    (wasm-end-location c to)))

(defun wasm-home (c home)
  (let ((row (and (wasm-code-reads c) (assoc home (wasm-code-reads c)))))
    (if row (wasm-load-location c (cdr row)) (wasm-load-slot c home))))
(defun wasm-written-location (c home)
  (or (and (wasm-code-writes c) (cdr (assoc home (wasm-code-writes c)))) (list :slot home)))
(defun wasm-begin-store (c home) (wasm-begin-location c (wasm-written-location c home)))
(defun wasm-end-store (c home) (wasm-end-location c (wasm-written-location c home)))

;;; Control items.

(defun wasm-item (c kind &rest details)
  (push (list* kind (pc c) details) (wasm-code-items c)))
(defun wasm-mark (c) (when (zerop (wasm-code-nest c)) (wasm-item c :mark)))
(defun wasm-label (c name)
  (assert (zerop (wasm-code-nest c)))
  (wasm-item c :label (wasm-name c name)))
(defun wasm-branch (c name opcode)
  (wasm-item c :branch (wasm-name c name) (wasm-code-nest c) opcode))
(defun wasm-jump (c name) (wasm-mark c) (wasm-branch c name #x0c))
(defun wasm-name (c name)
  (or (and (wasm-code-names c) (gethash name (wasm-code-names c))) name))
(defun wasm-resume (c)
  "Branch to resume point $A1."
  (wasm-item c :resume (wasm-code-nest c)))
(defun wasm-resume-point (c)
  (let ((label (fresh-label)))
    (push label (wasm-code-sites c))
    (wasm-label c label)))
(defun wasm-expand-resume (c)
  "The control items in order, with each branch to a resume point."
  (coerce (loop for item in (reverse (wasm-code-items c))
                if (eq (first item) :resume)
                  append (loop for name in (reverse (wasm-code-sites c)) for n from 0
                               collect (list :site (second item) name (third item) n))
                else collect item)
          'simple-vector))
(defun wasm-referenced-p (c name)
  (find-if (lambda (item) (and (eq (first item) :branch) (eq (third item) name)))
           (wasm-code-items c)))
(defun wasm-open (c) (octets-2 c #x04 #x40) (incf (wasm-code-nest c)))
(defun wasm-close (c)
  (octets c #x0b)
  (decf (wasm-code-nest c))
  (wasm-mark c))

(defstruct (wasm-scope (:constructor make-wasm-scope (loop-p label start end)))
  ;; Coordinates order the scopes: item I spans 2I to 2I+1.
  loop-p label start end (height 0))

(defun wasm-loops (items labels)
  "Loop scopes by ascending header, widened until none overlap in part."
  (let ((ends (make-hash-table)) (loops nil) (count (length items)) (after nil))
    ;; A branch inside a conditional leaves the loop after its end.
    (loop for i from (1- count) downto 0 for (kind nil name nest) = (svref items i) do
      (case kind
        (:mark (setf after i))
        (:branch
         (let ((target (or (gethash name labels) (error "Undefined label ~S" name)))
               (exit (if (zerop nest) i after)))
           (when (<= target i)
             (setf (gethash target ends) (max exit (gethash target ends 0))))))))
    (maphash (lambda (header end)
               (push (make-wasm-scope t header (* 2 header) (1+ (* 2 end))) loops))
             ends)
    (setf loops (sort (coerce loops 'vector) #'< :key #'wasm-scope-start))
    (loop for i from (- (length loops) 2) downto 0 for outer = (svref loops i) do
      (loop for j from (1+ i) below (length loops) for inner = (svref loops j)
            while (< (wasm-scope-start inner) (wasm-scope-end outer))
            do (setf (wasm-scope-end outer)
                     (max (wasm-scope-end outer) (wasm-scope-end inner)))))
    loops))

(defun wasm-scopes (items labels loops)
  "Return every scope, a table of branch routes and a table of dispatches.
A route is (SCOPE . KEY). A dispatch lists (KEY SCOPE . LAST-P) for a loop."
  (let ((blocks (make-hash-table)) (routes (make-hash-table))
        (dispatches (make-hash-table)) (heads (make-hash-table)) (anchor 0))
    (loop for s across loops do (setf (gethash (wasm-scope-label s) heads) s))
    (labels ((entry (from to)
               ;; The outermost loop that holds TO beyond its header, not FROM.
               (let ((low 0) (high (length loops)))
                 (loop while (< low high) do
                   (let ((middle (ash (+ low high) -1)))
                     (if (<= (wasm-scope-label (svref loops middle)) from)
                         (setf low (1+ middle))
                         (setf high middle))))
                 (loop for i from low below (length loops) for s = (svref loops i)
                       while (< (wasm-scope-label s) to)
                       when (< (* 2 to) (wasm-scope-end s)) return s)))
             (forward (start to)
               (let ((s (or (gethash to blocks)
                            (setf (gethash to blocks) (make-wasm-scope nil to start (* 2 to))))))
                 (setf (wasm-scope-start s) (min start (wasm-scope-start s)))
                 s))
             (route (from start to)
               (let ((into (entry from to)))
                 (cond (into
                        (let ((header (wasm-scope-label into)) (key (1+ to)))
                          (unless (assoc key (gethash header dispatches))
                            ;; Reserve the row before a nested route adds its own.
                            (let ((row (list key)))
                              (push row (gethash header dispatches))
                              (destructuring-bind (scope . inner)
                                  (route header (1+ (* 2 header)) to)
                                (setf (cdr row) (cons scope (null inner))))))
                          (cons (forward start header) key)))
                       (t (list (forward start to)))))))
      (loop for i from 0 for (kind nil name) across items do
        (case kind
          (:mark (setf anchor i))
          ((:branch :site)
           (let ((to (gethash name labels)))
             (setf (gethash i routes)
                   (if (<= to i) (list (gethash to heads)) (route i (* 2 anchor) to))))))))
    ;; Widen each block to the start of any scope it would cut in two.
    (let ((scopes (append (coerce loops 'list)
                          (loop for s being the hash-values of blocks collect s)))
          (closed nil))
      ;; Loops can end together. The inner one comes first.
      (setf scopes (sort scopes (lambda (a b)
                                  (let ((x (wasm-scope-end a)) (y (wasm-scope-end b)))
                                    (if (= x y)
                                        (> (wasm-scope-start a) (wasm-scope-start b))
                                        (< x y))))))
      (dolist (s scopes)
        (let ((start (wasm-scope-start s)))
          (loop while (and closed (> (cdar closed) start)) do
            (when (< (caar closed) start)
              (assert (not (wasm-scope-loop-p s)))
              (setf start (caar closed)))
            (pop closed))
          (setf (wasm-scope-start s) start)
          (push (cons start (wasm-scope-end s)) closed)))
      (values scopes routes dispatches))))

(defun wasm-assemble (c least most)
  "Nest the control items of C and replace its code by a function body.
The words LEAST and MOST precede it."
  (wasm-mark c)
  (let* ((items (wasm-expand-resume c))
         (labels (make-hash-table :test #'eql))
         (out (make-wasm-code)) (old (body-code-bytes c)) (copied 0) (height 0)
         ;; Old positions and what to add to each, in reverse order.
         (moves nil))
    (loop for i from 0 for (kind nil name) across items
          when (eq kind :label)
            do (assert (not (gethash name labels)))
               (setf (gethash name labels) i))
    (multiple-value-bind (scopes routes dispatches)
        (wasm-scopes items labels (wasm-loops items labels))
      (let* ((size (* 2 (1+ (length items))))
             (opens (make-array size :initial-element nil))
             (closes (make-array size :initial-element 0)))
        ;; Longest first at one place. SCOPES ascends by end.
        (dolist (s scopes)
          (push s (svref opens (wasm-scope-start s)))
          (incf (svref closes (wasm-scope-end s))))
        (labels ((flush (position)
                   (when (< copied position)
                     (push (cons copied (- (pc out) copied)) moves)
                     (loop for i from copied below position do (octets out (aref old i)))
                     (setf copied position)))
                 (open-at (at)
                   (dolist (s (svref opens at))
                     (setf (wasm-scope-height s) (incf height))
                     (octets-2 out (if (wasm-scope-loop-p s) #x03 #x02) #x40)))
                 (close-at (at)
                   (dotimes (i (svref closes at))
                     (decf height)
                     (octets out #x0b)))
                 (jump (opcode scope nest)
                   (octets out opcode)
                   (wasm-uleb out (+ nest (- height (wasm-scope-height scope)))))
                 (dispatch (rows)
                   ;; Most arrivals have no key.
                   (when rows
                     (wasm out (:nonzero $key))
                     (octets-2 out #x04 #x40)
                     (loop for (key scope . last-p) in rows do
                       (wasm out (:eq $key (:const key)))
                       (octets-2 out #x04 #x40)
                       (when last-p (wasm out (:set $key 0)))
                       (jump #x0c scope 2)
                       (octets out #x0b))
                     (octets out #x0b))))
          (little out least 4)
          (little out most 4)
          ;; One group of i64 locals.
          (octets-3 out 1 (- (wasm-code-locals c) 9) #x7e)
          (loop for i from 0 for (kind position nil nest opcode) across items do
            (flush position)
            (close-at (* 2 i))
            (open-at (* 2 i))
            (open-at (1+ (* 2 i)))
            (case kind
              (:label (dispatch (gethash i dispatches)))
              (:site
               ;; OPCODE is the number of the resume point.
               (destructuring-bind (scope . key) (gethash i routes)
                 (wasm out (:eq $a1 (:const opcode)))
                 (octets-2 out #x04 #x40)
                 (when key (wasm out (:set $key (:const key))))
                 (jump #x0c scope (1+ nest))
                 (octets out #x0b)))
              (:branch
               (destructuring-bind (scope . key) (gethash i routes)
                 (cond ((null key) (jump opcode scope nest))
                       ((= opcode #x0c)
                        (wasm out (:set $key (:const key)))
                        (jump opcode scope nest))
                       (t (octets-2 out #x04 #x40)
                          (wasm out (:set $key (:const key)))
                          (jump #x0c scope (1+ nest))
                          (octets out #x0b))))))
            (close-at (1+ (* 2 i))))
          (flush (pc c))
          (assert (zerop height))
          ;; Every path has returned or branched.
          (octets-2 out #x00 #x0b))))
    (let ((moves (coerce (nreverse moves) 'simple-vector)))
      (flet ((moved (position)
               ;; The segment that ends at or holds POSITION.
               (let ((low 0) (high (length moves)))
                 (loop while (< (1+ low) high) do
                   (let ((middle (ash (+ low high) -1)))
                     (if (< (car (svref moves middle)) position)
                         (setf low middle)
                         (setf high middle))))
                 (+ position (cdr (svref moves low))))))
        (dolist (row (body-code-fixups c)) (setf (first row) (moved (first row))))
        (dolist (row (body-code-resumes c)) (setf (third row) (moved (third row))))
        (setf (body-code-calls c)
              (loop for pc in (body-code-calls c)
                    collect (logior (logand pc #x80000000) (moved (logand pc #x7fffffff)))))
        (loop for label being the hash-keys of (body-code-labels c) using (hash-value position)
              do (setf (gethash label (body-code-labels c)) (moved position)))))
    ;; The code starts after the two argument counts.
    (setf (gethash :body (body-code-labels c)) 8)
    (setf (body-code-bytes c) (body-code-bytes out)
          (body-code-cursor c) (pc out))
    c))
