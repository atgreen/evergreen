# ANSI conformance and extensions

This page records EGCL's results on the ANSI Common Lisp test suite,
implementation choices and extensions. The suite measures coverage of
specific cases. Passing a chapter does not establish complete conformance.

## Results on Linux x86-64

EGCL passes **21,942 of 21,954 tests** with its default settings. The
suite expects a different final index for arithmetic `LOOP` and an
underflow condition from `EXP` and `EXPT` when a result rounds to zero.
Selecting `:last` and enabling the `:underflow` trap gives **21,954 of
21,954**. All tests run in both configurations.

| Settings | Isolated chapters, expanded evaluation | Combined run, batch compilation |
|---|---:|---:|
| Defaults | 21,942 / 21,954 | 21,942 / 21,954 |
| `:last` and `:underflow` enabled | 21,954 / 21,954 | 21,954 / 21,954 |

These results use the regular build at
[da52b603](https://github.com/atgreen/evergreen/commit/da52b60331a27981e0a467e04f6c818f9b74f11c).
Earlier builds signalled underflow by default, including the
[regular](https://github.com/atgreen/evergreen/commit/55b24ccffcc3cff9363164274dfbb26cdff686bb)
and [T2 release](https://github.com/atgreen/evergreen/commit/083c9ba32f5ae005d4010eb22e828ca1071bd8da)
builds tested on 2026-12-23. They passed 21,950 tests by default and
all 21,954 with `:last`.

The chapter breakdown below uses the current defaults. In CI,
`iteration` passes 843 of 843 and `numbers` passes 1,444 of 1,444.

| Chapter | Passed | Failed |
|---|---:|---:|
| `arrays` | 1,356 | 0 |
| `characters` | 259 | 0 |
| `conditions` | 673 | 0 |
| `cons` | 1,882 | 0 |
| `data-and-control-flow` | 1,428 | 0 |
| `environment` | 210 | 0 |
| `eval-and-compile` | 326 | 0 |
| `files` | 87 | 0 |
| `hash-tables` | 167 | 0 |
| `iteration` | 839 | 4 |
| `misc` | 740 | 0 |
| `numbers` | 1,436 | 8 |
| `objects` | 863 | 0 |
| `packages` | 500 | 0 |
| `pathnames` | 215 | 0 |
| `printer` | 2,446 | 0 |
| `reader` | 673 | 0 |
| `sequences` | 3,287 | 0 |
| `streams` | 803 | 0 |
| `strings` | 509 | 0 |
| `structures` | 1,394 | 0 |
| `symbols` | 1,145 | 0 |
| `system-construction` | 77 | 0 |
| `types-and-classes` | 627 | 0 |
| **Total** | **21,942** | **12** |

See [the twelve default failures](#interpreting-the-raw-failures) for the specific
differences from the expected results.

## Results on WebAssembly

The experimental [WebAssembly port](browser.md) passes 21,954 of 21,954 tests in
Node with `:last` and `:underflow` enabled, both with isolated chapters and in
the combined compiled run, on 2026-12-28.

## How conformance is checked

Run Paul Dietz's [ANSI test suite](https://gitlab.common-lisp.net/ansi-test/ansi-test)
with a local checkout and Python 3.12 or later.

```sh
git clone https://gitlab.common-lisp.net/ansi-test/ansi-test.git ~/git/ansi-test
make test-ansi
make test-ansi ANSI_CHAPTERS="arrays sequences"
make test-ansi-combined
```

If the checkout predates the pinned revision, run
`git -C ~/git/ansi-test fetch origin master`. Set `ANSI_TEST` to use a
different checkout. The runner uses `git archive`
at revision `941290a6151b1c0e5ede819739fe5f46d4b3d6b6`. With `make test-ansi`,
each of the 24 chapters runs in a fresh EGCL process with a private copy of the suite.
The runner leaves the checkout untouched and prints the location of the
chapter logs under `build/`. Run `python3 tests/ansi.py -j 1 arrays` to
use an existing bundle and one worker.

Use `make test-ansi-combined` to check interactions between chapters.
It loads `gclload2.lsp` in one process using a single private copy of the
suite and writes `combined.log`. Definitions and files created by earlier
chapters can affect later tests, so the two modes can give different results.

To test the T2 release image on Linux x86-64, run `make release` and
then invoke `python3 tests/ansi.py` directly. This uses the just-built
`target/release/egcl`. Add `--combined` for a single process.

Pass `--compile` to have the suite compile test functions in batches
before running them. RT retries individual tests when it cannot compile
a batch. This also exercises errors raised while compiling forms such
as invalid nested class definitions.

```sh
python3 tests/ansi.py --compile
python3 tests/ansi.py --compile --combined
```

Pass `--expanded` to run RT's expanded evaluation mode. It evaluates
arguments separately for many calls and rewrites some bindings into
lambda applications. This exercises runtime paths such as calling
`ARRAY-TOTAL-SIZE` through `SYMBOL-FUNCTION`. Use either `--expanded`
or `--compile` in a single run.

To reproduce the [CI](../../.github/workflows/ci.yml) runs, select both
settings before loading the suite.

```sh
python3 tests/ansi.py --expanded --loop-final-index last --trap-underflow
python3 tests/ansi.py --compile --combined --loop-final-index last --trap-underflow
```

Omit either option to use the corresponding EGCL default. The runner
prints both settings. The library tests in `tests/library/float-powers.lisp`
check both masked and enabled underflow independently of the ANSI suite.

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

Agreement with SBCL on these cases is not proof of conformance.

### Interpreting the raw failures

Eight tests (`EXP.ERROR.8` through `EXP.ERROR.11` and `EXPT.ERROR.8`
through `EXPT.ERROR.11`) expect `FLOATING-POINT-UNDERFLOW`. EGCL returns
a signed zero by default. `--trap-underflow` adds `:underflow` to the
existing [float traps](../developer/conditions.md#floating-point-traps-on-linux-x86-64-and-aarch64)
for the test process. It leaves ordinary arithmetic unchanged.

The other four cases assume that `FINALLY` sees the last in-range value of an
[arithmetic iteration variable](https://www.lispworks.com/documentation/HyperSpec/Body/06_abaa.htm).
The suite marks them with `:loop-iteration-values-in-finally` and
`:ansi-spec-problem`. The runner keeps all four enabled.

| Test | Iteration clause | Suite and EGCL `:last` | EGCL default and SBCL |
|---|---|---:|---:|
| `LOOP.1.40` | `from 1 to 5` | 5 | 6 |
| `LOOP.1.41` | `from 1 below 5` | 4 | 5 |
| `LOOP.1.42` | `from 10 downto 0` | 0 | −1 |
| `LOOP.1.43` | `from 10 above 0` | 1 | 0 |

By default EGCL follows the original Evergreen and SBCL. The variable retains the
value that failed the bound test. Babel uses this index as the exclusive
end of a substring. For example, sizing `"Aλ🙂"` for a seven-byte UTF-8
buffer returns seven bytes and index three. Index two would drop the
last character when encoding the substring.

### Choosing the final index

EGCL reads `egcl-ext:*loop-final-index*` when expanding `LOOP`. Bind it
around `COMPILE`, `COMPILE-FILE`, `EVAL` or a source `LOAD`. A compiled
function keeps its choice when called later or loaded from a FASL.

```lisp
(let ((egcl-ext:*loop-final-index* :last))
  (eval '(loop for i from 1 to 9 by 3 finally (return i))))  ; => 7
```

With `:last`, each bounded arithmetic driver checks the candidate before
assigning it. An empty range retains its starting value. In an `AND`
group, a failed arithmetic bound prevents the group's pending assignments.
`LOOP-FINISH` still uses the current value. Keep the default when compiling
libraries that rely on the exhausted index.

### Compiler diagnostics

`COMPILE-FILE.2` now passes. [COMPILE-FILE](https://www.lispworks.com/documentation/HyperSpec/Body/f_cmp_fi.htm)
reports conditions detected by the compiler. When a caller muffles a
style warning, EGCL suppresses the message and returns `T` for
`warnings-p` and `NIL` for `failure-p`. SBCL returns `NIL` for both.
A handler inside the compiled source can muffle the warning before
the compiler sees it. Both flags then stay false in EGCL.
See the [saved REPL checks](../../tests/asdf/repl.py) and
[library comparisons](../../tests/library/compile-warnings.lisp). The
warnings themselves are described in [compiler diagnostics](../developer/diagnostics.md).

## Implementation-defined values

Values below are for Linux x86-64. Run the forms in a fresh REPL to
check another target.

| Item | EGCL value |
|---|---|
| `lisp-implementation-type`, `-version` | `"Evergreen Common Lisp"`, `"0.4.0"` |
| Distinctive `*features*` | `:EGCL :64-BIT :X86-64 :LINUX :UNIX :LITTLE-ENDIAN :NON-BASE-CHARS-EXIST-P`, plus ASDF's |
| Fixnums | 62 bits plus sign: `most-positive-fixnum` is 2^62−1 |
| Floats | `short-float` = `single-float` (IEEE binary32); `long-float` = `double-float` (binary64). `*read-default-float-format*` is `single-float` |
| Characters | `char-code-limit` is 1114112 (Unicode code points). `base-char` covers codes 0 through 255 (Latin-1) |
| `array-rank-limit` | 4096 |
| `array-dimension-limit`, `array-total-size-limit` | 4294967294 |
| `call-arguments-limit`, `lambda-parameters-limit`, `multiple-values-limit` | 1073741824 |
| `internal-time-units-per-second` | 1000000 |
| Specialized arrays | EGCL packs signed and unsigned integers of 8, 16, 32 and 64 bits, fixnums, single and double floats, bits and characters. It also supports vectors of element type `nil`. Numeric stores check the upgraded element type, including through displaced arrays. |
| `upgraded-complex-part-type` | `rational`, `single-float` or `double-float` |
| Float traps | Overflow, invalid and division by zero are enabled in each thread. `(/ 1.0 0.0)` signals `DIVISION-BY-ZERO`. See EGCL-EXT:FLOAT-TRAPS |
| Pathnames | Unix namestrings. Host is `:UNSPECIFIC`, device is `NIL` |
| `compile`, `eval` | Every function is native code. `compiled-function-p` is true of all functions, including those made by `eval`. The REPL compiles each form with T1; hot functions are promoted to T2 |
| `function-lambda-expression` | Returns `NIL`, `T` and the function's name. Native code keeps no source. The name is a symbol or `(SETF symbol)` for named definitions and `NIL` for anonymous functions |
| String storage | Ordinary strings support Unicode. A `base-string` stores one byte per character and rejects codes above 255. The [readtable preference](../developer/representation.md) defaults to `:symbols` and preserves Unicode string literals. |
| Printing functions | `#<FUNCTION NAME>` for named functions, `#<FUNCTION>` otherwise. Readable output signals `print-not-readable` |
| Weak tables | `make-hash-table` accepts `:weakness` (`:key`, `:value` or `:key-and-value`) |
| `REQUIRE` | Consults `*MODULES*`, then ASDF (`asdf:module-provide-asdf`). Built-in modules are listed under [Modules](#modules) |

## Other limits and implementation choices

- Package locks cover definitions, assignments and `FLET` or `LABELS`
  bindings of Common Lisp names. `MACROLET` can still bind such names
  (eg2-zt7e.95). `TRACE` can wrap Common Lisp functions and `PROGV`
  can bind Common Lisp symbols. `egcl-ext:without-package-locks` and
  `egcl-ext:with-unlocked-packages`, as in SBCL, lift the lock for their
  body. Code compiled after a Common Lisp function is redefined calls
  the new definition.
- On x86-64, a tail call to a global function reuses the caller's stack
  frame, so mutual recursion runs in constant stack space. The caller
  then does not appear in a backtrace. These calls still use the stack:
  - calls in code compiled with `(debug 2)` or higher
  - calls to functions in the `COMMON-LISP` and `EGCL` packages
  - calls that pass more than six arguments, or that come from a
    function that received more than six
  - calls from a function that binds a special variable or contains a
    `CATCH`, `UNWIND-PROTECT`, handler or non-local exit
- On other targets, only self tail calls of functions with required and
  `&optional` parameters are sure to reuse the frame.
- The Latin-1 repertoire of `base-char` describes in-memory storage.
  Character files use UTF-8 unless `OPEN` is given `:external-format
  :latin-1` (or `:iso-8859-1`), one octet per character, for `:input` or
  `:output`. `:default` means `egcl-ext:*default-external-format*`,
  initially `:utf-8`. `LOAD` and `COMPILE-FILE` read source in either,
  by the same rule.

## Extensions

Each package below is built into `target/release/egcl`.

| Package | Contents | Documentation |
|---|---|---|
| EGCL-EXT | `SAVE-LISP-AND-DIE`, `*INIT-HOOKS*`, `RUN-PROGRAM`, `GETENV`, `SETENV`, `GETCWD`, `CHDIR`, `GC`, `FINALIZE`, `CANCEL-FINALIZATION`, `CAS`, `ATOMIC-INCF`, `ATOMIC-DECF`, `STRING-TO-OCTETS`, `OCTETS-TO-STRING`, `INFLATE`, `GET-PRECISE-TIME`, `REAL-TIME-NANOSECONDS`, `FLOAT-TRAPS`, `HASH-TABLE-WEAKNESS`, `FUNCTION-LAMBDA-LIST`, `DEFINITION-SOURCE`, `COMPUTE-BACKTRACE` and the frame API, `*INVOKE-DEBUGGER-HOOK*`, tiering and event diagnostics | [runtime-tools.md](runtime-tools.md), [tooling.md](../developer/tooling.md#swank-backend-support), [concurrency.md](../developer/concurrency.md) |
| EGCL-THREAD | Threads, mutexes, condition variables, semaphores, `INTERRUPT-THREAD`, `TERMINATE-THREAD`, `PRINT-THREAD-BACKTRACE` | [concurrency.md](../developer/concurrency.md) |
| EGCL-CONCURRENCY | Semaphores, queues, mailboxes and gates with SB-CONCURRENCY's interface | [concurrency.md](../developer/concurrency.md#egcl-concurrency) |
| EGCL-FIBER | Fibers and scheduler groups | [concurrency.md](../developer/concurrency.md) |
| EGCL-MOP | The metaobject protocol, as closer-mop expects | [extensions.md](../developer/extensions.md) |
| EGCL-GRAY-STREAMS | Gray streams | [extensions.md](../developer/extensions.md) |
| EGCL-FFI | Foreign function interface used by the pinned CFFI fork | [ffi.md](ffi.md) |
| EGCL-SOCKETS | TCP sockets used by the pinned usocket fork | [sockets.md](sockets.md) |
| EGCL-POSIX | Raw system calls with the old Evergreen interface | tests/ports/posix.lisp |
| EGCL-MACROEXPAND-ALL, EGCL-CLTL2 | Code walking and CLtL2 environment access | tests/ports |

### Atomic places

`EGCL-EXT:CAS`, `ATOMIC-INCF` and `ATOMIC-DECF` use a hardware
compare-and-swap on `CAR`, `CDR`, `FIRST`, `REST`, `SVREF`, writable
DEFSTRUCT slots (except raw `DOUBLE-FLOAT` slots) and `SLOT-VALUE` of
ordinary standard instances. Other places go through one lock. See
[concurrency.md](../developer/concurrency.md#atomics).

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
[tooling.md](../developer/tooling.md#swank-backend-support).

### Modules

`*MODULES*` lists these modules, and each is registered as an ASDF
preloaded system of the same name in lower case:

```
EGCL-EXT EGCL-THREAD EGCL-FIBER EGCL-MOP EGCL-MOP-PROTOCOL EGCL-GRAY-STREAMS
EGCL-FFI EGCL-POSIX EGCL-SOCKETS EGCL-CLTL2 EGCL-MACROEXPAND-ALL EGCL-CONCURRENCY
```

So `(require :egcl-sockets)` returns at once, and an ASDF system can
write `:depends-on ("egcl-sockets")`.
