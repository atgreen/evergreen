# EGCL developer documentation

This section is for people implementing, debugging, or validating EGCL itself.
It includes design records and implementation contracts. Application
programmers should start with the [end-user documentation](../user/README.md).

## Compiler and language pipeline

- [Compiler and runtime plan](compiler.md)
- [Bootstrap, macros, and shared front end](bootstrap.md)
- [Native compiler preview](preview.md)
- [Tiering, deoptimization, and on-stack replacement](tiering.md)
- [Register allocation](register-allocation.md)
- [Compiler diagnostics](diagnostics.md)
- [Validation and acceptance evidence](validation.md)

## Runtime contracts and architecture

- [Lisp ABI](abi.md)
- [Foreign function interface implementation](ffi.md)
- [Socket implementation](sockets.md)
- [Terminal implementation](terminal.md)
- [Object representation](representation.md)
- [Threads, fibers, and GC safepoints](concurrency.md)
- [Garbage collection](concurrent-gc.md)
- [Grove collector review and runtime survey](grove-review.md)
- [Grove experiments and results](grove-results.md)
- [Native FASLs](fasl.md)
- [Backend and target requirements](targets.md)

## Runtime implementation topics

- [Conditions and debugger implementation](conditions.md)
- [Runtime tooling and debugger integration](tooling.md)
- [Support diagnostics and CI evidence](support-diagnostics.md)
- [Runtime extension plans](extensions.md)
- [Android runtime integration](android-runtime.md)
- [Evergreen design notes](evergreen.md)

Treat design proposals and measurements as records of their stated status;
check the implementation and its validation evidence before relying on them as
current user-facing behavior.
