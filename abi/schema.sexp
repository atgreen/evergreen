;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; All offsets in bytes. Register numbers use instruction encoding order.
((object-magic #x31434745) (abi-version 1) (tag-version 7) (call-version 5) (map-version 1)
 (primitive-version 90) (primitive-invalid 0) (install-helper-miss 3)
 (env-stage-worker 31)
 (env-worker-result 32)
 (env-thread 33)
 (env-float-control 34)
 (env-foreign-operation 35)
 (env-socket-operation 36)
 (env-clock 37)
 (env-inflate 38)
 (env-crypto-block 39)
 (env-closure-capture 40)
 (env-request-gc 41)
 (env-weak-reference 42)
 (env-atomic-operation 43)
 (env-copy-instance 44)
 (env-try-float-sqrt 45)

 ;; Selectors are Lisp integers. Rust slice patterns use their tagged
 ;; representations. Arity excludes the selector. ALLOCATE means Lisp
 ;; heap allocation, BLOCK includes parking, and REENTER means a nested
 ;; Lisp call before the helper returns. AFTER emits a mapped poll.
 ;; DEFER lets the runtime request one at the next existing checkpoint.
 ;; NAME ID ARITIES RESULT LOCK [EFFECTS...]
 (operations thread
  (:current 0 (0) :tagged :team)
  (:spawn 1 (2) :tagged :heap :defer)
  (:status 2 (1) :tagged :team)
  (:name 3 (1) :tagged :team)
  (:next 4 (1) :tagged :team)
  (:take-result 5 (1) :tagged :team)
  (:yield 6 (0 1) :tagged :team :block :after)
  (:micros 7 (0) :tagged :none)
  (:try-lock 8 (2) :tagged :team)
  (:unlock 9 (1) :tagged :team)
  (:wait-condition 10 (2) :tagged :team)
  (:wait-status 11 (1) :tagged :team)
  (:notify 12 (2) :tagged :team)
  (:spawn-fiber 13 (3 4 5) :tagged :heap :defer)
  (:current-fiber 14 (0) :tagged :team)
  (:parallelism 15 (0) :tagged :team)
  (:idle 16 (0) :tagged :team)
  (:sleep 17 (1) :tagged :team :block :after)
  (:cancel-fiber 18 (1) :tagged :team)
  (:suspended 19 (1) :tagged :team)
  (:register-fiber 20 (1) :tagged :team)
  (:fibers 21 (0) :tagged :heap :allocate)
  (:backtrace 22 (2) :tagged :heap :allocate)
  (:handle 23 (1 2) :tagged :team)
  (:busy 24 (0) :tagged :none)
  (:wait 25 (1 2 3 4) :tagged :team :block :after)
  (:events 26 (0) :tagged :none)
  (:mutex-token 27 (0) :tagged :none)
  (:wake-lock 28 (1) :tagged :team)
  (:enqueue-waiter 29 (1) :tagged :team)
  (:handshake 30 (1) :tagged :none :defer)
  (:interrupt 32 (2) :tagged :team :defer)
  (:record-frames 33 (0) :tagged :team)
  (:arity-signaller 35 (1) :tagged :none)
  (:callback-dispatcher 36 (1) :tagged :none)
  (:bindings 37 (1) :tagged :heap :allocate)
  (:nested 38 (1) :tagged :none)
  (:stop-carrier 39 (1) :tagged :team)
  (:start-dump 40 (0) :tagged :internal :after)
  (:read-dump 41 (0) :tagged :internal :allocate)
  (:memory 42 (1) :tagged :heap :allocate)
  (:read-json 43 (2) :tagged :internal :allocate)
  (:retention 44 (2 3) :tagged :heap :allocate)
  (:cancel-dump 45 (0) :tagged :internal)
  (:join 46 (2) :tagged :team :block :defer)
  ;; Native-stack continuations for a language frontend. FRAME-MARK
  ;; returns where the caller's callees end. CAPTURE-FRAMES copies the
  ;; frames up to such a mark and REINSTATE-FRAMES puts segments back.
  (:frame-mark 47 (0 1) :tagged :none)
  (:capture-frames 48 (2) :tagged :heap :allocate)
  (:reinstate-frames 49 (3) :tagged :none))
 (operations atomic
  (:car 0 (4) :tagged :published)
  (:cdr 1 (4) :tagged :published)
  (:slot 2 (4) :tagged :barrier)
  (:fence 3 (1) :tagged :none))
 (linux-x64 1) (linux-arm64 2) (windows-x64 3) (linux-s390x 4) (linux-ppc64le 5) (wasm64 6)
 (word 8) (alignment 16) (tag-mask 15) (fixnum-mask 1)
 (list-tag 1) (callable-tag 3) (instance-tag 5) (heap-tag 7)
 (character-tag 9) (single-tag 11) (marker-tag 13) (reserved-tag 15)
 (literal-string-size #x80000000) (layout-mask #xffffffff) (size-shift 32)
 ;; Mixed instances use the low 16 size bits for total words and the
 ;; next 15 for the number of trailing raw binary64 words.
 (mixed-size #x80000000) (raw-count-shift 16) (mixed-word-mask #xffff)
 ;; Serialized literal edges use pool indices, never machine addresses.
 (edge-node 1) (edge-symbol 3) (edge-string 5) (edge-nil 7)
 (car-offset 0) (cdr-offset 8) (entry-offset 8) (environment-offset 16)
 (callable-version-offset 24) (closure-body-offset 32)
 ;; Optional T1 profiling relocations. One cache line per instrumented site.
 (profile-entry 11) (profile-backedge 12) (profile-call 13)
 (profile-branch 14) (profile-tags 15) (profile-sample 16) (profile-slot 17)
 (exit-before 18) (exit-after-call 19) (return-barrier 20) (exit-after-poll 21)
 (inline-call 22) (inline-leaf 23) (profile-layout 24) (profile-trips 25)
 (function-slot 26) (invoke-guard 27) (self-slot 28) (profile-invoke 29)
 (helper-definition-bit #x80000000)
 (profile-stride 64) (profile-keys 8) (profile-counts 40)
 (profile-other 56) (profile-seed 60)
 (exec-scratch 0) (exec-capacity 8) (exec-pending 16) (exec-arity-error 24)
 (exec-nil 32) (exec-cons-next 40) (exec-cons-end 48)
 (exec-type-error 56) (exec-storage-error 64) (exec-number-error 72)
 (exec-poll 80) (exec-poll-requested 343) (exec-host-fp 88)
 (exec-arithmetic 96) (exec-deopts 104) (exec-arity-stub 112) (exec-miss-stub 120)
 (exec-prepare 128) (exec-capture 136) (exec-restore 144)
 ;; Chain starts with direct-mapped pairs of symbol index + 1 and global address.
 (global-read-slots 8) (global-read-stride 16) (global-read-address 8)
 ;; Each movable read entry holds a symbol and a local value or RESERVED-TAG.
 (chain-movable-reads 128) (movable-read-slots 256) (symbol-value-offset 32)
 ;; Shared atomic flag set before a bound symbol can become a keyword.
 (chain-keyword-adoption 4224)
 (exec-control 160) (exec-chain 168) (exec-checkpoint 176)
 (exec-format 184) (exec-combine 216) (exec-pop-value 224) (exec-extend-values 232) (exec-pack 240) (exec-save-rest 248)
 (exec-instance 256) (exec-store-slot 264) (exec-vector 272)
 (exec-inline-entry 280) (exec-inline-data 288) (exec-key 296)
 (ctrl-catch 1) (ctrl-protect 2) (ctrl-throw 3) (ctrl-pop 4)
 (ctrl-begin 5) (ctrl-end 6) (ctrl-unwind 7)
 (ctrl-target 8) (ctrl-return 9) (ctrl-go 10)
 (ctrl-bind 11) (ctrl-unbind 12) (ctrl-read 13) (ctrl-write 14)
 (ctrl-progv 15) (ctrl-end-progv 16) (ctrl-bind-symbol 17) (ctrl-progv-lists 18) (ctrl-try-rebind 19) (ctrl-bind-current 20)
 (ctrl-bind-symbols 21) (ctrl-unbind-specials 22) (progv-list-limit 32)
 (exec-slot-cards 416) (slot-card-shift 10) (slot-card-mask #xfffff)
 (exec-runtime-error 432) (exec-satb 424) (satb-limit 65536) (exec-peek-primary 440) (exec-controls 448) (exec-cons-start 632) (exec-double-chunk 752) (exec-exclude-char 640) (exec-string-copy 648) (exec-packed 656) (exec-fp-region 664) (exec-undefined-function 304) (exec-symbol-cell 312) (exec-install-code 320) (exec-process-env 328) (symbol-link-offset 8)
 (callable-layout 1) (symbol-layout 2)
 (simple-vector-layout 3) (ratio-layout 4) (string-layout 5)
 (latin1-string-layout 6) (bmp-string-layout 7) (octet-vector-layout 8)
 (adjustable-vector-layout 9) (double-layout 10) (complex-layout 11) (bit-vector-layout 12) (bignum-layout 13) (double-vector-layout 14) (u16-vector-layout 15) (i16-vector-layout 16) (packed-vector-layout 17) (first-instance-layout 18)
 (stack-argument-limit 256) (home-limit 1024) (count-limit #x40000000) (status-normal 0) (status-transfer 1)
 (saved-fp 0) (return-pc 8) (incoming 16)
 (map-tagged 1) (map-scalar 2) (map-interior 3)
 (x64
  (registers rax rcx rdx rbx rsp rbp rsi rdi r8 r9 r10 r11 r12 r13 r14 r15)
  (args rdi rsi rdx r8 r9 r10) (results rax rdx r8)
  (count rcx) (callable rax) (execution r15) (transition r11)
  (frame rbp) (stack rsp) (status carry) (temps rbx r12 r13 r14))
 (arm64
  (registers x0 x1 x2 x3 x4 x5 x6 x7 x8 x9 x10 x11 x12 x13 x14 x15
             x16 x17 x18 x19 x20 x21 x22 x23 x24 x25 x26 x27 x28 x29 x30 sp)
  (args x0 x1 x2 x3 x4 x5) (results x0 x1 x2)
  (count x6) (callable x7) (execution x28) (transition x9)
  (frame x29) (stack sp) (status x8)
  (temps x10 x11 x12 x13 x14 x15 x19 x20 x21 x22 x23 x24 x25 x26 x27))
 ;; zSeries ELF ABI: r15 is the stack, r14 the link register and r0 is
 ;; never an address base. Frames keep the saved FP/return PC pair.
 (s390x
  (registers r0 r1 r2 r3 r4 r5 r6 r7 r8 r9 r10 r11 r12 r13 r14 r15)
  (args r2 r3 r4 r5 r6 r7) (results r2 r3 r4)
  (count r0) (callable r1) (execution r13) (transition r8)
  (frame r11) (stack r15) (status r9)
  (temps r10 r12))
 ;; ELFv2: r1 is the stack, r2 the TOC and r13 the thread pointer, none
 ;; of which Lisp code changes. r0 reads as zero in address bases.
 ;; Helpers are entered through r12, as their global entry requires.
 (ppc64le
  (registers r0 r1 r2 r3 r4 r5 r6 r7 r8 r9 r10 r11 r12 r13 r14 r15
             r16 r17 r18 r19 r20 r21 r22 r23 r24 r25 r26 r27 r28 r29 r30 r31)
  (args r3 r4 r5 r6 r7 r8) (results r3 r4 r5)
  (count r9) (callable r10) (execution r30) (transition r12)
  (frame r31) (stack r1) (status r11)
  (temps r16 r17 r18 r19 r20 r21 r22 r23 r24 r25 r26 r27 r28 r29)))
