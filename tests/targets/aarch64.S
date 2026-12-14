// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#include "abi.h"
.text
.global _start
_start:
    mov x0,sp
    bl rust_bridge
    mov x8,#93
    svc #0

// Set non-default controls only around the assembly entry adapter.
// Check their restoration on normal returns and pending transfers.
.global probe_enter
probe_enter:
    stp x29,x30,[sp,#-32]!
    mov x29,sp
    mrs x9,fpcr
    mrs x10,fpsr
    stp x9,x10,[sp,#16]
    mov x9,#0x1c00000
    mov x10,#2
    msr fpcr,x9
    msr fpsr,x10
    bl egcl_enter
    mrs x9,fpcr
    mrs x10,fpsr
    mov x11,#0x1c00000
    cmp x9,x11
    b.ne .Lbad_env
    cmp x10,#2
    b.ne .Lbad_env
    ldp x9,x10,[sp,#16]
    msr fpcr,x9
    msr fpsr,x10
    ldp x29,x30,[sp],#32
    ret
.Lbad_env:
    mov x0,#6
    mov x8,#93
    svc #0

caller:
    mrs x9,fpcr
    mrs x10,fpsr
    cbnz x9,.Lbad_env
    cbnz x10,.Lbad_env
    mov x9,#1
    msr fpsr,x9
    stp x29,x30,[sp,#-16]!
    mov x29,sp
    sub sp,sp,#32
    mov x19,x2
    stur x19,[x29,#-8]
    cmp x6,#257
    b.ne .Lsmall
    ldr x9,[x29,#EGCL_INCOMING]
    sub x9,x9,#EGCL_HEAP_TAG
    ldr x0,[x9,#2016]
    ldr x1,[x29]
    sub x1,x1,x29
    mov x6,#2
    mov x8,#0
    b .Ltransfer
.Lsmall:
    cmp x6,#7
    b.ne .Lcall
    ldr x9,[x29,#EGCL_INCOMING]
    str x9,[sp]
.Lcall:
    adrp x10,foo_slot
    add x10,x10,:lo12:foo_slot
    ldr x7,[x10]
    ldur x10,[x7,#(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)]
    blr x10
    cbnz x8,.Ltransfer
    ldur x19,[x29,#-8]
    add x0,x0,x19
.Ltransfer:
    mov sp,x29
    ldp x29,x30,[sp],#16
    ret

.global callback_sp
callback_sp:
    .cfi_startproc
    stp x29, x30, [sp, #-16]!
    .cfi_def_cfa_offset 16
    .cfi_offset x29, -16
    .cfi_offset x30, -8
    mov x0, sp
    ldp x29, x30, [sp], #16
    .cfi_def_cfa_offset 0
    .cfi_restore x29
    .cfi_restore x30
    ret
    .cfi_endproc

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
