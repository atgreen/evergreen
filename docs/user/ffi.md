# Calling C from EGCL

Use `EGCL-FFI` when a library does not have a Lisp interface. Start with a
small call, then add explicit ownership and cleanup for any memory or library
handles you keep.

## Call a C function

On Linux x86-64, this example loads `libm` and calls `cos`:

```lisp
(defparameter *libm* (egcl-ffi:load-foreign-library "libm.so.6"))
(egcl-ffi:foreign-call
 (egcl-ffi:foreign-symbol-pointer "cos" *libm*)
 :double '(:double) '(0d0))
;; => 1.0d0
```

`FOREIGN-CALL` takes a function pointer, a return type, a list of argument
types, and a list of argument values. Common scalar types include `:int`,
`:uint32`, `:long`, `:float`, `:double`, `:pointer`, and `:void`. The C ABI
widths for `:long` and related types depend on the target.

Close a library handle when you no longer need it:

```lisp
(egcl-ffi:close-foreign-library *libm*)
```

Closing a library invalidates symbols and pointers obtained from that handle.
Resolve them again after reopening the library or restoring an image.

## Allocate and access C memory

`FOREIGN-ALLOC` allocates bytes owned by EGCL. `MEM-REF` reads a value and
its SETF form writes one. Release the allocation even when an operation exits
with an error:

```lisp
(let ((buffer (egcl-ffi:foreign-alloc 4)))
  (unwind-protect
       (progn
         (setf (egcl-ffi:mem-ref buffer :int32) 42)
         (egcl-ffi:mem-ref buffer :int32))
    (egcl-ffi:foreign-free buffer)))
;; => 42
```

EGCL checks bounds and lifetime for memory allocated with `FOREIGN-ALLOC`.
It cannot check arbitrary addresses returned by C. Keep C-owned memory alive
for every call that uses it, and do not free it with `FOREIGN-FREE`.

Use `WITH-POINTER-TO-VECTOR-DATA` to borrow Lisp vector storage for the
body of a call. The pointer expires when the body exits; do not save it or
pass it to C code that will keep it for later. Movable or incompatible vectors
may use a temporary copy, which is copied back when the body exits.

## Callbacks and aggregates

`MAKE-CALLBACK` creates a C-callable pointer for a Lisp function on Linux
x86-64, AArch64, s390x and ppc64le, and on Windows x86-64. Keep the
callback alive while C may call it,
and call `FREE-CALLBACK` only after C has stopped using the pointer. If the
Lisp callback fails during a foreign call, EGCL reports `FFI-ERROR` after C
returns.

Foreign scalar calls are available on x86-64 Linux, AArch64 Linux and Android,
s390x Linux, and ppc64le Linux. Aggregate-by-value calls are also supported on
those targets. Other targets reject callback creation.

For the complete type, stream, socket, and callback API, see the
[EGCL-FFI interface implementation notes](../developer/ffi.md). CFFI support
and per-target details are tracked there.
