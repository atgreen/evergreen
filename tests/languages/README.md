# Evergreen language checks

## Acceptance on Linux x86-64

See the [verification report](verification.md) for exact revisions,
measurements, checks and limitations.

From a fresh checkout with the [build prerequisites](../../README.md#getting-egcl),
Git, Python 3, binutils, a C compiler and Java 21 installed, run

```sh
cargo fetch --locked
make lisps
make test-lisps
```

[CI](../../.github/workflows/lisps.yml) runs these commands on pushes to
`main`, `clojure-coverage` and `clojure-coverage-2`, and on pull requests targeting `main`.
The [acceptance runner](accept.py) checks the Core truth table,
saved images, three isolated terminals, automatic tier recovery, UTF-8
word counts and the Scheme and Clojure suites.

`make test-lisps-standalone` first [reads the three binaries](compiler.py)
using the Linux [saved application format](../../runtime/src/bin/egcl/application.rs).
It compares every runtime byte with `egcl-bootstrap`, then compares
the complete embedded compiler units with one another. The trace prints
their SHA-256 hashes and resolves the installed function slots for the
[T1 emitter](../../compiler/front.lisp), [T2 assignment](../../compiler/assign.lisp),
[x86-64 emitter](../../compiler/assigned-x64.lisp) and linked T2 compiler.
The [shared Core installer](../../languages/core.lisp) uses these compiler
paths. The [recovery test](recovery.py) checks actual tier transitions
in each language. The heaps containing language definitions differ.

It builds the [pinned Chibi checkout](#r7rs-small-tests) in
`build/chibi-scheme` or the directory named by `CHIBI_SCHEME`. An
existing checkout must be at the pinned commit with no tracked changes.
The runner checks both Chibi's own test results and Evergreen's answers.
For JVM comparisons it verifies SHA-256 hashes for Clojure 1.12.5,
spec.alpha 0.5.238 and core.specs.alpha 0.4.74 (Eclipse Public License
1.0). It looks in `~/.m2/repository` and downloads missing jars from
Maven Central into `build/lisp-references`. Missing references fail
acceptance. The individual suites below also support development runs
without Java. Run the separate EGCL regression checks with
`make test-all`, `make test-golden` and the [ANSI commands](#egcl-reference-measurements).

## Focused checks

On Linux x86-64 run `python3 tests/languages/truth.py` for the direct Core
check. It builds the existing Rust example offline and compares eighteen
native results. The fixture uses fresh objects for distinct identities.
Run `make test-egscm` for the Scheme reader and isolated application tests.

## One input, three word counters

Run `make test-language-words` to build the three binaries and run
[the comparison](words.py). To see the counts yourself, run

```sh
target/release/egcl --no-init --load examples/words/count.lisp < examples/words/input.txt
target/release/egscm examples/words/count.scm < examples/words/input.txt
target/release/egclj examples/words/count.clj < examples/words/input.txt
```

[Common Lisp](../../examples/words/count.lisp) uses a hash table,
[Scheme](../../examples/words/count.scm) keeps a sorted association
list and [Clojure](../../examples/words/count.clj) groups characters
and calls `frequencies`. All three read UTF-8 from standard input and
split on spaces, tabs, carriage returns and newlines. Case and Unicode
spellings are preserved. The [sample](../../examples/words/input.txt)
produces ten rows sorted by code point, from `Aa 2` to `雪 2`.

The test copies each executable and its source program to a temporary
directory with an empty home and PATH. Python's `Counter` computes the
expected output independently. The comparison checks every byte,
including the last newline, for the sample, empty input, separators
alone and a final word without a newline. EGCL uses its default mode.
EGSCM and EGCLJ run in all three modes. Set `CLOJURE_REFERENCE` as
[described below](#native-clojure) to check JVM Clojure too.

## EGCL reference measurements

The first build used `make` at `21d88cd4022b4e54e7729e40fbd7218b80d849c2`
on Linux 7.3.9 x86-64, Intel Core Ultra 7 255H, SBCL 2.6.11, Rust and Cargo
1.94.1 and GCC 16.2.1. This is the default build with sparse profiling.
Use the same build settings on both revisions.

```sh
make
make test
make test-selfhost
tests/languages/measure-egcl.sh 6 target/release/egcl
make test-ansi
python3 tests/ansi.py --loop-final-index last --trap-underflow iteration numbers
```

Both `make test` and `make test-selfhost` exited successfully at this
baseline. The self-host check matched SBCL for 25 modules in both T1
and allocated mode.

The executable was 54,434,224 bytes. The existing launch test starts a
fresh process for each sample, checks that adding 3 and 4 produces 7 and
includes exit time. Median EGCL launch was 347.69 ms over 16 runs with
a warm filesystem cache. The application rows below each have three
warmups and five measured runs pinned to CPU 6. Allocation includes
snapshot overhead. The workloads check their own answers.

| Workload | Median ms | Range ms | Bytes per run |
| --- | ---: | ---: | ---: |
| Takeuchi, sum 1,400 | 53.856 | 53.576–54.201 | 1,264 |
| Sort a million elements, checked order and extrema | 177.639 | 175.276–188.265 | 16,003,360 |

The host was also running tests. Use these numbers as a reference for
reproduction. Compare paired runs on a quiet machine for performance claims.

The pinned ANSI suite at `941290a6151b1c0e5ede819739fe5f46d4b3d6b6`
completed all 24 chapters with 21,942 passes and 12 failures. The default
command returns nonzero. All four iteration and eight numbers differences
match [the documented choices](../../docs/user/ansi.md). The second command
for those chapters passed all 2,287 cases.

## Independent R7RS checks

`make test-scheme-larceny` runs the 15 small-library programs and the supported Red Edition programs from
[Larceny's adaptation of Racket's suite](https://github.com/larcenists/larceny/tree/055102188f98887c10d2a0580d25f797c50e346b/test/R7RS/Lib).
Git and Python 3.12 or later are sufficient after building Evergreen.
The upstream LGPL sources remain outside this repository. The runner
extracts the pinned Git objects into a temporary directory. It mirrors
the base include files to support paths relative to the including file.
It leaves all Scheme code unchanged. For another mode or checkout run

```sh
python3 tests/languages/larceny.py --tier t2 --suite build/larceny
```

The language gate also runs `python3 tests/languages/chibi-srfi.py`.
It loads the unchanged SRFI test libraries from the pinned Chibi Git
objects and supplies a small `(chibi test)` adapter. The 255 set and
bag checks use their own parameterized comparators. Chibi can compare
fresh records by content, so the adapter uses `set=?` and `bag=?` for
such comparisons by default. The runner rejects any failed check, extra
output, or unexpected count in T1, T2 or automatic mode.

The same gate runs the 173 Chibi bitwise checks. For a second suite,
pass a checkout of [SRFI 151](https://github.com/scheme-requests-for-implementation/srfi-151)
to the adapter. It reads the pinned Git object, replaces only the test
driver and requires all 246 checks. Both use the same integer primitives
as EGCL, with Scheme booleans at the language boundary.

```sh
python3 -B tests/languages/chibi-srfi.py --srfi 151 --reference-151 /path/to/srfi-151
```

Automatic mode passed 2,143 of 2,149 small-library checks. The
additional Red Edition programs passed 172 list, 10 box, 103 vector,
158 comparator, 253 set and bag, and 2,562 sorting checks. Hash tables passed 81 of 82.
The [SRFI 125 constructor](https://srfi.schemers.org/srfi-125/srfi-125.html)
requires an immutable result from `hash-table` when supported. Larceny
expects the second table in its list to be mutable. Evergreen returns an
immutable table and separately tests rejection of writes, deletion and
clearing, plus independence of a mutable copy. The runner requires the
exact output of every program except for the reported countdown speed.
It rejects missing and extra checks, changes to diagnostics, skips,
timeouts and unexpected passes. The six small-library disagreements are visible
and kept separate from passes. See the [corrected report](https://standards.scheme.org/corrected-r7rs/r7rs-Z-H-8.html).

| Clause | Program | Checks | Reason |
| --- | --- | ---: | --- |
| 6.2.6 | inexact | 2 | A divisor of exact zero is an error even with an inexact dividend. The suite expects infinity or NaN. |
| 6.8 | base | 2 | A five-element vector copy cannot fit at index two of a five-element destination. Evergreen rejects it and leaves the vector unchanged. The second check expects a truncated copy. |
| 6.9 | base | 2 | A byte ranges from 0 to 255. The suite expects negative initializers to wrap. |

The suite also exercises multi-operand unquote and unquote-splicing in
element position. Evergreen supports these R6RS extensions. They are
outside the single-operand grammar in R7RS-small section 7.1.4.

## R7RS-small tests

Use the [Chibi suite](https://github.com/ashinn/chibi-scheme/blob/56295fae015e25f790f6a71b8ae64643ec663df0/tests/r7rs-tests.scm)
at the revision below. The checkout and its
[license](https://github.com/ashinn/chibi-scheme/blob/56295fae015e25f790f6a71b8ae64643ec663df0/COPYING)
stay together outside the tracked source.

```sh
git clone https://github.com/ashinn/chibi-scheme.git build/chibi-scheme
git -C build/chibi-scheme checkout --detach 56295fae015e25f790f6a71b8ae64643ec663df0
make test-r7rs
```

Set `CHIBI_SCHEME` to use another local Git checkout containing that
revision. The test reads the committed file with `git show`. For one mode
use `python3 tests/languages/r7rs.py --tier auto`. The default runs T1,
assigned T2 and automatic tiering separately.

The runner executes all 1,325 checks in the pinned file. The table
lists the 18 top-level sections and separates out the two nested
groups under Input and output.

| Section | Checks |
| --- | ---: |
| 4.1 Primitive expression types | 27 |
| 4.2 Derived expression types | 74 |
| 4.3 Macros | 26 |
| 5 Program structure | 15 |
| 6.1 Equivalence Predicates | 25 |
| 6.2 Numbers | 298 |
| 6.3 Booleans | 18 |
| 6.4 Lists | 65 |
| 6.5 Symbols | 17 |
| 6.6 Characters | 79 |
| 6.7 Strings | 130 |
| 6.8 Vectors | 43 |
| 6.9 Bytevectors | 39 |
| 6.10 Control Features | 34 |
| 6.11 Exceptions | 30 |
| 6.12 Environments and evaluation | 4 |
| 6.13 Input and output (excluding nested groups) | 63 |
| Read syntax | 94 |
| Numeric syntax | 231 |
| 6.14 System interface | 13 |

The runner copies the checks verbatim. It closes the outer input/output
group before the two nested groups and runs each group in a fresh
process. It uses the Scheme libraries from the suite and replaces
`(chibi test)` with a small adapter. The `test-values` macro collects
all returned values on both sides. The `test-error` macro delays its operand
until a handler is active. The handler must receive an error object.
The two-argument `test-assert` checks Scheme truth for the malformed
comment cases in Read syntax.

The driver compares single-line printed expected and actual values.
It rejects missing results, extra output, diagnostics and unsuccessful
exits. For a scalar inexact real expectation it uses the pinned Chibi
tolerance of 1e-5 relative to the larger magnitude, or absolute if
either side is zero. Complex numbers use this comparison separately for
each component. This adapter cannot establish general object equality.

The reader handles integers and ratios in bases 2, 8, 10 and 16, decimal
exponents up to 100,000 in magnitude, exactness prefixes, rectangular
and polar complex syntax, infinities and NaNs. A mixed exact and
inexact complex number can print with both components inexact.

For a reference run, use `make -C build/chibi-scheme` followed by
`make -C build/chibi-scheme test-r7rs`. Chibi on Linux x86-64 ran 1,325
checks in 18 groups at this revision. EGSCM passed 1,325 checks in
each of T1, T2 and automatic mode with the adapter on Linux x86-64.
The suite does not establish complete R7RS conformance.

For a direct comparison, build Chibi in that pinned checkout and run
`python3 tests/languages/r7rs.py --reference`. This also runs each
group on Chibi and compares every actual value with EGSCM's result.
The comparison accepts hexadecimal and decimal spellings of the same
byte, an omitted imaginary coefficient of one and equal exact and
inexact components within a mixed complex value. The original checks
of the suite's expected values still run. Both modes reject a mismatch
between the upstream group headings and the adapter's group list.

## Scheme numbers

[Arithmetic tests](scheme-numbers.py) compare both results of `floor/`
and `truncate/` with Python integer arithmetic across signs and large
integers. Dividing −5 by 2 gives −3 with remainder 1 for `floor/` and
−2 with remainder −1 for `truncate/`. The same tests check inexact
results, rounding ties to even, numerators, denominators, `gcd`, `lcm`
and `rationalize`. The latter finds the simplest fraction within the
requested tolerance using continued fractions.

The Scheme application starts with floating-point traps disabled.
Dividing by an inexact zero can produce a signed infinity or NaN.
An exact zero divisor still raises a Scheme error even with an inexact
numerator. The same tests exercise signed zero in `log`, infinite
arguments to `sqrt` and NaN propagation. EGCL retains its own
[floating-point settings](../../docs/developer/conditions.md#floating-point-traps-on-linux-x86-64-and-aarch64).

## Scheme imports and evaluation

[Export tests](scheme-exports.py) import all 557 entries across 16
libraries in [R7RS Appendix A](https://standards.scheme.org/corrected-r7rs/r7rs-Z-H-10.html).
The [expected names](r7rs-exports.txt) include shared names once per
library. The tests compare each library's public names in both directions.
They check availability and scope. The behavior of individual operations
is covered separately. For Evergreen extensions such as `collect-garbage`
and `library-export-names`, import `(evergreen diagnostics)`. The REPL
also provides `collect-garbage` at startup.

A file starting with `import` or `define-library` gets only the requested bindings.
The REPL and scripts with no import declaration start with the interactive
prelude. Use `only`, `except`, `prefix` or `rename` to adapt an import.
For instance this file prints 42 while keeping the other arithmetic
procedures out of scope.

```scheme
(import (rename (only (scheme base) +) (+ add)) (scheme write))
(write (add 40 2))
```

The four two-step operations such as `cadr` belong to `(scheme base)`.
Import `(scheme cxr)` for the 24 three- and four-step operations.
For example, `(caddr '(0 1 42))` returns 42. Each step requires a pair.
[Path tests](scheme-cxr.py) check all 28 operations and invalid inputs.

An imported macro can still reference its own private helpers. Conflicting
names across import declarations cause an error before the conflicting
declaration installs any bindings. A program can shadow imports with
local variables but cannot redefine or assign to the imported names.

Run `target/release/egscm examples/scheme/library.scm` to see
`(42 42 1)`. The import of `(demo sum)` looks for
[`demo/sum.sld`](../../examples/scheme/demo/sum.sld) relative to the
script directory (the working directory at the REPL). One matching
`define-library` per file is supported. A program can also declare
libraries inline before importing them. Use `import`, `export` (including
`rename`) and `begin` declarations. [Library tests](scheme-libraries.py)
check that two imports share private state across GC, that exported
macros see their private helpers and that import cycles fail.

For installed libraries, search continues through these directories in order.

* Repeat `-I DIR`, `--akku PROJECT` or `--snow PREFIX` before the script name.
  The latter two select `PROJECT/.akku/lib` and `PREFIX/share/snow/chibi`.
* Set `EGSCM_LIBRARY_PATH` to a colon-separated list of directories.
* Activated Akku projects also export their R7RS search path as
  `CHIBI_MODULE_PATH`, which Evergreen searches last.

Empty path components are ignored. The first matching file must declare
the requested library. The same search applies to `cond-expand`, the REPL
and imports made by libraries. See [search tests](scheme-paths.py).

Use `(include "one.scm" "two.scm")` to insert forms in order into
the current scope. Relative paths start at the file containing the
directive, or the working directory at the REPL. Each `include-ci`
file starts with case folding enabled for identifiers. In a library,
`include-library-declarations` can also supply imports, exports and
other declarations. [Include tests](scheme-includes.py) exercise nested
paths, local bindings, source locations and circular includes.

Use `cond-expand` in an expression, a body or a library declaration.
The first matching clause supplies the forms to compile. Feature
identifiers come from `(features)`. Combine them with `and`, `or`,
`not` and `(library (name ...))`. A library check recognizes an existing
library or reads a local declaration without running its initializer.
It does not check all dependencies. With no matching clause, EGSCM
expands an empty sequence. Use a final `else` for a portable fallback.

```scheme
(import (scheme base) (scheme write))
(write (cond-expand
         ((and r7rs (library (scheme base))) 42)
         (else 0)))
```

[Environment tests](scheme-environments.py) check `eval` with an
`interaction-environment` and with an immutable `environment` created
from library import sets. The latter can select, exclude, prefix or
rename bindings. The compiled procedure runs on the caller's current
continuation. The tests invoke a saved continuation twice after GC.
Cyclic input to `eval` is rejected.

[R5RS tests](scheme-r5rs.py) exercise the compatibility library in
[R7RS Appendix A](https://standards.scheme.org/corrected-r7rs/r7rs-Z-H-10.html).
`(scheme-report-environment 5)` exposes its 222 bindings, including
`exact->inexact` and `inexact->exact`. The syntax-only `(null-environment 5)`
can compile a lambda that accepts a procedure as an argument. The caller
must supply the procedure, even for arithmetic like `+`.

[Load tests](scheme-load.py) exercise `(load "app/defs.scm")` in the
interaction environment and with an explicit environment. The loader
buffers the source text and closes the file before running Scheme. It
reads and compiles one form at a time, so earlier definitions are visible
to later forms. A saved continuation retains the remaining forms, even
after deletion of the original file. Neither current port is redirected.

## Scheme ports

[Port tests](scheme-ports.py) mix datum, character and line reads on one
textual input port. The current input, output and error ports are Scheme
parameters. The test escapes from a redirected output port with `call/cc`,
collects garbage and resumes printing into the original string. A copy
returned by `get-output-string` remains independent of the port.

Import `(scheme file)` to open UTF-8 text files or binary files. Output
files use exclusive creation. If the path exists, opening it raises a
`file-error?` condition and preserves its contents. The [R7RS file
procedures](https://standards.scheme.org/corrected-r7rs/r7rs-Z-H-8.html)
leave that choice to the implementation. The test compares actual file
bytes with Python and checks that redirected ports close on normal return.
[Readiness tests](scheme-readiness.py) feed Linux named pipes one
fragment at a time. An idle pipe or a partial UTF-8 character returns
`#f`. A complete character, a pending byte or end of file returns `#t`.
The tests also check that a peek leaves the next read intact, that
reading can resume after an invalid lead byte, and that `/dev/null`
reports immediate end of file.

## Scheme process interface

Run `python3 tests/languages/scheme-system.py` after `make egscm`. The test
copies the executable to a temporary directory and supplies a controlled
environment. In a script, `(command-line)` starts with the script name and
includes all following arguments. For example, running `egscm -- test.scm "a b"`
returns `("test.scm" "a b")`. The REPL uses the executable name.
Use `egscm -` to run a script from standard input without printing
expression results. Its first argument is `"-"`. Use `--` before a
filename starting with a dash. Invalid options exit with status 2.
Unhandled script errors exit with status 1.

On Linux, environment enumeration uses the initial process environment
in `/proc/self/environ`. Jiffies are monotonic microseconds. The
[Scheme time API](https://standards.scheme.org/corrected-r7rs/r7rs-Z-H-8.html)
allows an approximate atomic clock. EGSCM adds 37 seconds to Unix time
using [IERS Bulletin C 72](https://datacenter.iers.org/data/html/bulletinc-072.html).
This constant needs updating when the UTC offset changes.

Normal exit runs outstanding `dynamic-wind` cleanup procedures from the
inside out. Emergency exit skips those procedures. Both accept integer
statuses from 0 through 255. Omitting the argument or passing `#t`
returns 0. Other values return 1. The standalone test also checks file
deletion and a recoverable error on a second deletion.

## Scheme text

EGSCM embeds the checked-in Unicode 18.0.0 tables. They use the same
Unicode release as EGCL and require no files at run time. Character
procedures use simple mappings. Whole strings support expansions and
context-sensitive final sigma. The table generator uses the
Unicode Character Database (UCD) directly, independent of the case
rules in the host Lisp and Python. See the
[Unicode license](../../lisp/UNICODE-LICENSE.txt).

To reproduce the tables from an unpacked Unicode 18.0.0 UCD directory,
run

```sh
python3 languages/scheme/build-unicode.py /usr/share/unicode/ucd | cmp - languages/scheme/unicode.sexp
```

`python3 tests/languages/scheme-text.py` checks named and hexadecimal
characters, delimiter round trips, non-ASCII properties, comparison
chains, string escapes, overlapping copies and invalid scalar values.
For example, `(string-downcase "ΟΣ ΟΣΑ")` returns `"ος οσα"`.
In isolation, `(char-downcase #\Σ)` uses the simple mapping `#\σ`.
Reader directives apply to one input port and preserve bar-quoted
names. The writer quotes ambiguous symbols such as `|+3|` and `|#f|` so
the reader can tell them apart from numbers and booleans.

## Scheme macros

Run `target/release/egscm examples/scheme/escape.scm` after `make egscm`.
The result `(42 100)` shows the early return and the caller's untouched
`found` variable. The `find-first` macro uses a local continuation with
the same spelling. During expansion, each introduced name has a fresh
identity and remembers the definition scope. Syntax supplied by the
caller keeps its own bindings. The resulting Scheme forms go through
the same Core compiler as handwritten expressions.

`make test-egscm` includes direct pattern tests and standalone checks for
`define-syntax`, `let-syntax`, `letrec-syntax`, shadowing, local macro scope,
nested and empty repetitions, dotted tails, escaped ellipses, invalid
macro calls and REPL recovery. [The standard Scheme macros](../../languages/scheme/derived.scm)
are read at build time and travel in the executable. The derived form
checks cover the scope of named `let`, parallel and sequential multiple
values, `case-lambda` dispatch and nested quasiquotation. A comma
evaluates one expression. A comma followed by `@` inserts a list of
elements into the surrounding list or vector.

## Scheme control flow

Run `python3 tests/languages/continuations.py` after `make egscm`. Each
non-tail call saves a compiled, single-argument procedure for the work
that follows. The procedure captures variable cells and already computed
operands. A tail call hands a procedure and argument list back to the
dispatch loop without extending that chain. Zero or several values travel
in one internal packet until a consumer unpacks them.

`call/cc` returns control through a procedure holding two list heads.
One points at the remaining work. The other points at active
`dynamic-wind` extents, including the exception handler bindings.
Jumping replaces the current work, leaves the old extents up to their
common tail and enters the new ones in reverse order. Popping a list
changes only the active head. A second invocation can use the same
saved lists and sees the current contents of shared mutable cells.

The active heads live in dynamically bound Lisp variables. Escaped heads
remain reachable through the saved procedure's environment, like other
heap references traced and updated by Evergreen's collector. No machine
stack addresses or copies of native frames are stored. Once neither the
active computation nor a reachable procedure retains a chain, the GC can
reclaim it. The automatic test saves a computation that will call
`count-down`, promotes that function to T2, collects garbage and resumes
twice. The exception tests cover explicit Scheme raises and primitive
errors. An uncaught error runs pending cleanup before REPL recovery.

Run `python3 tests/languages/scheme-lazy.py` to exercise `delay`,
`delay-force`, `make-promise`, `force` and `parameterize`. A promise
retains the first completed result. In a chain of delayed forces the
current promise takes over the next step. Aliases point back to the
current promise, so pending work stays bounded. The test compares peak
continuation depths at 10 and 100,000 steps.

A parameter is a zero-argument procedure. Its optional converter runs
at creation and on each new binding. A saved continuation re-enters
the converted bindings through `dynamic-wind` without running converters
again. The first force sees the settings active at that call. Later
forces return the cached result.

## Native Clojure

Run `make egclj`, then `target/release/egclj examples/clojure/vector.clj`.
Expect `[40 42 :ok]`. With no filename, evaluate forms at the `user>`
prompt. Use `:quit` to leave. Pass `--tier t1`, `--tier t2` or `--tier auto`
before the filename to select the compiler mode. A single `-` reads
a program from standard input without echoing expression results.
Use `--` before a filename starting with a dash. The remaining
arguments form the dynamic Var `*command-line-args*`, or `nil` when
none are given. [CLI tests](clojure-cli.py) check argument preservation,
status 1 for a missing script and status 2 for invalid options.

From a clean checkout with the acceptance prerequisites above and
the locked Cargo dependencies available, run the same command as CI.

```sh
make test-egclj-compatibility
```

This builds `egclj`, verifies the reference jars and checksums for the
inventory and 379 example programs, and compares each example's output
with JVM Clojure on all three native modes. A mismatch, error or timeout
fails the command. The independent suite runs after those checks.

Look in `build/clojure/` for the public API inventory (`inventory.tsv`),
example sources, expected output and diagnostics (`cases.jsonl`), and
an index by public name and argument count (`evidence.tsv`). Each row
lists the number of examples and the observed results for each host.
`untested` means the example set has no evidence for that row. A
`pass` covers only those examples. A trailing `+` marks a variadic
signature, and `-` means no argument counts were declared. Reader
syntax and special forms have separate rows outside the API totals.

Independent results and diagnostics are in `suite.jsonl` and the
per-namespace comparison is in `suite.tsv`.
The table includes all 369 reference namespaces. An `untested` cell
means the current run did not select that namespace. Each selected
namespace must match its own JVM test and assertion counts in all
three modes. The runner checks a digest of the individual JVM counts
so a gain in one namespace cannot hide a loss in another.

Run `python3 tests/languages/clojure-set.py --upstream` to repeat the
source compatibility check. It reads `clojure.template` and `clojure.set`
from the pinned Clojure 1.12.5 jar ([EPL 1.0](https://clojure.org/community/license))
in a temporary directory. Each tier uses the original template macros
and loads the unchanged set source. To run the set and join checks
without resolving the built-in library, the test also renames only the
namespace in a temporary copy. These cases are separate from the
cross-dialect counts.

To see which upstream source files load as scripts, run

```sh
make egclj
python3 tests/languages/clojure-coverage.py --load-sources --out build/clojure
```

The command checks the inventory and extracts source files from the
checksummed base Clojure jar to a temporary directory. Each namespace's
own file runs unchanged in a fresh process, with sibling sources available
for dependencies. A dependency can still resolve to an installed native
library. The command writes each tier's first diagnostic to `sources.tsv`.
It fails on a timeout, unexpected exit, disagreement between tiers or
regression loading either of the two known working sources.

At `b452f7164`, the three modes agreed on all 36 files. Only
`clojure.set` and `clojure.template` loaded. The first failures, including
those inside dependencies, broke down as follows.

| First failure | Namespaces |
| --- | ---: |
| Java interop, including `PersistentList` in `clojure.core` | 13 |
| Unsupported namespace clause | 10 |
| Unresolved `*warn-on-reflection*` | 8 |
| Unresolved `alias` or `mapcat` | 2 |
| Separate `clojure.spec.alpha` dependency absent from the base jar | 1 |

A load only evaluates top-level forms. It cannot establish that all
functions work. Conversely, the native library can support an API
whose upstream implementation uses Java. For example, the native
`clojure.walk/keywordize-keys` probe passes even though the original
`clojure.walk` file stops at a Java operation.

Run `make test-egclj-suite` to repeat just the independent
[jank-lang/clojure-test-suite](https://github.com/jank-lang/clojure-test-suite/tree/190712e94e1b5c8d26dc11229817a0e759b97831)
(MPL 2.0). The runner fetches this revision into `build/clojure-test-suite`.
Pass `--suite DIR` to the Python script to use an existing clone. It reads
the Git tree at the pin, ignoring working tree changes. JVM Clojure 1.12.5
runs all 369 test namespaces (373 tests, 10,466 assertions) plus two helper
namespaces. CI checks the native namespaces listed in `REQUIRED` on all
three tiers. The wider comparison is a separate command that currently
exits nonzero and keeps its results.

```sh
python3 tests/languages/clojure-suite.py --all --cljn jank
python3 tests/languages/clojure-suite.py --names clojure.string-test.trim
```

Some `.cljc` files select different assertions on the JVM. To investigate
these differences with the normal Evergreen binary, run

```sh
python3 tests/languages/clojure-suite.py --clj-branches --table build/clojure/clj-branches.tsv
```

This diagnostic defaults to the namespaces outside `REQUIRED`.
Use `--names` to narrow the selection or `--all` for the full inventory.
The runner reads each pinned test file one form at a time with
`{:read-cond :allow :features #{:clj}}` and calls `eval` on each form.
Temporary `.clj` loaders apply the same features to test dependencies
loaded by `require`. For example, `clojure.core-test.not-eq` uses the
checks defined in `clojure.core-test.eq`. Both files must select the JVM
cases to reach 71 assertions. The normal `:egclj` feature and the test
adapter remain available. This checks both feature selection and the
read/eval path. A failure can come from either. The same JVM
counts and tier checks apply, and incomplete runs exit nonzero.
The runner labels the results, writes `build/clojure/clj-branches.jsonl`
by default and rejects combining this option with `--cljn`. Keep these
results separate from the default coverage and paired comparisons.

Every native run starts a fresh process for one unchanged test namespace.
Evergreen uses a [test-only adapter](cts/clojure/test.clj) for `deftest`,
`testing`, `is`, `are`, `use-fixtures` and reporting. It selects tests
and fixtures by defining namespace, so importing another test file does
not run its tests twice. It also discovers Vars with `:test` metadata,
including private Vars, using `ns-interns`. The `:once` fixtures wrap the group and the
`:each` fixtures wrap individual tests. A self-test verifies nesting,
namespace isolation and cleanup on exceptions. Like the upstream assertion
dispatcher, `is` recognizes `p/thrown?` even without a namespace alias.
A separate self-test verifies both a passing case and a deliberate
failure in each mode. The portability adapter checks for
any thrown exception, identifies big integers with the upstream default
integer predicates, recognizes native lazy sequences with `instance?`,
implements `sleep` with a timed wait on a fresh promise,
provides string readers and temporary files in the runner's private
directory, selects JVM string indexing expectations and always
attempts guarded tests so missing functions surface as errors. Other
portability helpers may still be unavailable. ClojureNative uses its
own test library and the upstream portability file. See
`build/clojure/suite.jsonl` for the reference counts, statuses and
diagnostics. Each test group and assertion runs in a separate function
to keep large tables within the compiler's stack frame limit. The runner
enables `EGCL_TRACE_LIVE` for forced T2. If the compiler keeps a function
in T1, the runner records `fallback` even if every assertion passed.
A pass requires matching test and assertion totals with no failures,
errors, fallbacks, skips or timeouts. Dialect branches can differ even
with equal totals. A count mismatch requires review.

`make test-egclj` checks a copy of the executable without a usable PATH.
Set `CLOJURE_REFERENCE` to the Java classpath below for the independent
comparison. Only the reference test needs Java. These are the local Maven
artifacts used for the first comparison.

```sh
j=$HOME/.m2/repository/org/clojure
export CLOJURE_REFERENCE=$j/clojure/1.12.5/clojure-1.12.5.jar:$j/spec.alpha/0.5.238/spec.alpha-0.5.238.jar:$j/core.specs.alpha/0.4.74/core.specs.alpha-0.4.74.jar
make test-egclj
```

This early dialect accepts integers, strings, keywords, booleans, nil,
quoted data (apostrophe and `quote`), vector, map and set literals,
`ns`, `require`, `def`, `defn`, named and anonymous `fn`,
`let`, `do`, `if`, `loop` and tail-position `recur`. Its vector operations
are `vector`, `count`, `nth`, single-update
`assoc` and variadic `conj`. Other initial functions include
`+`, `-`, `*`, `/`, `println` and the native `collect-garbage` extension.

[Reader tests](clojure-reader.py) check that `#_` reads and discards the
next form without evaluating it. Character literals include `\a`, `\space`,
`\newline`, `\tab`, `\backspace`, `\return`, `\formfeed`, Unicode `\u03bb`
and octal `\o141`. Use `prn` for readable characters and `println` for
their text. Strings accept four-digit Unicode and octal escapes.

When loading namespaces, egclj looks for `.clj` first and then `.cljc`.
Use `#?(:egclj :native :default :portable)` to select the first matching
feature and `[0 #?@(:default [1 2])]` to splice forms into a collection.
After a match, the reader checks the syntax of the remaining forms
without interpreting them as further feature and value pairs.
An unmatched conditional contributes no forms. Both file types and the
REPL allow conditionals. Unselected branches still need readable syntax,
but foreign tags such as `#cpp` consume their data without calling a reader.

`(read-string "(+ 20 22)")` returns the list `(+ 20 22)` as data.
`read` consumes one form at a time from `*in*` or an explicit input
stream. For example, `(with-in-str "nil 42" [(read) (read) (read {:eof :done} *in*)])`
returns `[nil 42 :done]`. Both readers reject conditionals by default.
Pass `{:read-cond :allow :features #{:phone}}` to enable them and add
`:phone` to the native features. The native reader rejects read-time
evaluation (`#=`). Use `clojure.edn/read-string` for EDN input.

To inspect every platform branch, use
`(read-string {:read-cond :preserve} "#?(:phone 1 :default 2)")`.
`reader-conditional?` recognizes the result. Its `:form` holds the
whole list and `:splicing?` indicates whether it used `#?@`. Tags
inside the conditional remain data with `:tag` and `:form` fields.
Use `tagged-literal?` to recognize them and `tagged-literal` or
`reader-conditional` to construct new values.

The reader supports decimal, octal and hexadecimal integers, ratios such as
`-3/6`, and `##Inf`, `##-Inf` and `##NaN`. The latter three print in reader
syntax. `str` converts them to `Infinity`, `-Infinity` and `NaN`.

On Clojure 1.12.5 both `(= ##NaN ##NaN)` and `(not= ##NaN ##NaN)`
return `false`. The direct numeric comparison fails for NaN. The function
`not=` compares objects, and both arguments refer to the same constant.
This also explains why `(= (list ##NaN) (list ##NaN))` returns `true`.
Two literal vectors `[##NaN]` hold separate objects and compare unequal.
Use `NaN?` to test for NaN. The default branch of the independent
`not-eq` test expects a different result from its JVM branch.

Both source and EDN read `5.` as `5.0`, `5.e2` as `500.0` and
`1e400` as `##Inf`. An exponent can have only one sign.
Use bases 2 through 36 in literals such as `2r101` or `-16Rff`. A suffix
such as `N` counts as a digit in radix notation. `(char 65)` returns
`\A`. Numeric conversion accepts values from 0 through 65535 where the
native runtime can represent the character. Isolated UTF-16 surrogates
are unsupported.

Explicit BigInt (`N`) and BigDecimal (`M`) literals preserve their types
and decimal scale. For example, `1.20M` prints with its trailing zero and
`(str 1.20M)` returns `"1.20"`. Integer keys such as `1N` and `1` compare
equal. Decimal keys with different scales compare equal when their values
match. Use `bigint` and `bigdec` to convert values. By default, converting
a fraction like `1/3` to a decimal raises an error because it has no terminating
decimal expansion. Materializing a decimal as an exact ratio currently
requires an absolute scale of at most 100,000.

`num` accepts numbers and `nil`. `rationalize` converts finite floating
and decimal values to exact numbers using their decimal representations.
For example, `(rationalize 1.1)` gives `11/10`. `numerator` and
`denominator` require a ratio and return arbitrary-precision integers.
Like `biginteger`, they print without the `N` suffix. For example,
`(numerator -6/8)` prints `-3`, and `(inc (numerator -6/8))` prints `-2N`.

Arithmetic keeps exact values when possible. For example,
`(+ 0.1M 0.2M)` yields `0.3M` and `(* 1.20M 2.0M)` yields `2.400M`.
Division of two integers can return a ratio. Decimal division requires
a terminating result by default. Floating-point operands select double arithmetic.

`(with-precision 3 (/ 1M 3M))` returns `0.333M`. Precision counts significant
digits. Zero restores unlimited precision. The default rounding mode is
`HALF_UP`. For example, `(with-precision 2 :rounding HALF_EVEN (* 1.25M 1M))`
returns `1.2M`. Other choices are `HALF_DOWN`, `UP`, `DOWN`, `CEILING`,
`FLOOR` and `UNNECESSARY`. The last throws if rounding is needed.
The temporary `*math-context*` binding follows calls and futures and
is restored on exit. Decimal calculations still have a native limit
on materializing scales beyond 100,000 places.

`quot` truncates toward zero. A nonzero `rem` takes the dividend's
sign and `mod` takes the divisor's sign. For example,
`[(quot -10 3) (rem -10 3) (mod -10 3)]` returns `[-3 -1 2]`.
`abs` keeps the minimum signed long unchanged, matching JVM Clojure.
The upstream `abs` test selects a fallback that overflows computing
`(* -1 r/min-int)` on Evergreen. The JVM-backed numeric tests check
this boundary directly and the suite still reports the upstream error.

Use `==` for numeric comparisons across types, so `(== 1N 1.0 1M)` is true.
`min` and `max` preserve the selected argument and propagate NaN.
`min-key` and `max-key` compare numeric scores and choose the last
item on a tie. For example, `(min-key count "ab" "a" "c")` returns
`"c"`. A single item is returned without calling the key function.

`parse-boolean`, `parse-long` and `parse-double` return `nil` for
malformed strings and throw `IllegalArgumentException` for nonstrings.
Only `"true"` and `"false"` are booleans. `parse-long` accepts signed
decimal digits within the 64-bit range, including Unicode decimal
digits in the Basic Multilingual Plane. `parse-double` accepts decimal
and hexadecimal floats, surrounding ASCII whitespace, `NaN` and
`Infinity`. For example, `(parse-double "0x1.8p1")` gives `3.0`.

For fixed-width integers, `+`, `-`, `*`, `inc` and `dec` check for signed
64-bit overflow. Use `+'`, `-'`, `*'`, `inc'` and `dec'` to promote to BigInt
instead. For example, `(inc' 9223372036854775807)` yields `9223372036854775808N`.

[Numeric tests](clojure-numbers.py) check signed 8-bit `byte`,
16-bit `short`, 32-bit `int` and 64-bit `long` conversion,
`float`, `double`, sign and numeric type predicates, and comparisons
involving infinity or NaN. `int?` checks the signed 64-bit range, while
`integer?` also accepts larger integers. Fractional overflow checks
follow direct JVM casts. A direct `(int 2147483647.1)` overflows, while
`(apply int [2147483647.1])` truncates the boxed argument first and
returns `2147483647`. Values from `int` and `int-array` have class
`Integer` and can index vectors. Arithmetic such as `inc` returns a
`Long` for these inputs.

`(float ##NaN)` keeps NaN. Converting a double outside the finite
single-precision range with `float` throws `IllegalArgumentException`.
`float-array` rounds each element to single precision and can store
infinities. A decimal close to a rounding midpoint can give a different
result because `float` converts it to double precision first.
`Byte`, `Short`, `Integer`, `Long`, `Float` and `Double` expose native
`MIN_VALUE`, `MAX_VALUE`, `SIZE` and `BYTES` constants. The floating
types also provide `MIN_NORMAL`, `NaN`, `POSITIVE_INFINITY` and
`NEGATIVE_INFINITY`. For example, `Double/MIN_VALUE` is the smallest
positive double. Both short and `java.lang.` names work without Java.
These fields are constants and do not appear in `ns-interns`.

`range` validates explicit bounds and steps when called. Only the
zero-argument form omits the end bound.

`(rand)` returns a double from zero inclusive to one exclusive.
`(rand n)` scales that draw by `n`, and `rand-int` truncates toward zero.
`rand-nth` chooses an element by index. It returns `nil` for `nil` and
throws on an empty vector.

`shuffle` returns a vector containing each input item as many times
as it appeared in the original sequence or set. It accepts lazy
sequences and reads the entire input, so use a finite collection.

Bit operations accept fixed-width integers. `bit-and`, `bit-or`,
`bit-xor` and `bit-and-not` combine two or more operands. Shifts and
bit positions use the low six bits of the distance, so
`(bit-shift-left 1 64)` returns `1` and `(bit-set 0 -1)` sets the sign
bit. Right shifts preserve the sign unless you use
`unsigned-bit-shift-right`, which fills vacated bits with zeros.

[EDN tests](clojure-edn.py) exercise `clojure.edn/read-string` and
`clojure.edn/read`. Lists remain data. Use `:eof` to distinguish the
end of a stream from a literal `nil`. Supply tag handlers under
`:readers` or a fallback under `:default`. Explicit `uuid` and `inst`
readers override the built-in conversions. The reader rejects executable dispatch
forms and auto-resolved keywords.

With one argument, `(clojure.edn/read-string " ")` returns `nil`. With
an explicit options map, empty input throws unless `:eof` is present.
Discarded forms are still read and checked. Both source and EDN expand
`#:demo{:a 1 :_/b 2}` to `{:demo/a 1 :b 2}`. Only unqualified symbol
and keyword keys get the prefix. The namespace `_` removes a prefix.
In source, `#::{:a 1}` uses the current namespace and
`#::alias{:a 1}` uses a namespace alias.
Maps whose keys all share a namespace print with a single prefix.
For example, `(pr-str {:demo/x 1})` returns `"#:demo{:x 1}"`.
Bind `*print-namespace-maps*` to `false` to print the full keys.

The upstream EDN group selects 296 assertions on Evergreen and 297
on the JVM. The portable branch expects `foo/bar/baz` and `:foo/bar/baz`
to throw. Evergreen accepts both like JVM Clojure. The JVM branch
also checks integer overflow. The group stays outside the required
set even when a diagnostic build selecting `:clj` passes all 297 checks.

`#inst "2010-11-12T13:14:15.666-05:00"` reads a timestamp and prints
in UTC as `#inst "2010-11-12T18:14:15.666-00:00"`. `inst?` recognizes
these values. `inst-ms`, `inst-ms*` and the native date accessor
`(.getTime x)` return signed milliseconds since
1970-01-01 UTC. Fractional seconds beyond three digits are truncated.
As on the JVM, a compiled year-zero literal loses its era when printed
and read back, while the EDN reader preserves the original timestamp.

Both the source reader and EDN accept `#uuid "01234567-89ab-cdef-0123-456789abcdef"`.
`uuid?` recognizes UUID values. `parse-uuid` returns `nil` for malformed
strings and accepts abbreviated fields like `"0-0-0-0-0"`, following JVM
Clojure. The upstream portable branch instead expects `nil` for that
example. `random-uuid` builds a version 4 UUID from OS random bytes.

[Function tests](clojure-functions.py) cover multiple arities,
variadic `&` bindings, captured arguments and local recursion. Each
branch compiles to a native closure. A fixed match takes precedence
over a variadic branch with the same minimum argument count.
If a parameter name repeats, its last binding wins. For example,
`((fn [x x] x) 1 2)` returns `2`. Both arguments count toward the arity.
With no extra arguments the rest binding is `nil`. A `recur` inside
the variadic branch supplies the rest binding as one value.
For user-defined variadic functions, `apply` inspects a bounded prefix
and passes the remaining sequence through. For example,
`(apply (fn [& xs] (first xs)) (range))` returns `0`.

Use `letfn` to declare local functions that refer to one another. Each
evaluation creates a fresh group of closures. For example, the following
returns `[2 4 6]` even though `twice` is declared after `scale`.

```clojure
(letfn [(scale [xs] (mapv twice xs))
        (twice [n] (* n 2))]
  (scale [1 2 3]))
```

Use `defn-` for a function private to the defining namespace. It
adds `:private true` to the name's metadata and preserves the other
attributes. A `defn` can include a documentation string and attribute maps.
Expressions in an attribute map run when the Var is defined and can
capture local bindings. Read `:doc` and `:arglists` from the Var's metadata.
Each function arity
can check arguments before the body runs with `:pre` and check the result
bound to `%` with `:post`. A failed check throws an `AssertionError`.

`(assert test message)` evaluates the test once, returns `nil` on
success and evaluates the optional message only on failure.
`(set! *assert* false)` omits assertions and function conditions from
subsequently compiled code. Restore checks with `(set! *assert* true)`.
Previously compiled functions keep their original behavior.

```clojure
(defn successor "Return a larger number." [x]
  {:pre [(number? x)] :post [(> % x)]}
  (inc x))
```

Use `#(+ % 1)` for a short anonymous function. Inside `#(...)`, `%` and
`%1` name the first argument, `%2` names the second and `%&` holds extra
arguments. The highest numbered argument determines how many positions
are required. Nested shorthand functions are rejected.

`peek` and `pop` operate on the last element of a vector and the first
element of a list. Both return `nil` for `nil`. An empty list or vector
returns `nil` for `peek` and raises an error for `pop`.

Vector literals are built in groups of 32 so they can exceed the native
call argument limit. Elements are evaluated once in source order.

`(subvec [10 20 30 40] 1 3)` returns `[20 30]`. The end index is
exclusive and defaults to the vector length. Nested slices share the
original storage. Updating a slice with `assoc`, `conj` or `pop` leaves
the source unchanged. A nonempty slice cannot become a transient.

The vector test retains four versions across GC at sizes 32, 33, 1,024,
1,025, 32,768 and 32,769. On Linux x86-64 the mean bytes allocated per
index-zero update were 465, 737, 737, 1,009, 1,009 and 1,281 respectively
in all three modes. Each result includes loop and snapshot overhead over
1,000 updates. Each additional tree level costs 272 bytes in this test.
The diagnostic function `evergreen/allocated-bytes` reads the runtime's
cumulative allocation counter.

Hash maps and hash sets use the same persistent tree. The map test keeps
older versions alive and checks `get`, `contains?`, `count`, `assoc`, `conj`,
two-argument `=` and `hash`. Native hashes preserve equality for supported
collection keys. Exact hash numbers and iteration order can differ from
the JVM. The native test verifies that "Aa" and "BB" have identical
hashes and can still be updated independently.

`contains?` checks for keys, including keys whose values are nil.
It rejects lists and requires numeric indices for strings and arrays.
For example, `(contains? "ab" :x)` throws, while `(get "ab" :x)`
returns nil and `(contains? [:a :b] :x)` returns false.

Use `object-array` to allocate mutable slots or to copy a sequence.
`alength`, `aget` and `aset` work on arrays. Extra indices follow
nested arrays. `aclone` makes a shallow copy, while `to-array` can
reuse an existing object array. `seq` observes later writes to the
underlying array. Like JVM Clojure 1.12.5, `vec` shares an object array
of up to 32 elements. Use `(into [] a)` for a snapshot. `(Object.)` creates a
fresh identity token in the native runtime.

`(make-array String 2 3)` creates two independent rows with three
initially nil slots each. Writes check the component type, including
when replacing a whole row. `(into-array ["a" "b"])` infers String from
the first value. A missing or nil first value selects Object. Supply
`Object` explicitly for mixed values or use a primitive type token,
as in `(into-array Integer/TYPE [1 2])`. These tokens describe native
values and arrays. They do not load Java classes.

The eight primitive array constructors (`byte-array`, `short-array`,
`int-array`, `long-array`, `float-array`, `double-array`, `boolean-array`
and `char-array`) accept a size, a sequence, or a size and initializer.
For a bounded sequence initializer, excess items are ignored and unused
slots keep the type's default value. Numeric sequence elements narrow
to the element type. For example, `(vec (byte-array [128 255]))`
returns `[-128 -1]`. Use `bytes` to check an existing byte array.
Direct float array writes can narrow a primitive double. A boxed
double passed through `apply` raises an error.

Use `transient` to start editing a vector, hash set, hash map or array
map. Keep the return value of each `conj!`, `assoc!`, `dissoc!`, `disj!`
or `pop!`. Call `persistent!` once to get the result. For example,
`(persistent! (conj! (transient [1]) 2))` returns `[1 2]`.
The original collection stays intact, and further reads or edits
through the transient fail. The native implementation updates a private
reference to persistent trees. It still allocates paths during edits.

Use `array-map` for insertion order in a small map. Adding a new key
after eight entries can switch it to a hash map. `sorted-map` and
`sorted-set` use persistent balanced trees. Use `sorted?` to check
whether a collection keeps itself sorted. `sort` returns a sequence.
`rseq` traverses a vector or sorted collection in reverse.

`sorted-map-by`, `sorted-set-by`, `sort` and `sort-by` accept a numeric
comparator such as `compare` or a predicate such as `>`. The comparator
determines key identity. For example, in a map ordered by string length
the keys `"ab"` and `"zz"` occupy one position. A second insertion updates
the original key's value. [Ordered collection tests](clojure-ordered.py)
check these rules and retain old versions through 520 generated updates.

`assoc` accepts multiple key and value pairs, applying them from left
to right. `conj` on a map accepts a two-element vector, another map,
or a sequence of map entries. Map traversal yields entries.
Use `key` and `val` to read them, and
`map-entry?` to distinguish them from ordinary two-element vectors.
`keys` and `vals` can also project a sequence of entries. Both return
`nil` on empty input and check each element when read. Traversing a
map or set produces a sequence for which `list?` is false.
`(find {:a nil} :a)` returns `[:a nil]`, while an absent key returns
`nil`. Entries compare and hash like vectors. Converting an entry with
`vec` or modifying one with `assoc` produces an ordinary vector.
Vars used as keys keep their identity across redefinitions and root
updates, even inside another key such as a vector.

The [map tests](clojure-maps.py) also cover `get-in`, `assoc-in`, `update`
and `update-in`. Paths can mix map keys and vector indices. For example,
`(update-in {:scores [40]} [:scores 0] + 2)` returns `{:scores [42]}`.
Missing levels become maps on write. An update function receives the old
value (or `nil` for a missing key), followed by any extra arguments.
`get-in` returns its optional default only when a key is missing. An empty
path reads the whole value and writes at the key `nil`.

`update-keys` and `update-vals` transform each key or value once.
`(update-keys {:a 1} name)` returns `{"a" 1}` and
`(update-vals {:a 1} inc)` returns `{:a 2}`. Choose a key function
that produces distinct keys. Both functions preserve map metadata
and return an ordinary map for sorted input.

`zipmap` pairs keys and values until either input runs out. Later
occurrences of a key win. `merge` combines maps from left to right
and replaces the whole value at a duplicate key. `merge-with` calls
its function on the old and new values, even if one is `nil`.
For example, `(merge-with + {:n 40} {:n 2})` returns `{:n 42}`.

The [set tests](clojure-set.py) exercise `set?`, `disj`, `keys`, `vals`
and `select-keys` along with the twelve public functions in `clojure.set`.
Use `union`, `intersection`, `difference`, `select`, `subset?` and
`superset?` on sets. For sets of maps, `project` keeps selected keys,
`index` groups rows by them and `join` matches shared keys or a supplied
key mapping. `rename` changes the keys across a relation, `rename-keys`
works on a single map and `map-invert` swaps the keys and values.

Use `(require '[clojure.data :as d])` to compare nested values.
`(d/diff [1 2] [1 3])` returns `[[nil 2] [nil 3] [1]]`. The three
parts show what occurs only on the left, only on the right and in
both inputs. Sequence differences retain the original indexes. Map
differences preserve the distinction between a missing key and a key
whose value is `nil`. The [comparison tests](clojure-data.py) cover
arrays, sequences, maps, sets and custom implementations of
`d/EqualityPartition` and `d/Diff`.

The [tree traversal tests](clojure-walk.py) exercise `clojure.walk`.
`prewalk` changes each value before visiting its children. `postwalk`
visits the children first. Both preserve record types and collection
metadata. `keywordize-keys` and `stringify-keys` convert nested maps to
plain maps. To see the order of visits, call `prewalk-demo` or
`postwalk-demo` with a nested collection.

Use `(require '[clojure.zip :as z])` for [tree navigation](clojure-zip.py).
A location keeps the current node and a path back to its parents.
`(-> [10 [20 30]] z/vector-zip z/down z/right z/down z/node)` returns
`20`. Use `z/next` for depth-first traversal and stop when `z/end?` is
true. The last location holds the tree in `z/root`. Use `z/seq-zip` for
sequences, `z/xml-zip` for XML data or `z/zipper` with your own functions
for identifying branches, listing children and rebuilding a node.

[Callable value tests](clojure-callables.py) cover lookup by keyword
or symbol, `(my-map key default)`, vector indexing and set membership.
These values also work as arguments to `map`, `filter`, `apply` and
state updates. A callable Var resolves its current binding on each
call. Use `ifn?` for callable values and `fn?` for functions.
`complement` reverses a predicate's truth value. `partial` saves leading
arguments, returning the original callable if none are supplied.
`juxt` applies each callable from left to right to the same arguments
and returns a vector. For example, `((juxt :x :y) {:y 2 :x 1})` gives
`[1 2]`. All three defer calls until the returned function runs.
`fnil` replaces `nil` in the first one to three argument positions
with defaults. It preserves `false` and leaves later arguments alone.
For example, `(update-in {} [:counts :pear] (fnil inc 0))` gives
`{:counts {:pear 1}}`.
`some-fn` combines predicates and returns the first truthy result.
`every-pred` requires every predicate to succeed for every argument
and returns a boolean. Both stop once the answer is known. For example,
`((some-fn :x :y) {:y 1} {:x 2})` returns `2` because it tries `:x`
on both maps first.
`true?` and `false?` check the exact booleans. Only `nil` and the
literal `false` take the false branch of `if`. As on the JVM, the
constructor `(Boolean. "false")` creates a distinct object that compares
equal to `false`. It takes the true branch of `if` but converts to
`false` with `boolean`. The predicates `boolean?`, `char?` and
`any?` accept one argument. `constantly` returns a function that ignores
its arguments. Equality and `not=` accept one or more values.

The [list tests](clojure-lists.py) compare `list`, `list?`, `symbol?`,
`sequential?`, `count` and `conj` with Clojure 1.12.5. Prepending one
element shares the old list as the tail. Lists and vectors compare
element by element and have matching hashes even as nested map keys.
The empty list equals the empty vector and differs from `nil`.

[Sequence tests](clojure-sequences.py) cover `seq`, `seq?`, `empty?`,
`first`, `second`, `rest`, `next`, `cons`, `nth` with an optional default,
`apply`, `reduce`, `vec`, `into` and `reverse`. A vector or string view
shares storage and advances by index. Map and set traversal materializes
the entries. An exhausted `rest` is the empty list. An exhausted `next`
is `nil`.

`seqable?` checks whether a value supports `seq` without reading it.
`reversible?` recognizes vectors and sorted collections. `counted?`
distinguishes values such as vectors and finite integer ranges with
32-bit counts from lazy sequences. For example, `nil` is seqable but
neither counted nor reversible. Some map entry and reverse sequences
still report false for `counted?` where JVM Clojure reports true.

`list*` prepends its leading arguments and treats the last one as
a sequence. For example, `(list* :a :b [1 2])` gives `(:a :b 1 2)`.
With one argument it behaves like `seq`.

`tree-seq` visits a root and its descendants in depth-first order.
It asks for children only when the branch predicate succeeds.
`flatten` walks nested sequential collections and keeps non-sequential
leaves, including maps, strings, `nil` and `false`. For example,
`(flatten [[1] [nil false] []])` yields `(1 nil false)`.

`reduce-kv` calls a function with the accumulator, key and value.
Vectors supply zero-based indices as keys. A sequence of map entries
also works. Returning `reduced` stops before reading the next entry.

The same tests exercise `lazy-seq`, `range`, `iterate`, `filter`,
`map`, `take`, `drop` and `concat`. A lazy step saves a function until
the first request and caches its result. EGSCM and EGCL are unnecessary
when running these programs with `egclj`.

`map` with one input and `filter` process vector sequences and bounded,
nonzero-step ranges in batches called chunks. For example, asking for
the first result of `(map f (range 70))` calls `f` 32 times. Using
`(range)` instead calls it once. `(chunked-seq? (seq xs))` checks
whether the input exposes chunks. A vector keeps its original chunk
boundaries after `rest`, while a finite range can start a new batch
at its current value. `concat` preserves these boundaries, and `filter`
can return a shorter chunk or skip a rejected batch entirely.

`take` and `drop` accept big integer and decimal counts in both their
sequence and transducer forms. For example, `(drop 1.1M [0 1 2 3])`
returns `(2 3)`. A positive fraction still counts as one more step.
Vectors, vector sequences, repeated values and fixed-width integer
ranges with a signed 32-bit count support direct skipping. For example,
`(first (drop 2000000000 (range 2147483647)))` jumps to `2000000000`.
On these inputs, `drop` checks the count immediately and reports
overflow above 2,147,483,647. Lists and lazy inputs advance only as
needed, so dropping a larger count from a short list just yields `()`.

`(nthnext xs n)` returns the sequence after skipping `n` items, or
`nil` when it runs out. For positive counts `nthrest` returns `()` on
exhaustion. With zero or a negative count, `nthrest` preserves the
original collection. For example, `(nthrest [1 2] 0)` returns `[1 2]`
and `(nthnext [1 2] 0)` returns `(1 2)`.

`ffirst` and `nfirst` apply `first` and `next` to the first item.
For example, `(ffirst [[1 2] [3]])` gives `1`, and
`(nfirst [[1 2] [3]])` gives `(2)`. The corresponding operations on
the rest of the outer sequence are `fnext` and `nnext`. On that same
input they return `[3]` and `nil`.

`take-while` stops at the first item that fails its test. `take-nth`
starts at the first item and skips ahead by the requested stride.
For example, `(take 3 (take-nth 4 (range)))` yields `(0 4 8)`.
A zero or negative stride repeats the first item indefinitely in the
lazy form. The transducer selects indexes divisible by the stride, so
a zero stride throws on the first input.

`take-last` returns the final items of a finite collection. `butlast`
returns everything before the final item. Both return `nil` for an
empty result. `not-empty` returns the original collection if it has
any elements, even when the only element is `nil`.

`(drop-last xs)` leaves off the last item. `(drop-last n xs)` looks
`n` items ahead, so `(take 3 (drop-last 2 (range)))` yields `(0 1 2)`.
`(drop-while pred xs)` skips a prefix and keeps the rest, including the
first item for which the predicate returns `nil` or `false`. It never
tests later items. `(drop-while pred)` starts fresh on each reduction.

`distinct` keeps the first occurrence of each value in input order.
`(distinct [nil false nil false 3])` yields `(nil false 3)`. The lazy
sequence reads as needed. The zero-argument form is a transducer that
starts with a fresh set of seen values for each reduction.

`keep` applies a function and discards only `nil` results. For example,
`(keep identity [nil false 42])` returns `(false 42)`. Both `map-indexed`
and `keep-indexed` give the function the zero-based input position and
the item. Skipping a result leaves later positions unchanged, so
`(keep-indexed #(when %2 %1) [nil :a false :b])` returns `(1 3)`.
Omit the collection to get a transducer. Each reduction starts at zero.

`interleave` takes one item from each input per round until any input
runs out. For example, `(interleave (range) [:a :b])` yields `(0 :a 1 :b)`.
`(interpose :sep [1 2 3])` yields `(1 :sep 2 :sep 3)`. Omit the input
to get a transducer. A downstream `take` can stop on a separator.

Use `repeat` to reuse one value and `repeatedly` to call a function as
each element is requested. Both support a count or an unbounded sequence.
`(take 3 (repeat :a))` yields `(:a :a :a)`. Use `last` on finite inputs.
`cycle` repeats a collection, reusing values realized on the first pass.
It returns an empty list for empty input. For example,
`(take 5 (cycle [1 2]))` yields `(1 2 1 2 1)`.
`(apply (constantly :ok) (cycle [1 2]))` returns `:ok` without
collecting the infinite sequence.
`doall` forces a sequence and returns the input, while `dorun` returns
`nil`. A leading count limits traversal, which may request one element
past the bound. `mapv` and `filterv` eagerly build vectors. With several
collections `mapv` stops at the shortest one.

`some` returns the first truthy result. `every?`, `not-every?` and
`not-any?` return booleans. `group-by` keeps input order within each
group. Use `partition` or `partitionv` to form full groups with an optional
step and padding. The collection forms of `partition-all` and
`partitionv-all` also keep short final groups. Big integer sizes and
steps work in each variant. For example, `(partition 2N 1N [1 2 3])`
produces `((1 2) (2 3))`. Full groups compare the item count with the
requested size using Clojure equality. A floating-point size of `2.0`
therefore gives no full groups. The `partition-all` transducer truncates
its buffer size to an integer when created.

`for` builds a lazy sequence and `doseq` runs the body for its effects.
Both accept nested bindings, destructuring, `:let`, `:when` and `:while`.
For example, `(take 3 (for [i (range) :when (odd? i)] i))` yields
`(1 3 5)` even though the input never ends.

`(dotimes [i n] (println i))` evaluates `n` once, converts it to a long
and prints each index from zero up to but excluding that limit. It
returns nil. A function created inside the loop retains its own index.

[Transducer tests](clojure-transducers.py) cover `comp`, `identity`,
`completing`, `transduce` and all four arities of `into`. A transducer
describes a transformation independently of its input. For example,
`(into [] (comp (filter odd?) (map inc) (take 3)) (range))` returns
`[2 4 6]`. The single-argument forms of `map`, `filter`, `remove`, `take`,
`take-while`, `take-nth`, `drop`, `partition-all`, `partitionv-all` and
`partition-by` produce transducers. Each reduction has its own counters
and buffers.
`cat` passes the members of each input collection to the next step.
It stops both the inner and outer reductions when that step returns
`reduced`. For example, `(into [] (comp cat (take 3)) [(range)])`
returns `[0 1 2]`. Use `mapcat` to transform items before joining the
results. `(mapcat vector [1 2] [:a :b])` yields `(1 :a 2 :b)`.
`mapcat` and `(apply concat groups)` can read an infinite series of
groups. They may look ahead before the first result is requested.

`(sequence xs)` preserves an existing sequence and returns `()` for
empty collections. With a transducer, `sequence` stops at the shortest
input and flushes any buffered output. It looks for one result immediately.
Reading the first result fills a batch of 32 and looks for the next one,
so an effectful mapping function can already have run 33 times.

`(random-sample p xs)` lazily keeps each item with probability `p`,
preserving order and duplicates. `(random-sample p)` returns a transducer
that makes the same decision for each input.
`reduced` signals early completion. `reduced?`, `ensure-reduced`,
`unreduced` and `deref` let reducing functions handle that signal.

[Text tests](clojure-text.py) compare `str`, `set`, `remove`,
`partition-by`, `frequencies`, `sort-by` and `run!` with Clojure
1.12.5. When its callback returns a reduced value, `run!` stops before
fetching the next item and returns `nil`. Both the sequence of groups
and each group are lazy. Sorting is stable. Use numbers, strings,
characters or booleans
of the same kind as keys, with `nil` first, or supply a comparator
returning a boolean or a signed number. Native strings use Unicode
code points, so ordering above U+FFFF can differ from JVM UTF-16
ordering. `slurp` reads a UTF-8 file by name or reads a stream such
as `*in*` to the end. `(spit "log.txt" "hello")` creates or replaces a
file and returns `nil`. Add `:append true` to append. Both functions
accept `:encoding "UTF-8"`. Other encodings and URLs are unsupported.
After `(require '[clojure.java.io :as io])`, use
`(io/delete-file "log.txt")` for cleanup. A second argument of `true`
suppresses file errors.

Use `with-open` to close readers and writers in reverse order, even
when an initializer or the body throws. For example, after importing
`io` as above, read all the lines while the file is open.

```clojure
(with-open [in (io/reader "input.txt")]
  (vec (line-seq in)))
```

`line-seq` reads the first line immediately and the rest on demand.
For output, use `(with-open [w (io/writer "out.txt")] (binding [*out* w] (println 42)))`.
Native `reify` supports the single `close` method of `java.io.Closeable`
for custom resources. This does not load Java classes.

`read-line` reads one line from `*in*` and strips LF, CR or CRLF. It
returns `""` for a blank line and `nil` at end of input. For example,
`(with-in-str "a\nb" [(read-line) (read-line)])` returns `["a" "b"]`.
The temporary binding of `*in*` ends when the body returns or throws.

Run `target/release/egclj examples/clojure/echo.clj` for a local
[TCP echo](../../examples/clojure/echo.clj) using the native `evergreen.net`
extension. `(net/listen 0)` picks a free loopback port. An explicit host
can precede the port. Use `with-open` or `net/close!` for listeners and
duplex UTF-8 streams. Both `net/connect` and `net/accept` take an optional
map of positive millisecond limits. `:timeout-ms` bounds each connection
attempt or the accept wait, and `:read-timeout-ms` and `:write-timeout-ms`
bound stream I/O. Omitted limits default to blocking. Flush before waiting
for a reply. `(net/error-kind e)` returns `:timeout` on expiry. This is
plain TCP without TLS or HTTP.

`subs` counts UTF-16 units, with an inclusive start and an optional
exclusive end. For example, `(subs "a😀x" 1 3)` yields `"😀"`. Native
strings cannot represent isolated surrogates, so a nonempty slice
that cuts through a surrogate pair raises an error.

Use `#"\d+"` for a regular expression literal or `(re-pattern "\\d+")`
for a pattern built from text. `re-find` searches for a substring and
`re-matches` checks the entire input. For example,
`(re-matches #"([a-z]+)-(\d+)" "abc-42")` yields
`["abc-42" "abc" "42"]`. A missing group gives `nil`. Without groups a
successful match is a string. `re-seq` returns successive non-overlapping
matches and advances after an empty match. Use `re-matcher` for a mutable
cursor, `(re-find m)` to advance it and `(re-groups m)` to read its match.
After a match, `(nth m 0)` gives the entire match and `(nth m 1)` gives
the first capture. `(nth m 1 :missing)` yields `:missing` if the pattern
has no captures and `nil` if the first capture was optional and absent.

The native matcher supports alternatives, character classes, numeric
repeat bounds, greedy and reluctant quantifiers, capturing and
noncapturing groups, lookahead and the `i`, `m` and `s` flags.
Case folding and the word and digit classes use ASCII. Lookbehind,
backreferences, named captures, Unicode property escapes and class
intersections remain unsupported. Regex literals are not EDN.

The built-in `clojure.string` namespace provides `blank?`, `trim`, `triml`,
`trimr`, `trim-newline`, `join`, `reverse`, `upper-case`, `lower-case`,
`capitalize`, `index-of`, `last-index-of`, `includes?`, `starts-with?`,
`ends-with?`, `split`, `split-lines`, `escape` and `re-quote-replacement`.
`split` takes a regular expression. By default it drops trailing empty
fields. A negative limit keeps them and a positive limit caps the number
of fields, leaving the remainder in the last one.

`replace` and `replace-first` accept literal strings, characters and
regular expressions. With a regex, a replacement string can reference
the whole match as `$0` and captures as `$1`, `$2` and so on. A replacement
function receives the same string or vector as `re-find` and must return
a string, which is inserted literally.

Replacement, case conversion and prefix, suffix and substring tests convert the
first argument to text and reject `nil`. For example,
`(clojure.string/upper-case :a/b)` returns `":A/B"`. The search term
for `includes?`, `starts-with?` and `ends-with?` must be a string.
Search offsets count Unicode code points.
Case conversion uses the native character mappings and can differ for
locale-sensitive or multi-character conversions. This example prints `2`.

```clojure
(require '[clojure.string :as str])
(println (->> [" Ada " "" "Ada" "Grace"]
              (map str/trim)
              (remove str/blank?)
              frequencies
              (#(get % "Ada"))))
```

[Macro tests](clojure-macros.py) cover top-level `defmacro`,
`macroexpand-1`, `macroexpand`, syntax quote, `~` and `~@`. The reader
qualifies template names and gives each trailing-`#` symbol one fresh
identity per template. Macros are native functions. The compiler passes
them the original call in `&form` and a map of visible local names in
`&env` (values are presence flags). The result is compiled at the source
location of the call. A lexical function binding can shadow a macro.
The macro Var records `:macro true`, its documentation and any
attribute maps. Its `:arglists` contain the declared parameters.
The compiler supplies `&form` and `&env` automatically.
`comment` reads its body and expands to `nil`. Names in that body
need no definitions, and expressions inside it never run.

`eval` compiles a Clojure value as a top-level form in the current
namespace. For example, `(eval (list '+ 20 22))` returns `42`. Strings
remain strings. Evaluated forms see dynamic bindings and global Vars,
but cannot access lexical locals in the caller. Only evaluate trusted
data. Use `clojure.edn/read-string` to read data without executing it.

Core conditionals include `and`, `or`, `cond`, `when`, `when-not` and
`if-not`. Only `nil` and `false` are false in a test. `if-let` and
`when-let` bind a truthy result, while `if-some` and `when-some` also bind
`false`. `when-first` checks for a nonempty sequence before binding its
first element. All five support destructuring. The predicates `nil?`,
`some?` and `not` are available as functions.

`condp` calls a predicate with each test value and the shared input,
in that order. Use `:>>` to pass a successful result to a function.
For example, `(condp get :n {:n 41} :>> inc :missing)` returns `42`.
No match without a default raises an illegal argument error.

`defonce` initializes a Var only if it lacks a root value. Existing
`nil` and `false` roots both skip the initializer. A temporary binding
does not count as a root.

`case` evaluates its input once and matches literal constants. For
example, `(case :b (:a :b) :hit :miss)` returns `:hit`. A list groups
alternatives, so wrap a literal list in a second list to match it.
When all constants are signed 32-bit integers, a lazy sequence can
take the default branch without realizing any elements. An empty
group supplies no constants. A set of only empty groups is invalid.
Duplicate constants fail during expansion. Without a default, an
unmatched value throws a native `IllegalArgumentException`.

`->` threads a value into the first argument of each step and `->>` into
the last. Use `as->` to name the intermediate value. `some->` and
`some->>` stop at `nil`. `cond->` and `cond->>` test each clause in order
and skip individual steps when their tests fail.
`doto` evaluates its first expression once, supplies the same object
to each step in order, and returns it. For example,
`@(doto (promise) (deliver 42))` returns `42`.

[Exception tests](clojure-exceptions.py) cover `try`, ordered `catch`
clauses, `throw`, `finally`, `ex-info`, `ex-data`, `ex-cause` and
`ex-message`. `(ex-info nil nil)` keeps a missing message and supplies
an empty data map. Native constructors `(Exception. "message")` and
`(RuntimeException. "message" cause)` also accept no arguments or just
a cause. A plain `Exception` bypasses a `RuntimeException` handler.
Native catch categories include `Exception`, `Throwable`,
`RuntimeException`, `ArithmeticException` and `clojure.lang.ExceptionInfo`.
Other Java class names are rejected. A `recur` cannot cross a `try`
boundary.

Use `print` and `println` for display, or `pr` and `prn` for readable
quotes and escapes. `println` and `prn` add a newline. The corresponding
`print-str`, `println-str`, `pr-str` and `prn-str` functions return strings.
For several calls, `(with-out-str (print "a") (print "b"))` returns
`"ab"`. It temporarily binds `*out*` and restores the previous writer
even if the body throws. A future inherits that binding. Wait for it
inside the body to include its output in the resulting string.

`(format "%s=%04d" "id" 42)` returns `"id=0042"`. The same call to
`printf` writes to `*out*` and returns `nil`. Supported conversions include
`%s`, `%b`, `%c`, `%d`, `%o`, `%x`, `%f`, `%%` and `%n`. Use `%2$s` to
select the second argument or `%<s` to repeat the previous one. Width
and precision are limited to 1,000,000 and 100,000 respectively. Use
characters for `%c`. Evergreen does not distinguish Java Integer and Long.
Grouping uses commas and the decimal point is a period. Date, scientific,
general, hex floating-point and hash conversions remain unsupported.

[Binding tests](clojure-bindings.py) exercise nested vector and map
destructuring in `let`, `loop` and function arguments. They cover `&`,
`:as`, `:or`, `:keys`, `:strs`, `:syms`, explicit key expressions and a
trailing keyword argument map. A loop has one slot per argument pattern.
Each iteration binds names from the new slot values. Both
`{:person/keys [age]}` and `{:keys [person/age]}` bind `age` to the
value under `:person/age`. Use `:person/syms` for symbol keys.
A single options map passed to `[& {:as opts}]` retains its identity.

`(def x)` creates an unbound Var or keeps its existing value. After
`(def x nil)`, `(bound? #'x)` returns true because `nil` is a value.
`(declare f g)` lets a function refer to `f` and `g` before their
definitions appear. Calling either while it is unbound raises an
`IllegalStateException`. An unbound Var can still have a validator.
It checks the first value assigned to the Var.

`var-get` reads the current binding, including a temporary value from
`binding`. Use `thread-bound?` to check specifically for a thread binding.
Both `bound?` and `thread-bound?` accept multiple Vars and return true
only when every supplied Var satisfies the check.

### Clojure source namespaces

`(ns app (:require [demo.fruit-box :as box :refer [plus]]))` loads
`demo/fruit_box.clj` below the script directory. At the REPL the root
is the current directory. The first form of the library must declare
`(ns demo.fruit-box ...)`. Dependencies use the same root. A library
loads once per process. Use `box/plus` or `plus` to call the same Var.
Use `(require '[demo.fruit-box :as box])` at the top level or
pass a library spec to a function such as `(defn load-lib [spec] (require spec))`.
An alias added at runtime is available to later forms compiled in
the current namespace. The
[namespace tests](clojure-namespaces.py) cover `:rename`, referred
macros, record factories, failure cleanup, alias scope and cycles.
`:refer :all` brings in public Vars. `::fruit` belongs to the current
namespace, while `::box/fruit` resolves through the alias to
`:demo.fruit-box/fruit`.

An interface declared by `(definterface Describe (describe [value]))`
in `demo.fruit-box` is available to callers as
`demo.fruit_box.Describe` after loading the namespace. Hyphens in a
namespace become underscores in the full interface name. The short
name remains local to the declaring namespace.

`(ns-name *ns*)` returns the current namespace symbol. Each required
library gets a separate binding of `*ns*` while it loads. On return,
even after a load error, the caller sees its own namespace again.

`(resolve 'inc)` returns the Var `#'clojure.core/inc`. Use `ns-resolve`
to specify a namespace, or `find-var` to look up an interned Var by its
fully qualified name without following aliases. In a macro,
`(resolve &env sym)` returns `nil` when a local hides that name.
A namespace created with `create-ns` has no implicit core referrals.
Native class tokens such as `String` can resolve directly. Some operators
handled by the compiler, including `let` and `fn`, still lack macro Vars.

This loader reads local `.clj` sources. It has no dependency resolver or
JVM classpath. Java imports, method calls and constructors produce a
native-host diagnostic.

### Clojure records

`(defrecord Point [x y])` defines a named type with constructors
`(->Point 20 22)`, `(Point. 20 22)` and `(map->Point {:x 20 :y 22})`.
The dotted constructor also accepts metadata and an extension map
after the fields, as in `(Point. 20 22 {:source :input} {:color :red})`.
[Record tests](clojure-records.py) check keyword lookup, equality,
destructuring, metadata and persistent updates. Removing an extra key
with `dissoc` preserves the type. Removing a declared field produces a
plain map. Records satisfy `map?` and `record?` and are not callable.

You can put `defrecord` and `deftype` inside a function. For example,
compiling `(defn build [] (defrecord Parcel [weight]))` reserves the
Vars `->Parcel` and `map->Parcel`. Calling `(build)` binds them and makes
the class name `Parcel` available to later forms. Repeated calls return
the same class. Methods can read fields but cannot capture local variables
from `build`.

`class`, `class?`, `type` and `instance?` use native type descriptors. Short names
like `String`, `Long`, `Number` and `Object` refer to native categories.
The native collection categories are `Map`, `Set`, `Vector`, `List` and
`Seq`. No Java class loader or reflection is available. The `:type`
metadata key can override the result of `type`.

`(deftype Point [x y])` creates a type with identity equality. Use
`(->Point 1 2)`, `(Point. 1 2)` or `(new Point 1 2)` to construct one
and `(.-x point)` to read a public field. Instances do not implement
the map operations supplied by records. Protocol methods can use
`set!` for fields marked `^:volatile-mutable` or
`^:unsynchronized-mutable`. Both use synchronized native storage.
Nested functions capture the field value at creation. Native type
hints do not select JVM storage layouts.

### Clojure protocols

Run `target/release/egclj examples/clojure/harvest.clj`. The
[example](../../examples/clojure/harvest.clj) counts fruit in an orchard
and a basket using one protocol function. It prints `42` and then
`[40 50]` for the original orchard and an updated one.

Declare methods with `defprotocol`. Implement them in `defrecord`,
attach them to a type later with `extend-type`, or supply implementations
for several types together with `extend-protocol`. Methods compile to
native Core functions. The first argument selects the implementation.
`satisfies?` checks a value including inherited methods. `extends?` checks
the specified type directly. For example, an extension to `Number` covers
a `Long` value but does not count as a direct extension to `Long`.
`nil` requires its own extension. Method signatures have fixed argument
counts and may have several arities. Inside functions, `extend-type`
and `extend-protocol` install methods when the expression runs. A method
can capture a local value from that call. Existing instances see the
new method on the next call.

Use `reify` to create one object that implements one or more protocols.
For example, given `(defprotocol Label (label [x]))`, the expression
`(let [s "green"] (label (reify Label (label [_] s))))` returns
`"green"`. Methods retain their local bindings through `with-meta`.
Native `reify` also recognizes `Object`'s `toString` and
`clojure.lang.Seqable`'s `seq` method.

Use `definterface` to declare methods called through a receiver. This
example returns `"Hi Sam"`. The proxy keeps the local value of `prefix`.

```clojure
(definterface Greeting (hello [name]))
(let [prefix "Hi "
      greeter (proxy [Greeting] [] (hello [name] (str prefix name)))]
  (.hello greeter "Sam"))
```

Native interfaces work with `deftype`, `defrecord`, `reify` and `proxy`.
Proxy methods have an implicit `this` parameter and can have several
arities. Calling an omitted interface method throws
`UnsupportedOperationException`. The supported base classes are
`Object`, `Exception` and `RuntimeException`. The latter two preserve
the message and cause when thrown. Java class loading and arbitrary
superclasses remain unsupported.

Native interfaces support `^long`, `^double` and `^Object` parameters.
When methods have the same name and arity, annotate the parameters
on the implementations too. For example, given overloads for all
three types, `(.kind m (long 1))` picks the long method while
`(.kind m (num 1))` picks the object method. The compiler recognizes
numeric literals, casts, simple arithmetic and local `let` bindings.
It treats untyped function parameters as objects. This covers a subset
of JVM overload selection.

With `:extend-via-metadata true`, a protocol method first uses a direct
implementation on the type. Otherwise it looks for the fully qualified
method symbol in the value's metadata before trying external extensions.
Use `(:doc (meta #'label))` to read a method's documentation and
`(ns-name (:ns (meta #'label)))` to find its defining namespace.
`find-ns` returns nil for a missing namespace and `the-ns` throws.

### Clojure hierarchies

Use `derive` to add a direct relationship and `underive` to remove it.
With an explicit hierarchy, both return new maps and preserve the input.

```clojure
(def shapes (-> (make-hierarchy)
                (derive :square :rectangle)
                (derive :rectangle :shape)))
(isa? shapes :square :shape)       ; true
(parents shapes :square)           ; #{:rectangle}
(ancestors shapes :square)         ; #{:rectangle :shape}
(descendants shapes :rectangle)    ; #{:square}
```

Omitting the hierarchy selects the shared one and requires qualified
tags for `derive`. The two-argument forms of `derive` and `underive`
update it and return `nil`. `isa?` compares vectors element by element.
Native classes follow superclass links and directly implemented protocol
interfaces. A protocol named `Tag` in `demo.example-ns` has the interface
name `demo.example_ns.Tag`. Adding methods with `extend-type` changes
`satisfies?` without adding that interface. `associative?` recognizes
maps, records and vectors. The full set of JVM interfaces is unavailable.

### Clojure multimethods

`defmulti` defines a function that chooses a method using a dispatch
value. Each method receives the original arguments.

```clojure
(defmulti describe :kind)
(defmethod describe :book [{:keys [title]}] title)
(defmethod describe :default [_] "unknown")
(describe {:kind :book :title "Leaves"})  ; "Leaves"
```

Use `:hierarchy` with an atom or Var holding a hierarchy and `:default`
to change the fallback key. If two unrelated parent tags match, use
`prefer-method` to settle the ambiguity. Inspect the choices with
`methods`, `get-method` and `prefers`. Repeating `defmulti` preserves the
methods. Use `remove-method` to delete one or `remove-all-methods` to
clear both methods and preferences.

### Clojure metadata

`ns-interns` returns a map from unqualified symbols to Vars defined in
a namespace. `ns-publics` excludes private Vars. Both accept a namespace
symbol or a namespace object and omit names referred from another namespace.

`(create-ns 'trial.runtime)` creates a namespace or returns the existing
one. `(intern 'trial.runtime 'answer 42)` sets the root and returns the
Var. Omit the value to retrieve the same Var without changing its root
or to create an unbound Var. Passing `nil` explicitly binds it to `nil`.

`(test #'checked)` runs the zero-argument function under `:test` in the
Var's metadata. It returns `:ok` when that function returns normally,
or `:no-test` when no test is present. Exceptions propagate to the caller.

`special-symbol?` classifies symbols using Clojure 1.12.5's special
forms. For example, `'let*` is special and `'let` names a macro.
Recognizing a JVM symbol such as `'monitor-enter` does not implement
the associated Java operation.

`(with-meta [1 2] {:label :a})` attaches a map to a new vector sharing
the same elements. Read it with `meta`, use `vary-meta` to apply a
function to it, or pass `nil` to `with-meta` to remove it. [Metadata
tests](clojure-metadata.py) check lists, vectors, maps, sets, sequence
views and lazy sequences. Lookup and equality ignore metadata. A
persistent update retains it, while `vec` drops it. Attaching metadata
to a lazy sequence realizes its head. Reader annotations such as
`^:hot [1 2]` also work in quoted data and macro calls. Symbols carrying
metadata refer to the same local binding when a macro returns them.
A function with new metadata forwards calls to the original closure.
Var metadata includes the original unqualified symbol under `:name`,
even through a namespace alias. For example, `(:name (meta #'inc))`
returns the symbol `inc`. The two-argument `keyword` accepts a string
or `nil` for the namespace and requires a string for the name.

`ident?` recognizes symbols and keywords. Use `simple-ident?` for
names without a namespace and `qualified-ident?` for names with one.
For instance, `(simple-symbol? '/)` and `(qualified-keyword? :person/name)`
are both true. The corresponding `qualified-symbol?` and `simple-keyword?`
tests return false on those values.

An explicit namespace takes precedence over a slash in the name.
For example, `(symbol nil "x/y")` has the name `"x/y"` and no namespace.
`(symbol "x/y")` has the name `"y"` and namespace `"x"`. Both print as
`x/y`, but they are distinct map keys.

`(gensym)` generates a symbol with a fresh numeric suffix and the
prefix `G__`. Use `(gensym "tmp-")` to supply a prefix in a macro.

### Clojure concurrency

Run `target/release/egclj examples/clojure/histogram.clj` to count words
in three batches. The expected result is `[[cedar 2] [fir 4] [pine 2]]`.
The example uses `future` for independent work and `swap!` for shared
updates. Each native future uses one Evergreen OS thread. Dereference
all outstanding jobs before leaving a script. A failed job throws at
dereference and exposes the worker error through `ex-cause`.

Use `(volatile! initial)` for a mutable value with visible reads and
writes. Read it with `@`, replace it with `vreset!`, and test for it
with `volatile?`. The `vswap!` macro calls the update function once.
It evaluates its volatile expression twice, so bind the volatile to a
local name first. Concurrent updates can overwrite one another. Use
`swap!` on an atom when the update itself must be atomic.
`identical?` compares native object identity.

`delay` postpones a body until its first `force`, `deref` or `@`.
Readers share the result, including `nil`, `false` or an exception.
`delay?` identifies the wrapper. `realized?` reports whether execution
has finished. `force` returns other values unchanged.

The [concurrency tests](clojure-concurrency.py) cover `atom`, `swap!`,
`reset!`, `compare-and-set!`, `future`, `future?`, `promise`, `deliver`,
`realized?`, `@` and timed `deref`. A promise forces a conflict between
two writers to verify the retry path. A separate check reads one lazy
sequence from eight workers. The reference process shuts down its agent
pools after each test.

`(instance? clojure.lang.Atom (atom nil))` returns `true`.
`atom` accepts `:meta` and `:validator`. A validator checks the initial
value and each proposed change. Returning `nil` or `false` rejects the
change with `IllegalStateException`. `get-validator` reads the function,
and `set-validator!` checks the current value before installing a new
one. Use `nil` to remove it. `swap-vals!` and `reset-vals!` return a
vector containing the old and new values of the successful update.

`(add-watch a key f)` registers a callback on an atom. Each successful
write calls `(f key a old new)`, even when the value stays the same.
Failed attempts during `swap!` retries produce no notifications.
An exception from a callback leaves the new state in place. Register
the same key to replace a callback or use `(remove-watch a key)`.

A promise is callable. Both `(p value)` and `(deliver p value)` return
the promise on the first delivery and `nil` on later attempts. Even
`nil` and `false` count as delivered values. As on JVM Clojure 1.12.5,
`apply` on a promise fails. Futures are not callable.

Use `(add-tap f)` to receive values sent with `(tap> value)` on a
background thread. Registering the same function twice has no extra
effect. `tap>` returns `true` when the value enters the queue, or
`false` when 1,024 values are already waiting. The worker takes a fresh
snapshot of the listeners for each value. An exception from one listener
doesn't prevent delivery to others. Call `(remove-tap f)` to unsubscribe.
For a short script, wait for a signal from the listener before exiting.

`future-cancel` returns `true` if it wins the race with completion.
It interrupts the worker and wakes readers. A cancelled future is
both `future-done?` and `future-cancelled?`. Reading its result throws,
including when using timed `deref`. Cancellation cannot undo earlier
side effects. Use `finally` to release resources.

`#'name` and `(var name)` return a Var. Use `^:dynamic` on a definition
and `binding` to supply temporary values to called functions. A future
receives the caller's active bindings. Leaving a binding restores its
previous value, including during an exception.
`(set! *request* 42)` and `(var-set #'*request* 42)` update an active
binding owned by the calling thread. They reject changes to a Var's
root. A future can establish a new binding to change an inherited value
locally.

`bound-fn` saves the current dynamic bindings when you create a function.
Use `bound-fn*` to wrap an existing function. Each call installs a fresh
copy of the captured bindings, even on a worker thread. Bindings for
other Vars still come from the caller. For example, after defining
`(def ^:dynamic *id* 0)`, the function returned by
`(binding [*id* 42] (bound-fn [] *id*))` returns `42` outside the binding.

`pmap` runs a function on inputs in parallel and returns results in
input order, stopping at the shortest collection. `pcalls` takes
zero-argument functions and `pvalues` takes expressions. For example,
`(vec (pvalues (+ 1 2) (* 2 3)))` yields `[3 6]`. Evergreen starts up
to four futures ahead per traversal. The amount of work started early
and the timing of errors can differ from the JVM. The example runner
calls `shutdown-agents` after loading each JVM probe so idle workers
can exit before the timeout.

`locking` evaluates its lock object once and holds a recursive lock
while its body runs. Threads using the same object wait for release.
Distinct objects with equal contents have separate locks. Exiting
the body releases the lock even when an exception propagates.

`with-redefs` evaluates the replacement expressions first, then changes
the shared roots for the duration of the body. For example,
`(with-redefs [fetch (fn [] :offline)] (fetch))` returns `:offline`.
Other threads see these changes too. Existing thread bindings still take
precedence. `with-redefs-fn` accepts a map from Vars to replacements and
a zero-argument function. Both restore the original roots on exit.

`alter-var-root` applies a function to the shared root and any extra
arguments. Concurrent calls on a Var run one at a time. Var watches
observe root updates, including redefinition with `def`. Validators
check both root updates and temporary thread bindings.

Use `ref`, `dosync`, `ref-set`, `alter` and `ensure` for coordinated
changes. A transaction records the versions it sees and privately stages
updates. A short shared lock protects snapshot validation and publication
of all writes. Conflicts retry the body, so keep side effects outside it.
Nested transactions share the outer attempt. An escaping error discards
all staged values. The concurrency tests check 2,000 transfers, a
concurrent reader, rollback and a deliberately forced retry.
Refs accept `:meta` and `:validator`. Each written ref must pass
validation on its final proposed value before any writes are published.
Watches run after the transaction ends and can start a new transaction.
Reads, aborted writes and unsuccessful retries do not trigger watches.

Use `(agent initial-value)` and `(send a f arg)` to queue a change.
The worker replaces the value with `(f old-value arg)` on success.
Read it with `@a`. Use `(await a)` before program exit or `(await-for
milliseconds a)` for a bounded wait. Both `send` and `send-off` use
one native worker per active agent. A worker exits when its queue
empties. Evergreen has no JVM executor pools to shut down.
Agents accept `:meta` and `:validator`. A validator checks the initial
state, action results and restart values. Watches run after a successful
action publishes its value. Restarting does not trigger a watch.

[Agent tests](clojure-agents.py) exercise four concurrent senders,
per-action dynamic bindings, `*agent*`, deferred sends inside actions
and transactions, a forced retry and rollback. A failure in `:fail`
mode preserves the last value and pauses the queue. Inspect it with
`agent-error`, then use `restart-agent` to supply a value and resume.
The `:continue` mode skips the failed action. The implementation supports
the `:error-handler` and `:error-mode` constructor options.

### Tail-chain measurements

`python3 tests/languages/scheme-tail.py` enables a diagnostic counter
only around the calls under test. The counter observes every extension
and restoration of the continuation chain. The negative control grew
from 2 to 65 pending calls. Alternating one and seven arguments through
10,000 and 10,000,000 tail calls peaked at one pending call in both
runs, with eight native frames at the final sample. Linux reported
132 KiB for the main stack mapping after both runs under a 2 MiB stack
limit. This page-level measurement detects mapping growth and cannot
resolve the exact highest byte touched. The live heap after GC grew by
50,704 bytes. All three modes agreed on this Linux x86-64 run.

## Automatic recovery

`make test-language-recovery` runs [three source programs](recovery.py).
Each stores the old input, updates the current input and adds a captured
40. EGCL calls a closure from a named function. EGSCM and EGCLJ
run the closure directly. Each test checks the tier before and after integer
warmup, forces a full GC, and switches to eight distinct large integers.
The result and recorded previous input are checked on every call.
Replaying the stores during recovery would report the current input.

The live runtime's [eight-entry miss log](../../runtime/src/code/helpers.rs)
demotes the function on the eighth failed assumption. The test requires
that transition and checks a final small input on T1. The shared Core
builder samples addition operands. Each frontend evaluates the binding
and arguments once before the fast path. A redefined or shadowed `+`
still uses the language's ordinary calling convention.

The EGCL test exercises the named caller's tier changes and verifies
the definition file and offset at all three stages. In a separate REPL
experiment, a returned anonymous closure stayed in T1 during a single
warmup loop. Repeating the calls in batches at successive prompts let
the optimized code become visible. That closure also retained its capture
across GC and returned to T1 on the eighth miss.
EGSCM and EGCLJ also exercise a type error at each stage and require the
exact line and column of the original binary addition. This checks
source retention separately from the large-integer recovery itself.

## Scheme SRFIs and third-party tests

The executable contains SRFIs 0, 1, 2, 6, 8, 9, 11, 16, 23, 26, 27, 34,
39, 64, 69, 98, 111, 112, 128, 132 and 133. Use `(import (srfi 1))` for lists, `(import
(srfi 64))` for tests, or run `egscm examples/scheme/srfi.scm`. Both
`srfi-1` and `(library (srfi 1))` work in `cond-expand`. Built-in
libraries take precedence over files. Other SRFIs can be installed as
`srfi/N.sld`. Use a library requirement to check for those.

[Source credits](../../languages/scheme/srfi/SRFI-NOTICES.txt) identify the
upstream snapshots. SRFI 1 shares overlapping R7RS bindings, SRFI 26
wraps the reference macros, and SRFI 64 uses the reference runner's
R7RS branches with file logging off. It accepts an exception predicate
in `test-error`. A failing assertion is recorded in the runner, so check
its counters before exiting if you need a nonzero process status.

SRFI 69 uses growing bucket vectors. The tests force every key into
one bucket, cross two resize thresholds and check independent copies,
case folding, bounded hashes of cyclic data and missing keys.

SRFI 27 uses the integer implementation of MRG32k3a with R7RS records
and `current-jiffy`. SRFI 128 uses the portable comparator implementation
with strict ordering for empty lists, single evaluation in
`comparator-if<=>` and a unary missing-hash error procedure. SRFI 132 uses the portable sorting algorithms and
SRFI 27 for random selection. SRFI 133 uses the R7RS implementation of
the overlapping operations. The standalone test imports the libraries
under both names and verifies binding identity, stable ordering, vector
folding and random stream replay in each tier.

With a built Chibi tree from `make test-lisps` and Akku 1.2.0 on PATH,
`make test-scheme-packages` downloads pinned sources, verifies digests,
installs them in isolated directories and runs the authors' tests. See the
[package matrix](packages.md) for passing suites and exclusions. The
SRFI 64 meta-suite declares two expected failures. The TAP package
declares four skips. Missing tests, different counts, unexpected failures
and unexpected passes fail the gate. The [workflow](../../.github/workflows/lisps.yml)
shows how to run Akku from source with Chez Scheme.

[Wide Scheme calls](scheme-wide.py) check all argument values at group
boundaries and up to 1,024 arguments. Save a continuation inside a late
operand, collect garbage and resume twice. Only the later side effect
should repeat. Run as part of `make test-egscm` in all three tiers.
