# Introspection, profiling and debugging

Maintain one immutable registry entry per code version with address ranges, definition ID, package and symbol identity, source and macro origins, lexical scopes, inline tree, local location ranges, entry layout, tier, dependencies, safepoints and unwind rows. Register baseline templates, adapters, FASL code, optimized versions and transition stubs. Retain until frames, fibers, compiler jobs, debugger views and queued samples release ownership. Address reuse requires generation-aware attribution.

## Native listings in the preview

The Linux x86-64 CLI supports `--disassemble` with either `--script`
or `--eval`. It installs the unit and reads the selected function's
RX bytes without invoking the function or its runtime initializers.
Normal compile-time macro expansion still runs. The listing uses the
Evergreen iced-x86 decoder and NASM formatter. Return PCs, polls, OSR
entries and resume sites come from that version's verified maps.
When a library adds a wrapper, `--entry` still selects the source body.

```sh
target/release/egcl --disassemble --entry add --script tests/preview/sum.lisp
target/release/egcl --tier allocated --disassemble --script tests/preview/sum.lisp
```

On the cross-compiler host load `lisp/disasm-a64.lisp` and call
`(egcl-disasm:list-a64 (a64-unit-text unit) (a64-unit-maps unit))`
from EGCL.XC. The first argument can also be a raw vector of AArch64
code bytes. The optional third argument selects the output stream.
`decode-a64` returns the mnemonic and operands, a branch target offset
when available, and a recognition flag. Unknown words print as `.inst`.
For saved bytes run
`sbcl --script compiler/disassemble-a64.lisp FILE.text FILE.maps`.
Omit the second filename for code without metadata. The AArch64 suite
uses this command on a relocated pair of installed T2 and T1 bodies.
These are compiler and CLI tools. The running Lisp image still needs
CL:DISASSEMBLE and live AArch64 version lookup.

## Debugging Linux baseline code

Set `EGCL_GDB_JIT=1` before starting the process. For a source file
that defines and calls `PROBE` in `CL-USER`, use the full package name
and quote the function name in GDB.

```sh
EGCL_GDB_JIT=1 gdb --args target/release/egcl --no-init --load probe.lisp
```

```gdb
set breakpoint pending on
break 'COMMON-LISP-USER::PROBE'
run
break probe.lisp:5
continue
info args
info locals
bt
```

Choose an executable line inside the lexical scope for the second stop.
A name breakpoint can land before arguments have been spilled. The
`egcl_word` values are raw tagged words, so the fixnum 21 appears as 42.
GDB can display a version's unique `eg2_d…_t1_v…` linkage name in a
backtrace. A breakpoint on that name targets that particular installation.
Redefinition keeps both versions registered while their code remains live.

The runtime batches the initial code window and restored helper code,
then registers new baseline helpers as they are installed. New source or
name records replace the corresponding symfile before publication. GDB
can attach after installation. Window teardown unregisters the symfiles
before releasing executable memory. Set `EGCL_GDB_JIT=trace` to print ELF
sizes and separate generation and registration times. Both settings are
off by default.

Resident compilation of source files provides lines and columns for
tracked reader forms, required arguments and direct lexical homes.
Packed or captured locals can be unavailable. Saved code without source
records still has address ranges, unwind information, linkage names and
numbered argument homes when the frame layout permits. This path covers
Linux T1 code on x86-64, AArch64, ppc64le and s390x. T2, inline frames and
parked fibers need separate debugger support.

After `make build`, run `tests/targets/jit-live.sh` for native GDB launch
and late attach. This requires GDB with Python and permission to trace a
child. Run `tests/targets/jit.sh` for the native emitter or pass one or
more of `x86_64 aarch64 powerpc64le s390x`. The script uses SBCL, jq,
LLVM's dwarfdump and GDB. Cross runs use QEMU user mode with a private
Unix socket and a multi-architecture GDB. AArch64 and ppc64le use Rust's
musl targets. For s390x, use a GNU cross toolchain or set
`S390X_GNU_SYSROOT` to a glibc 2.34 or newer runtime tree to link with Zig.

## Naming and DWARF

Use [DWARF 5](https://dwarfstd.org/doc/DWARF5.pdf) compilation units with provisional private language code 0xe702. There is no Common Lisp entry in the [DWARF 5 language table](https://dwarfstd.org/languages.html). Emit a DW_TAG_subprogram per concrete body. DW_AT_name carries a readable Lisp name such as MY-PKG::FOO. DW_AT_linkage_name names a unique ELF function such as eg2_d42_t1_v3. Keep the runtime definition ID unique across loads. Emit an additional readable ELF alias when unambiguous. GDB 18.1 resolved the linkage name but missed the display name alone in the minimal fixture. The alias allowed `break 'MY-PKG::FOO'` on both static targets. Use explicit version names for ambiguity and a helper to track current or all bodies through redefinition.

Preserve case and escape package and symbol components independently. Distinguish setters, lexical functions, methods, lambdas and uninterned names by structured IDs. A symbol object is a tagged runtime value, separate from a function name. Describe tagged words with a named 64-bit type. Use DW_TAG_variable and DW_TAG_formal_parameter with register or frame location lists. A GDB helper reads the versioned layout to decode tags, symbol name, package and global cells and consults the selected fiber for dynamic values. Never evaluate Lisp or dereference stale heap addresses during a moving collection. Report unavailable or optimized-out locations explicitly.

Generate line tables, ranges, lexical blocks, inline call sites and CFI through prologues, epilogues and transitions. Keep precise GC maps separate. Use the [GDB JIT interface](https://sourceware.org/gdb/current/onlinedocs/gdb.html/JIT-Interface.html) with a version-one __jit_debug_descriptor and retained __jit_debug_register_code notification hook. Serialize linked-list changes, register an in-memory target ELF with final addresses before execution and unregister before freeing its bytes. Preserve late attach. Batch by installation unit. [Transient compiler code](fasl.md) keeps mandatory registry metadata but may defer GDB symbol registration while debugging is disabled. Measure symbol generation and registration costs separately.

## Runtime tools

Expose Lisp operations for describing a function and its versions, disassembling by source form, walking physical and inline frames, inspecting live lexical and dynamic bindings, selecting workers and parked fibers, listing handlers and restarts and stepping at mapped forms. Pause a fiber through the scheduler before inspecting it. Walk parked stacks from saved cursors. A GDB helper presents fibers separately from OS threads. High-debug policy retains extra homes and source stops. Support condition debugger entry without losing the signaling context.

Use preallocated per-worker sample rings. Capture time, worker, fiber, PC, code generation and bounded physical PCs at sample time. Never allocate, lock, signal Lisp conditions or follow moving objects in asynchronous capture. Do not assume prebuilt Rust std has frame pointers. Use frame-pointer builds through std for full-chain profiling or capture bounded registers and stack bytes for offline DWARF or Windows unwind. Stop at unknown frames and mark truncation. Verify a known call chain through std on each build. Mark transitions and dropped records. Symbolize later against retained metadata and expand inline frames. Expose inclusive and exclusive CPU time, allocations, GC pauses, blocked time and tier events separately. Keep statistical profiling independent of PGO. Export symbolized folded stacks and a Linux perf map for the active code set.

Require native GDB attach before and after registration, source breakpoints, mixed Rust/Lisp backtraces, tagged locals, old and new definitions, parked fiber inspection, inline recovery and retirement. Verify DWARF with LLVM and compare profiler attribution to known loops across promotion. Static tests in tests/targets do not exercise live JIT registration.

## Swank backend support

These EGCL-EXT and EGCL-THREAD operations give a Swank or Slynk backend
arglists, `M-.` and a structured debugger. `tests/ports/swank-backend.lisp`
and `tests/threads/terminate.lisp` exercise them.

### Lambda lists and definition sources

The compiler notes each `DEFUN`, `DEFMACRO`, `DEFGENERIC`, `DEFMETHOD`,
`DEFVAR`, `DEFPARAMETER`, `DEFCONSTANT`, `DEFCLASS`, `DEFSTRUCT`,
`DEFINE-CONDITION`, `DEFTYPE`, `DEFINE-COMPILER-MACRO`, `DEFSETF`,
`DEFINE-SETF-EXPANDER`, `DEFINE-MODIFY-MACRO`,
`DEFINE-METHOD-COMBINATION`, `DEFINE-SYMBOL-MACRO` and `DEFPACKAGE`.
A macro that expands into one of them counts too. Source `LOAD`, `EVAL`
and the REPL record a definition when they process it. A FASL records its
file's definitions in one load action after its last form. The note keeps
the lambda list as written. Defaults that a FASL literal cannot hold are
reduced to their variable names.

```lisp
(egcl-ext:function-lambda-list 'foo)        ; (A &OPTIONAL (B 2) &KEY C), T
(egcl-ext:definition-source 'foo)           ; "/src/foo.lisp", 312, (4)
(egcl-ext:definition-source '*bar* :variable)
(egcl-ext:definition-source (find-class 'point))
(egcl-ext:definition-source method)         ; a method object
(egcl-ext:definition-source '(area (:before) (circle)) :method)
```

`DEFINITION-SOURCE` returns the file's namestring, the character offset
of the top-level form and the form path, or `NIL`. The offset counts
characters, not bytes, from the start of the file. The reader notes it
after whitespace, comments and forms that `#+` or `#-` skip. The form
path is the number of the top-level form in the file, followed by the
position of each enclosing `PROGN`, `EVAL-WHEN`, `LOCALLY`, `MACROLET`
or `SYMBOL-MACROLET` subform after macroexpansion. For example, the
`DEFPARAMETER` in `(progn (defvar *a* 1) (defparameter *b* 2))` as the
fifth form has the path `(4 2)`. NAME can be a function name, a symbol,
or a package name with the `:PACKAGE` kind. It can also be a function,
generic function, method, class or package object. KIND is one of
`:FUNCTION`, `:GENERIC-FUNCTION`, `:MACRO`, `:COMPILER-MACRO`,
`:VARIABLE`, `:CONSTANT`, `:SYMBOL-MACRO`, `:CLASS`, `:STRUCTURE`,
`:CONDITION`, `:TYPE`, `:SETF-EXPANDER`, `:METHOD-COMBINATION`,
`:PACKAGE` or `:METHOD`. A method key is (NAME QUALIFIERS
SPECIALIZER-NAMES), with `(EQL object)` for an EQL specializer. Without
KIND, the first kind of definition found in that order is returned.

`EVAL` attributes definitions to `EGCL-EXT:*SOURCE-FILE*` and
`*SOURCE-POSITION*` when they are bound, as a backend does when it
compiles an editor region. A redefinition without a location forgets the
old one. `FUNCTION-LAMBDA-LIST` uses a recorded lambda list only while
the name still holds the function that `DEFUN` made and the argument counts
agree. Otherwise it falls back to positional names.

`EGCL-EXT:*SOURCE-TRACKING-POLICY*` controls recording of locations:

| Value | Locations are recorded |
|---|---|
| `T` (default) | always |
| `(DEBUG n)` | when the `DEBUG` quality in effect, including the definition's own declarations, is at least n |
| `NIL` | never. Lambda lists are still recorded |

`EGCL-EXT:CLEAR-DEFINITION-SOURCES` forgets every location and keeps
the lambda lists. The bundled executable calls it before it saves
itself, so the build directory is not carried in the image. Do the same
before `SAVE-LISP-AND-DIE` for an image that should hold no pathnames.

### Frames

```lisp
(egcl-ext:call-with-debugging-environment
  (lambda ()
    (dolist (frame (egcl-ext:compute-backtrace 0 10))
      (egcl-ext:print-frame frame *standard-output*)
      (terpri))))
```

`COMPUTE-BACKTRACE start end` returns frame objects, innermost first,
from index START below END, or to the outermost frame when END is `NIL`.
Frame 0 is the caller of `COMPUTE-BACKTRACE`. Inside
`CALL-WITH-DEBUGGING-ENVIRONMENT`, frame 0 is the caller of that
function instead. The frames are captured once when it is entered, so
every call returns the same frame objects with the same indices until
it returns. A Swank backend should run its debugger inside it. The frames
are captured from the thread's Lisp frames as `PRINT-THREAD-BACKTRACE`
records them. Runtime and foreign frames do not appear.

| Function | Result |
|---|---|
| `frame-name` | A symbol or `(SETF symbol)`, the printed name when it does not resolve to a symbol (library code), or `NIL` for an anonymous function |
| `frame-function` | The current definition of that name, or `NIL`. After a redefinition, this is the new function |
| `frame-tier` | The executing code tier (1 or 2) of the physical frame, even after promotion or redefinition |
| `frame-inline-p` | True for a logical frame reconstructed from a named x86-64 inline poll |
| `frame-operation` | The original Core operation number at the poll or caller's call site, or `NIL` without a mapping |
| `frame-operation-source` | Five values giving the original form, file, one-based line and column, and whether the callable still matches. Missing fields are `NIL` |
| `frame-arguments` | The values of the frame's parameters on entry, in lambda-list order, `&AUX` excluded. `NIL` if not kept |
| `frame-arguments-available-p` | True when the function was compiled at `DEBUG` 2 or more |
| `print-frame` | Prints `(NAME ARG...)`, or `(NAME ...)` without arguments |

At an inline poll, `PRINT-THREAD-BACKTRACE` numbers logical frames
`I.D`, where `I` is the physical index and `D` the inline depth. Its
count limit applies to physical frames. `COMPUTE-BACKTRACE` and the
terminal debugger number the expanded frames consecutively, starting
with the innermost call. Query `frame-operation-source` on the frame
itself to avoid looking up a redefined function by name.

### DEBUG 2

A `DEFUN` compiled with a `DEBUG` quality of 2 or more, from a
`DECLAIM` or its own declarations, keeps its arguments for
`FRAME-ARGUMENTS`. It binds a special variable around its body, which
also keeps its frame on the stack. The resident compiler retains no
Core for such a definition. Callers cannot inline it, and the REPL never
promotes it to T2. Its `FASL` copy is never inlined, but the runtime can
still promote it, with the same behavior. Methods and local functions
do not keep their arguments.

### Terminating a thread

`(egcl-thread:terminate-thread thread)` interrupts THREAD and throws out
of its function at its next safepoint, as `SB-THREAD:TERMINATE-THREAD`
does. Its `UNWIND-PROTECT` cleanups run. A parked, sleeping or waiting
thread wakes to do it. `JOIN-THREAD` then signals an error, as for a
thread that failed. A thread that has already finished is left as it
is. Terminating the current thread unwinds it at once. The main thread
cannot be terminated: that signals an error. It returns THREAD.
