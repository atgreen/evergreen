;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Operand roles are in source order. :inputs and :outputs consume the
;;; remaining homes, :parameters preserves a list of immediates. An :empty
;;; destination explicitly discards the primary in the call encoding.
(in-package #:egcl.abi)

;; One :OCTET-SUM commits at most this many bytes between polls.
;; The selector and both native encoders must agree on this bound.
(defconstant +octet-sum-chunk+ 256)

(defstruct core-contract
  roles (effect :pure) (result :none) (control :next)
  (safepoint nil) (packet :same) (support :both)
  ;; Proof required to skip a repeated evaluation. NIL forbids reuse.
  ;; :stable needs invariant inputs, :exact also needs exact arithmetic,
  ;; :shape needs a simple vector, :length its length operation. Calls
  ;; require an identified callee and packets a complete producer/consumer.
  (reuse nil)
  ;; Establishes a landing that a nonlocal exit can reach.
  (landing nil))

;;; Every operation name, in definition order. Derived lists keep it.
(defvar *core-operations* nil)

(defparameter *core-contracts*
  (let ((table (make-hash-table :test #'eq)) (order nil))
    (flet ((define (names roles effect result &rest properties)
             (let ((contract (apply #'make-core-contract :roles roles :effect effect
                                    :result result properties)))
               (dolist (name names)
                 (assert (not (gethash name table)))
                 (push name order)
                 (setf (gethash name table) contract)))))
      (define '(:constant :symbol) '(:dst :imm) :pure :one :reuse :stable)
      (define '(:string) '(:dst :imm) :pure :one)
      (define '(:literal :character) '(:dst :imm) :pure :one :reuse :stable)
      (define '(:nil) '(:dst) :pure :one :reuse :stable)
      (define '(:copy) '(:dst :src) :pure :one :reuse :stable)
      (define '(:fixnum-test) '(:dst :src :src :parameter :parameter) :pure :one :reuse :stable)
      (define '(:tag-test) '(:dst :src :src :parameter) :pure :one :reuse :stable)
      (define '(:car) '(:dst :src :failure-slot) :checked :one)
      (define '(:cdr) '(:dst :src :failure-slot) :checked :one :reuse :shape)
      (define '(:char-code :code-char) '(:dst :src :failure-slot) :checked :one)
      (define '(:array-size) '(:dst :src) :checked :one :reuse :shape)
      (define '(:bits-single :single-bits) '(:dst :src) :checked :one)
      (define '(:svref :aref :char :schar) '(:dst :src :src :failure-slot) :checked :one)
      (define '(:store :svstore :char-store :schar-store)
              '(:dst :src :src :src :failure-slot) :runtime :one)
      (define '(:add :sub :logand) '(:dst :src :src :failure-slot) :checked :one :reuse :exact)
      (define '(:logior :logxor) '(:dst :src :src :failure-slot) :checked :one :support :general :reuse :exact)
      (define '(:cons-ref)
              '(:dst :src :src) :checked :one)
      (define '(:ash-right) '(:dst :src :src) :checked :one :support :general :reuse :exact)
      (define '(:u16le) '(:dst :src :src) :checked :one :support :general)
      (define '(:try-ash) '(:dst :src :src) :pure :one :support :general :reuse :stable)
      ;; The immediate is (kind divisor) or :LOGCOUNT or :INTEGER-LENGTH.
      ;; The source is a proven fixnum.
      (define '(:divide-immediate :bit-measure) '(:dst :src :imm) :pure :one :support :general :reuse :stable)
      ;; Any value and the octets of a Latin-1 literal. This reads mutable
      ;; storage, so it is not pure.
      (define '(:literal-test) '(:dst :src :imm) :checked :one :support :general)
      ;; A fixnum dividend and a positive fixnum divisor.
      (define '(:fixnum-divide) '(:dst :src :src :imm) :pure :one :support :general :reuse :stable)
      (define '(:cons) '(:dst :src :src) :allocate :one :safepoint :poll)
      (define '(:check-end) '(:src) :checked :none)
      (define '(:format) '(:dst :u32 :inputs) :runtime :one)
      (define '(:structure :key-call :process-env :install-code :symbol-cell) '(:dst :imm :inputs) :runtime :one)
      (define '(:vector-call) '(:dst :imm :inputs) :runtime :one :reuse :length)
      (define '(:bind-special :write-special) '(:src :u32) :dynamic :none)
      (define '(:read-special) '(:dst :u32) :dynamic :one)
      (define '(:bind-symbol :bind-lists) '(:src :src) :dynamic :none :support :general)
      (define '(:bind-symbols) '(:inputs) :dynamic :none :support :general)
      (define '(:unbind-specials) '(:u32) :dynamic :none :support :general)
      (define '(:bind-current) '(:dst :inputs) :dynamic :one :support :general)
      (define '(:try-rebind) '(:dst :src :src) :dynamic :one :support :general)
      (define '(:bind-progv) '(:src) :dynamic :none :support :general)
      (define '(:end-progv) nil :dynamic :none :support :general)
      (define '(:unbind-special) nil :dynamic :none)

      (define '(:label) '(:imm) :pure :none :control :label :reuse :stable)
      (define '(:jump) '(:imm) :pure :none :control :jump :reuse :stable)
      (define '(:short-group :full-group) '(:src :src :imm) :pure :none :control :exit :support :general)
      (define '(:exit-lt) '(:src :src :imm) :checked :none :control :exit :support :general :reuse :exact)
      (define '(:exit-ge) '(:src :src :imm) :checked :none :control :exit :reuse :exact)
      (define '(:branch-real-ge) '(:src :src :imm :failure-slot) :runtime :none :control :exit :reuse :exact)
      (define '(:branch-eq) '(:src :src :imm) :pure :none :control :eq :reuse :stable)
      (define '(:branch-nil) '(:src :imm) :pure :none :control :nil :reuse :stable)
      (define '(:poll) nil :poll :none :safepoint :poll :reuse :shape)
      (define '(:octet-sum) '(:out-list :inputs) :runtime :homes :support :canonical)
      (define '(:double-run :double-reduce :double-map :double-loop) '(:imm :out-list :inputs) :runtime :homes :support :canonical)
      (define '(:inline-keep) '(:inputs) :pure :none :support :canonical)
      (define '(:inline-publish) '(:inputs) :packet :packet :packet :peek :support :canonical)
      (define '(:inline-guard) '(:u32 :inputs) :checked :none :support :canonical)
      (define '(:word-inline :field-inline) '(:dst :imm :inputs) :checked :one :support :canonical)
      (define '(:environment) '(:dst) :dynamic :one :support :general)
      (define '(:cell-store) '(:src :src) :runtime :none :support :general)
      (define '(:closure) '(:dst :src :src) :runtime :one :support :general)
      (define '(:function) '(:dst :u32) :dynamic :one)
      (define '(:invoke) '(:dst :src :inputs) :call :primary :safepoint :call :support :general)
      (define '(:save-invoke) '(:empty :src :inputs) :call :packet
              :safepoint :call :packet :push :support :general)
      (define '(:invoke-packet) '(:parameter :src) :packet :packet
              :packet :combine :safepoint :call :support :general)
      (define '(:call) '(:dst :u32 :inputs) :call :primary :safepoint :call :reuse :call)
      (define '(:save-call) '(:empty :u32 :inputs) :call :packet
              :safepoint :call :packet :push :reuse :call)
      (define '(:forward-call) '(:empty :u32 :inputs) :call :multiple
              :safepoint :call :control :return :packet :empty)
      (define '(:return) '(:inputs) :consume :multiple :control :return :packet :empty)
      (define '(:return-saved) nil :packet :multiple :control :return :packet :last)
      (define '(:save-values) '(:inputs) :packet :packet :packet :push :reuse :packet)
      (define '(:pack-arguments) '(:dst :u32) :packet :one :packet :peek-groups)
      (define '(:combine-values) '(:parameter :parameter) :packet :packet
              :packet :combine :safepoint :conditional-call)
      (define '(:peek-primary) '(:dst) :packet :one :packet :peek)
      (define '(:pop-value) '(:out :out) :packet :homes :packet :peek)
      (define '(:extend-values) '(:dst :src) :packet :one :packet :peek)
      (define '(:bind-values) '(:outputs) :packet :homes :packet :pop :reuse :packet)
      (define '(:nth-value) '(:dst :src) :packet :one :packet :pop)

      ;; Explicit template and canonical-home probes, outside preview T2.
      (define '(:require-cons) '(:src) :checked :none :support :canonical)
      (define '(:rational-product :integer-product :rational-divide :real-compare :ieee-compare)
              '(:dst :src :src :failure-slot) :runtime :one :support :general :reuse :exact)
      (define '(:rational-numerator :rational-denominator) '(:dst :src :failure-slot) :runtime :one :support :general :reuse :exact)
      (define '(:words-double :make-complex) '(:dst :src :src) :runtime :one :support :general)
      (define '(:double-low :double-high :complex-real :complex-imag) '(:dst :src) :checked :one :support :general)
      (define '(:single-add :single-mul) '(:dst :src :src) :checked :one :support :canonical)
      (define '(:fixnum-add) '(:dst :src :src :imm) :checked :one
              :control :miss :support :canonical)
      (define '(:numeric-failure) nil :checked :none :control :transfer :reuse :exact)

      (define '(:osr-header) '(:parameters) :poll :none :safepoint :poll :support :t1)
      (define '(:checkpoint) '(:imm) :poll :none :safepoint :poll :support :t1)
      (define '(:push-block) '(:dst :imm) :dynamic :one :support :general :landing t)
      (define '(:push-tags) '(:dst :parameters) :dynamic :one :support :general :landing t)
      (define '(:push-catch) '(:src :imm) :dynamic :none :support :general :landing t)
      (define '(:push-cleanup) '(:imm) :dynamic :none :support :general :landing t)
      (define '(:pop-catch :pop-target :begin-cleanup :end-cleanup)
              nil :dynamic :none :support :general)
      (define '(:throw :return-from) '(:src) :dynamic :none :control :transfer :packet :peek :support :general)
      (define '(:go) '(:src :u32) :dynamic :none :control :transfer :support :general)
      (define '(:take-primary) '(:dst) :dynamic :primary :packet :pop :support :general))
    (setf *core-operations* (nreverse order))
    table))

(declaim (inline core-contract core-safepoint after-call-p))
;; A linked LENGTH carries its condition handler alongside the mode.
;; Its variable input list still contains only homes.
(defun vector-length-mode-p (mode)
  (eq (if (consp mode) (car mode) mode) :length))

(defun core-contract (name)
  (or (gethash name *core-contracts*) (error "Unknown Core operation ~S" name)))

(defun core-operand (form role &optional (occurrence 0))
  "Read a role in an encoded Core row. Repeated roles count from zero.
A variadic role returns the existing tail, including an empty tail."
  (let ((args (cddr form)))
    (dolist (field (core-contract-roles (core-contract (second form))))
      (when (eq field role)
        (when (zerop occurrence)
          (return-from core-operand
            (if (member role '(:inputs :outputs :parameters)) args (car args))))
        (decf occurrence))
      (pop args))
    (error "No ~S operand at this occurrence in ~S" role (second form))))

(defmacro define-core-readers (&rest definitions)
  `(progn
     ,@(loop for (name role) in definitions collect
             `(defun ,name (form &optional (occurrence 0))
                (core-operand form ,role occurrence)))))

(define-core-readers (core-source :src) (core-destination :dst) (core-immediate :imm))

(defmacro with-core-operands (bindings &body body)
  ;; Bind from already matched rows. The role list remains the only
  ;; authority for operand order, including optional failure slots.
  `(let ,(loop for (name row role . index) in bindings collect
               `(,name (core-operand ,row ,role ,@index)))
     ,@body))

;;; Properties derived from the contracts. Use these, not lists of names.
(defun core-terminal-p (op)
  "OP ends its block: nothing falls through to the next operation."
  (member (core-contract-control (core-contract op)) '(:jump :return :transfer)))

(defun core-leaves-body-p (op)
  "OP returns or transfers control out of the body; no jump follows it."
  (member (core-contract-control (core-contract op)) '(:return :transfer)))

(defun core-failure-linked-p (op)
  "OP carries a failure slot that linking binds to its condition handler."
  (member :failure-slot (core-contract-roles (core-contract op))))

(defun core-landing-p (op)
  "OP establishes a landing that a nonlocal exit can reach."
  (core-contract-landing (core-contract op)))

(defun core-operations-where (predicate)
  "The operations satisfying PREDICATE, in definition order."
  (remove-if-not predicate *core-operations*))

(defun core-safepoint (contract args)
  (case (core-contract-safepoint contract)
    (:conditional-call (and (second args) :call))
    (otherwise (core-contract-safepoint contract))))

(defun after-call-p (contract point)
  ;; Forwarding has a call map but no continuation in this frame.
  (and (eq :call point)
       (eq :next (core-contract-control contract))))

(defun packet-depth-after (contract args depth)
  (flet ((require-count (count)
           (check-type count (unsigned-byte 32))
           (when (> count depth) (error "Missing saved packets"))))
    (ecase (core-contract-packet contract)
      (:same depth)
      (:empty (unless (zerop depth) (error "Unconsumed saved values")) 0)
      (:last (unless (= depth 1) (error "Invalid saved return")) 0)
      (:push (1+ depth))
      (:peek (require-count 1) depth)
      (:pop (require-count 1) (1- depth))
      (:peek-groups (require-count (second args)) depth)
      (:combine (require-count (first args)) (1+ (- depth (first args)))))))

(defun check-core-home (x homes)
  (unless (typep x '(unsigned-byte 32)) (error "Bad home ~S" x))
  ;; Both words are unsigned. A positive difference proves the bound
  ;; without constructing a rest list for a generic comparison in T1.
  (unless (typep (- homes x) '(integer 1 4294967295))
    (error "Home ~D outside frame" x))
  x)

(defun decode-operands (contract args homes &optional (collect t))
  "Return reads, primary destination, packet destinations, immediate and failure link.
A linked nonbranch also keeps its link in the immediate for existing SSA users.
With COLLECT false, validate only. Keep output and packet checks in both modes."
  (check-type homes (unsigned-byte 32))
  (let (reads dst outputs imm parameters failure)
    (dolist (role (core-contract-roles contract))
      (case role
        (:inputs
         (dolist (src args)
           (check-core-home src homes)
           (when collect (push src reads)))
         (setf args nil))
        (:out-list
         (unless (and args (consp (car args))) (error "Missing result homes"))
         (dolist (out (pop args)) (push (check-core-home out homes) outputs)))
        (:outputs (dolist (out args) (push (check-core-home out homes) outputs)) (setf args nil))
        (:parameters (setf imm args args nil))
        (:failure-slot
         (when args
           (setf failure (pop args))
           (check-type failure (unsigned-byte 32))
           ;; Conditional branches already use IMM for the destination.
           (unless (eq (core-contract-control contract) :exit)
             (setf imm failure))))
        (otherwise
         (unless args (error "Missing Core operand ~S" role))
         (let ((arg (pop args)))
           (ecase role
             (:dst (setf dst (check-core-home arg homes)))
             (:src (check-core-home arg homes) (when collect (push arg reads)))
             (:out (push (check-core-home arg homes) outputs))
             (:empty (assert (null arg)))
             (:imm (setf imm arg))
             (:u32 (check-type arg (unsigned-byte 32)) (setf imm arg))
             (:parameter
              (when (or collect (eq (core-contract-packet contract) :combine))
                (push arg parameters))))))))
    (when args (error "Surplus Core operands ~S" args))
    (when (and outputs (/= (length outputs) (length (remove-duplicates outputs))))
      (error "Overlapping packet destinations"))
    (when parameters (setf imm (nreverse parameters)))
    (when (eq (core-contract-packet contract) :combine)
      (check-type (first imm) (unsigned-byte 32))
      (check-type (second imm) (or null (unsigned-byte 32))))
    (when collect (values (nreverse reads) dst (nreverse outputs) imm failure))))

(defun encode-operands (contract reads dst outputs immediate &optional failure)
  (loop for role in (core-contract-roles contract)
        append (ecase role
                 (:inputs reads) (:out-list (list outputs)) (:outputs outputs) (:parameters immediate)
                 (:failure-slot (let ((slot (if (eq (core-contract-control contract) :exit)
                                                 failure immediate)))
                                  (when slot (list slot))))
                 (:dst (list dst)) (:src (list (pop reads))) (:out (list (pop outputs)))
                 (:empty (list nil)) ((:imm :u32) (list immediate))
                 (:parameter (list (pop immediate))))))
