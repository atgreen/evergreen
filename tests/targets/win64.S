// Object-only unwind fixture. Incoming RBP is preserved and carry signals exit.
.text
.globl eg2_exit_probe
.seh_proc eg2_exit_probe
eg2_exit_probe:
    pushq %rbp
    .seh_pushreg %rbp
    movq %rsp, %rbp
    .seh_setframe %rbp, 0
    .seh_endprologue
    testq %rcx,%rcx
    jz transfer
    clc
    leaq (%rbp),%rsp
    popq %rbp
    ret
transfer:
    stc
    leaq (%rbp),%rsp
    popq %rbp
    ret
.seh_endproc
