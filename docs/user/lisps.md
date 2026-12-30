# Three standalone Lisps

[Linux RPMs, DEBs and archives](../../packaging/linux/README.md) are
available for Common Lisp and Scheme. Build the Clojure and Python
previews from source. To build on Linux x86-64,
install the [source build prerequisites](../../README.md#getting-egcl).
From an `eg-lisp` checkout, run

```sh
cargo fetch --locked
make lisps
```

This also builds `target/release/egcl`. The three files in
`target/release` each contain a native compiler and runtime. Copy the
one you want to a compatible system. Keep any source libraries your
program imports alongside the program.

On Linux x86-64 the binaries use the system loader `ld-linux-x86-64.so.2`,
`libc.so.6` and `libgcc_s.so.1`. Run `make test-lisps-standalone` to
inspect the linked libraries with `readelf` and test each copied binary
with a fresh home and no tools on its search path. This exercises a
terminal session, a source file, command-line arguments and a failing
program's exit status and location.

For the full language check, run `make test-lisps`. The test host needs
Git, Python 3, a C compiler, binutils and Java 21 in addition to the
build prerequisites. The first run can download the
[pinned reference implementations](../../tests/languages/README.md#acceptance-on-linux-x86-64).
The copied executables run without those tools.

## Try the REPL

Run one command below in a terminal. Enter the definition, then the
call at the next prompt. All three calls return `42`. Type `:quit` on
its own line or press Ctrl-D to leave.

| Command | Definition | Call |
| --- | --- | --- |
| `target/release/egcl --no-init` | `(defun add2 (x) (+ x 2))` | `(add2 40)` |
| `target/release/egscm` | `(define (add2 x) (+ x 2))` | `(add2 40)` |
| `target/release/egclj` | `(defn add2 [x] (+ x 2))` | `(add2 40)` |

## Run a program and investigate an error

**Common Lisp.** Run
`target/release/egcl --no-init --load examples/words/count.lisp < examples/words/input.txt`.
Expect ten lines ending with `雪 2`. To inspect a calculation at the
terminal, insert `(break "pause")` in a function and call it. The
[debugger](manual.md#the-debugger-and-break) shows the stack before
the calls unwind. Type `abort` to return to the REPL. See the
[ANSI status](ansi.md) for implementation gaps.
Use `--` after the file name to pass arguments. The list returned by
`(egcl-ext:raw-command-line-arguments)` includes the separator. A load
error gives the starting line and column of the failing top-level form.

**Scheme.** See the [Evergreen Scheme guide](scheme.md) for application builds,
packages, SRFIs and WebAssembly. Run `target/release/egscm examples/scheme/escape.scm`.
The [macro](../../examples/scheme/escape.scm) uses `call/cc` to return
early when it finds an even number. The output `(42 100)` shows that
the macro left the caller's variable named `found` alone. At `EGSCM>`,
try `(missing 1)`, read the line and column in the diagnostic, define
`missing` and repeat the call. Use `(command-line)` from
`(scheme process-context)` for the script name and arguments.

**Clojure.** Run `target/release/egclj examples/clojure/histogram.clj`.
Three [workers](../../examples/clojure/histogram.clj) update a shared
count and print `[[cedar 2] [fir 4] [pine 2]]`. At `user=>`, use
`(prn *command-line-args*)` to see the script arguments or `nil` when
there are none. A missing name reports the source location. Define it
and retry. For failures inside a future, dereference it with `@` to
surface the error and use `ex-cause` on the caught exception.

For Scheme and Clojure, use `-` as the script to read standard input.
Only explicit output is printed. Use `--` before a script name beginning
with a dash. Place `--tier t1` or `--tier t2` before the script to compare
the baseline and optimizing compilers. The default `--tier auto` starts
with the baseline and can optimize frequently called functions.

## What works

Scheme targets R7RS-small. The [suite report](../../tests/languages/README.md#r7rs-small-tests)
describes the 1,325 Chibi checks, the test adapter and its limits.

| Scheme feature | Try it | Current behavior |
| --- | --- | --- |
| Closures and truth | [Adder](../../examples/scheme/adder.scm) | An empty list is true. The returned function retains its argument. |
| Numbers | [Arithmetic](../../tests/languages/scheme-numbers.py) | Exact ratios, large integers, complex numbers and nonfinite values. |
| Tail calls | [Alternating arities](../../tests/languages/scheme-tail.py) | Ten million calls fit a small stack. |
| Continuations | [Re-entry](../../tests/languages/continuations.py) | Resume more than once across garbage collection, with `dynamic-wind` cleanup. |
| Libraries | [Imports](../../examples/scheme/library.scm) | Local `.sld` files resolve relative to the program. |
| Standard names | [Export checks](../../tests/languages/scheme-exports.py) | All 16 library lists match R7RS Appendix A, including the R5RS compatibility library. |
| Loading source | [Load tests](../../tests/languages/scheme-load.py) | `(load "defs.scm")` runs in the interaction environment by default. A continuation can resume after the file closes. |
| Conditional code and includes | [File tests](../../tests/languages/scheme-includes.py) | `cond-expand` selects code before compilation. Includes resolve relative to the file containing the directive. |
| Ports | [I/O tests](../../tests/languages/scheme-ports.py) | Text and binary streams, bytevectors and files. |

Evergreen Clojure is a native dialect. Its [core API and reference test instructions](../../tests/languages/README.md#native-clojure)
describe the supported operations. The JVM is only used for optional comparisons.

| Clojure feature | Try it | Current behavior |
| --- | --- | --- |
| Collections | [Vector](../../examples/clojure/vector.clj) | `[40 42 :ok]` keeps the original vector intact. Lists, vectors, sets and maps share data across updates. |
| Functions and loops | [Loop tests](../../tests/languages/clojure-loops.py) | `loop/recur` rebinds in parallel. Tail position and argument counts are checked. |
| Macros and bindings | [Macros](../../tests/languages/clojure-macros.py), [destructuring](../../tests/languages/clojure-bindings.py) | Syntax quote, unquote, multiple arities, variadic arguments and nested patterns. |
| Namespaces | [Source loading](../../tests/languages/clojure-namespaces.py) | Local `.clj` files, aliases and referred Vars. Java interop and JVM libraries are unavailable. |
| Metadata and types | [Metadata](../../tests/languages/clojure-metadata.py), [orchard](../../examples/clojure/harvest.clj) | Metadata leaves equality unchanged. Protocols dispatch on the first argument's native type. |
| Sequences | [Word counts](../../examples/words/count.clj) | Lazy operations process one element at a time. Transducer arities are unsupported. |
| Exceptions | [Handlers](../../tests/languages/clojure-exceptions.py) | `try`, `catch`, `finally` and `ex-info` use native exceptions. |
| Concurrency | [State and retries](../../tests/languages/clojure-concurrency.py), [agents](../../tests/languages/clojure-agents.py) | Dynamic bindings travel with work. Atoms and ref transactions can retry. Futures and active agents use native threads. |

Run `make test-language-words test-language-recovery` to check the
[same input](../../tests/languages/README.md#one-input-four-word-counters)
and [compiler recovery](../../tests/languages/README.md#automatic-recovery)
in all three languages. Use `make test-egscm test-egclj` for the two
new language suites.

The same build also makes a Python executable. Run `make egpy` and see
[Evergreen Python](python.md).
