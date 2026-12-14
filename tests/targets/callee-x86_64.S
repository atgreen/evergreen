// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#include "abi.h"
.text
.global probe
probe:
    push %rbp
    mov %rsp,%rbp
    cmp $7,%rcx
    jne .Ltransfer
    mov EGCL_EXEC_SCRATCH(%r15),%r11
    mov %rsi,(%r11)
    add %r8,(%r11)
    mov %r9,8(%r11)
    mov EGCL_INCOMING(%rbp),%rax
    movq $0,EGCL_INCOMING(%rbp)
    mov %r10,%rdx
    mov %rdi,%r8
    mov $5,%ecx
    xor %ebx,%ebx
    clc
    lea (%rbp),%rsp
    pop %rbp
    ret
.Ltransfer:
    movq $1,EGCL_EXEC_PENDING(%r15)
    stc
    lea (%rbp),%rsp
    pop %rbp
    ret
