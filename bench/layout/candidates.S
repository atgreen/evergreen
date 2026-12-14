// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# x86-64 hot paths. Input RDI, NIL RSI. INT3 stands for an out-of-line stub.
# Old eg2 candidate: cons 1, other 3, kind byte 42 for functions.
.text
.macro begin name
.p2align 4
.globl \name
.type \name, @function
\name:
.endm
.macro end name
.size \name, .-\name
.endm
begin car8
    mov %rdi,%rax
    cmp %rsi,%rdi
    je 1f
    mov -1(%rdi),%rax
1:  ret
end car8
begin car16
    mov -1(%rdi),%rax
    ret
end car16
begin checked8
    mov %rdi,%rax
    cmp %rsi,%rdi
    je 1f
    lea -1(%rdi),%eax
    test $7,%al
    jne 2f
    mov -1(%rdi),%rax
1:  ret
2:  int3
end checked8
begin checked16
    lea -1(%rdi),%eax
    test $15,%al
    jne 2f
    mov -1(%rdi),%rax
    ret
2:  int3
end checked16
# Predicate in AL, before Lisp boolean selection.
begin endp8
    cmp %rsi,%rdi
    je 1f
    lea -1(%rdi),%eax
    test $7,%al
    jne 2f
    xor %eax,%eax
    ret
1:  mov $1,%eax
    ret
2:  int3
end endp8
begin endp16
    lea -1(%rdi),%eax
    test $15,%al
    jne 2f
    cmp %rsi,%rdi
    sete %al
    ret
2:  int3
end endp16
# Zero-argument tail call. RAX must contain callable on entry to target.
.macro invoke name mask old
begin \name
    lea -3(%rdi),%eax
    test $\mask,%al
    jne 2f
.if \old
    cmpb $42,-3(%rdi)
    jne 2f
.endif
    mov %rdi,%rax
    xor %ecx,%ecx
    jmp *5(%rax)
2:  int3
end \name
.endm
invoke invoke8 7 1
invoke invoke16 15 0
# Exact layout guard only. Slow path handles subtypes.
begin slot8
    lea -3(%rdi),%eax
    test $7,%al
    jne 2f
    cmpw $123,-1(%rdi)
    jne 2f
    mov 5(%rdi),%rax
    ret
2:  int3
end slot8
begin slot16
    lea -5(%rdi),%eax
    test $15,%al
    jne 2f
    cmpl $123,-5(%rdi)
    jne 2f
    mov 3(%rdi),%rax
    ret
2:  int3
end slot16
.section .note.GNU-stack,"",@progbits
