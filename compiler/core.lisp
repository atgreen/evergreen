;;; Operand roles are in source order. :inputs and :outputs consume the
;;; remaining homes, :parameters preserves a list of immediates. An :empty
;;; destination explicitly discards the primary in the call encoding.
(in-package #:egcl.abi)

(defstruct core-contract
  roles (effect :pure) (result :none) (control :next)
  (safepoint nil) (packet :same) (support :both))

(defparameter *core-contracts*
  (let ((table (make-hash-table :test #'eq)))
    (flet ((define (names roles effect result &rest properties)
             (let ((contract (apply #'make-core-contract :roles roles :effect effect
                                    :result result properties)))
               (dolist (name names)
                 (assert (not (gethash name table)))
                 (setf (gethash name table) contract)))))
      (define '(:constant :symbol :string :literal :character) '(:dst :imm) :pure :one)
      (define '(:nil) '(:dst) :pure :one)
      (define '(:copy) '(:dst :src) :pure :one)
      (define '(:fixnum-test) '(:dst :src :src :parameter :parameter) :pure :one)
      (define '(:tag-test) '(:dst :src :src :parameter) :pure :one)
      (define '(:car :cdr :array-size :char-code) '(:dst :src) :checked :one)
      (define '(:cons-ref :char :aref :svref :add :sub :logand)
              '(:dst :src :src) :checked :one)
      (define '(:cons) '(:dst :src :src) :allocate :one :safepoint :poll)
      (define '(:check-end) '(:src) :checked :none)
      (define '(:format) '(:dst :u32 :inputs) :runtime :one)
      (define '(:structure :key-call :vector-call) '(:dst :imm :inputs) :runtime :one)
      (define '(:bind-special :write-special) '(:src :u32) :dynamic :none)
      (define '(:read-special) '(:dst :u32) :dynamic :one)
      (define '(:unbind-special) nil :dynamic :none)

      (define '(:label) '(:imm) :pure :none :control :label)
      (define '(:jump) '(:imm) :pure :none :control :jump)
      (define '(:short-group :full-group) '(:src :src :imm) :pure :none :control :exit :support :general)
      (define '(:exit-lt) '(:src :src :imm) :checked :none :control :exit :support :general)
      (define '(:exit-ge) '(:src :src :imm) :checked :none :control :exit)
      (define '(:branch-eq) '(:src :src :imm) :pure :none :control :eq)
      (define '(:branch-nil) '(:src :imm) :pure :none :control :nil)
      (define '(:poll) nil :poll :none :safepoint :poll)
      (define '(:inline-keep) '(:inputs) :pure :none :support :canonical)
      (define '(:inline-publish) '(:inputs) :packet :packet :packet :peek :support :canonical)
      (define '(:inline-guard) '(:u32 :inputs) :checked :none :support :canonical)
      (define '(:function) '(:dst :u32) :dynamic :one :support :general)
      (define '(:invoke) '(:dst :src :inputs) :call :primary :safepoint :call :support :general)
      (define '(:save-invoke) '(:empty :src :inputs) :call :packet
              :safepoint :call :packet :push :support :general)
      (define '(:invoke-packet) '(:parameter :src) :packet :packet
              :packet :combine :safepoint :call :support :general)
      (define '(:call) '(:dst :u32 :inputs) :call :primary :safepoint :call)
      (define '(:save-call) '(:empty :u32 :inputs) :call :packet
              :safepoint :call :packet :push)
      (define '(:forward-call) '(:empty :u32 :inputs) :call :multiple
              :safepoint :call :control :return :packet :empty)
      (define '(:return) '(:inputs) :consume :multiple :control :return :packet :empty)
      (define '(:return-saved) nil :packet :multiple :control :return :packet :last)
      (define '(:save-values) '(:inputs) :packet :packet :packet :push)
      (define '(:pack-arguments) '(:dst :u32) :packet :one :packet :peek-groups)
      (define '(:combine-values) '(:parameter :parameter) :packet :packet
              :packet :combine :safepoint :conditional-call)
      (define '(:pop-value) '(:out :out) :packet :homes :packet :peek)
      (define '(:extend-values) '(:dst :src) :packet :one :packet :peek)
      (define '(:bind-values) '(:outputs) :packet :homes :packet :pop)
      (define '(:nth-value) '(:dst :src) :packet :one :packet :pop)

      ;; Explicit template and canonical-home probes, outside preview T2.
      (define '(:require-cons) '(:src) :checked :none :support :canonical)
      (define '(:single-add :single-mul) '(:dst :src :src) :checked :one :support :canonical)
      (define '(:fixnum-add) '(:dst :src :src :imm) :checked :one
              :control :miss :support :canonical)
      (define '(:numeric-failure) nil :checked :none :control :transfer :support :canonical)

      (define '(:osr-header) '(:parameters) :poll :none :safepoint :poll :support :t1)
      (define '(:checkpoint) '(:imm) :poll :none :safepoint :poll :support :t1)
      (define '(:push-block) '(:dst :imm) :dynamic :one :support :general)
      (define '(:push-tags) '(:dst :parameters) :dynamic :one :support :general)
      (define '(:push-catch) '(:src :imm) :dynamic :none :support :general)
      (define '(:push-cleanup) '(:imm) :dynamic :none :support :general)
      (define '(:pop-catch :pop-target :begin-cleanup :end-cleanup)
              nil :dynamic :none :support :general)
      (define '(:throw :return-from) '(:src) :dynamic :none :control :transfer :packet :peek :support :general)
      (define '(:go) '(:src :u32) :dynamic :none :control :transfer :support :general)
      (define '(:take-primary) '(:dst) :dynamic :primary :packet :pop :support :general))
    table))

(declaim (inline core-contract core-safepoint after-call-p))
(defun core-contract (name)
  (or (gethash name *core-contracts*) (error "Unknown Core operation ~S" name)))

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

(defun decode-operands (contract args homes)
  "Return reads, primary destination, packet destinations and immediate."
  (let (reads dst outputs imm parameters)
    (flet ((home (x)
             (unless (typep x '(unsigned-byte 32)) (error "Bad home ~S" x))
             (unless (< x homes) (error "Home ~D outside frame" x))
             x))
      (dolist (role (core-contract-roles contract))
        (case role
          (:inputs (dolist (src args) (push (home src) reads)) (setf args nil))
          (:outputs (dolist (out args) (push (home out) outputs)) (setf args nil))
          (:parameters (setf imm args args nil))
          (otherwise
           (unless args (error "Missing Core operand ~S" role))
           (let ((arg (pop args)))
             (ecase role
               (:dst (setf dst (home arg)))
               (:src (push (home arg) reads))
               (:out (push (home arg) outputs))
               (:empty (assert (null arg)))
               (:imm (setf imm arg))
               (:u32 (check-type arg (unsigned-byte 32)) (setf imm arg))
               (:parameter (push arg parameters)))))))
      (when args (error "Surplus Core operands ~S" args))
      (when (and outputs (/= (length outputs) (length (remove-duplicates outputs))))
        (error "Overlapping packet destinations"))
      (when parameters (setf imm (nreverse parameters)))
      (when (eq (core-contract-packet contract) :combine)
        (check-type (first imm) (unsigned-byte 32))
        (check-type (second imm) (or null (unsigned-byte 32))))
      (values (nreverse reads) dst (nreverse outputs) imm))))

(defun encode-operands (contract reads dst outputs immediate)
  (loop for role in (core-contract-roles contract)
        append (ecase role
                 (:inputs reads) (:outputs outputs) (:parameters immediate)
                 (:dst (list dst)) (:src (list (pop reads))) (:out (list (pop outputs)))
                 (:empty (list nil)) ((:imm :u32) (list immediate))
                 (:parameter (list (pop immediate))))))
