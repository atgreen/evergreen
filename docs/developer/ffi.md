# Evergreen-compatible foreign interface

Provide the EGCL-FFI package before loading CFFI. Preserve source-level lambda lists and conditions from Evergreen c0926876, lib/boot.lisp lines 5184–5231 and 5417–5446. Reuse the [pinned CFFI backend](https://github.com/atgreen/cffi/tree/ee7e4ea5238efce6ce4be7d6f0f29699884ad791) including src/cffi-egcl.lisp and src/cffi-egcl-fsbv.lisp. Both files exist in the local sibling cffi checkout at the recorded revision. Keep :eg2 as the implementation feature. Extend the fork's unsupported-implementation guard and both ASDF module selectors to recognize :eg2, and exclude cffi-libffi on eg2 in cffi-tests.asd. Avoid globally advertising :egcl, which would select unrelated ports.

## Status

`lisp/ffi.lisp` defines the package in the bundled REPL. The runtime half
is `runtime/src/code/ffi.rs`, reached through `EGCL-PRIM:FOREIGN-OPERATION`.
Lisp passes scalar arguments as raw bits and keeps borrowed storage rooted
for the duration of each call.

| Area | State |
|---|---|
| Pointers, memory, type sizes | Done. `FOREIGN-ALLOC` blocks carry an identity that is never reused. Accesses through them are range-checked, and use after free or a double free signals `FFI-ERROR`. Pointers read from foreign memory keep only their address. `FOREIGN-FREE` still accepts one when it is the start of a live `FOREIGN-ALLOC` block. It refuses memory that C allocated, as Evergreen does. |
| Libraries | Done. `dlopen` uses `RTLD_NOW` and `RTLD_GLOBAL`, so default lookups see loaded libraries. Embedded libraries are found first. Closing a handle invalidates its symbols and their derived pointers. Unloading a dynamic library also invalidates default lookups. Resolve these symbols again after close or image restore. Close rejects an active call through the handle or a potentially affected default lookup. Callers must coordinate raw addresses, data accesses and pointers retained by C with unloading. |
| Scalar calls | Done for x86-64 System V, AAPCS64 (Linux and Android), ELFv2 and s390x. Each target has one fixed trampoline that loads registers from a frame and copies stack words, with no JIT. Variadic tails promote float to double. |
| `WITH-POINTER-TO-VECTOR-DATA` | Borrows stable native storage directly. Other vectors use a temporary copy with write-back on every exit. |
| `FOREIGN-CALL-BUFFERED`, aggregates | Done on all four targets. Lisp computes each descriptor's size, alignment and scalar leaves, as Evergreen does. The runtime reads each argument from its buffer and applies the target's rules: System V eightbyte classes; AAPCS64 HFAs, small aggregates in GPRs, larger ones by reference and the X8 result; ELFv2 homogeneous float aggregates and doubleword images; and s390x 1-, 2-, 4- and 8-byte aggregates in registers, others by reference and every aggregate result in memory. The call returns the result buffer, or NIL for void. |
| errno | Done. The runtime saves errno as each `FOREIGN-CALL` or `FOREIGN-CALL-BUFFERED` returns, before the collector or runtime code can change it, and keeps it per thread. `FOREIGN-LAST-ERROR` returns it. `(SETF FOREIGN-LAST-ERROR)` sets it, and the next call starts with C's errno set to that value. |
| C ABI widths | Done. `:LONG`, `:ULONG`, `:SIZE-T`, `:SSIZE-T`, `:INTPTR-T`, `:UINTPTR-T`, `:PTRDIFF-T` and `:WCHAR-T` take their size from the runtime, not an LP64 assumption. `FOREIGN-ABI-INFO` returns `(:LONG-SIZE n :WCHAR-T-SIZE n :SIZE-T-SIZE n :CHAR-SIGNED bool)`. `:CHAR` stays signed, as in CFFI, even where C's plain char is unsigned (AArch64, POWER, s390x). |
| Callbacks | Done on Linux x86-64, AArch64, s390x and ppc64le, and Windows x64, for scalar arguments and results; elsewhere `MAKE-CALLBACK` signals `FFI-ERROR` (eg2-ovne). Each callback has a stub in a page that is written, then made executable. The stub enters `EGCL-FFI::%CALLBACK-DISPATCH` nested below the Lisp frame that made the enclosing foreign call, so collections inside a callback update the suspended frames. The entry is a barrier: an error, or a THROW, RETURN-FROM or GO aimed outside, gives C a zero result, records text for `CALLBACK-ERROR` and makes the enclosing call signal `FFI-ERROR`. A thread C created gets the same zero result. So does any callback while other Lisp threads run, since the call is then deferred to the thread's park (eg2-9sow). Registration and freeing are synchronized. Restoring an image makes new entries before user startup hooks run. Request a fresh pointer after restore. Old pointers and pointers to freed callbacks signal FFI-ERROR. Ensure C has stopped using a callback before freeing it. |
| CFFI | The pinned fork, `cffi-grovel` and `cffi-tests` load and build their C libraries. `uiop:define-package` still needs `ensure-package` recompiled at the REPL (eg2-e9ac), and the suite has not yet run to completion (eg2-1wa). |

A foreign call runs on the calling thread inside a runtime helper, like a
blocking read. Run `make test-ffi` for the C fixtures. Set `EGCL`, `CC`
and `QEMU_LD_PREFIX` to run `tests/ffi/scalars.py` or
`tests/ffi/aggregates.py` against a cross build.
Fedora's cross compilers need `-nostdlib` in `CC`, since the fixture
calls no C library functions and they cannot find libatomic.

## Borrowing vector storage

`MAKE-SHAREABLE-BYTE-VECTOR` returns a zero-filled simple octet vector
whose data starts on a 16-byte boundary. With the default octet type,
Lisp and C see each other's writes immediately, even across a callback
that triggers GC. Use this constructor when immediate visibility matters.

`WITH-POINTER-TO-VECTOR-DATA` can also borrow a nonmoving simple packed
vector when the requested scalar type matches its native representation
and range. Movable vectors, displaced views and conversions use a copy.
The copy is written back on return or unwinding, so avoid modifying the
original vector during the borrow. Synchronize other threads before use.

The pointer and pointers derived with `INC-POINTER` expire when the body
exits. Never free them or store their addresses for later use. Raw C
addresses carry no bounds or lifetime checks. Obtain a fresh pointer
after restoring an image.

## Required public surface

| Group | Contract |
|---|---|
| Types | FFI-ERROR as SIMPLE-ERROR, FOREIGN-POINTER, FOREIGN-LIBRARY, FOREIGN-CALLBACK and their predicates POINTERP, FOREIGN-LIBRARY-P and FOREIGN-CALLBACK-P |
| Pointers | MAKE-POINTER address, POINTER-ADDRESS pointer, POINTER-EQ a b, NULL-POINTER, NULL-POINTER-P pointer, INC-POINTER pointer bytes |
| Memory | FOREIGN-ALLOC bytes, FOREIGN-FREE pointer, MEM-REF pointer type &optional offset, its SETF form and MEM-SET value pointer type &optional offset. Byte offset defaults to zero. |
| Arrays | MAKE-SHAREABLE-BYTE-VECTOR size and WITH-POINTER-TO-VECTOR-DATA ((pointer vector &optional type) &body body). Default :unsigned-char. Back shareable byte vectors with stable nonmoving aligned storage. For a contiguous native-layout span, retain a scoped rooted lease and pass its address directly. For movable, displaced or incompatible storage copy in and out. Release on every exit and preserve all body values. Test GC inside the dynamic extent, including callback reentry. Never retain a borrowed pointer past the extent. |
| Layout | FOREIGN-TYPE-SIZE type and FOREIGN-TYPE-ALIGNMENT type using the target ABI |
| Library | LOAD-FOREIGN-LIBRARY path, CLOSE-FOREIGN-LIBRARY handle and FOREIGN-SYMBOL-POINTER name &optional library. Keep EMBED-FOREIGN-LIBRARY, EMBEDDED-FOREIGN-LIBRARIES and EMBEDDED-FOREIGN-LIBRARY-P as deployment extensions. |
| Calls | FOREIGN-CALL pointer return-type argument-types arguments &optional fixed-count and FOREIGN-CALL-BUFFERED pointer return-type argument-types argument-buffers result-buffer &optional fixed-count |
| Callbacks | MAKE-CALLBACK function return-type argument-types, CALLBACK-POINTER, FREE-CALLBACK and CALLBACK-ERROR |
| Extensions | FOREIGN-LAST-ERROR and its SETF form; FOREIGN-ABI-INFO |

Validate the actual backend references with `python3 tests/ffi/check.py`. This is a source inventory. Only native tests can prove ABI behavior.

## Runtime requirements

Keep the Lisp ABI and foreign ABI separate. Reuse Evergreen's layout algorithms where they pass independent C fixtures. Rewrite glue tied to object tags, stack maps, lifetimes and transitions. Cache immutable native call plans by platform, convention, full signature and supplied fixed-count including zero. The fork accepts :default and :cdecl. Model argument promotions and host-specific register and return rules. Support signed and unsigned integer widths including C long, float, double, pointer and void. CFFI maps a void return to zero Lisp values. Reject impossible types and malformed lists before calling.

Buffered calls classify :struct and :union recursively. Array members expand into repeated fields. Verify size, alignment and each natural field offset against CFFI and compiled C. Reject incompatible packing. Never insert fake fields to force layout. Keep the existing native aggregate path independent of a runtime C compiler or libffi.

Track owned allocation identity through derived pointers and stored pointer values. Reject freed aliases, double frees, invalid owned ranges and stale library handles. Raw external pointers require caller-provided lifetime. Use foreign buffers for movable Lisp data. Root arguments and callback closures across GC. Pin the fiber across foreign frames, publish a safe cursor before blocking, and attach foreign threads before Lisp callbacks. Route callback failure through a documented C return and CALLBACK-ERROR. No Lisp transfer crosses arbitrary C frames. Preserve CFFI's stable address for same-signature callback redefinition. Keep older signature trampolines alive while C may hold them.

Use the system loader for glibc builds and DLLs on Windows. Support explicit handles and default lookup. The pinned named-call backend uses the default namespace. Synchronize caches, retain libraries across active calls and invalidate on close or image restore. Fully static musl builds resolve explicitly registered link-time symbols and named libraries. Report unavailable dynamic loading via FFI-ERROR. Evergreen's limited custom ELF loader is a separate compatibility decision. Record symbolic imports and reopen actions in images, never raw foreign addresses.

## Acceptance

Run Evergreen's ffi_scalars.c, ffi_callbacks.c and ffi_aggregates.c cases against each port. Include C long differences, varargs, nested callbacks with forced relocation, close races and saved images. Load the pinned CFFI fork and run cffi-tests, tracking counts and failures per target. For static builds link fixture symbols into the test executable and distinguish dynamic-loader-only cases. EGCL.md reports 342/344 in the older runtime. Recheck FUNCALL.NIL-SKIP and STRING.ENCODINGS.ALL.BASIC independently. Do not inherit a waiver. Cover compiler macros on SETF places, symbol macros through EVAL, nested DEFTYPE, method argument precedence and LOOP finally semantics.
