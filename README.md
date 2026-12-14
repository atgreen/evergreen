# Evergreen Common Lisp (EGCL)

A native Common Lisp implementation under development. In the planned architecture, T1 emits machine code from templates. T2 uses profiles, guarded inlining and speculative SSA. OSR enters optimized loops already running. Deoptimization resumes native baseline code. Both tiers use one Lisp calling convention and share a single native stack with Rust on each fiber.

**Status** — R1 native compiler preview on Linux x86-64. The `egcl`
executable runs a restricted Common Lisp subset with a choice of T1
and T2 compilers. The Rust runtime verifies and installs native bodies.
A [moving collector](docs/concurrency.md#native-collector-checkpoint)
updates mapped stack roots at safepoints for conses, strings, simple
vectors and ordinary instances. Both compilers run [ordinary DEFSTRUCT](docs/preview.md)
with inheritance, constructors and checked accessors. On Linux x86-64 the cold T1 compiler
rebuilds itself. SBCL hosts stage zero and the preview cross-compiler. The [general SSA builder](docs/tiering.md#graph-and-inference)
can verify the preview workload. Opt-in [T1 profiling](docs/tiering.md#native-profile-collection)
collects runtime feedback and reports proposed optimizations.
The CLI uses explicit tier selection. T2 can decline unsupported Core.
The [automatic entry pilot](bench/arithmetic/README.md#automatic-entry-pilot)
runs on Linux x86-64 with one mutator and the SBCL cross-compiler.
AArch64 QEMU probes are separate from physical hardware acceptance.
The next milestone covers conditions, native FASLs and
debugger metadata. Automatic tiering and additional platforms are later
[release milestones](docs/compiler.md#milestones-and-exit-criteria).

## Run the native REPL

From the checkout on x86-64 Linux, build once with Rust, SBCL and
cached Cargo dependencies. Then start EGCL with no arguments.

```sh
compiler/bootstrap/build-cold.sh
target/release/egcl
```

```lisp
CL-USER> (defun bump (x) (+ x 1))
BUMP
CL-USER> (values (bump 41) (bump 0))
42
1
```

The build also writes `build/compiler.cold.core`. The REPL maps the
initialized compiler and library heaps from this file. Use `--repl IMAGE`
to select a different cold image, or `--repl IMAGE CORE` to require a
specific core. Rebuild after changing the runtime. Without a matching
adjacent core EGCL compiles the libraries from scratch. If the file is
missing, EGCL tries to save the initialized libraries before evaluating
your first form so later launches can reuse them.
See [mapped cores](docs/preview.md#mapped-repl-cores) for details.

Terminal prompts use the shortest package nickname. Piped input has
no prompts. Use EOF or `:quit` on its own line to exit. The REPL runs
without SBCL and leaves input editing to your terminal or front end.
Use trusted inputs only. See [current limits](docs/preview.md#interactive-sessions).

### Start with ASDF and UIOP loaded

Build the standalone executable once on x86-64 Linux. This also builds
the ordinary REPL.

```sh
compiler/bootstrap/build-asdf-repl.sh
target/release/egcl-asdf
```

```lisp
CL-USER> (asdf:asdf-version)
"3.3.7"
```

The executable includes the resident T1 compiler and the initialized
ASDF heap. You can move it outside the checkout. It accepts forms on
standard input and exits on EOF or `:quit`. For a local system under
`~/common-lisp/`, try `(asdf:load-system "my-system")`. To register an
individual file, use `(asdf:load-asd (truename "my-system.asd"))` first.
See the [ASDF checks and limitations](tests/asdf/README.md).

After [installing the pinned EGCL ports](tests/asdf/README.md#babel-in-the-saved-repl),
start the ASDF REPL from the repository root with their source registry.

```sh
CL_SOURCE_REGISTRY="(:source-registry (:tree \"$PWD/build/babel-ports/ocicl/\") :ignore-inherited-configuration)" target/release/egcl-asdf
```

```lisp
CL-USER> (asdf:load-system :babel)
T
CL-USER> (defparameter *bytes* (babel:string-to-octets "Héλ🌲" :encoding :utf-8))
*BYTES*
CL-USER> (babel:octets-to-string *bytes* :encoding :utf-8)
"Héλ🌲"
```

## Run the compiler preview

On Linux x86-64 with Rust and SBCL, try

```sh
cargo fetch --locked  # once for the x86-64 disassembler dependencies
cargo build --release --offline --locked --bin egcl
target/release/egcl --eval '(+ 40 2)'
target/release/egcl --tier T2 --trace --script tests/preview/sum.lisp 100
```

Use `--disassemble` before `--script` or `--eval` to inspect the
installed entry. See [native listings](docs/tooling.md#native-listings-in-the-preview)
for x86-64 and AArch64 examples.

See the [preview guide](docs/preview.md) for the supported subset,
forced tiers, example programs and current limits. Use trusted source.
The preview modes `--eval` and `--script` require SBCL at run time.

## Compile a lambda without SBCL

On Linux x86-64, build the compiler image once with SBCL and Rust
(with Cargo dependencies already cached). Then give EGCL a new lambda.

```sh
compiler/bootstrap/build-cold.sh
PATH=/nonexistent target/release/egcl --cold build/compiler.cold '(lambda (x) (+ x 1))' 41
# 42
target/release/egcl --cold build/compiler.cold '(lambda (x) (loop repeat 3 do (incf x) finally (return x)))' 3
# 6
target/release/egcl --cold-file build/compiler.cold tests/selfhost/cold-unit.lisp 39
# 42
# 40
```

Only load trusted images and source. Both execute native code.
This first [cold compiler](docs/bootstrap.md#cold-lambda-compiler)
accepts a standalone lambda or a file defining MAIN, with numeric
command-line arguments. File mode supports direct calls within the
unit, compile-time helpers, macros, structures, closures and load actions.
It can rebuild the x86-64 T1 emitter from the generated ABI constants,
`compiler/core.lisp` and `compiler/template.lisp`. The cold test compares
the resulting increment object byte for byte with SBCL's reference.
The compiler can rebuild itself from the combined Lisp source. Use
fresh output paths. Only the first command below requires SBCL.

```sh
compiler/bootstrap/build-cold.sh build/cross.cold build/compiler.lisp
PATH=/nonexistent target/release/egcl --rebuild-cold build/cross.cold build/compiler.lisp build/self.cold
PATH=/nonexistent target/release/egcl --cold build/self.cold '(lambda (x) (+ x 1))' 41
# 42
```

`tests/selfhost/rebuild.sh` compares the SBCL-built image with two
successive EGCL builds byte for byte and boots each to compile fresh
source. This checkpoint covers x86-64 Linux and the T1 compiler.
T2 and arbitrary Lisp libraries remain outside it.

## ASDF compatibility

The [ASDF milestone](tests/asdf/README.md) uses the supplied ASDF 3.3.7
source and a two-file system. The native file compiler processes the
supplied ASDF source with a driver, loads the system, and reuses both
FASLs on the second run. Loading ASDF itself via an ordinary interactive
`LOAD` remains separate.

## First decision

Can speculative compilation beat SBCL on ordinary unannotated Lisp? Test that early on x86-64. FASL loading through first use must match or beat SBCL on each [latency workload](docs/validation.md#fasl-load-through-first-use). The [benchmark plan and reference data](docs/validation.md) define a measurable decision before language breadth. The [implementation sequence](docs/compiler.md) separates that experiment from the later release requirements.

The [first paired native experiment](bench/early.md) passed both early timing thresholds on one Linux x86-64 host. Automatic warmup, FASL latency and broader workloads remain unverified.

## Design

* [Bootstrap, target symbols, compiler macros and shared source transforms](docs/bootstrap.md)
* [Implementation plans for eight runtime extensions](docs/extensions.md)
* [Evergreen feature audit](docs/evergreen.md) and [EGCL-FFI compatibility for CFFI](docs/ffi.md)
* [Object layout, Evergreen and SBCL tag comparison](docs/representation.md)
* [Lisp ABI](docs/abi.md) and [backend mappings](docs/targets.md)
* [Shared stacks, native threads, fibers, special bindings and generational GC](docs/concurrency.md)
* [Profile-guided SSA, inlining, deoptimization and OSR](docs/tiering.md)
* [Native FASLs with core IR and compiler warmup](docs/fasl.md)
* [Lisp condition system](docs/conditions.md) and [introspection, profiling, GDB and DWARF](docs/tooling.md)

## Check the native baseline

Run `tests/baseline.sh` on Linux x86-64 with Rust and Cargo, SBCL,
Python 3, Clang, GCC, GNU binutils, GDB and llvm-dwarfdump. It builds
and exercises native calls, moving collection, special bindings,
non-local exits and a fixed-frame recovery probe. The probe switches
between independently emitted loops while preserving pending operands
and multiple values. Automatic promotion is still under development.

The script also runs each synthetic call path, verifies 10,000 freshly
emitted functions and summarizes the recorded measurements. For new
timing evidence follow the [native call](bench/calls/README.md) and
[template emission](bench/templates/README.md) protocols separately.

## Run the controls

```sh
# Rust, SBCL and Clang on Linux x86-64
cargo test --offline
tests/bootstrap/run.sh
tests/selfhost/run.sh
tests/selfhost/cold.sh
# Optional second host, requires ../miser
tests/bootstrap/miser.sh
python3 bench/layout/check.py
sbcl --noinform --script tests/float.lisp
sbcl --noinform --script tests/abi.lisp
sbcl --noinform --script tests/tiering.lisp
tests/targets/run.sh
tests/platform/run.sh
python3 tests/ffi/check.py
sbcl --noinform --script bench/named.lisp
sbcl --noinform --script bench/thesis.lisp
bd ready
```

The Lisp programs test reference behavior under SBCL. The assembly probes test candidate conventions on static binaries. Neither demonstrates eg2 throughput or tier transitions.
