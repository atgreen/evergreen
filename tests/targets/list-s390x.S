#include "abi.h"
.text
.global _start
_start:
    larl %r13,execution
    aghi %r15,-32
    .irp body,1,2,3,4
    .irp tail,0,42
    lghi %r2,14
    stg %r2,0(%r15)
    la %r2,16+EGCL_LIST_TAG(%r15)
    stg %r2,8(%r15)
    lghi %r2,18
    stg %r2,16(%r15)
    lghi %r2,\tail
    stg %r2,24(%r15)
    la %r2,EGCL_LIST_TAG(%r15)
    lghi %r3,66
    lghi %r0,2
    brasl %r14,body\body
    cghi %r9,0
    jne fail
    cghi %r0,3
    jne fail
    cghi %r2,14
    jne fail
    .if \tail
    cghi %r3,0
    .else
    cghi %r3,18
    .endif
    jne fail
    cghi %r4,66
    jne fail
    .endr
    .endr
    lghi %r2,0
    svc 1
fail:
    lghi %r2,1
    svc 1
body1: .incbin "list1.bin"
body2: .incbin "list2.bin"
body3: .incbin "list3.bin"
body4: .incbin "list4.bin"
.bss
.balign 16
execution:
    .zero EGCL_EXEC_INLINE_DATA+64
