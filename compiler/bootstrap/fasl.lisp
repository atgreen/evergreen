;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Resident binary units. The envelope contains a sequence of metadata
;;; graphs, each followed by its T1 objects in dependency order.
(in-package #:egcl.xc)

(defvar *loaded-core* nil)

(defun fasl-core-fields (core)
  ;; Small words are unsigned immediates. Everything else stays in the
  ;; ordinary action graph, including objects shared with literal pools.
  (let* ((fields (packed-core-fields core)) (words (aref fields 4))
         (bytes (make-array (* 2 (length words)) :element-type '(unsigned-byte 8)))
         (refs (make-array 16 :adjustable t :fill-pointer 0))
         (ids (make-hash-table :test #'eq)) (upper (byte 8 8)) (at 0))
    (dotimes (i (length words))
      (let* ((x (aref words i))
             (v (if (typep x '(unsigned-byte 15)) x
                    (or (gethash x ids)
                        (progn
                          (when (eql (length refs) 32768)
                            (return-from fasl-core-fields fields))
                          (setf (gethash x ids) (+ 32768 (vector-push-extend x refs))))))))
        (setf (aref bytes at) (logand v 255)
              (aref bytes (1+ at)) (if (typep v '(unsigned-byte 8)) 0 (ldb upper v)))
        (incf at 2)))
    (setf (aref fields 4) (cons bytes (coerce refs 'simple-vector)))
    fields))

(defun fasl-core-words (bytes refs)
  (unless (evenp (length bytes)) (error "Odd FASL Core size"))
  (let* ((n (ash (length bytes) -1))
         (words (make-array n)) (high (metadata-high-bytes))
         (limit (+ 32768 (length refs))) (p 0))
    (dotimes (i n)
      (let ((v (or (egcl-prim:u16le bytes p)
                   (+ (aref bytes p) (aref high (aref bytes (1+ p)))))))
        (setf (aref words i)
              (cond ((typep v '(unsigned-byte 15)) v)
                    ((typep (- limit v) '(integer 1 4294967295)) (aref refs (- v 32768)))
                    (t (error "Invalid FASL Core dictionary index")))))
      (incf p 2))
    words))

(defun unpack-fasl-body (name body)
  (let* ((fields (copy-seq (aref body 1))) (words (aref fields 4)))
    (when (consp words)
      (setf (aref fields 4) (fasl-core-words (car words) (cdr words))))
    (unpack-core-fields name fields)))

(defun retain-loaded-core (fn name body)
  (unless *loaded-core* (setf *loaded-core* (make-hash-table :test #'eq)))
  (setf (gethash fn *loaded-core*) (cons name body))
  (when *eager-t2* (funcall 'promote-wasm64 fn)))

#+egcl
(defun retain-local-core (fn owner index body)
  ;; The label is for humans. The pinned callable, never a printed
  ;; name or a particular environment, identifies this compilation.
  (let* ((base (if (consp owner) (second owner) owner))
         (package (symbol-package base))
         (label (format nil "~A~A::~A/LOCAL-~D" (if (consp owner) "SETF-" "")
                        (if package (package-name package) "#") (symbol-name base) index)))
    (egcl-prim::library-helper "%NATIVE-BODY" fn label)
    (retain-loaded-core fn (cons :local label) body)))

(defun loaded-core (fn)
  ;; A redefinition can leave older callers holding the previous function.
  ;; Each optimizer gets private operation lists for that exact callable.
  (let ((record (and *loaded-core* (gethash fn *loaded-core*))))
    (when record
      (values (unpack-fasl-body (car record) (cdr record)) (aref (cdr record) 0)))))

(defun resident-reader-descriptor (core symbols)
  ;; Match the open-world %STRUCTURE-REF expansion in FRONT. Only the
  ;; successful arm may be bypassed. A new descendant still needs the
  ;; original layout-miss call, and callers must check callable identity.
  (let ((ops (core-function-operations core)))
    (when (and (= 1 (core-function-arity core)) (not (core-function-minimum core))
               (not (core-function-rest-p core)) (= 13 (length ops))
               (eq (second (first ops)) :symbol) (eq (second (fourth ops)) :structure)
               (eq t (aref symbols (fourth (first ops)))))
      (let* ((desc (fourth (fourth ops))) (variants (third desc))
             (truth (third (first ops))) (hit (third (second ops)))
             (miss (fourth (third ops))) (field (third (fourth ops)))
             (dst (third (fifth ops))) (done (third (sixth ops)))
             (fallback (third (eighth ops))))
        (when (and (eq (first desc) :read) (typep (second desc) '(unsigned-byte 27))
                   (= 1 (length variants)) (null (second (first variants)))
                   (not (zerop truth)) (not (zerop hit))
                   (equal (mapcar #'cdr ops)
                          `((:symbol ,truth ,(fourth (first ops)))
                            (:structure ,hit (:test nil ,variants) 0 ,truth)
                            (:branch-nil ,hit ,miss)
                            (:structure ,field ,desc 0)
                            (:copy ,dst ,field)
                            (:jump ,done)
                            (:label ,miss)
                            (:call ,fallback ,(fourth (eighth ops)) 0)
                            (:copy ,dst ,fallback)
                            (:label ,done)
                            (:return ,dst)
                            (:label ,(third (nth 11 ops)))
                            (:return-saved))))
          desc)))))

#+egcl
(defun resident-writer-descriptor (core symbols)
  ;; Only bypass the generated writer's successful arm. Match the saved
  ;; receiver, layout test, store of argument zero and returned value.
  (let* ((body (core-function-operations core)) (ops (cdr body)))
    (when (and (fixed-core-p core 2) (null (core-function-types core))
               (= (length body) 14) (eq (second (first body)) :copy)
               (eq (second (first ops)) :symbol) (eq (second (fourth ops)) :structure)
               (eq t (aref symbols (fourth (first ops)))))
      (let* ((desc (fourth (fourth ops))) (variants (third desc))
             (layout (caar variants)) (bounds (second (first variants)))
             (receiver (third (first body))) (truth (third (first ops)))
             (hit (third (second ops))) (miss (fourth (third ops)))
             (field (third (fourth ops))) (dst (third (fifth ops)))
             (done (third (sixth ops))) (fallback (third (eighth ops))))
        (when (and (eq (first desc) :write) (typep (second desc) '(unsigned-byte 27))
                   (= 1 (length variants))
                   (or (null bounds)
                       (and (consp bounds) (= (length bounds) 2)
                            (every (lambda (v) (typep v '(signed-byte 63))) bounds)
                            (<= (first bounds) (second bounds))))
                   (>= receiver 2) (>= truth 2) (>= hit 2)
                   (/= receiver truth) (/= receiver hit)
                   (equal (mapcar #'cdr body)
                          `((:copy ,receiver 1)
                            (:symbol ,truth ,(fourth (first ops)))
                            (:structure ,hit (:test nil ((,layout nil))) ,receiver ,truth)
                            (:branch-nil ,hit ,miss)
                            (:structure ,field ,desc ,receiver 0)
                            (:copy ,dst ,field)
                            (:jump ,done)
                            (:label ,miss)
                            (:call ,fallback ,(fourth (eighth ops)) ,receiver 0)
                            (:copy ,dst ,fallback)
                            (:label ,done)
                            (:return ,dst)
                            (:label ,(third (nth 11 ops)))
                            (:return-saved))))
          desc)))))

#+egcl
(defun helper-reader-imports (core pools)
  ;; Probe unary readers and binary SETF writers. The owner keeps the pinned functions.
  ;; Only local import numbers and relocated numeric descriptors travel.
  (let* ((links (aref pools 0)) (seen nil) (readers (resident-read-imports links)) (pins nil))
    (dolist (op (core-function-operations core))
      (when (and (eq :call (second op)) (member (length op) '(5 6))
                 (not (member (first op) (core-function-notinline core)))
                 (not (member (fourth op) seen)))
        (let* ((slot (fourth op)) (link (aref links slot)) (writer (= 6 (length op))))
          (when (and (vectorp link) (eq writer (aref link 1)))
            (push slot seen)
            (let* ((fn (egcl-prim::library-helper "%READ-FUNCTION" (aref link 0) writer))
                   (record (and fn (gethash fn *loaded-core*)))
                   (fields (and record (aref (cdr record) 1)))
                   (words (and fields (aref fields 4))))
              ;; Reject large unrelated callees without unpacking them.
              ;; A writer adds one COPY and two extra operands.
              (when (and fields (= (if writer 2 1) (aref fields 0))
                         (= (if writer 69 62)
                            (if (consp words) (ash (length (car words)) -1) (length words))))
                (let* ((callee (unpack-fasl-body (car record) (cdr record)))
                       (roots (aref (cdr record) 0))
                       (desc (if writer (resident-writer-descriptor callee (aref roots 1))
                                 (resident-reader-descriptor callee (aref roots 1)))))
                  (when desc
                    (push (cons slot desc) readers)
                    (push (cons slot fn) pins)))))))))
    (values readers pins)))

#+egcl
(defun primary-inline-fields (fn name callee)
  ;; Resolve the sampled callable on the owner. Only a direct, current
  ;; receiver line can authorize exporting its method's Core.
  (let* ((s (resident-session))
         (state (funcall (gethash (mop-symbol s "%GENERIC-STATE")
                                  (session-helpers s)) fn)))
    (when state
      (dolist (entry (egcl-ext:generic-method-profile name))
        (let ((row (nth (fourth entry) (car state))))
          (when (and (eq callee (second row))
                     (dominant-profile-p (fifth entry)
                                         (egcl-ext:generic-receiver-profile-count name)))
            (return (or (seventh row)
                        ;; Native FASLs retain their packed bodies separately.
                        (let ((core (loaded-core callee)))
                          (when (and core (<= (length (core-function-operations core)) 5))
                            (packed-core-fields core)))))))))))

#+egcl
(defun without-block-landing (original)
  ;; A resident DEFUN ends with an implicit BLOCK landing. Only strip
  ;; an unreachable suffix. The retained T1 operation numbers stay fixed.
  (let* ((core (copy-core-function original))
         (ops (core-function-operations core))
         (tail (reverse ops)))
    (when (eq :return-saved (second (car tail)))
      (pop tail)
      (loop while (eq :label (second (car tail))) do
        (let ((label (third (pop tail))))
          (when (some (lambda (op) (member label (cddr op))) tail)
            (return-from without-block-landing nil))))
      (setf (core-function-operations core) (nreverse tail)))
    core))

#+egcl
(defun named-inline-call-p (op)
  (member (second op) '(:call :save-call :forward-call)))

#+egcl
(defun named-inline-core (original child &optional keep-pools)
  (let* ((core (without-block-landing original))
         (ops (and core (if (and child (eq egcl.abi::*machine-target* :x64))
                            (funcall 'integer-entry-checks core)
                            (core-function-operations core)))))
    (when (and (member (second (car (last ops))) '(:return :forward-call))
               (not (core-function-minimum core)) (not (core-function-rest-p core))
               (<= (core-function-arity core) 6)
               (loop for op in ops always
                 (and (or (inline-operation-p (second op) keep-pools)
                          (and (eq (second op) :forward-call) (eq op (car (last ops)))))
                      ;; Do not interpret a child's local pool in the parent.
                      (not (member (second op) '(:aref :read-special :write-special)))
                      (not (and child (named-inline-call-p op))))))
      core)))

#+egcl
(defun named-inline-candidate (core pools call target definition callee &optional nested (outer t))
  (let* ((slot (fourth call)) (link (aref (aref pools 0) slot)))
    (when (and target (symbolp (car target)) (vectorp link)
               (null (aref link 1))
               (eq callee (egcl-prim::library-helper "%READ-FUNCTION" (aref link 0) nil)))
      (named-inline-path core call definition (unpack-fasl-body (car target) (cdr target))
                         outer target nested))))

#+egcl
(defun named-inline-path (core call definition raw outer &optional target nested)
  (let* ((body (named-inline-core raw (null nested)))
         (ops (and body (core-function-operations body)))
         (words (and body (+ (inline-frame-words core) (inline-frame-words body))))
         (budget (max 16 (floor (length (core-function-operations core)) 4)))
         (size (length ops)) (leaf-body body)
         (extra nil) (pin nil))
    ;; The ARM worker can replace one checked index call even when
    ;; the surrounding array loop cannot be flattened.
    (when (and outer (null nested) (eq egcl.abi::*machine-target* :aarch64)
               (eq (second call) :call) (= (length call) 5)
               (fixed-core-p raw 1) (funcall 'adjusted-integer-expression raw))
      (return-from named-inline-path
        (list (first call) definition (packed-core-fields raw) :named)))
    ;; A guarded integer expression replaces only this CALL. It does
    ;; not flatten the caller or interpret its other operations.
    (when (and outer (null nested) (eq (second call) :call)
               (null (core-function-minimum core)) (not (core-function-rest-p core))
               (eq egcl.abi::*machine-target* :x64)
               (null (core-function-minimum raw)) (not (core-function-rest-p raw))
               (= (length (cddddr call)) (core-function-arity raw))
               (let ((expr (funcall 'integer-return-expression raw t)))
                 ;; Prefer full inlining (including double recurrences)
                 ;; for sums when the caller can already be flattened.
                 (and expr (or (not (eq (car expr) :add))
                               (not (named-inline-core core nil outer))))))
      (return-from named-inline-path
        (list (first call) definition (packed-core-fields raw) :word)))
    (unless (named-inline-core core nil outer) (return-from named-inline-path nil))
    (when (and body nested)
      (let* ((site (aref nested 3)) (edge (assoc site ops))
             (leaf (aref nested 5)) (imports (and target (aref (cdr target) 0))))
        (unless (and (dominant-profile-p (aref nested 2) (aref nested 1))
                     (named-inline-call-p edge)
                     (not (member site (core-function-notinline body)))
                     (= 1 (count-if #'named-inline-call-p ops)))
          (return-from named-inline-path nil))
        (setf extra
              (if imports
                  (named-inline-candidate body imports edge (gethash leaf *loaded-core*)
                                          (aref nested 4) leaf nil nil)
                  ;; Live jobs carry decoded Core in place of a callable.
                  (named-inline-path body edge (aref nested 4) leaf nil)))
        (unless extra (return-from named-inline-path nil))
        (setf leaf-body (unpack-core-fields 'leaf (third extra)))
        (incf size (length (core-function-operations leaf-body)))
        (incf words (inline-frame-words leaf-body))
        ;; Boundary jobs pin the symbol. Live jobs keep the wrapper's
        ;; local slot under the high bit for the owner's second lookup.
        (let ((index (if imports #x80000000 (logior #x80000000 (fourth edge)))))
          (when imports
            (setf pin (cons index (cons (aref (aref (aref imports 0) (fourth edge)) 0) leaf))))
          (setf (core-function-operations body)
                (substitute (list* site (second edge) (third edge) index (cddddr edge))
                            edge ops)))))
    (when (and body (= (length (cddddr call)) (core-function-arity body))
               ;; Bound the original path as well as the inlined code.
               (<= size 64)
               (or (<= size budget)
                   (and (eq egcl.abi::*machine-target* :x64)
                        (eq :symbol (second (car (core-function-operations leaf-body))))
                        (<= (+ (if nested (length ops) 0)
                               (funcall 'x64-inline-leaf-cost leaf-body))
                            budget)))
               (<= words egcl.abi::+home-limit+))
      (values (list (first call) definition (packed-core-fields body) :named extra) pin))))

#+egcl
(defun live-inline-candidate (world core envelope generic)
  ;; Only the owner can match the original import to this profiled
  ;; definition. The worker emits a padded guard for that exact slot.
  (let* ((site (aref envelope 2))
         (call (assoc site (core-function-operations core))))
    (when (and (not (member site (core-function-notinline core)))
               (if generic
                   ;; The owner verifies dominance over all receivers.
                   ;; Corroborate it at the sampled invocation as well.
                   (and (eq (second call) :save-invoke) (>= (aref envelope 4) 16)
                        (>= (* 100 (aref envelope 4)) (* 95 (aref envelope 5))))
                   (and (member (second call) '(:call :save-call :forward-call :invoke))
                        (dominant-profile-p (aref envelope 4) (aref envelope 5)))))
      (let* ((child (aref envelope 1))
             (nested (vectorp (aref child 0)))
             (data (decode-helper-input world (if nested (aref child 0) child)))
             (raw (unpack-fasl-body 'callee (vector nil (car data))))
             (definition (aref envelope 3)))
        (cond (generic
               (when (funcall 'primary-leaf-operation raw (length (cddddr call)))
                 (list site definition (packed-core-fields raw) :primary)))
              ((eq (second call) :invoke)
               ;; The capture template checks the callable version and
               ;; reads the actual environment on each hit.
               (when (and (eq (second data) :local)
                          (funcall 'capture-operation raw (length (cddddr call)) (third data)))
                 (list site definition (packed-core-fields raw) :capture (third data))))
              ((and (null (second data)) (eq (second call) :forward-call)
                    (find :cons (core-function-operations core) :key #'second))
               (live-pair-candidate core site raw))
              ((null (second data))
               (let ((edge (when nested
                             (let* ((fields (car (decode-helper-input world (aref child 1))))
                                    (leaf (unpack-fasl-body 'leaf (vector nil fields))))
                               (vector nil (aref child 5) (aref child 4) (aref child 2)
                                       (aref child 3) leaf)))))
                 (named-inline-path core call definition raw t nil edge))))))))

#+egcl
(defun linked-double-candidate (core pools)
  ;; The owner can identify fixed library imports even in a plain image
  ;; without linked Core. Never infer the operator from a printed name.
  (let* ((ops (core-function-operations core))
         (site (inline-double-site ops))
         (call (and site (assoc site ops))))
    (when (and (eq (second call) :call) (= (length call) 6)
               (not (member site (core-function-notinline core))))
      (let* ((slot (fourth call)) (fn (aref (aref pools 0) slot))
             (helpers (session-helpers (resident-session)))
             (op (and (functionp fn)
                      (cond ((eq fn (gethash '* helpers)) :rational-product)
                            ((eq fn (gethash '/ helpers)) :rational-divide)))))
        (when op (list site slot op :linked-double))))))

#+egcl
(defun pair-result-path (ops symbols homes head tail remaining splits)
  ;; Only forward jumps are representable. Each unresolved test forks
  ;; the private state. Two levels bound the summary to four leaves.
  (loop while (and ops (plusp remaining))
        for op = (pop ops) for dst = (third op) for src = (fourth op) do
    (decf remaining)
    (case (second op)
      (:copy (setf (aref homes dst) (aref homes src)))
      ((:car :cdr)
       (unless (eq (aref homes src) :pair) (return nil))
       (setf (aref homes dst) (if (eq (second op) :car) head tail)))
      (:nil (setf (aref homes dst) :false))
      ((:constant :character) (setf (aref homes dst) (list (second op) src)))
      ;; SETF checks CONSP and branches to a type error on failure.
      (:symbol
       (unless (and symbols (eq (aref symbols src) t)) (return nil))
       (setf (aref homes dst) :true))
      (:tag-test
       ;; Only the fresh object and its aliases are known non-NIL conses.
       ;; Its fields still have the caller's unknown tags.
       (unless (and (eq (aref homes src) :pair)
                    (eq (aref homes (fifth op)) :true)) (return nil))
       (setf (aref homes dst)
             (case (sixth op)
               ((:cons :list) :true)
               ((:atom :null) :false)
               (otherwise (return nil)))))
      ((:branch-nil :branch-eq :jump)
       (let* ((test nil)
              (target
                (case (second op)
                  (:jump dst)
                  (:branch-nil
                   (let ((a (aref homes dst)))
                     (cond ((eq a :false) src)
                           ((integerp a) (setf test (list :branch-nil a)) src)
                           ((null a) (return nil)))))
                  (:branch-eq
                   (let ((a (aref homes dst)) (b (aref homes src)))
                     ;; A fresh pair cannot equal a pre-allocation value.
                     (cond ((or (null a) (null b)) (return nil))
                           ((eql a b) (fifth op))
                           ((or (eq a :pair) (eq b :pair)) nil)
                           (t (setf test (list :branch-eq a b)) (fifth op))))))))
         (when target
           (let ((fallthrough ops))
             (loop while ops until (and (eq (second (car ops)) :label)
                                        (eq (third (car ops)) target)) do (pop ops))
             (when test
               (unless (and ops (plusp splits)) (return nil))
               (let* ((left (pair-result-path fallthrough symbols (copy-seq homes)
                                              head tail remaining (1- splits)))
                      (right (and left (pair-result-path ops symbols homes
                                                         head tail remaining (1- splits)))))
                 (return (and right (list :if test left right)))))))))
      (:label)
      (:symbol-cell
       ;; %WRITE-CAR and %WRITE-CDR return the stored value. A
       ;; write through any other argument could affect the caller.
       (unless (and (= (length op) 6) (member src '(6 7))
                    (eq (aref homes (fifth op)) :pair)) (return nil))
       (let ((value (aref homes (sixth op))))
         ;; A self-link denotes the same private identity on subsequent reads.
         (unless value (return nil))
         (if (= src 6) (setf head value) (setf tail value))
         (setf (aref homes dst) value)))
      (:return
       (let ((results (mapcar (lambda (h) (aref homes h)) (cddr op))))
         ;; A visible pair needs one shared cell with the final fields on
         ;; this path. No operation above can publish an intermediate state.
         (return (and (<= 1 (length results) 3) (not (member nil results))
                      (if (member :pair results)
                          (list* :cons head tail results)
                          results)))))
      (otherwise (return nil)))))

#+egcl
(defun pair-result-homes (reader symbols fields count actuals)
  ;; Evaluate a bounded, effect-free path with a private mutable pair.
  ;; Integers denote original caller homes, never immediate Lisp values.
  (when (and (= count (core-function-arity reader))
             (not (core-function-minimum reader)) (not (core-function-rest-p reader))
             ;; SETF emits cold type-error arms. Bound the entire scan
             ;; separately from the 64 operations we actually interpret.
             (null (nthcdr 128 (core-function-operations reader))))
    (let ((homes (make-array (core-function-homes reader) :initial-element nil))
          (ops (core-function-operations reader)))
      (dotimes (i count)
        (setf (aref homes i) (if actuals (nth i actuals) :pair)))
      (pair-result-path ops symbols homes (first fields) (second fields) 64 2))))

#+egcl
(defun pair-result-uses-t-p (results)
  (if (eq (first results) :if)
      (or (member :true (second results))
          (pair-result-uses-t-p (third results))
          (pair-result-uses-t-p (fourth results)))
      (member :true results)))

#+egcl
(defun pair-result-operands (fn record results)
  ;; A proven T needs a traced symbol relocation in the caller. Extend
  ;; only its retained pools, preserving every existing index and the
  ;; original FASL body. Publication reads these pools again on the owner.
  (let* ((pools (aref (cdr record) 0)) (symbols (aref pools 1))
         (needs-t (pair-result-uses-t-p results))
         (index (and needs-t (position t symbols))))
    (when (and needs-t (null index))
      (let ((body (copy-seq (cdr record))) (extended (copy-seq pools)))
        (setf index (length symbols)
              (aref extended 1) (concatenate 'simple-vector symbols (vector t))
              (aref body 0) extended)
        (retain-loaded-core fn (car record) body)))
    (subst (list :nil) :false
           (if needs-t (subst (list :symbol index) :true results) results))))

#+egcl
(defun arm-pair-lender (core)
  ;; Reconstruct a pure wrapper from its original argument homes. The
  ;; guard runs at entry, so neither path may repeat any side effects.
  ;; Only lend to a real call with register arguments. The owner
  ;; verifies the reader against every alias before pinning its binding.
  (when (and (null (core-function-minimum core)) (not (core-function-rest-p core))
             (<= (core-function-arity core) 6))
    (let ((homes (make-array (core-function-homes core) :initial-element nil))
          allocation fields)
      (dotimes (i (core-function-arity core)) (setf (aref homes i) i))
      (loop for (op . more) on (core-function-operations core)
            for dst = (third op) do
        (case (second op)
          (:copy (setf (aref homes dst) (aref homes (fourth op))))
          (:nil (setf (aref homes dst) :nil))
          (:cons
           (when allocation (return nil))
           (setf fields (mapcar (lambda (h) (aref homes h)) (cdddr op)))
           (unless (and (= (length fields) 2) (not (member nil fields))) (return nil))
           (setf (aref homes dst) :pair allocation op))
          (:forward-call
           (let ((args (mapcar (lambda (h) (aref homes h)) (cddddr op))))
             (when (and (null more) allocation (<= 2 (length args) 6)
                        (not (member nil args)) (member :pair args))
               (return (values op allocation args (list (fourth op) fields args))))))
          (otherwise (return nil)))))))

#+egcl
(defun helper-pair-site (core)
  (when (find :cons (core-function-operations core) :key #'second)
    (let ((body (without-block-landing core)))
      (when body
        ;; The ARM scalar hit returns directly at CONS. Only allow a final
        ;; unary call consuming that exact fresh cell, with no intervening
        ;; operations. The ordinary path still allocates on a guard miss.
        (when (eq egcl.abi::*machine-target* :aarch64)
          (return-from helper-pair-site
            (let* ((ops (core-function-operations body))
                   (tail (member :cons ops :key #'second))
                   (allocation (first tail)) (call (second tail)))
              (if (and (= (length tail) 2) (eq (second call) :forward-call)
                       (equal (cddddr call) (list (third allocation)))
                       (not (member (first call) (core-function-notinline body)))
                       (loop for op in ops until (eq op allocation)
                             always (eq (second op) :copy)))
                  (values call allocation)
                  (arm-pair-lender body)))))
        (multiple-value-bind (allocation call shape actuals) (funcall 'aggregate-call-site body nil)
          (declare (ignore shape))
          (when (and (eq (second allocation) :cons) (eq (second call) :forward-call))
            (values call allocation actuals)))))))

#+egcl
(defun live-pair-candidate (core site reader)
  ;; Live jobs have no symbol pools. Decline paths that need a symbol
  ;; and leave stack borrowing to the owner at an input boundary.
  (multiple-value-bind (call allocation actuals lender) (helper-pair-site core)
    (when (and (null lender) (eql site (first call)))
      (let ((results (pair-result-homes reader nil (cdddr allocation)
                                        (length (cddddr call)) actuals)))
        (when results
          (list site (fourth call) (subst (list :nil) :false results) :pair))))))

#+egcl
(defun helper-pair-candidate (core pools)
  ;; Keep reader pools on the owner. Export the slot and any proven
  ;; result homes. The ticket pins the callable until publication.
  (multiple-value-bind (call allocation actuals lender) (helper-pair-site core)
    (when call
      (let* ((slot (fourth call)) (link (aref (aref pools 0) slot))
             (fn (and (vectorp link) (null (aref link 1))
                      (egcl-prim::library-helper "%READ-FUNCTION" (aref link 0) nil)))
             (record (and fn (gethash fn *loaded-core*)))
             ;; Nested IFs can leave an unreachable jump to the block
             ;; landing. Scalar analysis rejects any reachable saved
             ;; return. Stack borrowing still checks the whole body.
             (reader (and record (unpack-fasl-body (car record) (cdr record))))
             (count (length (cddddr call)))
             (results (and reader (not lender)
                           (not (member (first call) (core-function-notinline core)))
                           (pair-result-homes reader (aref (aref (cdr record) 0) 1)
                                              (cdddr allocation) count actuals))))
        (when (and reader
                   (if (and (eq egcl.abi::*machine-target* :aarch64) (not lender))
                       (and results (every #'integerp results))
                       (or results (funcall 'shared-pair-reader-p
                                            (without-block-landing reader) count actuals))))
          (values (list (first call) slot results :pair) (cons slot fn)))))))

#+egcl
(defun mark-accessor-entry (core record)
  ;; Only literal indices and a profiled counter index cross to the
  ;; worker. Replace the private descriptor, preserving shared Core.
  (let ((slots (and (= (length record) 4) (aref record 3))))
    (when slots
      (let* ((profile (aref (aref (aref record 0) 3) (first slots)))
             (probe
               (if (third slots)
                   (cond ((loop for bin from 11 to 12 for line = (svref profile bin)
                                thereis (and line (svref line 2))) slots)
                         ((let ((history (svref profile 14)))
                            (and history (not (second history)) (third history)
                                 (loop for line across (third history)
                                       thereis (and line (svref line 3)))))
                          (append slots (list :optional))))
                   (let ((line (svref profile 15)))
                     (when (and line (= (length line) 6) (eq (svref line 1) :writer)
                                (svref line 4))
                       (append slots (list nil (svref line 4))))))))
        (when probe
          ;; ARM64's generic fallback uses ordinary Lisp dispatch. Keep
          ;; the entry hint separate from the operations in that body.
          (when (and (eq egcl.abi::*machine-target* :aarch64)
                     (null (third probe)) (member (fourth probe) '(0 1)))
            (return-from mark-accessor-entry
              (list :slot-writer (first probe) (second probe) (fourth probe)
                    (egcl-prim::library-helper "%INSTANCE-LAYOUT"))))
          (dolist (op (core-function-operations core))
            (when (and (eq (second op) :structure) (eq (car (fourth op)) :primary-line))
              (setf (fourth op) (list :primary-line probe (third (fourth op)))))))))))

#+egcl
(defun helper-t2-input (fn samples hits site definition callee)
  ;; The worker has a different heap. Send only Core, keeping the
  ;; actual relocation pools on the owner through the final check.
  (let* ((record (and *loaded-core* (gethash fn *loaded-core*)))
         (name (car record)) (writer (consp name))
         (nested (and (vectorp callee) callee))
         (callee (if nested (aref nested 0) callee)))
    ;; Lifted bodies have no global binding to re-read. Redefining the
    ;; enclosing DEFUN installs new descriptors. Old closures retain
    ;; their own code and pools, still checked by the worker ticket.
    (when (and record
               (or (and writer (eq (car name) :local))
                   (eq fn (egcl-prim::library-helper "%READ-FUNCTION"
                                                     (if writer (second name) name) writer))))
      (if samples
          (handler-case
              (let ((core (unpack-fasl-body name (cdr record))))
                (multiple-value-bind (readers pins)
                    (case egcl.abi::*machine-target*
                      ((:x64 :aarch64) (helper-reader-imports core (aref (cdr record) 0))))
                  (let ((entry (mark-accessor-entry core (cdr record))))
                    (when entry (push entry readers)))
                  (let* ((call (and callee
                                    (> definition egcl.abi::+helper-definition-bit+)
                                    (not (member site (core-function-notinline core)))
                                    (assoc site (core-function-operations core))))
                         (target (and call (gethash callee *loaded-core*)))
                         (candidate
                           (cond ((and (named-inline-call-p call)
                                       ;; A pair reader needs the owner's symbol pools
                                       ;; and a pinned binding even at a hot call site.
                                       (not (helper-pair-site core))
                                       (or (dominant-profile-p hits samples)
                                           ;; Early evidence only buys a local double fast path.
                                           ;; Keep the general inline threshold unchanged.
                                           (and (null nested) (dominant-profile-p hits samples 32)
                                                (inline-double-site (core-function-operations core)))))
                                  (multiple-value-bind (choice pin)
                                      (named-inline-candidate core (aref (cdr record) 0)
                                                              call target definition callee nested)
                                    (when pin (push pin pins))
                                    (when choice
                                      (unless (or (eq (fourth choice) :word) (dominant-profile-p hits samples))
                                        (setf (fourth choice) :early-double))
                                      (push (cons (fourth call) callee) pins))
                                    choice))
                                 ((and (eq (second call) :invoke) (dominant-profile-p hits samples)
                                       (consp (car target)) (eq :local (caar target)))
                                  (let ((body (unpack-fasl-body (car target) (cdr target))))
                                    (when (<= (length (core-function-operations body)) 6)
                                      (list site definition (packed-core-fields body) :capture
                                            (fixed-product-import-p (aref (cdr target) 0))))))
                                 ;; Dispatch counts every receiver. Use that full
                                 ;; population for the usual 256/95% gate and
                                 ;; corroborate the selected callable at this site.
                                 ((and (eq (second call) :save-invoke)
                                       (>= hits 16) (>= (* hits 100) (* samples 95)))
                                  (let ((fields (primary-inline-fields fn name callee)))
                                    (when fields (list site definition fields :primary))))
                                 ((member egcl.abi::*machine-target* '(:x64 :aarch64))
                                  (or (and (eq egcl.abi::*machine-target* :x64)
                                           (linked-double-candidate core (aref (cdr record) 0)))
                                      (multiple-value-bind (pair pin)
                                          (helper-pair-candidate core (aref (cdr record) 0))
                                        (when (third pair)
                                          (setf (third pair) (pair-result-operands fn record (third pair))))
                                        (when pin (push pin pins))
                                        pair))))))
                    (values (coerce (encode-metadata (session-world (resident-session))
                                                     (list* (packed-core-fields core) candidate readers))
                                    'simple-vector)
                            pins))))
            (error () nil))
          (aref (cdr record) 0)))))

#+egcl
(defun inline-double-operation (callee)
  ;; Only a pure binary body returning its sole result.
  (let* ((steps (core-function-operations callee)) (op (first steps)))
    (and (= (core-function-arity callee) 2)
         (= (length steps) 2) (member (second op) '(:add :sub))
         (eql (fourth op) 0) (eql (fifth op) 1)
         (equal (cdr (second steps)) (list :return (third op)))
         (second op))))

#+egcl
(defun specialize-field-calls (core readers observations)
  ;; The owner pinned the exact generated accessors. Keep the CALL's
  ;; original site, argument homes and effect order for a Before exit.
  ;; Only specialize repeated accesses to one layout. A pointer writer
  ;; still needs the general barrier and its mapped call.
  (let ((ops (core-function-operations core)) candidates seen shared sums)
    (dolist (op ops)
      (when (and (eq (second op) :call) (not (member (first op) (core-function-notinline core))))
        (let* ((desc (cdr (assoc (fourth op) readers)))
               (variant (first (third desc))) (layout (first variant)))
          ;; A profiled integer update can use the guarded writer even
          ;; for a general slot. The profile only selects a speculation.
          ;; Check both old and new tags before omitting the GC barrier.
          (when (and (eq (first desc) :write) (null (second variant))
                     (member (fifth op) sums))
            (setf desc (list :write (second desc)
                             (list (list layout '(-4611686018427387904 4611686018427387903))))
                  variant (first (third desc))))
          (when (and layout (typep (second desc) '(unsigned-byte 27))
                     (case (first desc)
                       (:read (= (length op) 5))
                       (:write (and (= (length op) 6) (second variant)))))
            (when (member layout seen) (pushnew layout shared))
            (push layout seen)
            (push (cons op desc) candidates))))
      ;; Only copies can separate the sampled arithmetic from the
      ;; store. A branch, label or any other operation ends the chain.
      (case (second op)
        ((:add :sub)
         (setf sums (when (profiled-fixnum-pair-p (first op) observations) (list (third op)))))
        (:copy
         (when sums
           (if (member (fourth op) sums) (pushnew (third op) sums)
               (setf sums (remove (third op) sums)))))
        (otherwise (setf sums nil))))
    (if (null shared) core
        (let ((copy (copy-core-function core)))
          (setf (core-function-operations copy)
                (loop for op in ops for desc = (cdr (assoc op candidates))
                      collect (if (member (caar (third desc)) shared)
                                  (list* (first op) :field-inline (third op)
                                         (list (fourth op) desc) (cddddr op))
                                  op)))
          copy))))

#+egcl
(defun compile-helper-t2 (bytes observations imports)
  ;; As in EMIT-SEED, helper object identities are local to one body.
  ;; The arena assigns distinct profile IDs independently.
  ;; The resident ppc64le and wasm64 compilers have no helper emitter yet.
  (handler-case
      (let* ((world (if (member egcl.abi::*target-architecture* '(:ppc64le :wasm64))
                        (return-from compile-helper-t2 nil)
                        (session-world (resident-session))))
             (live (vectorp (aref bytes 0)))
             (input (decode-helper-input world (if live (aref bytes 0) bytes)))
             (fields (car input)) (readers (cddr input))
             (original (unpack-fasl-body 'helper (vector nil fields)))
             (generic (eq (second input) :generic))
             (word-site nil)
             (arm64 (eq egcl.abi::*machine-target* :aarch64))
             (indirect (cond ((and arm64 (not generic))
                              (let ((candidate (if live (live-inline-candidate world original bytes nil)
                                                   (second input))))
                                (and (consp candidate) (member (fourth candidate) '(:primary :named :pair :capture))
                                     candidate)))
                             (generic (or (and live (live-inline-candidate world original bytes t))
                                          (return-from compile-helper-t2 nil)))
                             (live (live-inline-candidate world original bytes nil))
                             (t (second input))))
             (core (or (and (eq egcl.abi::*machine-target* :x64)
                            (or (funcall 'lower-double-map original)
                                (funcall 'lower-double-reduction original)
                                (funcall 'lower-octet-sum original)
                                (funcall 'lower-double-accumulator original)
                                (and observations
                                     (profiled-heap-pair-p (double-choice-site (core-function-operations original))
                                                           observations)
                                     (funcall 'lower-double-run original t))
                                (when observations
                                  (let ((site (double-run-site (core-function-operations original))))
                                    (and (profiled-heap-pair-p site observations)
                                         (funcall 'lower-double-run original nil nil site))))))
                       original)))
        (when arm64
          ;; Only an immutable resident import has the exact (slot :READ)
          ;; descriptor. Structure readers have additional layout fields.
          (let ((egcl.abi::*a64-slot-writer* (cdr (assoc :slot-writer readers)))
                (egcl.abi::*resident-read-slot*
                  (loop for entry in readers
                        when (and (consp entry) (equal (cdr entry) '(:read))) return (car entry))))
            (return-from compile-helper-t2
              (funcall 'compile-helper-aarch64
                       (or (funcall 'lower-octet-sum original)
                           (and readers (not (helper-retry-p observations))
                                (specialize-field-calls original readers observations))
                           original)
                       observations indirect imports readers))))
        (let* ((*prefer-ties* (member egcl.abi::*machine-target* '(:x64 :s390x)))
               (guess (symbol-value '*speculate-unsampled*))
               ;; Profile rows name sites of the original Core. A lowered or
               ;; inlined body can neither match them as evidence nor resume
               ;; a guessed exit in the original T1 frame. Guess only in the
               ;; final build of the unchanged original.
               (*speculate-unsampled* nil))
          (declare (special *prefer-ties* *speculate-unsampled*))
          (when (eq (fourth indirect) :pair)
            (let ((body (funcall 'emit-helper-pair (without-block-landing original)
                                 (second indirect) (third indirect))))
              (when body (return-from compile-helper-t2 (coerce body 'simple-vector))))
            (setf indirect nil))
          (when (eq (fourth indirect) :linked-double)
            ;; The publisher verifies the definition against the original
            ;; callable and patches the guard to read its live binding.
            (let* ((slot (second indirect))
                   (definition (and (< slot (length imports)) (aref imports slot))))
              (when (and (eq core original) definition (plusp definition)
                         (profiled-heap-pair-p (first indirect) observations))
                (setf core (or (funcall 'lower-double-accumulator original (first indirect)
                                       (third indirect) definition)
                               original))))
            (setf indirect nil))
          (when (and (eq core original) (eq (fourth indirect) :word))
            (let* ((call (assoc (first indirect) (core-function-operations core)))
                   (raw (unpack-core-fields 'callee (third indirect))))
              (multiple-value-bind (expr bounds) (funcall 'integer-return-expression raw t)
                (when (and expr (eq (second call) :call))
                  (cond ((and (= (length call) 6)
                              (equal expr '(:rational-product (:arg 0) (:arg 1)))
                              (every #'null bounds)
                              (profiled-heap-pair-p (first call) observations))
                         ;; The owner pinned this exact binding. Recheck it
                         ;; on every step and retain the original loop
                         ;; for non-doubles, redefinition or an FP exception.
                         (setf core (or (funcall 'lower-double-accumulator original
                                                 (first call) :rational-product)
                                        original)))
                        ((word-inline-operands-p (first call) observations)
                         (setf word-site (first call)
                               core (copy-core-function original)
                               (core-function-operations core)
                               (substitute (list* word-site :word-inline (third call)
                                                  (list (fourth call) expr bounds) (cddddr call))
                                           call (core-function-operations original)))))))
              (setf indirect nil)))
          (when (and (eq core original) (member (fourth indirect) '(:named :early-double)))
            (let* ((nested (fifth indirect))
                   (caller (named-inline-core core nil t))
                   (callee (unpack-core-fields 'callee (third indirect)))
                   (path (list* (list 1 caller (first indirect))
                                (list (second indirect) callee (first nested))
                                (when nested
                                  (list (list (second nested)
                                              (unpack-core-fields 'leaf (third nested)) nil)))))
                   (double (and (null nested) observations
                                ;; Double lowering consumes Core without the
                                ;; inline job's argument guard descriptors.
                                (not (eq :symbol (second (car (core-function-operations callee)))))
                                (profiled-heap-pair-p (inline-double-site (core-function-operations core))
                                                      observations)
                                (or (funcall 'lower-double-accumulator caller (first indirect)
                                             (inline-double-operation callee))
                                    (funcall 'lower-double-run (flatten-inline-path path t) nil caller))))
                   (result (handler-case
                               (cond (double
                                      (funcall 'emit-assigned-x64 (build-helper-machine double nil)
                                               :helper-backoff t))
                                     ((eq (fourth indirect) :named)
                                      (emit-inline-job (prepare-inline-job path :x64 (register-bank :x64)) t)))
                             (error () nil))))
              (when result (return-from compile-helper-t2 (coerce result 'simple-vector)))
              (setf indirect nil)))
          ;; The substituted CALL has no operand sample. Other sites
          ;; still identify their original arithmetic and array reads.
          (let* ((retry (and readers (helper-retry-p observations)))
                 (machine (let ((*speculate-unsampled* (and guess (eq core original))))
                           (declare (special *speculate-unsampled*))
                           (build-helper-machine
                            (if (and readers (not retry) (eq core original) (eq egcl.abi::*machine-target* :x64))
                                (specialize-field-calls core readers observations)
                                core)
                            (and (or word-site (eq core original)) observations)))))
            (coerce (cond ((eq egcl.abi::*target-architecture* :s390x)
                           (funcall 'emit-assigned-s390x machine :helper-backoff t))
                          ((or imports readers indirect)
                           (funcall 'emit-reader-t2 machine (or imports #()) readers
                                    (and (eq core original) indirect) nil retry))
                          (t (funcall 'emit-assigned-x64 machine :helper-backoff t)))
                    'simple-vector))))
    (error () nil)))

(defun fasl-target ()
  (ecase egcl.abi::*target-architecture*
    (:s390x egcl.abi::+linux-s390x+)
    (:aarch64 egcl.abi::+linux-arm64+)
    (:ppc64le egcl.abi::+linux-ppc64le+)
    (:wasm64 egcl.abi::+wasm64+)
    (:x86-64 (if (eq egcl.abi::*target-os* :windows)
                 egcl.abi::+windows-x64+ egcl.abi::+linux-x64+))))

(defun fasl-header ()
  (list 0 69 71 70 5 (fasl-target)
        egcl.abi::+abi-version+
        egcl.abi::+tag-version+ egcl.abi::+call-version+ egcl.abi::+map-version+
        egcl.abi::+primitive-version+ 11)) ; Core schema

(defun fasl-word (out n)
  (unless (typep n '(unsigned-byte 32)) (error "FASL field overflow"))
  (dotimes (i 4) (vector-push-extend (ldb (byte 8 (* 8 i)) n) out)))

(defun fasl-octets (data)
  ;; Only the adjustable output builder needs packing. Its fill pointer
  ;; bounds both the checksum and the subsequent binary write.
  (if (typep data '(simple-array (unsigned-byte 8) (*)))
      data
      (let ((packed (make-array (length data) :element-type '(unsigned-byte 8))))
        (dotimes (i (length data) packed) (setf (aref packed i) (aref data i))))))

(defun fasl-checksum (data &optional (i 0) (size (length data)))
  (fasl-block-checksum (fasl-octets data) i size))

(defun fasl-block-checksum (bytes i size)
  ;; The file buffer is already a flat octet vector. Keep only tagged
  ;; objects and offsets across the loop poll.
  (let ((state 1))
    (do () ((eql i size) state)
      (let ((end (min size (+ i 65536))))
        (setf state (or (egcl-prim:adler32-block bytes i end state)
                        (error "Invalid FASL checksum block"))
              i end)))))

(defun pack-fasl-sections (sections)
  ;; Each action ends in a zero count or a :BINDING placeholder. Compute
  ;; the group checksum directly over the finished graph and T1 objects.
  (let ((size 0))
    (loop for item across sections do
      (incf size 4)
      (when (vectorp item) (incf size (length item))))
    (unless (typep size '(unsigned-byte 32)) (error "FASL field overflow"))
    (let ((out (make-array size :element-type '(unsigned-byte 8)))
          (at 0) (start 0))
      (loop for item across sections do
        (let ((n (cond ((integerp item) item)
                       ((eq item :binding) (fasl-block-checksum out start at))
                       (t (length item)))))
          (unless (typep n '(unsigned-byte 32)) (error "FASL field overflow"))
          (dotimes (i 4)
            (setf (aref out at) (ldb (byte 8 (* 8 i)) n))
            (incf at))
          (when (vectorp item)
            ;; Copy metadata in the same blocks as T1 code. N is the
            ;; logical length, excluding any unused builder capacity.
            (let ((i 0) (source (funcall (egcl-prim::library-helper "%OWNED-STORAGE") item)))
              (loop until (eq i n) do
                (let ((size (min 4096 (- n i))))
                  (unless (egcl-prim:copy-octets out at source i size)
                    (dotimes (j size)
                      (setf (aref out (+ at j)) (aref item (+ i j)))))
                  (incf at size)
                  (incf i size)))))
          (when (or (eql item 0) (eq item :binding)) (setf start at))))
      out)))

(defun write-native-file (path builder)
  (let ((data (pack-fasl-sections builder)) (header (make-array 64 :adjustable t :fill-pointer 0)))
    (dolist (x (fasl-header)) (vector-push-extend x header))
    (loop for c across (egcl-ext::%build-fingerprint) do
      (vector-push-extend (char-code c) header))
    (fasl-word header (length data))
    (fasl-word header (fasl-checksum data))
    (with-open-file (out path :direction :output :element-type '(unsigned-byte 8)
                              :if-exists :supersede :if-does-not-exist :create)
      (write-sequence header out)
      (write-sequence data out))))

(defun fasl-effects ()
  ;; Order is part of EGF5. Append new effects to preserve opcode numbers.
  #(:package :declaim :select :generic :constant :execute :condition
    :method :special :function :modify :place :macro :compiler-macro :type :layout :constant-init
    :reader-method :short-defsetf :declaration :long-defsetf :inline-function))

(defun fop-fields (kind)
  ;; Only split fresh compiler descriptors. User lists, even when
  ;; circular or shared with a pool, stay in the literal table.
  (case kind
    ((:constant :modify :short-defsetf :long-defsetf :inline-function) 2)
    (:generic 4)
    (:method 4)
    (:reader-method 5)
    (:condition 6)
    (t 1)))

(defun fasl-program (action)
  (destructuring-bind (kind name bodies) action
    (let* ((fields (fop-fields kind)) (count (length bodies))
           (root (make-array (+ 3 fields)))
           (size (+ fields (if (= fields 1) 0 1) count 1))
           (code (make-array size :element-type '(unsigned-byte 8)))
           (pc 0))
      (unless (or (= fields 1) (= fields (length name)))
        (error "Invalid FASL descriptor for ~S" kind))
      ;; Slot zero supplies the file's NIL identity for Core preflight.
      (setf (aref root 0) nil (aref root 1) code (aref root 2) bodies)
      (dotimes (i fields)
        (setf (aref root (+ 3 i)) (if (= fields 1) name (nth i name))
              (aref code pc) i)
        (incf pc))
      (unless (= fields 1)
        (setf (aref code pc) (+ 16 fields))
        (incf pc))
      (dotimes (i count)
        (setf (aref code pc) 32)
        (incf pc))
      (setf (aref code pc) (+ 64 (position kind (fasl-effects))))
      root)))

;; Recognize a complete leaf, including its argument order and single
;; result. Its interface is a projection of the actual emitted Core.
(defun fasl-inline-leaf (core)
  (when (and (= (core-function-arity core) 2) (null (core-function-minimum core))
             (not (core-function-rest-p core)))
    (let* ((body (without-block-landing core))
           (ops (and body (core-function-operations body)))
           (op (first ops)) (ret (second ops)))
      (when (and (= (length ops) 2) (member (second op) '(:add :sub))
                 (eql (fourth op) 0) (eql (fifth op) 1)
                 (eq (second ret) :return) (equal (cddr ret) (list (third op))))
        (second op)))))

(defun fasl-action (s form out symbols)
  (let ((op (car form)) (name (second form)) (bodies nil) (objects nil) (next 0)
        (inlinep nil) (leaf nil))
    (labels ((collect-body (bytes pools core descriptors)
               (when inlinep (setf leaf (fasl-inline-leaf core)))
               (push bytes objects)
               (let ((fields (fasl-core-fields core)))
                 (push (if descriptors (vector pools fields descriptors)
                           (vector pools fields)) bodies))
               (prog1 (list :local next) (incf next)))
             (emit-body (kind key lambda-form)
               (setf inlinep (and (eq kind :function)
                                  (symbol-package (if (consp key) (second key) key))
                                  (eq 'inline (cdr (assoc key (environment-inlining (session-root s))
                                                         :test #'equal)))))
               (install-cold-helper s lambda-form *source-environment* #'collect-body
                                    nil (when (eq kind :function) key))
               (list (if leaf :inline-function kind) (if leaf (list key leaf) key)
                     (coerce (nreverse bodies) 'simple-vector))))
      (let ((action
              (cond ((eq op 'defun)
                     (emit-body :function name
                                (list* 'lambda (third form)
                                       (named-function-body name (cdddr form) 'block))))
                    ((and (eq op (standard-name s "DEFSETF")) (symbolp (third form)) (third form))
                     (list :short-defsetf (list name (third form)) nil))
                    ((eq op (standard-name s "DEFSETF"))
                     ;; The long form. The key carries the store count.
                     (destructuring-bind (parameters stores &rest body) (cddr form)
                       (emit-body :long-defsetf (list name (length stores))
                                  (expander-lambda s (long-defsetf-lambda-list parameters stores)
                                                   body nil name))))
                    ((eq op (cltl2-name s "DEFINE-DECLARATION"))
                     (emit-body :declaration name (cons 'lambda (cddr form))))
                    ((eq op 'define-modify-macro)
                     (emit-body :modify (list name (fourth form))
                                (modify-binder-lambda s (cddr form))))
                    ((member op '(defmacro define-compiler-macro deftype define-setf-expander))
                     (emit-body (cond ((eq op 'defmacro) :macro)
                                      ((eq op 'deftype) :type)
                                      ((eq op 'define-setf-expander) :place)
                                      (t :compiler-macro))
                                name (expander-lambda s (if (eq op 'deftype)
                                                            (deftype-lambda-list (third form))
                                                            (third form))
                                                      (cdddr form)
                                                      (eq op 'define-compiler-macro)
                                                      (if (consp name) (second name) name))))
                    ((member op '(:method :reader-method)) (emit-body op name (third form)))
                    ((eq op :condition) (emit-body :condition name (third form)))
                    ((eq op :layout)
                     (let ((parent (getf name :parent)))
                       (list :layout
                             (if parent
                                 (vector name (structure-signature
                                               (gethash parent (structure-plans s name))))
                                 name)
                             nil)))
                    ((eq op :generic) (list :generic name nil))
                    ((eq op :initialize) (emit-body :execute nil (list 'lambda nil name)))
                    ((eq op 'defconstant)
                     ;; DEFCONSTANT evaluates its initializer at load time.
                     ;; Compile it as a thunk for instances, which cannot
                     ;; be represented by a literal graph.
                     (let ((value (gethash name (session-constants s))))
                       (if (instance-constant-p value)
                           (emit-body :constant-init name (list 'lambda nil (third form)))
                           (list :constant (list name value) nil))))
                    ((eq op 'declaim) (list :declaim (cdr form) nil))
                    ((eq op 'defpackage) (list :package (cdr form) nil))
                    ((eq op 'in-package) (list :select (string name) nil))
                    ((special-definition-p s op)
                     (emit-body :special name
                                `(lambda ()
                                   ,(when (cddr form)
                                      (let ((store `(set ',name ,(third form))))
                                        (if (eq op 'defvar)
                                            `(unless (boundp ',name) ,store) store))))))
                    (t (error "Unsupported native file action ~S" op)))))
        (let ((program (fasl-program action)))
          (vector-push-extend (encode-metadata (session-world s) program symbols) out))
        (vector-push-extend next out)
        (dolist (obj (nreverse objects)) (vector-push-extend obj out))
        (when (plusp next) (vector-push-extend :binding out))))))

(defun fasl-table (table)
  (funcall (egcl-prim::library-helper "%COPY-COMPILER-TABLE") table))

(defun compile-source (input &rest options)
  (let ((*file-constants* (list nil)))
    (unwind-protect (apply #'compile-source-file input options)
      (dolist (name (car *file-constants*)) (makunbound name)))))

(defun compile-source-file (input &key (output-file nil supplied) (verbose *compile-verbose*)
                             (print *compile-print*) (external-format :default) inline-files)
  (unless (source-encoding external-format) (error "Unsupported source encoding ~S" external-format))
  (let* ((start (when verbose (get-internal-real-time)))
         (parent (resident-session)) (s (copy-session parent))
         (*compile-file-pathname* (pathname (merge-pathnames input))) (*compile-file-truename* (truename input))
         (*package* *package*) (*readtable* *readtable*) (*active-compile-session* s)
         (*compile-print* print) (*compile-verbose* verbose)
         (path (if supplied (compile-file-pathname input :output-file output-file)
                   (compile-file-pathname input)))
         (symbols (make-hash-table :test #'equal))
         (data (make-array 64 :adjustable t :fill-pointer 0))
         (root (copy-environment (session-root s)))
         (*definition-file* (namestring *compile-file-truename*))
         (*definition-notes* (list nil))
         (warnings-p nil) (failure-p nil))
    (when (and (probe-file path)
               (equal (namestring *compile-file-truename*) (namestring (truename path))))
      (error "Output would replace the input"))
    (when verbose
      (format t "~&; compiling file ~S~%" (namestring *compile-file-truename*))
      (finish-output))
    (setf (session-root s) root (environment-session root) s
          (session-function-publisher s) nil
          (session-native-file-p s) t
          (session-inline-imports s) (when inline-files (fasl-inline-imports s inline-files))
          (session-operator-groups s) nil
          (session-layouts s) (fasl-table (session-layouts parent))
          (session-typed-structures s) (fasl-table (session-typed-structures parent))
          (session-layout-order s) (make-array (length (session-layout-order parent)) :adjustable t
                                              :fill-pointer t :initial-contents (session-layout-order parent))
          (session-functions s) (make-hash-table :test #'equal)
          (session-constants s) (fasl-table (session-constants parent))
          (session-helper-links s) (make-hash-table :test #'equal)
          (session-helpers s) (fasl-table (session-helpers parent))
          (session-macros s) (fasl-table (session-macros parent))
          (session-compiler-macros s) (fasl-table (session-compiler-macros parent))
          (session-place-expanders s) (fasl-table (session-place-expanders parent))
          (session-types s) (fasl-table (session-types parent))
          (session-source-macros s) nil
          (session-actions s) (make-array 16 :adjustable t :fill-pointer 0)
          (session-load-initializer s) (lambda (body id) (declare (ignore id)) (list :initialize body))
          (session-on-action s) (lambda (form id) (declare (ignore id)) (fasl-action s form data symbols)))
    (install-constant-query s)
    ;; Inherit known names, including (SETF name), for place resolution.
    ;; :LOADED tracks earlier definitions within this output file only.
    ;; Importing that marker would redirect a first DEFUN to a replacement.
    (maphash (lambda (name state)
               (when state (setf (gethash name (session-functions s)) t)))
             (session-functions parent))
    (multiple-value-setq (warnings-p failure-p)
      (call-noting-diagnostics
       (lambda ()
         (call-in-compilation-unit
          (lambda ()
            (call-with-source-reader
             s (lambda ()
                 (with-open-file (file input :element-type '(unsigned-byte 8))
                   (dolist (definition (reverse *pending-macros*)) (install-resident-macro s definition))
                   (call-with-file-source (source-text file (source-encoding external-format))
                                          (lambda (in) (process-source s in print)))
                   ;; Record the file's definitions once all are loaded.
                   (when (car *definition-notes*)
                     (let ((notes (nreverse (car *definition-notes*))) (*definition-notes* nil))
                       (process-top-level s (list (definition-recorder) (list 'quote notes)))))))))))))
    (write-native-file path data)
    (release-file-session s data parent)
    (let ((output (truename path)))
      (when verbose
        (let* ((ms (floor (* 1000 (- (get-internal-real-time) start))
                          internal-time-units-per-second))
               (seconds (floor ms 1000)))
          (format t "~&; wrote ~A~%; compilation finished in ~D:~2,'0D:~2,'0D.~3,'0D~%"
                  (namestring output) (floor seconds 3600) (mod (floor seconds 60) 60)
                  (mod seconds 60) (mod ms 1000))
          (finish-output)))
      (values output warnings-p failure-p))))

;;; The FASL is written, but code compiled for this file at compile time
;;; can live on: a macro's expander, a method added to a live generic, a
;;; structure test that meets a new layout. Its links reach the session,
;;; and with it the FASL and copies of every resident table: in a program
;;; built and saved in one process, most of the image. Release the copies.
;;; The session keeps its layouts and the helpers this file defined, so
;;; such code still finds the file's own functions and structures before
;;; the FASL is loaded; other names resolve to their global definitions.
(defun release-file-session (s data parent)
  (flet ((empty (table) (make-hash-table :test (hash-table-test table))))
    (let ((own (empty (session-helpers s))) (inherited (session-helpers parent)))
      (maphash (lambda (name fn)
                 (unless (eq fn (gethash name inherited)) (setf (gethash name own) fn)))
               (session-helpers s))
      (funcall (egcl-prim::library-helper "%FORWARD-DESIGNATORS") (session-helpers s) own)
      (adjust-array data 0 :fill-pointer 0)
      (setf (session-actions s) (make-array 0 :adjustable t :fill-pointer 0)
            (session-inline-imports s) nil
            (session-helpers s) own
            (session-functions s) (empty (session-functions s))
            (session-helper-links s) (empty (session-helper-links s))
            (session-helper-generics s) (empty (session-helper-generics s))
            (session-constants s) (empty (session-constants s))
            (session-macros s) (empty (session-macros s))
            (session-compiler-macros s) (empty (session-compiler-macros s))
            (session-place-expanders s) (empty (session-place-expanders s))
            (session-types s) (empty (session-types s))))))

;; One revision per currently exported name. Keep the provider callable
;; in the ordinary traced pool of each importing body.
(defvar *loaded-inline* nil)

(defun fasl-inline-target (link)
  ;; Compare the pinned slot with the mutable named slot on each call.
  ;; A private fresh closure makes a missing or stale import miss.
  (let* ((name (second link))
         (entry (and *loaded-inline* (gethash name *loaded-inline*))))
    (if (and entry (equal (cdr entry) (cddr link))
             (fboundp name) (eq (car entry) (fdefinition name)))
        (car entry)
        (lambda () (error "Unmatched FASL inline reference ~S" link)))))

(defun fasl-link (s link installed)
  (case link
    (:read (egcl-prim::library-helper "%RESIDENT-VALUE"))
    (:bind #'helper-binding)
    (:resolve (funcall (egcl-prim::library-helper "%DESIGNATOR-RESOLVER")
                       (session-helpers s)))
    (t (ecase (first link)
         (:inline (fasl-inline-target link))
         (:layout-miss (layout-miss-helper s link))
         (:structure-error (structure-error-handler (second link)))
         (:name (or (helper-import s (second link)) (error "Missing FASL import")))
         (:local (or (aref installed (second link)) (error "Invalid local reference")))))))

(defun check-fasl-program (nodes count)
  ;; Validate the complete, straight-line program before any package
  ;; effects. REF operands are relative to the start of the literal pool.
  (let ((root (aref nodes 0)))
    (unless (and (simple-vector-p root) (<= 4 (length root) 9))
      (error "Invalid FASL program root"))
    (let* ((record (aref nodes (aref root 1)))
           (code (and (consp record) (eq (car record) :octets) (second record)))
           (end (1- (length code)))
           (index (and (plusp end) (- (aref code end) 64)))
           (effects (fasl-effects)))
      (unless (and index (<= 0 index) (< index (length effects))
                   (eq (or (< index 5) (eq (aref effects index) :layout)
                           (eq (aref effects index) :short-defsetf))
                       (zerop count)))
        (error "Invalid FASL effect or body count"))
      (let* ((kind (aref effects index)) (fields (fop-fields kind))
             (start (if (= fields 1) 1 (1+ fields))))
        (unless (and (= (length root) (+ fields 3))
                     (= end (+ start count))
                     (or (= fields 1) (= (aref code fields) (+ 16 fields))))
          (error "Invalid FASL operand stack"))
        (dotimes (i fields)
          (unless (= (aref code i) i) (error "Invalid FASL literal reference")))
        (dotimes (i count)
          (unless (= (aref code (+ start i)) 32) (error "Invalid FASL body operation")))
        kind))))

(defun check-fasl-core (nodes count high &optional locations)
  (unless (eq (check-fasl-program nodes count) :function) (setf locations nil))
  (let* ((root (aref nodes 0))
         (null-node (aref nodes (aref root 0)))
         (bodies (aref nodes (aref root 2))))
    (unless (equal null-node '(:symbol "COMMON-LISP" "NIL"))
      (error "Invalid FASL action tail"))
    (when (and (zerop count) (eq bodies null-node))
      (return-from check-fasl-core nil))
    (unless (and (simple-vector-p bodies) (= count (length bodies)))
      (error "Missing FASL body"))
    (let ((scratch (make-array 8 :adjustable t :fill-pointer 0)))
      ;; All arities share suffixes of one temporary operand list.
      ;; DECODE-OPERANDS consumes it synchronously and never mutates it.
      (vector-push-extend nil scratch)
      (labels ((fields (index size)
                 (let ((node (aref nodes index)))
                   (unless (and (simple-vector-p node)
                                (or (not size) (= size (length node))))
                     (error "Invalid FASL Core vector"))
                   node))
               (contract (entry)
                 ;; The spelling belongs to the file dictionary. Only
                 ;; opcode uses populate its private validation slot.
                 (unless (and (consp entry) (eq (car entry) :keyword))
                   (error "Invalid FASL opcode"))
                 (or (car (third entry))
                     (progn
                       ;; Cache a direct walk only for independent fields.
                       ;; Packet combinations and overlapping destinations
                       ;; still require the shared operand decoder.
                       (let* ((schema (egcl.abi::core-contract (find-symbol (second entry) :keyword)))
                              (roles (egcl.abi::core-contract-roles schema)))
                         (setf (car (third entry))
                               (if (and (not (eq :combine (egcl.abi::core-contract-packet schema)))
                                        (loop for role in roles
                                              always (member role '(:dst :src :imm :u32 :inputs))))
                                   ;; Fixed forms avoid a role walk per instruction.
                                   (cond ((equal roles '(:dst :src)) :two-homes)
                                         ((equal roles '(:dst :src :src)) :three-homes)
                                         ((equal roles '(:dst :imm)) :home-immediate)
                                         (t (cons :direct roles)))
                                   schema)))))))
        (dotimes (i count)
          (let* ((body (fields (aref bodies i) nil))
                 (core (progn
                         (unless (member (length body) '(2 3)) (error "Invalid FASL body"))
                         ;; Two more fields follow in a body with tail calls.
                         (fields (aref body 1)
                                 (if (= 11 (length (fields (aref body 1) nil))) 11 9))))
                 (homes (aref nodes (aref core 3)))
                 (record (aref nodes (aref core 4))) (at 0))
            (let* ((packed (and (consp record) (integerp (car record))))
                   (data (when packed (aref nodes (car record))))
                   (bytes (when packed
                            (unless (eq (car data) :octets) (error "Invalid FASL Core bytes"))
                            (second data)))
                   (refs (fields (if packed (cdr record) (aref core 4)) nil))
                   (bound (+ 32768 (length refs)))
                   (end (if packed (ash (length bytes) -1) (length refs))))
              (when (and packed (oddp (length bytes))) (error "Odd FASL Core size"))
              (unless (and (typep homes '(unsigned-byte 32)) (plusp end))
                (error "Invalid FASL Core header"))
              ;; Every token, including an opaque immediate, must be
              ;; checked before the first load action can run.
              (macrolet ((token (index)
                           `(if packed
                                (let* ((offset ,index) (p (+ offset offset))
                                       (v (or (egcl-prim:u16le bytes p)
                                              (+ (aref bytes p) (aref high (aref bytes (1+ p)))))))
                                  (cond ((typep v '(unsigned-byte 15)) v)
                                        ((typep (- bound v) '(integer 1 4294967295))
                                         (aref nodes (aref refs (- v 32768))))
                                        (t (error "Invalid FASL Core dictionary index"))))
                                (aref nodes (aref refs ,index)))))
                (loop until (eq at end) do
                  (let ((n (token at)))
                    (unless (and (typep n '(integer 2 4294967295))
                                 (typep (- (- end at) n) '(integer 1 4611686018427387903))
                                 (typep (token (1+ at)) '(unsigned-byte 32)))
                      (error "Invalid FASL instruction"))
                    (let ((schema (contract (token (+ at 2)))) (arity (- n 2)))
                      (incf at 3)
                      (cond
                        ((or (eq schema :two-homes) (eq schema :three-homes)
                             (eq schema :home-immediate))
                         (unless (eq arity (if (eq schema :three-homes) 3 2))
                           (error "Invalid fixed Core operand count"))
                         (egcl.abi::check-core-home (token at) homes)
                         (let ((second (token (1+ at))))
                           (if (eq schema :home-immediate)
                               (when (and locations packed (typep second '(unsigned-byte 15)))
                                 ;; Only a raw small immediate may vary, never a
                                 ;; reference that happens to denote an integer.
                                 (let ((p (+ at at 2)))
                                   (when (< (aref bytes (1+ p)) 128)
                                     (push (cons (car record) p) (cdr locations)))))
                               (egcl.abi::check-core-home second homes)))
                         (when (eq schema :three-homes)
                           (egcl.abi::check-core-home (token (+ at 2)) homes))
                         (incf at arity))
                        ((consp schema)
                          (let ((limit (+ at arity)))
                            (dolist (role (cdr schema))
                              (if (eq role :inputs)
                                  (loop until (eq at limit) do
                                    (egcl.abi::check-core-home (token at) homes)
                                    (incf at))
                                  (progn
                                    (when (eq at limit) (error "Missing Core operand ~S" role))
                                    (case role
                                      (:imm (token at))
                                      (:u32 (unless (typep (token at) '(unsigned-byte 32))
                                              (error "Invalid Core unsigned operand")))
                                      (otherwise
                                       (egcl.abi::check-core-home (token at) homes)))
                                    (incf at))))
                            (unless (eq at limit) (error "Surplus Core operands"))))
                        (t
                            (loop while (typep (- arity (length scratch)) '(integer 0 4294967295)) do
                              (vector-push-extend (cons nil (aref scratch (1- (length scratch)))) scratch))
                            (let ((args (aref scratch arity)))
                              (loop for cell on args do
                                (let ((value (token at)))
                                  (setf (car cell) (unless (eq value null-node) value)))
                                (incf at))
                              (egcl.abi::decode-operands schema args homes nil)))))))))))))))

(defun relocate-fasl-structures (s name body)
  ;; Reuse native text unless the loading image assigned different
  ;; layout numbers. Update retained Core for subsequent tiering too.
  (let* ((core (unpack-fasl-body name body))
         (ops (loop for op in (core-function-operations core)
                    when (eq (second op) :structure) collect op))
         (old (mapcar #'fourth ops))
         (descriptors (aref body 2)))
    (unless (= (length ops) (length descriptors))
      (error "Invalid structure relocation count"))
    (loop for op in ops for descriptor in descriptors
          do (setf (fourth op) descriptor))
    (link-resident-structures s core)
    (unless (equal old (mapcar #'fourth ops))
      (let* ((pools (aref body 0)) (old-links (aref pools 0))
             (links (make-array (length old-links) :adjustable t :fill-pointer t
                                :initial-contents old-links))
             (egcl.abi::*structure-error-link* (structure-error-links s links nil))
             (egcl.abi::*compact-object-records* t)
             (egcl.abi::*profile-t1* (helper-profile-mode core name t))
             (*helper-osr* name))
        (setf (aref body 1) (fasl-core-fields core))
        (prog1 (emit-core-t1 core 1 1)
          (setf (aref pools 0) (coerce links 'simple-vector)))))))

(defun fop-load-code (s name body span data installed i localp &optional cache)
  (let* ((pools (aref body 0)) (links (aref pools 0)))
    (let ((symbols (aref pools 1)))
      (dotimes (j (length symbols))
        (let ((sym (aref symbols j)))
          (when (stringp sym)
            (setf (aref symbols j)
                  (cond ((equal sym "%UNBOUND") (egcl-prim::library-helper "%UNBOUND"))
                        ((equal sym "*HANDLERS*") (egcl-prim::library-helper "*HANDLERS*"))
                        ((equal sym "*RESTARTS*") (egcl-prim::library-helper "*RESTARTS*"))
                        ((equal sym "*ASSOCIATIONS*") (egcl-prim::library-helper "*ASSOCIATIONS*"))
                        (t (error "Invalid FASL symbol import ~S" sym))))))))
    (dotimes (j (length links))
      (setf (aref links j) (fasl-link s (aref links j) installed)))
    (let* ((bytes (when (= (length body) 3) (relocate-fasl-structures s name body)))
           (input (live-helper-pools pools (aref body 1) localp nil nil cache))
           (fn (if bytes (egcl-prim:install-code bytes input 0 (length bytes))
                   (egcl-prim:install-code data input (car span) (cdr span)))))
      (when installed (setf (aref installed i) fn))
      (if localp (retain-local-core fn (or name :initializer) i body)
          (retain-loaded-core fn name body))
      fn)))

(defun apply-fasl-action (s root objects data digest &optional cache)
  ;; Preflight bounds the stack to six literal operands. LOAD-CODE
  ;; saves each callable by ordinal for later :LOCAL links.
  (let* ((code (aref root 1)) (bodies (aref root 2))
         (kind (aref (fasl-effects) (- (aref code (1- (length code))) 64)))
         (single (and (eq kind :function) (= (length objects) 1)))
         (installed (unless single (make-array (length objects) :initial-element nil)))
         (stack nil) (i 0))
    ;; Preflight proved PUSH 0, LOAD-CODE, FUNCTION and excluded local
    ;; imports. No operand stack or callable table can escape this group.
    (when single
      (let ((name (aref root 3)))
        (return-from apply-fasl-action
          (publish-loaded-function s name
            (fop-load-code s name (aref bodies 0) (aref objects 0) data nil 0 nil cache)))))
    (dotimes (pc (length code))
      (let ((op (aref code pc)))
        (cond ((< op 16) (push (aref root (+ 3 op)) stack))
              ((< op 32) (setf stack (list (nreverse stack))))
              ((= op 32)
               ;; Nested bodies are emitted before the defining function.
               (fop-load-code s (if (eq kind :inline-function) (caar stack) (car stack))
                              (aref bodies i) (aref objects i) data installed i
                              (and (< (1+ i) (length bodies))
                                   ;; Initializers can publish closures too.
                                   ;; Only their nested bodies lack a global
                                   ;; binding. Use the pinned callable as key.
                                   (member kind '(:function :inline-function :special
                                                  :constant-init :execute))))
               (incf i))
              (t (return-from apply-fasl-action
                   (apply-fasl-effect s kind
                                      (car stack) (when (plusp i) (aref installed (1- i)))
                                      installed digest))))))))

(defun apply-fasl-effect (s kind name fn installed digest)
  (let ((w (session-world s)))
    (ecase kind
      (:package
       (let ((pkg (registered-package w (string (car name)))))
         (if pkg
             (install-local-nicknames w pkg
               (local-nickname-bindings w (string (car name)) pkg nil (cdr name)))
             (process-top-level s (cons 'defpackage name) t nil))))
      (:declaim (setf (session-root s) (apply-declarations (session-root s) name)))
      (:select (setf *package* (select-package w name)))
      (:execute (funcall fn))
      (:constant-init (install-target-constant s name (funcall fn)))
      (:condition
       (destructuring-bind (class parents order slots defaults report) name
         (publish-condition-class s class parents order)
         (let ((plan (make-condition-plan :parents parents :precedence order :slots slots
                                          :defaults defaults :report report)))
           (setf (world-condition-plans w)
                 (acons class plan (remove class (world-condition-plans w) :key #'car))
                 (gethash class (session-condition-constructors s)) fn))))
      (:generic
       (destructuring-bind (generic signature order &optional lambda-list) name
         (if signature
             (let ((plan (progn (check-generic-binding s generic)
                                (ensure-generic-plan s generic order signature :defgeneric t))))
               (setf (cddr (generic-plan-state plan)) order)
               (when lambda-list (note-generic-lambda-list s plan lambda-list)))
             ;; Only a lambda list derived from a method (DEFMETHOD).
             (note-image-lambda-list s generic lambda-list t))))
      ((:method :reader-method)
       (destructuring-bind (generic qualifier specs signature &optional reader) name
         (let ((plan (ensure-generic-plan s generic specs signature nil t)))
           (when (egcl-prim::library-helper "%NATIVE-BODY" fn 6)
             ;; Do not print user objects from EQL specializers.
             (let* ((base (if (consp generic) (second generic) generic))
                    (package (symbol-package base))
                    (label (format nil "~A~A::~A/METHOD-~A"
                                   (if (consp generic) "SETF-" "")
                                   (if package (package-name package) "#")
                                   (symbol-name base)
                                   (if (symbolp qualifier) (symbol-name qualifier) "QUALIFIED"))))
               (dolist (spec specs)
                 (setf label (concatenate 'string label "/"
                                          (if (symbolp spec) (symbol-name spec) "EQL"))))
               ;; The last body is the method. Give its lifted functions
               ;; perf labels without naming them for reflection or tiering.
               (dotimes (i (1- (length installed)))
                 (egcl-prim::library-helper "%NATIVE-BODY" (aref installed i)
                                            (vector (format nil "~A/LOCAL-~D" label i))))
               (egcl-prim::library-helper "%NATIVE-BODY" fn (vector label))))
           (install-method-row s plan qualifier fn specs signature t reader nil
                               (and (eq qualifier :primary)
                                    (method-ignores-next-p (loaded-core fn)))))))
      (:constant
       ;; Decoding a container literal creates a fresh object even when
       ;; the source initializer returned the original constant. Preserve
       ;; identity only for an exact, element-for-element replay.
       (let* ((key (first name)) (value (second name))
              (old (gethash key (session-constants s))))
         (install-target-constant s key
           (if (or (and (vectorp old) (vectorp value)
                        (equal (array-element-type old) (array-element-type value))
                        (= (length old) (length value))
                        (every #'eql old value))
                   (and (hash-table-p old) (hash-table-p value)
                        (eq (hash-table-test old) (hash-table-test value))
                        (= (hash-table-count old) (hash-table-count value))
                        (loop for key being the hash-keys of old using (hash-value item)
                              always (multiple-value-bind (other present) (gethash key value)
                                       (and present (eql item other))))))
               old value))))
      (:special (declare-target-special s name) (funcall fn))
      (:layout
       ;; A separately compiled child must still have the prefix assumed
       ;; by its parent's accessors, including any overridden slots.
       (let* ((plan (if (vectorp name) (aref name 0) name))
              (parent (getf plan :parent)))
         (when parent
           (let ((base (gethash parent (structure-plans s plan))))
             (unless base (error "Missing included structure ~S" parent))
             (unless (equal (structure-signature base) (aref name 1))
               (error "Incompatible included structure ~S" parent))))
         (register-structure-plan s plan t)))
      (:function (publish-loaded-function s name fn))
      (:inline-function
       (unless *loaded-inline* (setf *loaded-inline* (make-hash-table :test #'equal)))
       (when (eq (second name) (fasl-inline-leaf (loaded-core fn)))
         (setf (gethash (first name) *loaded-inline*) (list fn (second name) digest)))
       (publish-loaded-function s (first name) fn))
      (:modify (setf (gethash (first name) (session-macros s))
                     (wrap-modify-expander s (second name) fn)))
      (:short-defsetf
       (setf (gethash (first name) (session-place-expanders s))
             (make-defsetf-expander s (list (second name)))))
      (:long-defsetf
       (setf (gethash (first name) (session-place-expanders s))
             (long-defsetf-expander (second name) fn)))
      (:place (setf (gethash name (session-place-expanders s)) fn))
      (:macro (setf (gethash name (session-macros s)) fn))
      (:declaration (setf (gethash name (session-declarations s)) fn))
      (:compiler-macro (setf (gethash name (session-compiler-macros s)) fn))
      (:type (setf (gethash name (session-types s)) fn)))))

(defun fasl-name-key (nodes index)
  ;; Work entirely with uninterned descriptions during preflight. Bound
  ;; the walk to the two conses of a compound function name.
  (let* ((name (aref nodes index)) (writer (and (consp name) (integerp (car name))))
         (base (if writer
                   (let ((tail (aref nodes (cdr name))))
                     (unless (and (equal (aref nodes (car name)) '(:symbol "COMMON-LISP" "SETF"))
                                  (equal (aref nodes (cdr tail)) '(:symbol "COMMON-LISP" "NIL")))
                       (error "Invalid FASL writer"))
                     (aref nodes (car tail)))
                   name)))
    ;; A private symbol constructed during decode cannot be an import key.
    (when (and (symbolp base) (null (symbol-package base)))
      (return-from fasl-name-key nil))
    (unless (and (consp base) (eq (car base) :symbol))
      (error "Invalid FASL function name"))
    (when (second base) (list (second base) (third base) writer))))

(defun fasl-leaf-op (node)
  (let ((op (and (consp node) (eq (car node) :keyword) (find-symbol (second node) :keyword))))
    (unless (member op '(:add :sub)) (error "Invalid FASL inline operation"))
    op))

(defun check-fasl-links (nodes count)
  (let* ((root (aref nodes 0)) (bodies (aref nodes (aref root 2))))
    (dotimes (i count)
      (let* ((body (aref nodes (aref bodies i))) (pools (aref nodes (aref body 0)))
             (links (aref nodes (aref pools 0))))
        (unless (and (simple-vector-p pools) (= (length pools) 4) (simple-vector-p links))
          (error "Invalid FASL pools"))
        (loop for index across links for link = (aref nodes index) do
          (if (eq (car link) :keyword)
              (unless (member (second link) '("READ" "BIND" "RESOLVE") :test #'equal)
                (error "Invalid FASL service"))
              (let* ((tag (aref nodes (car link))) (tail (aref nodes (cdr link)))
                     (kind (and (eq (car tag) :keyword) (find-symbol (second tag) :keyword))))
                (case kind
                  (:local
                   (let ((id (aref nodes (car tail))))
                     (unless (and (integerp id) (<= 0 id) (< id i))
                       (error "Invalid FASL local import"))))
                  (:inline
                   (fasl-name-key nodes (car tail))
                   (let* ((op (aref nodes (cdr tail))) (revision (aref nodes (cdr op))))
                     (fasl-leaf-op (aref nodes (car op)))
                     (unless (and (typep (aref nodes (car revision)) '(unsigned-byte 32))
                                  (equal (aref nodes (cdr revision)) '(:symbol "COMMON-LISP" "NIL")))
                       (error "Invalid FASL inline revision"))))
                  ((:name :structure-error :layout-miss))
                  (otherwise (error "Invalid FASL import"))))))))))

;; A run of definitions can have the same validated graph modulo Latin-1
;; spellings and small immediate operands. Derive a mask from the decoder's
;; actual record boundaries. Keep every tag, length, edge, symbol ID, opcode
;; and home significant. No hashes or assumptions about the emitter.
(defun fasl-pattern (nodes data start size offsets immediates)
  (let* ((root (aref nodes 0)) (last (1- (length nodes)))
         (name (aref nodes last)) (program (aref root 1))
         (mask (make-array size :element-type '(unsigned-byte 8) :initial-element 255))
         (patches nil) (names nil) (octets nil) (vectors nil) (pairs nil))
    ;; Exactly one dictionary addition, after every reference. Exclude
    ;; special spellings (NIL and SETF) used in structural checks.
    (unless (and (= last (aref root 3)) (consp name) (eq :symbol (car name))
                 (second name) (not (equal "COMMON-LISP" (second name)))
                 (eql 17 (aref data (aref offsets last))))
      (return-from fasl-pattern nil))
    (dotimes (i (length nodes))
      (let* ((pos (aref offsets i)) (tag (aref data pos)) (node (aref nodes i)))
        (cond
          ((or (>= tag 128) (= tag 14)))
          ((= tag 15) (push (cons i node) vectors))
          ((= tag 19) (push i pairs))
          ((= tag 18) (push i names))
          ((= tag 17)
           (when (= i last) (push i names))
           (unless (or (= i last) (symbolp node)) (return-from fasl-pattern nil))
           (let* ((n (length (if (= i last) (third name) (symbol-name node))))
                  (p (- (if (= i last) size (- (aref offsets (1+ i)) start)) n)))
             (dotimes (j n) (setf (aref mask (+ p j)) 0))
             (push (list i p n) patches)))
          ((= tag 12)
           (push i octets)
           (let ((p (+ (- pos start) 5)))
             (push (list i p (length (second node))) patches)
             (unless (= i program)
               (dolist (entry immediates)
                 (when (= i (car entry))
                   (let ((at (+ p (cdr entry))))
                     (setf (aref mask at) 0 (aref mask (1+ at)) 128)))))))
          (t (return-from fasl-pattern nil)))))
    ;; The mask fixes every node kind. Record the ordered dictionary
    ;; references, octet wrappers and edge shells once for the whole run.
    ;; Each action consumes a private node vector, including the first.
    (vector (copy-seq nodes) start mask patches
            (vector (nreverse names) octets vectors pairs))))

(defun match-fasl-pattern (pattern data start size symbols)
  (let ((mask (aref pattern 2)))
    (when (and (= size (length mask))
               (eql 1 (egcl-prim:equal-octets data data start size (aref pattern 1) mask)))
      (let* ((source (aref pattern 0)) (nodes (make-array (length source))))
        (dotimes (i (length nodes)) (setf (aref nodes i) (aref source i)))
        (dolist (patch (aref pattern 3))
          (let* ((i (first patch)) (p (+ start (second patch))) (n (third patch))
                 (x (aref source i)))
            (setf (aref nodes i)
                  (if (and (consp x) (eq (car x) :octets))
                      (let ((v (make-array n :element-type '(unsigned-byte 8))))
                        (unless (egcl-prim:copy-octets v 0 data p n)
                          (dotimes (j n) (setf (aref v j) (aref data (+ p j)))))
                        (list :octets v))
                      (let ((name (egcl-prim:make-base-string n 0)))
                        (dotimes (j n) (setf (char name j) (code-char (aref data (+ p j)))))
                        (if (symbolp x)
                            (egcl-prim::library-helper "%NEW-SYMBOL" name nil)
                            (list :symbol (second x) name)))))))
        ;; Extend the file dictionary as DECODE-METADATA would, in node
        ;; order: each new uninterned symbol, then the last spelling.
        (dotimes (i (1- (length nodes)))
          (when (and (symbolp (aref source i)) (not (eq (aref source i) (aref nodes i))))
            (vector-push-extend (aref nodes i) symbols)))
        (vector-push-extend (aref nodes (1- (length nodes))) symbols)
        nodes))))

(defun read-native-file (s file &optional imports)
  ;; The caller consumed the distinguishing NUL byte. Reject a different
  ;; image and check all sections before performing any load actions.
  (dolist (x (cdr (fasl-header)))
    (unless (eql (read-byte file nil) x) (error "Incompatible FASL")))
  (loop for c across (egcl-ext::%build-fingerprint) do
    (unless (eql (read-byte file nil) (char-code c)) (error "Wrong FASL build")))
  (flet ((word () (loop for i from 0 below 4 sum (ash (read-byte file) (* 8 i)))))
    (let ((size (word)) (digest (word)) (start (file-position file)))
      (file-position file :end)
      (unless (= (+ start size) (file-position file)) (error "Wrong FASL size"))
      (file-position file start)
      (let ((data (make-array size :element-type '(unsigned-byte 8))) (at 0) (actions nil) (pattern nil) (previous-size 0)
            (symbols (make-array 64 :adjustable t :fill-pointer 0))
            (target (fasl-target)) (inline-op (+ 64 (position :inline-function (fasl-effects))))
            (high (metadata-high-bytes)) (*active-compile-session* s))
        (unless (and (= size (read-sequence data file)) (= digest (fasl-checksum data)))
          (error "Corrupt FASL"))
        (labels ((uint ()
                   (unless (<= (+ at 4) size) (error "Short FASL field"))
                   (let ((lo (aref data at)) (mid (aref data (+ at 1)))
                         (hi (aref data (+ at 2))) (top (aref data (+ at 3))))
                     (incf at 4)
                     (+ lo (aref high mid)
                        (if (eql hi 0) 0 (ash hi 16))
                        (if (eql top 0) 0 (ash top 24)))))
                 (section ()
                   (let* ((n (uint)) (end (+ at n)))
                     (unless (<= end size) (error "Short FASL section"))
                     (prog1 (cons at end) (setf at end)))))
          (loop while (< at size) do
            (let* ((start at) (metadata (section)) (count (uint)))
              (unless (<= (* 4 count) (- size at)) (error "Invalid FASL count"))
              (let ((objects (make-array count)))
                (dotimes (i count)
                  (let ((span (section)))
                    ;; The object verifier also accepts cross-target input.
                    ;; Native LOAD requires the target of this very image.
                    (unless (and (>= (- (cdr span) (car span)) 8)
                                 (= (aref data (+ (car span) 4)) target)
                                 (egcl-prim:install-code data nil (car span) (cdr span)))
                      (error "Invalid FASL object"))
                    (setf (aref objects i) span)))
                (let* ((p (car metadata)) (n (- (cdr metadata) p))
                       (hit (and pattern (= count 1) (match-fasl-pattern pattern data p n symbols)))
                       (locations (and (not hit) (not imports) (= count 1) (= n previous-size)
                                       (<= n 4096) (cons nil nil)))
                       (nodes (or hit (decode-metadata nil data p (cdr metadata) high symbols locations))))
                  (setf previous-size n)
                  (unless hit (check-fasl-core nodes count high locations))
                  (let ((binding (and (plusp count) (fasl-block-checksum data start at))))
                    (when (and binding (/= binding (uint)))
                      (error "Mismatched FASL Core and native objects"))
                    (unless hit
                      (check-fasl-links nodes count)
                      (setf pattern (and locations (cdr locations)
                                         (fasl-pattern nodes data p n (car locations) (cdr locations)))))
                    (let* ((root (aref nodes 0)) (code (second (aref nodes (aref root 1)))))
                      (when (= (aref code (1- (length code))) inline-op)
                        (let ((key (fasl-name-key nodes (aref root 3)))
                              (op (fasl-leaf-op (aref nodes (aref root 4)))))
                          (when (and imports key) (setf (gethash key imports) (list op binding))))))
                    (unless imports (push (list nodes objects binding (and pattern (aref pattern 4))) actions))))))))
        (values (nreverse actions) data)))))

(defun fasl-inline-imports (s files)
  ;; Index exact package and symbol spellings, even for SETF names.
  ;; The provider might define a package that does not exist here.
  (let ((index (make-hash-table :test #'equal)))
    (dolist (path files)
      (with-open-file (file path :element-type '(unsigned-byte 8))
        (unless (eql 0 (read-byte file nil)) (error "Expected native FASL"))
        (read-native-file s file index)))
    index))

(defun load-native-file (s file)
  (multiple-value-bind (actions data) (read-native-file s file)
    (let* ((w (session-world s)) (previous (world-current w)) (*active-compile-session* s)
           ;; One worker dictionary per load, only for repeated graph shapes.
           (cache (cons nil nil)))
      (unwind-protect
           (progn
             (setf (world-current w) *package*)
             (dolist (action actions)
               (apply-fasl-action s (materialize-literal w (first action) t (fourth action))
                                  (second action) data (third action) (and (fourth action) cache))))
        (setf (world-current w) previous))))
  t)
