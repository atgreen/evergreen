// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#include "abi.h"
.text
.global probe
probe:
    aghi %r15,-16
    stg %r11,0(%r15)
    stg %r14,8(%r15)
    lgr %r11,%r15
    cghi %r0,7
    jne .Ltransfer
    lg %r12,EGCL_EXEC_SCRATCH(%r13)
    agr %r3,%r5
    stg %r3,0(%r12)
    stg %r6,8(%r12)
    lgr %r4,%r2
    lgr %r3,%r7
    lg %r2,EGCL_INCOMING(%r11)
    mvghi EGCL_INCOMING(%r11),0
    lghi %r0,5
    lghi %r10,0
    lghi %r9,EGCL_STATUS_NORMAL
    j .Lreturn
.Ltransfer:
    lghi %r9,EGCL_STATUS_TRANSFER
    stg %r9,EGCL_EXEC_PENDING(%r13)
.Lreturn:
    lgr %r15,%r11
    lg %r14,8(%r15)
    lg %r11,0(%r15)
    la %r15,16(%r15)
    br %r14
.section .note.GNU-stack,"",%progbits
