;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Inline job exits for Linux s390x. Load after inline.lisp and
;;; assigned-s390x.lisp. INLINE.LISP calls this only for s390x machines.
(in-package #:egcl.xc)

(defun emit-inline-exit-s390x (c total frames)
  (incf *frame-exits*)
  ;; Stage in increasing address order. No calls into Rust, allocation
  ;; or safepoints until every T1 frame is live. A child stage re-enters
  ;; the parent's T1 call at its entry load with R1 naming a private
  ;; callable whose entry word is the next stage. BASR then supplies
  ;; the mapped return address in R14, which the child prologue saves.
  (labels ((copy (count)
             ;; R6 source, R5 destination, R7 count. Word order is kept.
             (when (plusp count)
               (let ((loop (gensym)))
                 (egcl.abi::s390-lghi c 7 count)
                 (egcl.abi::mark-label c loop)
                 (egcl.abi::s390-lg c 9 0 6)
                 (egcl.abi::s390-stg c 9 0 5)
                 (egcl.abi::s390-aghi c 6 egcl.abi::+word+)
                 (egcl.abi::s390-aghi c 5 egcl.abi::+word+)
                 (egcl.abi::octets c #xa7 #x77)        ; BRCTG R7,loop
                 (egcl.abi::big c (ash (- (gethash loop (egcl.abi::body-code-labels c))
                                          (- (egcl.abi::pc c) 2))
                                       -1)
                                2))))
           (address (reg disp base)
             (if (typep disp '(signed-byte 20))
                 (egcl.abi::s390-rxy c #xe371 reg disp base)  ; LAY
                 (progn (egcl.abi::s390-lgr c reg base)
                        (egcl.abi::s390-ril c #xc28 reg disp))))) ; AGFI
    (let ((d egcl.abi::+exec-deopts+))
      (egcl.abi::octets c #xeb 1 (logior #xd0 (ldb (byte 4 8) d)) (ldb (byte 8 0) d) 0 #x7a))
    (egcl.abi::s390-lg c 5 egcl.abi::+exec-inline-data+ 13)
    (address 6 (* -8 total) egcl.abi::+s390-fp+)
    (copy total)
    (loop for (frame child) on frames
          for base = (inline-frame-base frame)
          for core = (inline-frame-core frame)
          for homes = (core-function-homes core)
          for size = (egcl.abi::entry-frame-size homes nil)
          for next = (gensym) do
      (if (zerop base)
          (egcl.abi::s390-rxy c #xe371 egcl.abi::+s390-sp+ (- size) egcl.abi::+s390-fp+)
          (progn
            (egcl.abi::s390-aghi c egcl.abi::+s390-sp+ -16)
            (egcl.abi::s390-stg c egcl.abi::+s390-fp+ 0 egcl.abi::+s390-sp+)
            (egcl.abi::s390-stg c egcl.abi::+s390-link+ 8 egcl.abi::+s390-sp+)
            (egcl.abi::s390-lgr c egcl.abi::+s390-fp+ egcl.abi::+s390-sp+)
            (egcl.abi::s390-ril c #xc28 egcl.abi::+s390-sp+ (- size))
            (egcl.abi::s390-lg c 6 egcl.abi::+exec-inline-data+ 13)
            (address 6 (* 8 (- total base homes)) 6)
            (address 5 (* -8 homes) egcl.abi::+s390-fp+)
            (copy homes)))
      (when child
        (egcl.abi::octets c #xc0 #x90)                  ; LARL R9,next
        (egcl.abi::reference c 0 next)
        (egcl.abi::s390-stg c 9 egcl.abi::+exec-inline-entry+ 13)
        (egcl.abi::s390-rxy c #xe371 1 (- egcl.abi::+exec-inline-entry+
                                          (- egcl.abi::+entry-offset+ egcl.abi::+callable-tag+))
                            13))                         ; LAY R1
      (egcl.abi::octets c #xc0 #xf4)                    ; BRCL 15
      (egcl.abi::reference c (if child egcl.abi::+inline-call+ egcl.abi::+inline-leaf+)
                           (inline-frame-site frame))
      ;; Unreachable descriptor follows the unconditional branch.
      (dolist (w (list (inline-frame-definition frame) 1 homes
                       (logior (core-function-arity core)
                               (if (and child (inline-frame-packet frame)) #x80000000 0))
                       base total))
        (egcl.abi::little c w 4))
      (egcl.abi::mark-label c next))))
