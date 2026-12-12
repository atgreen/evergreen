// Linux caller. Exercise the first overflow slot and explicit transfer status.
.text
.global _start
_start:
    mov x0, sp
    bl rust_bridge
    cmp x0, #1
    b.ne fail
    sub sp, sp, #16
    mov x9, #14
    str x9, [sp]
    mov x0, #2
    mov x1, #4
    mov x2, #6
    mov x3, #8
    mov x4, #10
    mov x5, #12
    mov x6, #7
    adrp x10, foo_slot
    add x10, x10, :lo12:foo_slot
    ldr x7, [x10]
    ldur x10, [x7, #5]
    blr x10
    cbnz x8, fail
    cmp x6, #3
    b.ne fail
    cmp x0, #14
    b.ne fail
    cmp x1, #12
    b.ne fail
    cmp x2, #2
    b.ne fail
    mov x6, #0
    adrp x10, foo_slot
    add x10, x10, :lo12:foo_slot
    ldr x7, [x10]
    ldur x10, [x7, #5]
    blr x10
    cmp x8, #1
    b.ne fail
    mov x0, #0
    b exit
fail:
    mov x0, #1
exit:
    mov x8, #93
    svc #0
probe:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp x6, #7
    b.ne transfer
    mov x2, x0
    mov x1, x5
    ldr x0, [x29, #16]
    mov x6, #3
    mov x8, #0
    ldp x29, x30, [sp], #16
    ret
transfer:
    mov x8, #1
    ldp x29, x30, [sp], #16
    ret

.global callback_sp
callback_sp:
    .cfi_startproc
    stp x29, x30, [sp, #-16]!
    .cfi_def_cfa_offset 16
    .cfi_offset x29, -16
    .cfi_offset x30, -8
    mov x0, sp
    ldp x29, x30, [sp], #16
    .cfi_def_cfa_offset 0
    .cfi_restore x29
    .cfi_restore x30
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
