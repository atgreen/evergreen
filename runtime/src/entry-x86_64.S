// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// System V: exec, tagged callable, argc, argv, prefix (count + three words).
// Noncollecting bootstrap entry. Host has checked argc and stack budget.
.text
.global egcl_enter
.type egcl_enter,@function
.seh_proc egcl_enter
egcl_enter:
    .cfi_startproc
    push %rbp
    .seh_pushreg %rbp
    .cfi_def_cfa_offset 16
    .cfi_offset rbp,-16
    mov %rsp,%rbp
    .cfi_def_cfa_register rbp
    push %rbx
    .seh_pushreg %rbx
    .cfi_offset rbx,-24
    push %r12
    .seh_pushreg %r12
    .cfi_offset r12,-32
    push %r13
    .seh_pushreg %r13
    .cfi_offset r13,-40
    push %r14
    .seh_pushreg %r14
    .cfi_offset r14,-48
    push %r15
    .seh_pushreg %r15
    .cfi_offset r15,-56
    push %r8
    .seh_stackalloc 8
    // Preserve the host environment. EGCL starts with round-to-nearest,
    // masked exceptions, gradual underflow and clear sticky flags.
    sub $16,%rsp
    .seh_stackalloc 16
    .seh_setframe %rbp,64
    .seh_endprologue
    stmxcsr -52(%rbp)
    movl $0x1f80,-56(%rbp)
    ldmxcsr -56(%rbp)
    mov %rdi,%r15
    mov %rbp,EGCL_EXEC_HOST_FP(%r15)
    mov %rsi,%rax
    mov %rcx,%r11
    mov %rdx,%rcx
    cmp $6,%rcx
    jbe .Lregisters
    cmp $EGCL_STACK_ARGUMENT_LIMIT,%rcx
    jbe .Lstack
    // The host has packed the tail into one tagged vector.
    sub $16,%rsp
    mov 48(%r11),%rbx
    mov %rbx,(%rsp)
    jmp .Lregisters
.Lstack:
    lea -48(,%rcx,8),%rbx
    add $15,%rbx
    and $-16,%rbx
    sub %rbx,%rsp
    mov $6,%ebx
.Lcopy:
    mov (%r11,%rbx,8),%rdi
    mov %rdi,-48(%rsp,%rbx,8)
    inc %rbx
    cmp %rcx,%rbx
    jb .Lcopy
.Lregisters:
    // argv has at least six readable slots, including unused padding.
    mov (%r11),%rdi
    mov 8(%r11),%rsi
    mov 16(%r11),%rdx
    mov 24(%r11),%r8
    mov 32(%r11),%r9
    mov 40(%r11),%r10
    call *(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)(%rax)
    jc .Ltransfer
    mov -48(%rbp),%r11
    mov %rcx,(%r11)
    mov %rax,8(%r11)
    mov %rdx,16(%r11)
    mov %r8,24(%r11)
    mov $EGCL_STATUS_NORMAL,%eax
    jmp .Lrestore
.Ltransfer:
    mov $EGCL_STATUS_TRANSFER,%eax
.Lrestore:
    ldmxcsr -52(%rbp)
    lea -40(%rbp),%rsp
    pop %r15
    .cfi_restore r15
    pop %r14
    .cfi_restore r14
    pop %r13
    .cfi_restore r13
    pop %r12
    .cfi_restore r12
    pop %rbx
    .cfi_restore rbx
    pop %rbp
    .cfi_def_cfa rsp,8
    .cfi_restore rbp
    ret
    .cfi_endproc
.seh_endproc
.size egcl_enter,.-egcl_enter

// Preserve the closure and every argument. Follow the pinned body's
// current entry without introducing a frame or a second return PC.
.global egcl_closure_entry
.type egcl_closure_entry,@function
egcl_closure_entry:
    .cfi_startproc
    mov (EGCL_CLOSURE_BODY_OFFSET-EGCL_CALLABLE_TAG)(%rax),%r11
    jmp *(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)(%r11)
    .cfi_endproc
.size egcl_closure_entry,.-egcl_closure_entry
.section .note.GNU-stack,"",@progbits

// Shared wrong-argument-count exit for a T2 frame without dynamic
// obligations, reached by JMP [R15+EXEC_ARITY_STUB] with RBP as that
// frame. Identical to the inline stub: the key helper in arity mode signals
// in the caller's context, given the caller's return PC and frame. The frame
// is never resumed; return with carry set for the pending transfer.
.text
.global egcl_shared_arity
.type egcl_shared_arity,@function
.seh_proc egcl_shared_arity
egcl_shared_arity:
    // The jump inherits the originating body's RBP frame.
    .seh_pushreg %rbp
    .seh_setframe %rbp,0
    .seh_endprologue
    pushq 8(%rbp)
    pushq (%rbp)
    mov %rsp,%rdx
    mov $2,%ecx
    mov $4,%esi
    mov %r15,%rdi
    call *EGCL_EXEC_KEY(%r15)
    add $16,%rsp
    stc
    lea (%rbp),%rsp
    pop %rbp
    ret
.seh_endproc
.size egcl_shared_arity,.-egcl_shared_arity

// Shared speculation-miss logger for T2 guard exits, reached by
// CALL [R15+EXEC_MISS_STUB] with RCX = Core site (bit 32: double
// assumption). The return address identifies the exact code body. The
// install service is noncollecting; every caller-saved register may
// change, as for the inline call it replaces. The caller's RSP is 16-byte
// aligned at its CALL, as for that inline call.
.text
.global egcl_shared_miss
.type egcl_shared_miss,@function
.seh_proc egcl_shared_miss
egcl_shared_miss:
    mov (%rsp),%rdx
    mov %r15,%rdi
    mov $EGCL_INSTALL_HELPER_MISS,%esi
    sub $8,%rsp
    .seh_stackalloc 8
    .seh_endprologue
    call *EGCL_EXEC_INSTALL_CODE(%r15)
    add $8,%rsp
    ret
.seh_endproc
.size egcl_shared_miss,.-egcl_shared_miss
