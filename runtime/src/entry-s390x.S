// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// zSeries ELF ABI counterpart of entry-x86_64.S, same preconditions.
// egcl_enter(exec r2, callable r3, count r4, args r5, prefix r6) -> r2.
// r6-r15 go to the caller's register save area. The adapter frame,
// addressed by r11, holds:
//   0 saved r11      8 return PC (r14)   16 f8-f15
//  80 prefix pointer 88 caller r15       96 caller FPC
.text
.global egcl_enter
.type egcl_enter,%function
egcl_enter:
    .cfi_startproc
    stmg %r6,%r15,48(%r15)
    .cfi_offset %r6,-112
    .cfi_offset %r7,-104
    .cfi_offset %r8,-96
    .cfi_offset %r9,-88
    .cfi_offset %r10,-80
    .cfi_offset %r11,-72
    .cfi_offset %r12,-64
    .cfi_offset %r13,-56
    .cfi_offset %r14,-48
    .cfi_offset %r15,-40
    lgr %r1,%r15
    .cfi_def_cfa_register %r1
    // Lisp frames keep the 16-byte stack alignment of the other targets.
    aghi %r15,-112
    nill %r15,0xfff0
    stg %r1,88(%r15)
    stg %r11,0(%r15)
    stg %r14,8(%r15)
    lgr %r11,%r15
    // CFA = [r11 + 88] + 160
    .cfi_escape 0x0f,0x07,0x7b,0xd8,0x00,0x06,0x23,0xa0,0x01
    std %f8,16(%r11)
    std %f9,24(%r11)
    std %f10,32(%r11)
    std %f11,40(%r11)
    std %f12,48(%r11)
    std %f13,56(%r11)
    std %f14,64(%r11)
    std %f15,72(%r11)
    stg %r6,80(%r11)
    // Round to nearest, non-trapping IEEE exceptions and fresh flags.
    efpc %r0
    st %r0,96(%r11)
    lghi %r0,0
    sfpc %r0
    lgr %r13,%r2
    stg %r11,EGCL_EXEC_HOST_FP(%r13)
    lgr %r1,%r3
    lgr %r0,%r4
    lgr %r8,%r5
    clgfi %r0,6
    jle .Lregisters
    lgr %r10,%r0
    aghi %r10,-6
    clgfi %r0,EGCL_STACK_ARGUMENT_LIMIT
    jle .Lstack
    lg %r12,48(%r8)
    aghi %r15,-16
    stg %r12,0(%r15)
    j .Lregisters
.Lstack:
    la %r12,1(%r10)
    nill %r12,0xfffe
    sllg %r12,%r12,3
    sgr %r15,%r12
    la %r12,48(%r8)
    lgr %r14,%r15
.Lcopy:
    lg %r7,0(%r12)
    stg %r7,0(%r14)
    la %r12,8(%r12)
    la %r14,8(%r14)
    brctg %r10,.Lcopy
.Lregisters:
    lmg %r2,%r7,0(%r8)
    lg %r8,(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)(%r1)
    basr %r14,%r8
    ltgr %r9,%r9
    jne .Lrestore
    lg %r8,80(%r11)
    stg %r0,0(%r8)
    stmg %r2,%r4,8(%r8)
.Lrestore:
    lgr %r2,%r9
    lfpc 96(%r11)
    ld %f8,16(%r11)
    ld %f9,24(%r11)
    ld %f10,32(%r11)
    ld %f11,40(%r11)
    ld %f12,48(%r11)
    ld %f13,56(%r11)
    ld %f14,64(%r11)
    ld %f15,72(%r11)
    lg %r15,88(%r11)
    .cfi_def_cfa %r15,160
    lmg %r6,%r15,48(%r15)
    .cfi_restore %r6
    .cfi_restore %r7
    .cfi_restore %r8
    .cfi_restore %r9
    .cfi_restore %r10
    .cfi_restore %r11
    .cfi_restore %r12
    .cfi_restore %r13
    .cfi_restore %r14
    .cfi_restore %r15
    br %r14
    .cfi_endproc
.size egcl_enter,.-egcl_enter
// Preserve the closure and every argument. Follow the pinned body's
// current entry without introducing a frame or a second return PC.
.global egcl_closure_entry
.type egcl_closure_entry,%function
egcl_closure_entry:
    .cfi_startproc
    lg %r8,(EGCL_CLOSURE_BODY_OFFSET-EGCL_CALLABLE_TAG)(%r1)
    lg %r8,(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)(%r8)
    br %r8
    .cfi_endproc
.size egcl_closure_entry,.-egcl_closure_entry
.section .note.GNU-stack,"",%progbits
