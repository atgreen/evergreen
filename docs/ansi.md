# ANSI conformance and extensions

This page records how EGCL 0.1.0 relates to ANSI Common Lisp: the
values it chooses where the standard leaves a choice to the
implementation, the gaps known today, and the extensions that libraries
rely on. Beads own the status of each gap. The IDs below were current
when this page was written. Check `bd show <id>` before relying on an
entry.

## How conformance is checked

Run Paul Dietz's [ANSI test suite](https://gitlab.common-lisp.net/ansi-test/ansi-test)
with a local checkout and Python 3.12 or later.

```sh
git clone https://gitlab.common-lisp.net/ansi-test/ansi-test.git ~/git/ansi-test
make test-ansi
make test-ansi ANSI_CHAPTERS="arrays sequences"
make test-ansi-combined
```

Set `ANSI_TEST` to use a different checkout. The runner uses `git archive`
at revision `ca06bd919661af162c67407c9d994e881870bdb3`. With `make test-ansi`,
each of the 24 chapters runs in a fresh EGCL process with a private copy of the suite.
The runner leaves the checkout untouched and prints the location of the
chapter logs under `build/`. Run `python3 tests/ansi.py -j 1 arrays` to
use an existing bundle and one worker.

Use `make test-ansi-combined` to check interactions between chapters.
It loads `gclload2.lsp` in one process using a single private copy of the
suite and writes `combined.log`. Definitions and files created by earlier
chapters can affect later tests, so the two modes can give different results.

A failed test, failed load, timeout (240 seconds per chapter or 900 seconds
for the combined run), empty run or mismatch between registered and completed
test counts makes the command exit nonzero. Totals cover only completed runs. The
suite registers some tests conditionally, so counts can change between
implementations and as EGCL gains features.

Other checks include the following.

- `make test-library` (tests/library/run.sh) evaluates each case file
  form by form in EGCL and in SBCL and compares the printed values. A
  case passes only when every value agrees, so SBCL's choices also
  decide implementation-dependent results in these files.
- `make test-ports`, `make test-asdf` and `make test-threads` check the
  extension packages and real ASDF loads.
- Library ports (usocket, CFFI, babel and others) load from pinned
  forks. Their test suites are not part of the gate yet (eg2-zt7e.49).

Agreement with SBCL on these cases is not proof of conformance.

### Interpreting the raw failures

The runner keeps the following cases enabled and counts their failures.

- `LOOP.1.40` through `LOOP.1.43` carry the suite's
  `:loop-iteration-values-in-finally` and `:ansi-spec-problem` notes.
  EGCL and SBCL expose the index that failed the arithmetic bound test.
  For example, `(loop for i from 0 below 2 finally (return i))` returns
  2. Babel uses this value as a count when sizing UTF-8 buffers.
- `COMPILE-FILE.2` expects a true second return value for a style warning.
  The suite's outer handler invokes `MUFFLE-WARNING`. EGCL and SBCL
  both return false for both warning and failure flags in that case.
  Without the handler, the warning flag is true and the failure flag
  stays false.

## Implementation-defined values

Values below are for Linux x86-64. Run the forms in a fresh REPL to
check another target.

| Item | EGCL value |
|---|---|
| `lisp-implementation-type`, `-version` | `"Evergreen Common Lisp"`, `"0.1.0"` |
| Distinctive `*features*` | `:EGCL :64-BIT :X86-64 :LINUX :UNIX :LITTLE-ENDIAN :NON-BASE-CHARS-EXIST-P`, plus ASDF's |
| Fixnums | 62 bits plus sign: `most-positive-fixnum` is 2^62−1 |
| Floats | `short-float` = `single-float` (IEEE binary32); `long-float` = `double-float` (binary64). `*read-default-float-format*` is `single-float` |
| Characters | `char-code-limit` is 1114112 (Unicode code points). `base-char` covers codes 0 through 255 (Latin-1) |
| `array-rank-limit` | 4096 |
| `array-dimension-limit`, `array-total-size-limit` | 4294967294 |
| `call-arguments-limit`, `lambda-parameters-limit`, `multiple-values-limit` | 1073741824 |
| `internal-time-units-per-second` | 1000000 |
| Specialized arrays | `bit`, `base-char`, `character`, `(unsigned-byte 8)`, `(unsigned-byte 16)` and `double-float`. Every other element type, including `fixnum`, `single-float` and `(unsigned-byte 32)`, upgrades to `T`. Arrays of such a type start filled with `0` (or `0.0` for `single-float`) and check their initial elements. Arrays of rank other than one also check stores; vectors do not yet |
| `upgraded-complex-part-type` | `rational`, `single-float` or `double-float` |
| Float traps | Overflow, invalid and division by zero are enabled in each thread. `(/ 1.0 0.0)` signals `DIVISION-BY-ZERO`. See EGCL-EXT:FLOAT-TRAPS |
| Pathnames | Unix namestrings. Host is `:UNSPECIFIC`, device is `NIL` |
| `compile`, `eval` | Every function is native code. `compiled-function-p` is true of all functions, including those made by `eval`. The REPL compiles each form with T1; hot functions are promoted to T2 |
| `function-lambda-expression` | Returns `NIL`, `T` and the function's name. Native code keeps no source. The name is a symbol or `(SETF symbol)` for named definitions and `NIL` for anonymous functions |
| Printing functions | `#<FUNCTION NAME>` for named functions, `#<FUNCTION>` otherwise |
| Weak tables | `make-hash-table` accepts `:weakness` (`:key`, `:value` or `:key-and-value`) |
| `REQUIRE` | Consults `*MODULES*`, then ASDF (`asdf:module-provide-asdf`). Built-in modules are listed under [Modules](#modules) |

## Known gaps

These differences from the standard were verified on HEAD while mining
Miser's history (`miser-learnings.md`). Other work may have closed some
of them since.

### Missing or partial operators

| Gap | Bead |
|---|---|
| `PROG2`, `COPY-STRUCTURE`, `CTYPECASE`, `DO-ALL-SYMBOLS` and `WITH-HASH-TABLE-ITERATOR` are undefined | eg2-zt7e.16 |
| `TRACE`, `UNTRACE` and `STEP` are undefined | eg2-zt7e.17 |
| `COMPUTE-APPLICABLE-METHODS` and `DESCRIBE-OBJECT` are undefined. `DESCRIBE` ignores user methods and shows no slots. `MAKE-INSTANCES-OBSOLETE` is undefined | eg2-zt7e.6 |
| Operators open-coded by the compiler, such as `MAKE-STRING`, `VALUES-LIST`, `VECTOR-PUSH`, `VECTOR-PUSH-EXTEND`, `ARRAY-ELEMENT-TYPE` and `NTH-VALUE`, work in code but are not `FBOUNDP` and cannot be called through a symbol. Standard macros such as `DEFUN` have no `MACRO-FUNCTION` | eg2-zt7e.16 |

### Language semantics

| Gap | Bead |
|---|---|
| `LOOP REPEAT` after a body clause runs the body N+1 times | eg2-zt7e.20 |
| `LOOP for x on L and y = … then …` tests ON exhaustion before the AND group steps | eg2-zt7e.19 |
| `(multiple-value-setq () (values 1 2))` returns `NIL`, not 1 | eg2-zt7e.23 |
| `MAPLIST`, `MAPL` and `MAPCON` accept atoms and dotted lists silently | eg2-zt7e.22 |
| `LOAD-TIME-VALUE` is evaluated lazily, at the first call, in the caller's lexical environment | eg2-zt7e.15 |
| Loading a file leaks its `(declaim (optimize …))` into the session | eg2-zt7e.18 |
| Package locks cover definitions, assignments and `FLET`/`LABELS` bindings of COMMON-LISP names; `TRACE` may wrap COMMON-LISP functions and `PROGV` may bind COMMON-LISP symbols, as in SBCL. `MACROLET` of a COMMON-LISP name is not yet rejected | eg2-zt7e.62 |
| Self tail calls loop in a `DEFUN` with required and `&OPTIONAL` parameters, through `IF`, `COND`, `CASE`, `WHEN`, `UNLESS`, `PROGN`, `BLOCK` and lexical `LET`/`LET*`. Functions with `&KEY` or `&REST`, and mutual recursion between global functions, still grow the stack | eg2-zt7e.61 |
| Stack exhaustion aborts the process instead of signaling `STORAGE-CONDITION` | eg2-zt7e.38 |
| Type errors from library preconditions, for example `(byte 8 -1)`, have `NIL` datum and expected type | eg2-zt7e.21 |

### Compiler interface

| Gap | Bead |
|---|---|
| `COMPILE` always returns `NIL` `NIL` for warnings-p and failure-p | eg2-zt7e.12 |
| No warning for undefined free variables | eg2-zt7e.14 |

### CLOS and conditions

| Gap | Bead |
|---|---|
| Methods specialized on `HASH-TABLE` never apply | eg2-zt7e.1 |
| `DEFCLASS` redefinition that changes slots or superclasses is rejected | eg2-zt7e.2 |
| `PRINT-OBJECT` methods on condition classes are ignored by the printer | eg2-zt7e.3 |
| `MAKE-INSTANCE` of a condition class signals "Unknown initarg" | eg2-zt7e.4 |
| Subclasses of `FUNCALLABLE-STANDARD-CLASS` do not produce funcallable instances | eg2-zt7e.5 |
| `(break)` at the REPL ends the process | eg2-zt7e.45 |

### Numbers, characters and the printer

| Gap | Bead |
|---|---|
| Float `EXPT` with a negative integer power overflows or loses accuracy | eg2-zt7e.26 |
| `ABS` of a complex overflows or underflows | eg2-zt7e.27 |
| `(make-random-state t)` is deterministic | eg2-zt7e.28 |
| `NAME-CHAR` does not accept `Bs`, `Lf`, `Ff`, `Cr`, `Sp` or `Del` | eg2-zt7e.29 |
| With `*print-escape*`, control characters such as `#\Nul` and U+0080–U+00A0 print raw | eg2-zt7e.30 |
| FORMAT `~T` ignores the column the stream is already at | eg2-zt7e.31 |
| `*print-readably*` does not make functions signal `PRINT-NOT-READABLE` | — |

### Streams and the environment

| Gap | Bead |
|---|---|
| `READ-CHAR-NO-HANG` and `LISTEN` on stdin ignore pending pipe data and EOF | eg2-zt7e.42 |
| `UIOP:RUN-PROGRAM` ignores `:input`, pathname outputs, `:if-output-exists` and `:lines` | eg2-zt7e.40 |
| `INTERRUPT-THREAD` does not wake a thread blocked in a socket read | eg2-zt7e.41 |
| `OPEN` accepts only UTF-8 character files: `:external-format :latin-1` signals a `FILE-ERROR` | — |

## Extensions

Each package below is built into `target/release/egcl`.

| Package | Contents | Documentation |
|---|---|---|
| EGCL-EXT | `SAVE-LISP-AND-DIE`, `*INIT-HOOKS*`, `RUN-PROGRAM`, `GETENV`, `SETENV`, `GETCWD`, `CHDIR`, `GC`, `FINALIZE`, `CANCEL-FINALIZATION`, `CAS`, `ATOMIC-INCF`, `ATOMIC-DECF`, `STRING-TO-OCTETS`, `OCTETS-TO-STRING`, `INFLATE`, `GET-PRECISE-TIME`, `REAL-TIME-NANOSECONDS`, `FLOAT-TRAPS`, `HASH-TABLE-WEAKNESS`, `FUNCTION-LAMBDA-LIST`, `DEFINITION-SOURCE`, `COMPUTE-BACKTRACE` and the frame API, `*INVOKE-DEBUGGER-HOOK*`, tiering and event diagnostics | [runtime-tools.md](runtime-tools.md), [tooling.md](tooling.md#swank-backend-support), [concurrency.md](concurrency.md) |
| EGCL-THREAD | Threads, mutexes, condition variables, semaphores, `INTERRUPT-THREAD`, `TERMINATE-THREAD`, `PRINT-THREAD-BACKTRACE` | [concurrency.md](concurrency.md) |
| EGCL-CONCURRENCY | Semaphores, queues, mailboxes and gates with SB-CONCURRENCY's interface | [concurrency.md](concurrency.md#egcl-concurrency) |
| EGCL-FIBER | Fibers and scheduler groups | [concurrency.md](concurrency.md) |
| EGCL-MOP | The metaobject protocol, as closer-mop expects | [extensions.md](extensions.md) |
| EGCL-GRAY-STREAMS | Gray streams | [extensions.md](extensions.md) |
| EGCL-FFI | Foreign function interface used by the pinned CFFI fork | [ffi.md](ffi.md) |
| EGCL-SOCKETS | TCP sockets used by the pinned usocket fork | [sockets.md](sockets.md) |
| EGCL-POSIX | Raw system calls with the old Evergreen interface | tests/ports/posix.lisp |
| EGCL-MACROEXPAND-ALL, EGCL-CLTL2 | Code walking and CLtL2 environment access | tests/ports |

### Atomic places

`EGCL-EXT:CAS`, `ATOMIC-INCF` and `ATOMIC-DECF` use a hardware
compare-and-swap on `CAR`, `CDR`, `FIRST`, `REST`, `SVREF`, writable
DEFSTRUCT slots (except raw `DOUBLE-FLOAT` slots) and `SLOT-VALUE` of
ordinary standard instances. Other places go through one lock. See
[concurrency.md](concurrency.md#atomics).

### Debugger hook and introspection

`EGCL-EXT:*INVOKE-DEBUGGER-HOOK*` works like SBCL's: `INVOKE-DEBUGGER`,
`BREAK` and errors that no handler takes call it with the condition and
the hook, bound to `NIL`, before `*DEBUGGER-HOOK*`. At the REPL and in
`--load` or `--eval`, a hook that returns leaves the error to the usual
report. There the REPL catches an unhandled `ERROR` without calling
`*DEBUGGER-HOOK*`; only explicit `INVOKE-DEBUGGER` and `BREAK` reach it.

`EGCL-EXT:FUNCTION-LAMBDA-LIST` returns a lambda list and `T`, or `NIL`
and `NIL`. `DEFUN`, `DEFMACRO` and `DEFGENERIC` record the lambda list as
written. Other native code keeps only argument counts, so a function
made some other way reports positional names, for example
`(ARG0 &OPTIONAL ARG1 &REST MORE)`, with `&KEY` parameters as `&REST`.
`EGCL-EXT:DEFINITION-SOURCE`, the frame API and DEBUG 2 are described in
[tooling.md](tooling.md#swank-backend-support).

### Modules

`*MODULES*` lists these modules, and each is registered as an ASDF
preloaded system of the same name in lower case:

```
EGCL-EXT EGCL-THREAD EGCL-FIBER EGCL-MOP EGCL-MOP-PROTOCOL EGCL-GRAY-STREAMS
EGCL-FFI EGCL-POSIX EGCL-SOCKETS EGCL-CLTL2 EGCL-MACROEXPAND-ALL EGCL-CONCURRENCY
```

So `(require :egcl-sockets)` returns at once, and an ASDF system can
write `:depends-on ("egcl-sockets")`.
