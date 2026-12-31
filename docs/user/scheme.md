# 🌲 Evergreen Scheme

`egscm` is a standalone Scheme compiler and interactive prompt built on
Evergreen. It targets R7RS-small. Pick a starting point below. Use trusted
programs, libraries and saved applications. Native and Node programs have
access to the files and environment of the account running them.

## How Scheme runs

The [Scheme compiler](../../languages/scheme/compiler.lisp) expands
forms and translates them to Evergreen's shared compiler operations.
The [code generator](../../languages/core.lisp) emits native code on
Linux x86-64 and WebAssembly on wasm64. The REPL compiles each new
form. [`eval`](../../languages/scheme/environments.lisp) also compiles
the expression in its requested environment. A saved application
stores compiled entry points and runs them at launch.

T1 is a quick compiler. T2 spends more time optimizing. In automatic
mode the runtime can switch a running loop to T2. Both tiers may call
a dispatcher to start another compiled procedure or resume a saved
continuation. That supports proper tail calls and `call/cc`. The
dispatcher handles calls and returned values without reading Scheme
syntax. The benchmark named `scheme` is itself an interpreter written
in Scheme, which Evergreen compiles like any other program.

## Run Scheme on Linux x86-64

Install the Scheme package or use a checkout with the Evergreen build
prerequisites. From the repository root, run

```sh
cargo fetch --locked
make egscm
export PATH="$PWD/target/release:$PATH"
egscm --version
egscm
```

At the `EGSCM>` prompt, enter these forms one at a time.

```scheme
(import (scheme base) (srfi 1))
(define (sum xs) (fold + 0 xs))
(sum (iota 10))
```

The answer is `45`. The first form brings in the base language and a
list library. The last one sums the integers from zero through nine.
Type `:quit` on a line by itself to leave. To run a file, use
`egscm examples/scheme/escape.scm`. It prints `(42 100)`. The macro
uses `call/cc` to leave a search early without overwriting the caller's
variable. Linux packages put
the example files next to this guide in `/usr/share/doc/egscm/`.
Use `egscm -` to read a script from standard input. Only explicit
output is printed in script mode.

## Build an executable

Save this program as `hello.scm`.

```scheme
(import (scheme base) (scheme process-context) (scheme write))
(define args (cdr (command-line)))
(display "Hello, ")
(display (if (null? args) "world" (car args)))
(newline)
```

```sh
egscm --build hello hello.scm
./hello Evergreen
```

The second command prints `Hello, Evergreen`. Copy just `hello` to a
compatible Linux x86-64 machine. It uses the system loader, libc and
libgcc. It carries the Evergreen runtime and compiler, so even a small
application takes tens of megabytes.

The build compiles the program, imported libraries and included source.
Top-level effects such as opening files or reading arguments happen when
the application starts. Each invocation gets its own input, arguments
and environment. Files read at runtime, including code opened with
`load`, still need to be deployed. A library requested dynamically via
`environment` can be supplied through `EGSCM_LIBRARY_PATH` or
`CHIBI_MODULE_PATH` at launch. The executable does not search the original
build directories for new libraries. Use a fresh output name. A successful
build can replace an existing file. Place arguments after the executable
when running it.

Run `egscm --help` for options. Place options before the script name.
Use `--` to end options, and `--tier t1` or `--tier t2` to force the
baseline or optimizing compiler. The default `--tier auto` starts with
the baseline and can optimize frequently called functions.

## Find libraries

For an import such as `(tool calc)`, install `tool/calc.sld` under a
library directory. Standard and bundled libraries are available inside
the executable. For external libraries the first match wins.

1. The directory containing the script, or the current directory for standard input.
2. Each command-line directory, in order. Repeat `-I DIR` as needed.
   `--snow PREFIX` adds `PREFIX/share/snow/chibi` and `--akku PROJECT`
   adds `PROJECT/.akku/lib`.
3. The colon-separated directories in `EGSCM_LIBRARY_PATH`, then
   `CHIBI_MODULE_PATH`. Empty entries are ignored.

An include inside a library resolves relative to the including file.
Use the package manager to install dependencies first. For example, run
these commands in a project containing an Akku manifest and lockfile.

```sh
akku install
egscm --akku . main.scm
egscm --akku . --build my-app main.scm
```

For libraries installed by Snow into Chibi's layout, use
`egscm --snow "$HOME/.local" main.scm` with your install prefix.
Use `-I` for a different layout. These options locate portable R7RS
source. Packages requiring another implementation's native extensions,
R6RS libraries or private modules may need porting.

## Use SRFIs and run tests

A Scheme Request for Implementation (SRFI) describes a reusable Scheme
extension. Implementations choose which ones to supply. This build ships
24 numbered imports. No package installation is needed for these.
The [R7RS-large coverage table](scheme-large.md) tracks additional
standard names for lists, boxes, sets, hash tables, comparators, sorting, vectors and bitwise operations.

| Import numbers | What they provide, in order |
| --- | --- |
| 0, 1, 2 | Feature selection, lists, conditional binding |
| 6, 8, 9 | String ports, receiving multiple values, records |
| 11, 16, 23 | Multiple-value bindings, case-lambda, error reporting |
| 26, 27, 34, 39 | Partial application, random sources, exceptions, parameters |
| 64, 69, 98, 111, 112 | Tests, basic hash tables, environment variables, boxes, system information |
| 113 | Sets and bags |
| 125 | Hash tables with comparators, immutable copies and set operations |
| 128 | Comparators for equality, ordering and hashing |
| 132, 133 | Sorting and selection, vector operations |
| 151 | Bitwise operations on exact integers |

For example, sort a copy of a vector and find the sum of its first
three elements. The original vector stays in its input order.

```scheme
(import (scheme base) (scheme sort) (scheme vector) (scheme write))
(define scores (vector 9 2 7 4))
(define ordered (vector-sort < scores))
(write (vector-fold + 0 (vector-copy ordered 0 3)))  ; 13
```

Use `(scheme bitwise)` or `(srfi 151)` to work with flags or packed
fields. Bit zero is the rightmost bit. The field starts at the first
index and stops before the second. Negative numbers have infinitely
many leading one bits.

```scheme
(import (scheme base) (scheme write) (scheme bitwise))
(define flags (copy-bit 130 0 #t))
(write (bit-set? 130 flags))             ; #t
(write (bit-field #b1101101010 3 9))     ; 45
(write (arithmetic-shift -7 -1))         ; -4
```

A set keeps one copy of each distinct item. A bag counts repeated items.
Pass the same comparator to collections that you want to combine.

```scheme
(import (scheme base) (scheme comparator) (scheme set) (scheme write))
(define keys (make-default-comparator))
(define fruit (bag keys 'apple 'pear 'apple))
(write (bag-element-count fruit 'apple))  ; 2
(write (set-size (bag->set fruit)))        ; 2
(write (set-size (set-xor (set keys 1 2) (set keys 2 3))))  ; 2
```

`(scheme set)` and `(srfi 113)` share procedures. The mapping and
unfolding procedures accept both the comparator-first SRFI 113 order
and the procedure-first order in the Red Edition tests. Use the
returned collection from operations ending in `!` since they may reuse
an input collection.

Use a comparator to choose how keys match. This table treats upper
and lower case alike. Both imports provide string hashing procedures,
so prefix the table library to keep their names separate.

```scheme
(import (scheme base) (scheme char) (scheme comparator) (scheme write)
        (prefix (scheme hash-table) h:))
(define words (make-comparator string? string-ci=? string-ci<? string-ci-hash))
(define counts (h:make-hash-table words))
(h:hash-table-set! counts "Tree" 2)
(h:hash-table-update! counts "tree" (lambda (n) (+ n 1)))
(write (h:hash-table-ref counts "TREE"))  ; 3
```

`(srfi 125)` exports the same bindings. Use `make-hash-table` for a
mutable table. The `hash-table` constructor and `hash-table-copy`
produce immutable tables by default. Pass `#t` as the second argument
to `hash-table-copy` for a mutable copy. Weak, ephemeral and thread-safe
tables are unsupported and requesting them raises an error. Identity
tables use a common bucket for mutable objects so that edits to a key
preserve its identity. Lookups among many such keys can take linear time.

A comparator bundles the rules for comparing and hashing values.
For example, import `(scheme comparator)` and `(scheme sort)` alongside
`(scheme base)` to sort strings without distinguishing letter case.

```scheme
(import (scheme base) (scheme char) (scheme comparator) (scheme sort))
(define by-name (make-comparator string? string-ci=? string-ci<? string-ci-hash))
(list-stable-sort (comparator-ordering-predicate by-name)
                  '("oak" "Ash" "ash"))  ; ("Ash" "ash" "oak")
```

Use `(srfi 27)` for repeatable simulations. Call
`(random-source-pseudo-randomize! source i j)` with the same indices
to replay a stream. `random-source-randomize!` uses the host clock.
Keep separate sources for independent simulations.

Some of these interfaces are also part of R7RS. Use
`(cond-expand ((library (srfi 1)) 'available) (else 'missing))` to
check for a library before relying on it. For an example test suite run
`egscm examples/scheme/srfi.scm`. To make a failed check fail a shell
command, keep the runner and check its counters explicitly.

```scheme
(import (scheme base) (scheme process-context) (srfi 1) (srfi 64))
(test-begin "lists" 2)
(define runner (test-runner-current))
(test-equal '(1 3) (filter odd? (iota 5)))
(test-equal 45 (fold + 0 (iota 10)))
(test-end "lists")
(exit (and (= 2 (test-runner-pass-count runner))
           (zero? (test-runner-fail-count runner))
           (zero? (test-runner-xpass-count runner))))
```

## Run WebAssembly

From an unpacked `egscm-wasm64` archive, use Node 24 with Memory64 support.
The archive's examples live directly under `examples/`.

```sh
node egcl.mjs egscm examples/escape.scm
node egcl.mjs egscm --build demo examples/library.scm
node egcl.mjs demo
```

Expect `(42 100)` and `(42 42 1)`. The saved program contains a wasm64
module and an Evergreen image. Keep the supplied JavaScript host files
together and launch the program through `egcl.mjs`. A bare Wasm loader
or WASI runtime cannot start this format. Each compiler builds for its
own platform.

For the browser prompt, run this command from the extracted archive.

```sh
python3 -m http.server 8000 --directory web --bind 127.0.0.1
```

Visit <http://127.0.0.1:8000/> in a recent Chrome or Firefox. Serve
over localhost or HTTPS so the service worker can enable cross-origin
isolation for shared memory. The worker has a browser-local filesystem
and environment. Files outside `/tmp` can persist in browser storage.
Enter runs a complete form and otherwise starts an indented line.
Use the arrow keys for history and Ctrl-R to search it.

To build both versions from the repository root, install Rust nightly
with rust-src, SBCL and Node 24, then run

```sh
RUSTUP_TOOLCHAIN=nightly runtime/wasm/build.sh
runtime/wasm/build-scheme.sh
node runtime/wasm/egcl.mjs target/wasm64-unknown-unknown/release/egscm examples/scheme/escape.scm
python3 tests/languages/scheme-app.py --wasm
packaging/wasm/package-scheme.sh
```

The browser files are under `build/wasm64/scheme/`. The archive and
checksum are in `target/packages/`.

## What has been checked

The native tests cover the export lists of all 16 R7RS-small libraries,
tail calls, re-entering continuations, macros, ports, packages and
source-free applications. The pinned Chibi R7RS suite runs 1,325 checks
per compiler mode through an Evergreen adapter. The WebAssembly workflow
uses automatic tiering for that suite under Node and separate interactive
checks in Chrome and Firefox. These are regression checks. They cannot
establish conformance for every program or every SRFI.

From a checkout run `make test-egscm` for focused tests and
`make test-lisps` for the pinned reference comparisons. After the latter
has built Chibi, run `make test-scheme-packages` with Akku installed and
network access. It checks the upstream SRFI 64 tests and suites from
Snow Fort and Akku, including expected failures and skips.

## Inspect an optimized loop

On Linux x86-64, [try the loop probe](../../bench/scheme/loops.scm).
A named let that uses only its parameters, numeric constants, immutable
binary arithmetic, conditionals and tail calls to itself can run as a
native loop. In automatic mode a long loop can switch to T2 while it
runs. If a procedure captures an iteration or calls other Scheme code,
the usual continuation machinery keeps the variables alive.

Import `(evergreen diagnostics)` to inspect scripts or the REPL.

* Call `(start-loop-measurement)` before the definitions you want to
  compile. `(loop-tiers)` returns pairs of source location and runtime
  tier for live native loops. `(stop-loop-measurement)` clears the list.
  In automatic mode the runtime reports promotion. Forced T2 loops
  report 2 from installation. The lower-level `procedure-tier` reports
  only the runtime publication state, which starts at 1 even when
  forced compilation bypasses promotion.
* `(memory-counts)` returns allocated Lisp bytes, collection count and
  cumulative GC pause microseconds as a three-element list. Subtract two
  snapshots with `(map - after before)`. This includes measurement costs.
* `(start-events)` resets and starts the calling thread's runtime log.
  `(finish-events)` stops it and returns a JSON string. See the
  [event reference](runtime-tools.md) for units, limits and event names.

[The list probe](../../bench/scheme/pairs.scm) reverses a list using
`do` and verifies the result against `reverse`. Run it with
`echo 100000 | target/release/egscm bench/scheme/pairs.scm`.
A loop limited to immutable pair selectors through two levels,
`pair?`, `null?`, `cons`, the empty list and the arithmetic subset
above can use the same compiler. Selectors check each intermediate
pair. Rebinding a selector or inserting a callback retains the
ordinary Scheme dispatch path.

[The vector probe](../../bench/scheme/vectors.scm) copies a vector
in reverse order and checks every element. Run it with
`echo 100000 | target/release/egscm bench/scheme/vectors.scm`.
Loops can use surrounding variables, including a vector allocated by
the enclosing procedure. The compiler captures the variable itself so
an assignment in a loop initializer is visible at entry. Reads and
writes check the vector and index. On a bad index, earlier writes
remain visible to the exception handler.

## Build a command-line tool from packages

[egcase](../../examples/scheme/egcase.scm) converts identifier names.
It uses Snow's getopt and string-inflection packages and Akku's alist-util.
After building Chibi with `make test-lisps`, put Akku 1.2.0 on PATH and
run from the repository root with network access and a fresh output name.

```sh
python3 tests/languages/scheme-packages.py --output ./egcase
./egcase -s snake HTTPServer fooBar
printf 'hello_world\n' | ./egcase -s camel
```

The first invocation prints `http_server` and `foo_bar` on separate lines.
The second prints `helloWorld`. Options are kebab (default), snake, camel
and pascal. Pass `--` before names starting with a dash. Invalid options
print usage on standard error and exit with status 2.

The build runs the upstream tests, checks the script, compiles it and
removes the build directory, including all installed sources. It tests
the executable again before copying it to the requested path.

### Inspect recursive arithmetic

Some procedures call themselves in the middle of an expression. For
example, Fibonacci needs the answer to its first call while it runs its
second call. When a procedure uses only its arguments, numeric literals,
conditionals, immutable binary arithmetic, comparisons, `not` and calls
to itself, egscm can store pending operands in a reusable vector. The
vector grows with nesting depth. A tail call needs no extra entry.

A saved alias of a global function checks that the name still refers to
the original procedure. After reassignment the alias takes the ordinary
call path, so its recursive calls see the replacement. An unknown call
or an exposed continuation also needs the ordinary path.

Run `echo 36 | target/release/egscm bench/scheme/branching.scm` to see
the initial tier, a list of the answer, elapsed ticks, ticks per second
and memory counters, then the final tier. The expected answer is
14,930,352. Promotion depends on how long the call runs.

### Floating-point loops

On Linux x86-64, T1 and T2 can keep double-precision loop variables in
CPU registers for up to 256 iterations between polls. For example, try
`echo 1000000.0 | target/release/egscm bench/scheme/floating.scm`.
The sum is 500000500000.0. The memory counters include two boxed values
per batch, plus the cost of measurement.

This optimization applies to a single relational test with a recursive
call on one arm. Each new value can copy a variable or constant, or
combine two of them with a standard arithmetic operation. The variables,
double literals and simultaneous results must fit in eight registers.
Exact operands retain their usual arithmetic. The ordinary Scheme path
also handles unordered comparisons, the exit expression and procedures
that could capture a continuation. The compiler keeps each arithmetic
operation in source order, including its rounding.
