// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// AAPCS64 counterpart of entry-x86_64.S, same preconditions.
.text
.global egcl_enter
.type egcl_enter,%function
egcl_enter:
    .cfi_startproc
    stp x29,x30,[sp,#-176]!
    .cfi_def_cfa_offset 176
    .cfi_offset x29,-176
    .cfi_offset x30,-168
    mov x29,sp
    .cfi_def_cfa_register x29
    stp x19,x20,[sp,#16]
    stp x21,x22,[sp,#32]
    stp x23,x24,[sp,#48]
    stp x25,x26,[sp,#64]
    stp x27,x28,[sp,#80]
    stp d8,d9,[sp,#96]
    stp d10,d11,[sp,#112]
    stp d12,d13,[sp,#128]
    stp d14,d15,[sp,#144]
    .cfi_offset x19,-160
    .cfi_offset x20,-152
    .cfi_offset x21,-144
    .cfi_offset x22,-136
    .cfi_offset x23,-128
    .cfi_offset x24,-120
    .cfi_offset x25,-112
    .cfi_offset x26,-104
    .cfi_offset x27,-96
    .cfi_offset x28,-88
    .cfi_offset 72,-80
    .cfi_offset 73,-72
    .cfi_offset 74,-64
    .cfi_offset 75,-56
    .cfi_offset 76,-48
    .cfi_offset 77,-40
    .cfi_offset 78,-32
    .cfi_offset 79,-24
    str x4,[sp,#160]
    // FPCR and FPSR occupy the remaining two words. Use nearest-even,
    // gradual underflow, masked exceptions and fresh sticky flags.
    mrs x9,fpcr
    mrs x10,fpsr
    stp w9,w10,[sp,#168]
    msr fpcr,xzr
    msr fpsr,xzr
    mov x28,x0
    str x29,[x28,#EGCL_EXEC_HOST_FP]
    mov x7,x1
    mov x6,x2
    mov x9,x3
    subs x10,x6,#6
    b.ls .Lregisters
    cmp x6,#EGCL_STACK_ARGUMENT_LIMIT
    b.ls .Lstack
    ldr x11,[x9,#48]
    str x11,[sp,#-16]!
    b .Lregisters
.Lstack:
    add x11,x10,#1
    bic x11,x11,#1
    sub sp,sp,x11,lsl #3
    add x12,x9,#48
    mov x13,sp
.Lcopy:
    ldr x14,[x12],#8
    str x14,[x13],#8
    subs x10,x10,#1
    b.ne .Lcopy
.Lregisters:
    ldp x0,x1,[x9]
    ldp x2,x3,[x9,#16]
    ldp x4,x5,[x9,#32]
    ldur x10,[x7,#(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)]
    blr x10
    cbnz x8,.Lrestore
    ldr x9,[x29,#160]
    stp x6,x0,[x9]
    stp x1,x2,[x9,#16]
.Lrestore:
    mov x0,x8
    mov sp,x29
    ldp w9,w10,[sp,#168]
    msr fpcr,x9
    msr fpsr,x10
    ldp d14,d15,[sp,#144]
    ldp d12,d13,[sp,#128]
    ldp d10,d11,[sp,#112]
    ldp d8,d9,[sp,#96]
    ldp x27,x28,[sp,#80]
    ldp x25,x26,[sp,#64]
    ldp x23,x24,[sp,#48]
    ldp x21,x22,[sp,#32]
    ldp x19,x20,[sp,#16]
    ldp x29,x30,[sp],#176
    .cfi_def_cfa sp,0
    .cfi_restore x29
    .cfi_restore x30
    ret
    .cfi_endproc
.size egcl_enter,.-egcl_enter

// Preserve the closure and every argument. Follow the pinned body's
// current entry without introducing a frame or a second return PC.
.global egcl_closure_entry
.type egcl_closure_entry,%function
egcl_closure_entry:
    .cfi_startproc
    ldur x10,[x7,#(EGCL_CLOSURE_BODY_OFFSET-EGCL_CALLABLE_TAG)]
    ldur x10,[x10,#(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)]
    br x10
    .cfi_endproc
.size egcl_closure_entry,.-egcl_closure_entry
.section .note.GNU-stack,"",%progbits
