// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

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
    // Fixnum hit and two misses. The stub checks both argument
    // orders and deliberately overwrites volatile registers.
    larl %r1,arithmetic
    stg %r1,EGCL_EXEC_ARITHMETIC(%r13)
    .irp x,8,9
    lghi %r2,\x
    lghi %r3,6
    lghi %r4,2
    lghi %r0,3
    brasl %r14,sum
    cghi %r9,0
    jne fail
    cghi %r0,3
    jne fail
    cghi %r2,12
    jne fail
    cghi %r3,\x
    jne fail
    cghi %r4,6
    jne fail
    .endr
    lghi %r2,0
    svc 1
arithmetic:
    cgr %r2,%r13
    jne fail
    cghi %r5,0
    jne minus
    cghi %r3,9
    jne fail
    cghi %r4,6
    jne fail
    lghi %r2,15
    j poison
minus:
    cghi %r5,1
    jne fail
    cghi %r3,15
    jne fail
    cghi %r4,2
    jne fail
    lghi %r2,12
poison:
    lghi %r3,-1
    lghi %r4,-1
    lghi %r5,-1
    br %r14
sum: .incbin "sum.bin"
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
