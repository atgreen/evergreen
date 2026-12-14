// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#include "abi.h"
.text
.global _start
_start:
    mov %rsp,%rdi
    call rust_bridge
    mov %rax,%rdi
    mov $60,%eax
    syscall

caller:
    push %rbp
    mov %rsp,%rbp
    sub $32,%rsp
    mov %rdx,%rbx
    mov %rbx,-8(%rbp)
    cmp $257,%rcx
    jne .Lsmall
    mov EGCL_INCOMING(%rbp),%r11
    mov (2016-EGCL_HEAP_TAG)(%r11),%rax
    mov (%rbp),%rdx
    sub %rbp,%rdx
    mov $2,%ecx
    clc
    lea (%rbp),%rsp
    pop %rbp
    ret
.Lsmall:
    cmp $7,%rcx
    jne .Lcall
    mov EGCL_INCOMING(%rbp),%r11
    mov %r11,(%rsp)
.Lcall:
    mov foo_slot(%rip),%rax
    call *(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)(%rax)
    jc .Ltransfer
    mov -8(%rbp),%rbx
    add %rbx,%rax
    clc
    lea (%rbp),%rsp
    pop %rbp
    ret
.Ltransfer:
    stc
    lea (%rbp),%rsp
    pop %rbp
    ret

.global callback_sp
callback_sp:
    .cfi_startproc
    mov %rsp, %rax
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
