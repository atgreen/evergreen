// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// ELFv2 counterpart of entry-x86_64.S, same preconditions. build.rs
// assembles this file after abi.inc, since stable Rust has no PowerPC
// global_asm!. Nothing here reads the TOC, so each global entry is also
// the local entry.
//
// The frame keeps the ELFv2 link area at 0-31, then r14-r31 at 32,
// f14-f31 at 176, the results pointer at 320, FPSCR at 328, r2 at 336
// and CR at 344. Lisp frames start below it: r31 holds this frame's SP
// as the host FP, so the first Lisp frame saves it at 0(FP).
.set FRAME, 352
.abiversion 2
.text
.global egcl_enter
.type egcl_enter,@function
.p2align 4
egcl_enter:
    .cfi_startproc
    mflr 0
    std 0,16(1)
    stdu 1,-FRAME(1)
    .cfi_def_cfa_offset FRAME
    .cfi_offset lr,16
    std 14,32(1)
    std 15,40(1)
    std 16,48(1)
    std 17,56(1)
    std 18,64(1)
    std 19,72(1)
    std 20,80(1)
    std 21,88(1)
    std 22,96(1)
    std 23,104(1)
    std 24,112(1)
    std 25,120(1)
    std 26,128(1)
    std 27,136(1)
    std 28,144(1)
    std 29,152(1)
    std 30,160(1)
    std 31,168(1)
    stfd 14,176(1)
    stfd 15,184(1)
    stfd 16,192(1)
    stfd 17,200(1)
    stfd 18,208(1)
    stfd 19,216(1)
    stfd 20,224(1)
    stfd 21,232(1)
    stfd 22,240(1)
    stfd 23,248(1)
    stfd 24,256(1)
    stfd 25,264(1)
    stfd 26,272(1)
    stfd 27,280(1)
    stfd 28,288(1)
    stfd 29,296(1)
    stfd 30,304(1)
    stfd 31,312(1)
    .cfi_offset r14,-320
    .cfi_offset r15,-312
    .cfi_offset r16,-304
    .cfi_offset r17,-296
    .cfi_offset r18,-288
    .cfi_offset r19,-280
    .cfi_offset r20,-272
    .cfi_offset r21,-264
    .cfi_offset r22,-256
    .cfi_offset r23,-248
    .cfi_offset r24,-240
    .cfi_offset r25,-232
    .cfi_offset r26,-224
    .cfi_offset r27,-216
    .cfi_offset r28,-208
    .cfi_offset r29,-200
    .cfi_offset r30,-192
    .cfi_offset r31,-184
    std 7,320(1)
    std 2,336(1)
    mfcr 0
    std 0,344(1)
    // Use nearest-even, masked exceptions and fresh sticky flags.
    mffs 0
    stfd 0,328(1)
    li 0,0
    std 0,-8(1)
    lfd 0,-8(1)
    mtfsf 0xff,0
    mr 30,3
    mr 31,1
    std 31,EGCL_EXEC_HOST_FP(30)
    mr 10,4
    mr 9,5
    mr 12,6
    cmpldi 9,6
    ble 0,.Lregisters
    cmpldi 9,EGCL_STACK_ARGUMENT_LIMIT
    ble 0,.Lstack
    ld 11,48(12)
    stdu 11,-16(1)
    b .Lregisters
.Lstack:
    // Reserve COUNT-6 words rounded up to 16 bytes and copy them in
    // order from the lowest address.
    addi 11,9,-6
    addi 0,11,1
    rldicr 0,0,3,59
    neg 0,0
    stdux 1,1,0
    mtctr 11
    addi 6,12,40
    addi 5,1,-8
.Lcopy:
    ldu 0,8(6)
    stdu 0,8(5)
    bdnz .Lcopy
.Lregisters:
    ld 3,0(12)
    ld 4,8(12)
    ld 5,16(12)
    ld 6,24(12)
    ld 7,32(12)
    ld 8,40(12)
    addi 12,10,(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)
    ld 12,0(12)
    mtctr 12
    bctrl
    cmpdi 11,0
    bne 0,.Lrestore
    ld 12,320(31)
    std 9,0(12)
    std 3,8(12)
    std 4,16(12)
    std 5,24(12)
.Lrestore:
    mr 3,11
    mr 1,31
    lfd 0,328(1)
    mtfsf 0xff,0
    ld 0,344(1)
    mtcrf 0xff,0
    ld 2,336(1)
    lfd 14,176(1)
    lfd 15,184(1)
    lfd 16,192(1)
    lfd 17,200(1)
    lfd 18,208(1)
    lfd 19,216(1)
    lfd 20,224(1)
    lfd 21,232(1)
    lfd 22,240(1)
    lfd 23,248(1)
    lfd 24,256(1)
    lfd 25,264(1)
    lfd 26,272(1)
    lfd 27,280(1)
    lfd 28,288(1)
    lfd 29,296(1)
    lfd 30,304(1)
    lfd 31,312(1)
    ld 14,32(1)
    ld 15,40(1)
    ld 16,48(1)
    ld 17,56(1)
    ld 18,64(1)
    ld 19,72(1)
    ld 20,80(1)
    ld 21,88(1)
    ld 22,96(1)
    ld 23,104(1)
    ld 24,112(1)
    ld 25,120(1)
    ld 26,128(1)
    ld 27,136(1)
    ld 28,144(1)
    ld 29,152(1)
    ld 30,160(1)
    ld 31,168(1)
    addi 1,1,FRAME
    .cfi_def_cfa_offset 0
    ld 0,16(1)
    mtlr 0
    blr
    .cfi_endproc
.size egcl_enter,.-egcl_enter

// Preserve the closure and every argument. Follow the pinned body's
// current entry without introducing a frame or a second return PC.
.global egcl_closure_entry
.type egcl_closure_entry,@function
.p2align 4
egcl_closure_entry:
    .cfi_startproc
    // Tagged displacements are not multiples of four, which LD needs.
    addi 12,10,(EGCL_CLOSURE_BODY_OFFSET-EGCL_CALLABLE_TAG)
    ld 12,0(12)
    addi 12,12,(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)
    ld 12,0(12)
    mtctr 12
    bctr
    .cfi_endproc
.size egcl_closure_entry,.-egcl_closure_entry

// Make freshly written text visible to instruction fetch: flush each
// data block, then invalidate each instruction block. 32 bytes is the
// smallest block size, so the loops never skip a line.
.global egcl_sync_text
.type egcl_sync_text,@function
.p2align 4
egcl_sync_text:
    .cfi_startproc
    rldicr 5,3,0,58
.Lflush:
    cmpld 5,4
    bge 0,.Lflushed
    dcbst 0,5
    addi 5,5,32
    b .Lflush
.Lflushed:
    sync
    rldicr 5,3,0,58
.Linvalidate:
    cmpld 5,4
    bge 0,.Linvalidated
    icbi 0,5
    addi 5,5,32
    b .Linvalidate
.Linvalidated:
    sync
    isync
    blr
    .cfi_endproc
.size egcl_sync_text,.-egcl_sync_text

// egcl_ffi_call(function, frame): a scalar ELFv2 C call for EGCL-FFI.
// The frame layout is Frame in code/ffi.rs. The outgoing frame always
// reserves 32 bytes of linkage, the eight-doubleword register save area
// the callee may use, and the stack words copied from the frame.
.p2align 4
.global egcl_ffi_call
.type egcl_ffi_call,@function
egcl_ffi_call:
    .cfi_startproc
    mflr 0
    std 0, 16(1)
    std 31, -8(1)
    std 30, -16(1)
    std 2, 24(1)
    mr 31, 1
    .cfi_def_cfa_register 31
    .cfi_offset 65, 16
    .cfi_offset 31, -8
    .cfi_offset 30, -16
    mr 30, 4
    mr 12, 3
    ld 9, 176(30)
    sldi 10, 9, 3
    addi 10, 10, 32 + 64 + 16 + 15
    rldicr 10, 10, 0, 59
    neg 10, 10
    stdux 31, 1, 10
    ld 11, 168(30)
    li 8, 0
.Lffi_copy:
    cmpld 8,9
    bge 0,.Lffi_ready
    sldi 7, 8, 3
    ldx 6, 11, 7
    addi 7, 7, 96
    stdx 6, 1, 7
    addi 8, 8, 1
    b .Lffi_copy
.Lffi_ready:
    lfd 1, 64(30)
    lfd 2, 72(30)
    lfd 3, 80(30)
    lfd 4, 88(30)
    lfd 5, 96(30)
    lfd 6, 104(30)
    lfd 7, 112(30)
    lfd 8, 120(30)
    lfd 9, 128(30)
    lfd 10, 136(30)
    lfd 11, 144(30)
    lfd 12, 152(30)
    lfd 13, 160(30)
    ld 3, 0(30)
    ld 4, 8(30)
    ld 5, 16(30)
    ld 6, 24(30)
    ld 7, 32(30)
    ld 8, 40(30)
    ld 9, 48(30)
    ld 10, 56(30)
    mtctr 12
    bctrl
    ld 2, 24(31)
    std 3, 192(30)
    std 4, 200(30)
    stfd 1, 216(30)
    stfd 2, 224(30)
    stfd 3, 232(30)
    stfd 4, 240(30)
    stfd 5, 248(30)
    stfd 6, 256(30)
    stfd 7, 264(30)
    stfd 8, 272(30)
    mr 1, 31
    ld 30, -16(1)
    ld 31, -8(1)
    ld 0, 16(1)
    mtlr 0
    blr
    .cfi_endproc
.size egcl_ffi_call,.-egcl_ffi_call
// The PROCESS-ENV helper. Record the calling body's FP (Execution
// helper_fp, asserted in code.rs) so a foreign call made through it can
// nest callbacks at that body's caller, then continue at the Rust
// helper's global entry. Compiled code enters helpers through r12.
.set EXEC_HELPER_FP, 736
.global egcl_access_shim
.type egcl_access_shim,@function
.p2align 4
egcl_access_shim:
0:  .cfi_startproc
    std 31,EXEC_HELPER_FP(3)
    addis 12,12,(egcl_process_env_access-0b)@ha
    addi 12,12,(egcl_process_env_access-0b)@l
    mtctr 12
    bctr
    .cfi_endproc
.size egcl_access_shim,.-egcl_access_shim

// egcl_resume_frames(exec, copies, count, lo, value): put a continuation's
// frames back and return VALUE from the wrapper that captured the
// innermost one (runtime/src/code/continuation.rs). Each copy is a source,
// a destination and a length. Move below everything that will be written,
// copy, then leave as PPC-EPILOGUE does: the value in r3, a count of one
// in r9, a zero status in r11 and the execution in r30.
.global egcl_resume_frames
.type egcl_resume_frames,@function
.p2align 4
egcl_resume_frames:
    mr 30,3
    mr 12,6
    mr 14,7
    addi 8,6,-4096
    cmpld 8,1
    blt 1f
    mr 8,1
1:  rldicr 8,8,0,59
    mr 1,8
2:  cmpdi 5,0
    beq 5f
    ld 9,0(4)
    ld 10,8(4)
    ld 11,16(4)
3:  cmpdi 11,0
    beq 4f
    lbz 0,0(9)
    stb 0,0(10)
    addi 9,9,1
    addi 10,10,1
    addi 11,11,-1
    b 3b
4:  addi 4,4,24
    addi 5,5,-1
    b 2b
5:  ld 0,8(12)
    mtlr 0
    addi 1,12,16
    ld 31,0(12)
    mr 3,14
    li 9,1
    li 11,0
    blr
.size egcl_resume_frames,.-egcl_resume_frames

// egcl_touch_stack(addr): make the main thread's stack mapping reach
// ADDR, a doubleword far below SP. Power kernels before 5.9 refuse to
// grow a stack for an access more than 2048 bytes below r1 unless it is
// a store with update of r1, so store r1 at ADDR with STDUX, which moves
// r1 there, and restore r1 at once. Leaf, no frame.
.global egcl_touch_stack
.type egcl_touch_stack,@function
.p2align 4
egcl_touch_stack:
    .cfi_startproc
    subf 4,1,3
    mr 5,1
    stdux 5,1,4
    mr 1,5
    blr
    .cfi_endproc
.size egcl_touch_stack,.-egcl_touch_stack

// The common callback entry, reached from a stub (callback.rs) with the
// identity in r11 and this address in r12. Save r3-r10 and f1-f13,
// pass them and the caller's parameter save area to
// egcl_callback_dispatch, and return its pair as r3 and f1.
.set CALLBACK_FRAME, 208
.global egcl_callback_entry
.type egcl_callback_entry,@function
.p2align 4
egcl_callback_entry:
0:  .cfi_startproc
    mflr 0
    std 0,16(1)
    std 2,24(1)
    stdu 1,-CALLBACK_FRAME(1)
    .cfi_def_cfa_offset CALLBACK_FRAME
    .cfi_offset lr,16
    std 3,32(1)
    std 4,40(1)
    std 5,48(1)
    std 6,56(1)
    std 7,64(1)
    std 8,72(1)
    std 9,80(1)
    std 10,88(1)
    stfd 1,96(1)
    stfd 2,104(1)
    stfd 3,112(1)
    stfd 4,120(1)
    stfd 5,128(1)
    stfd 6,136(1)
    stfd 7,144(1)
    stfd 8,152(1)
    stfd 9,160(1)
    stfd 10,168(1)
    stfd 11,176(1)
    stfd 12,184(1)
    stfd 13,192(1)
    clrldi 3,11,32
    addi 4,1,32
    addi 5,1,CALLBACK_FRAME+32
    addis 12,12,(egcl_callback_dispatch-0b)@ha
    addi 12,12,(egcl_callback_dispatch-0b)@l
    mtctr 12
    bctrl
    std 4,200(1)
    lfd 1,200(1)
    addi 1,1,CALLBACK_FRAME
    .cfi_def_cfa_offset 0
    ld 0,16(1)
    ld 2,24(1)
    mtlr 0
    blr
    .cfi_endproc
.size egcl_callback_entry,.-egcl_callback_entry
.section .note.GNU-stack,"",@progbits
