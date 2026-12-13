#include "abi.h"
.text
.global _start
_start:
    adrp x28,execution
    add x28,x28,:lo12:execution
    mov x9,#42
    str x9,[x28,#EGCL_EXEC_NUMBER_ERROR]
    mov x9,#14
    str x9,[x28,#EGCL_EXEC_ARITY_ERROR]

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
    mov x0,#0
    b done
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
execution:
    .zero 128
