// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#include "abi.h"
.text
.global probe
probe:
    stp x29,x30,[sp,#-16]!
    mov x29,sp
    cmp x6,#7
    b.ne .Ltransfer
    ldr x9,[x28,#EGCL_EXEC_SCRATCH]
    add x1,x1,x3
    stp x1,x4,[x9]
    mov x2,x0
    mov x1,x5
    ldr x0,[x29,#EGCL_INCOMING]
    str xzr,[x29,#EGCL_INCOMING]
    mov x6,#5
    mov x19,#0
    mov x8,#EGCL_STATUS_NORMAL
    ldp x29,x30,[sp],#16
    ret
.Ltransfer:
    mov x8,#EGCL_STATUS_TRANSFER
    str x8,[x28,#EGCL_EXEC_PENDING]
    ldp x29,x30,[sp],#16
    ret
