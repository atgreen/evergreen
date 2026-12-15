// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#include "abi.h"
.equ calls, EGCL_EXEC_INLINE_DATA+8
.equ helpers_run, calls+8
.equ revoke_ptr, helpers_run+8
.text
.global _start
_start:
    adrp x28,execution
    add x28,x28,:lo12:execution
    mov x9,#42
    str x9,[x28,#EGCL_EXEC_NUMBER_ERROR]
    mov x9,#14
    str x9,[x28,#EGCL_EXEC_ARITY_ERROR]
    // Template LOGAND and ASH-RIGHT reach the helper on a tag miss.
    adr x9,arithmetic
    str x9,[x28,#EGCL_EXEC_ARITHMETIC]

    // Two list cells, with NIL or a non-NIL tail. Test both edges
    // while keeping X1's incoming value live across all four reads.
    sub sp,sp,#32
    .irp body,9,10,11,12
    .irp tail,0,42
    mov x0,#14
    add x1,sp,#16+EGCL_LIST_TAG
    stp x0,x1,[sp]
    mov x0,#18
    mov x1,#\tail
    stp x0,x1,[sp,#16]
    add x0,sp,#EGCL_LIST_TAG
    mov x1,#66
    mov x6,#2
    bl egcl_body_\body
    cbnz x8,fail
    cmp x6,#3
    b.ne fail
    cmp x0,#14
    b.ne fail
    .if \tail
    cbnz x1,fail
    .else
    cmp x1,#18
    b.ne fail
    .endif
    cmp x2,#66
    b.ne fail
    .endr
    .endr
    add sp,sp,#32

    // Generated caller reverses the operands into arguments one and seven.
    mov x0,#20
    mov x1,#54
    mov x6,#2
    bl egcl_body_1
    cbnz x8,fail
    cmp x6,#3
    b.ne fail
    cmp x0,#68
    b.ne fail
    cmp x1,#20
    b.ne fail
    cmp x2,#54
    b.ne fail

    // A checked failure must propagate through the same caller.
    mov x0,#21
    mov x1,#54
    mov x6,#2
    bl egcl_body_1
    cmp x8,#EGCL_STATUS_TRANSFER
    b.ne fail
    ldr x9,[x28,#EGCL_EXEC_PENDING]
    cmp x9,#42
    b.ne fail
    str xzr,[x28,#EGCL_EXEC_PENDING]

    sub sp,sp,#16
    .irp body,2,3,4
    .irp first,0,2,64,254,256
    .irp last,0,64,254
    mov x0,#\first
    mov x1,#0
    mov x2,#0
    mov x3,#0
    mov x4,#0
    mov x5,#0
    mov x6,#7
    mov x9,#\last
    str x9,[sp]
    bl egcl_body_\body
    cbnz x8,fail
    cmp x6,#3
    b.ne fail
    mov x9,#(\first & 254)
    cmp x1,x9
    b.ne fail
    cmp x2,#\last
    b.ne fail
    sub x9,x9,#\last
    cmp x0,x9,lsl #1
    b.ne fail
    .endr
    .endr
    .endr
    add sp,sp,#16
    mov x0,#-42
    mov x6,#1
    bl egcl_body_5
    cbnz x8,fail
    cmn x0,#42
    b.ne fail
    mov x6,#0
    bl egcl_body_5
    cmp x8,#EGCL_STATUS_TRANSFER
    b.ne fail
    ldr x9,[x28,#EGCL_EXEC_PENDING]
    cmp x9,#14
    b.ne fail

    adr x9,arithmetic
    str x9,[x28,#EGCL_EXEC_ARITHMETIC]
    mov x29,sp
    .macro check_guard body,a,b,c,result,exits,helpers,error=0
    str xzr,[x28,#EGCL_EXEC_PENDING]
    str xzr,[x28,#EGCL_EXEC_DEOPTS]
    stp xzr,xzr,[x28,#calls]
    adr x9,egcl_revoked_\body\()_2
    str xzr,[x9]
    str x9,[x28,#revoke_ptr]
    mov x0,#\a
    mov x1,#\b
    mov x2,#\c
    mov x6,#3
    bl egcl_body_\body
    cmp sp,x29
    b.ne fail
    ldp x9,x10,[x28,#calls]
    cmp x9,#1                  // the original call must never replay
    b.ne fail
    cmp x10,#\helpers
    b.ne fail
    ldr x9,[x28,#EGCL_EXEC_DEOPTS]
    cmp x9,#\exits
    b.ne fail
    ldr x9,[x28,#EGCL_EXEC_PENDING]
    .if \error
    cmp x8,#EGCL_STATUS_TRANSFER
    b.ne fail
    cmp x9,#42
    b.ne fail
    .else
    cbnz x9,fail
    cbnz x8,fail
    cmp x6,#3
    b.ne fail
    cmp x0,#\result
    b.ne fail
    cmp x1,#\a
    b.ne fail
    cmp x2,#\b
    b.ne fail
    .endif
    .endm
    .irp id,6,7,8
    check_guard \id,20,54,10,64,0,0
    check_guard \id,22,54,10,68,1,2
    check_guard \id,26,54,10,0,0,0,1
    check_guard \id,21,54,10,64,1,2
    check_guard \id,20,55,10,64,1,2
    check_guard \id,20,54,11,64,1,1
    check_guard \id,0x7ffffffffffffffe,2,0,0,1,1,1
    check_guard \id,0x8000000000000000,0,2,0,1,1,1
    .endr
    mov x0,#0
    b done

count_call:
    ldr x9,[x28,#calls]
    add x9,x9,#1
    str x9,[x28,#calls]
    mov x8,#EGCL_STATUS_NORMAL
    cmp x0,#22
    b.eq revoke
    cmp x0,#26
    b.ne normal
revoke:
    ldr x9,[x28,#revoke_ptr]
    mov x10,#1
    str x10,[x9]
    add x0,x0,#2
    cmp x0,#28
    b.ne normal
    mov x9,#42
    str x9,[x28,#EGCL_EXEC_PENDING]
    mov x8,#EGCL_STATUS_TRANSFER
    ret

// Stand-in for the noncollecting numeric helper. Odd test words
// denote the preceding even value. Check the canonical SP on entry.
arithmetic:
    cmp x0,x28
    b.ne fail
    // Integer kernels (LOGAND, ASH-RIGHT) reject these marker words, as
    // the runtime rejects a non-integer, before the SP check below.
    cmp x3,#7
    b.lo arithmetic_sum
    mov x9,#42
    str x9,[x28,#EGCL_EXEC_PENDING]
    ret
arithmetic_sum:
    sub x9,x29,#32
    cmp sp,x9
    b.ne fail
    ldr x9,[x28,#helpers_run]
    add x9,x9,#1
    str x9,[x28,#helpers_run]
    bic x1,x1,#1
    bic x2,x2,#1
    cbnz x3,subtract
    adds x0,x1,x2
    b checked
subtract:
    subs x0,x1,x2
checked:
    b.vc normal
    mov x9,#42
    str x9,[x28,#EGCL_EXEC_PENDING]
normal:
    ret
fail:
    mov x0,#1
done:
    mov x8,#93
    svc #0
.data
.balign EGCL_ALIGNMENT
.global egcl_slot_0
egcl_slot_0:
    .quad leaf+EGCL_CALLABLE_TAG
.balign EGCL_ALIGNMENT
leaf:
    .quad (4 << EGCL_SIZE_SHIFT) + 1
    .quad egcl_body_2
    .quad 0,0
.balign EGCL_ALIGNMENT
.global egcl_slot_1
egcl_slot_1:
    .quad counter+EGCL_CALLABLE_TAG
.balign EGCL_ALIGNMENT
counter:
    .quad (4 << EGCL_SIZE_SHIFT) + 1
    .quad count_call
    .quad 0,0
.balign EGCL_ALIGNMENT
execution:
    .zero revoke_ptr+8
    .irp id,6,7,8
    .global egcl_revoked_\id\()_2
egcl_revoked_\id\()_2:
    .quad 0
    .endr
