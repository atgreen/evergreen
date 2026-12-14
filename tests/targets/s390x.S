// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#include "abi.h"
.text
.global _start
_start:
    lgr %r2,%r15
    aghi %r15,-160
    brasl %r14,rust_bridge
    svc 1

// Set a non-default FPC only around the assembly entry adapter.
// Check its restoration on normal returns and pending transfers.
.global probe_enter
probe_enter:
    stmg %r14,%r15,112(%r15)
    lgr %r1,%r15
    aghi %r15,-176
    stg %r1,0(%r15)
    efpc %r0
    st %r0,160(%r15)
    // Round toward zero with the inexact flag already set.
    iilf %r0,0x00080001
    sfpc %r0
    brasl %r14,egcl_enter
    efpc %r0
    clfi %r0,0x00080001
    jne .Lbad_env
    l %r0,160(%r15)
    sfpc %r0
    lmg %r14,%r15,288(%r15)
    br %r14
.Lbad_env:
    lghi %r2,6
    svc 1

caller:
    efpc %r10
    ltr %r10,%r10
    jne .Lbad_env
    iilf %r10,0x00080000
    sfpc %r10
    aghi %r15,-16
    stg %r11,0(%r15)
    stg %r14,8(%r15)
    lgr %r11,%r15
    aghi %r15,-32
    lgr %r10,%r4
    stg %r10,-8(%r11)
    cghi %r0,257
    jne .Lsmall
    lg %r12,EGCL_INCOMING(%r11)
    lg %r2,(2016-EGCL_HEAP_TAG)(%r12)
    lg %r3,0(%r11)
    sgr %r3,%r11
    lghi %r0,2
    lghi %r9,0
    j .Ltransfer
.Lsmall:
    cghi %r0,7
    jne .Lcall
    lg %r12,EGCL_INCOMING(%r11)
    stg %r12,0(%r15)
.Lcall:
    larl %r12,foo_slot
    lg %r1,0(%r12)
    lg %r8,(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)(%r1)
    basr %r14,%r8
    ltgr %r9,%r9
    jne .Ltransfer
    lg %r10,-8(%r11)
    agr %r2,%r10
.Ltransfer:
    lgr %r15,%r11
    lg %r14,8(%r15)
    lg %r11,0(%r15)
    la %r15,16(%r15)
    br %r14

.global callback_sp
.type callback_sp,%function
callback_sp:
    .cfi_startproc
    stmg %r14,%r15,112(%r15)
    .cfi_offset %r14,-48
    .cfi_offset %r15,-40
    lgr %r2,%r15
    lmg %r14,%r15,112(%r15)
    .cfi_restore %r14
    .cfi_restore %r15
    br %r14
    .cfi_endproc
.size callback_sp,.-callback_sp

.data
.balign EGCL_ALIGNMENT
.global caller_slot
caller_slot:
    .quad caller_object+EGCL_CALLABLE_TAG
foo_slot:
    .quad callable+EGCL_CALLABLE_TAG
caller_object:
    .quad (4 << EGCL_SIZE_SHIFT) + 1
    .quad caller
    .quad 0,0
callable:
    .quad (4 << EGCL_SIZE_SHIFT) + 1
    .quad probe
    .quad 0,0

.balign EGCL_ALIGNMENT
packed_tail:
    .quad (253 << EGCL_SIZE_SHIFT) + EGCL_SIMPLE_VECTOR_LAYOUT
    .quad 502
    .zero 2000
    .quad 514
.global packed_slot
packed_slot:
    .quad packed_tail+EGCL_HEAP_TAG
.section .note.GNU-stack,"",%progbits
