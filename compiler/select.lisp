;;; Target selection on pruned SSA. Keep the original instruction on
;;; every operation for effects, packet state and recovery positions.
(in-package #:egcl.xc)

(defstruct machine-op source opcode inputs outputs immediate tie clobbers)
(defstruct machine-function cfg target regions blocks sites)

(defun tagged-operands (names)
  (remove-if-not (lambda (name) (eq :tagged (ssa-name-kind name))) names))

(defun target-immediate (target op range)
  ;; Constants in Core are mathematical integers. Machine operands are
  ;; already tagged. AArch64 logical immediates need a separate encoding.
  (when (and range (= (car range) (cdr range)))
    (let ((bits (ash (car range) 1)))
      (when (ecase target
              (:x64 (typep bits '(signed-byte 32)))
              (:aarch64 (and (member op '(:add :sub))
                             (typep bits '(unsigned-byte 12)))))
        bits))))

(defun select-operation (inst target analysis)
  (let* ((op (instruction-op inst))
         (inputs (tagged-operands (instruction-inputs inst)))
         (outputs (tagged-operands (instruction-results inst)))
         (fold (and analysis (gethash inst (range-analysis-constants analysis)))))
    (cond
      (fold
       (make-machine-op :source inst :opcode :literal :outputs outputs
                        :immediate (ash fold 1)))
      ((and analysis (gethash inst (range-analysis-safe analysis)))
       (assert (and (member op '(:add :sub :logand))
                    (= 2 (length inputs)) (= 1 (length outputs))))
       (let* ((ranges (gethash inst (range-analysis-inputs analysis)))
              (imm (target-immediate target op (second ranges))))
         (when (and (null imm) (member op '(:add :logand)))
           (setf imm (target-immediate target op (first ranges)))
           (when imm (setf inputs (reverse inputs))))
         (make-machine-op :source inst :opcode op
                          :inputs (if imm (list (first inputs)) inputs)
                          :outputs outputs :immediate imm
                          :tie (when (eq target :x64) 0)
                          :clobbers (when (eq target :x64) '(:flags)))))
      (t
       ;; Until selected individually, template operations consume and
       ;; produce canonical homes and can destroy every managed register.
       (make-machine-op :source inst :opcode :template :inputs inputs
                        :outputs outputs :clobbers '(:all))))))

(defun select-machine-function (cfg regions analysis target)
  (check-type target (member :x64 :aarch64))
  (let* ((sites (make-hash-table))
         (blocks (make-array (length (cfg-blocks cfg)))))
    (dolist (block (cfg-blocks cfg))
      (setf (aref blocks (bb-index block))
            (loop for inst in (bb-instructions block)
                  for selected = (select-operation inst target analysis)
                  unless (eq :template (machine-op-opcode selected))
                    do (setf (gethash (instruction-id inst) sites) selected)
                  collect selected)))
    (make-machine-function :cfg cfg :regions regions :target target
                           :blocks blocks :sites sites)))

(defun build-selected-ssa (core definition revision &key (target :x64) (optimize t))
  (multiple-value-bind (cfg regions analysis) (build-analyzed-ssa core definition revision)
    (select-machine-function cfg regions (and optimize analysis) target)))

(defun encode-stack-operation (selected c load-home store-home)
  ;; The stack assignment uses RAX for the tied result and RDX for a
  ;; second register input. Read both operands before overwriting a home.
  (let ((op (machine-op-opcode selected))
        (inputs (machine-op-inputs selected))
        (imm (machine-op-immediate selected)))
    (if (eq op :literal)
        (progn (egcl.abi::octets c #x48 #xb8)
               (egcl.abi::little c imm 8))
        (progn
          (funcall load-home 0 (ssa-name-variable (first inputs)))
          (if imm
              (let ((short (typep imm '(signed-byte 8))))
                (egcl.abi::octets c #x48 (if short #x83 #x81)
                                  (ecase op (:add #xc0) (:sub #xe8) (:logand #xe0)))
                (egcl.abi::little c imm (if short 1 4)))
              (progn
                (funcall load-home 2 (ssa-name-variable (second inputs)))
                (egcl.abi::octets c #x48 (ecase op (:add #x01) (:sub #x29) (:logand #x21))
                                  #xd0)))))
    (funcall store-home (ssa-name-variable (first (machine-op-outputs selected))) 0)))

(defun emit-selected-stack (machine)
  (assert (eq :x64 (machine-function-target machine)))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg)))
    ;; Identity home assignment makes all phi shuffles and synthetic
    ;; preheaders empty. Retain original source order and resume keys.
    (egcl.abi::emit-baseline
     (cfg-definition cfg) (cfg-revision cfg)
     (core-function-arity core) (core-function-homes core)
     (core-function-operations core) (core-function-minimum core) (core-function-rest-p core)
     (machine-function-sites machine) #'encode-stack-operation)))
