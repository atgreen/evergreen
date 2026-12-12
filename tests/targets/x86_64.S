# Freestanding Linux caller. Push tagged 7 as the first overflow argument.
.text
.global _start
_start:
    mov %rsp, %rdi
    call rust_bridge
    cmp $1, %rax
    jne fail
    sub $16, %rsp
    movq $14, (%rsp)
    mov $2, %edi
    mov $4, %esi
    mov $6, %edx
    mov $8, %r8d
    mov $10, %r9d
    mov $12, %r10d
    mov $7, %ecx
    mov foo_slot(%rip), %rax
    call *5(%rax)
    jc fail
    cmp $3, %rcx
    jne fail
    cmp $14, %rax
    jne fail
    cmp $12, %rdx
    jne fail
    cmp $2, %r8
    jne fail
    xor %ecx, %ecx
    mov foo_slot(%rip), %rax
    call *5(%rax)
    jnc fail
    xor %edi, %edi
    jmp exit
fail:
    mov $1, %edi
exit:
    mov $60, %eax
    syscall
probe:
    push %rbp
    mov %rsp, %rbp
    cmp $7, %rcx
    jne transfer
    mov 16(%rbp), %rax
    mov %r10, %rdx
    mov %rdi, %r8
    mov $3, %ecx
    clc
    lea (%rbp), %rsp
    pop %rbp
    ret
transfer:
    stc
    lea (%rbp), %rsp
    pop %rbp
    ret

.global callback_sp
callback_sp:
    .cfi_startproc
    mov %rsp, %rax
    ret
    .cfi_endproc

.data
.balign 8
foo_slot:
    .quad callable+3
.balign 16
callable:
    .quad 0 // mock header
    .quad probe
