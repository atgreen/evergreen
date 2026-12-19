<p align="center">
  <img src="docs/assets/evergreen-banner2x.png" alt="Evergreen Common Lisp" width="1280">
</p>

# Evergreen Common Lisp (EGCL)

**Evergreen Common Lisp** is an experimental native Common Lisp implementation
with a compiler written in Lisp and a runtime written in Rust. On x86-64 Linux,
EGCL can rebuild its own T1 compiler. One executable includes the compiler,
REPL, ASDF and UIOP.

The `main` branch now develops EGCL 0.1.0. The previous implementation
is preserved on [`legacy`](https://github.com/atgreen/evergreen/tree/legacy).
For the last published release of that implementation, see
[Evergreen 0.0.11](https://github.com/atgreen/evergreen/releases/tag/v0.0.11).
The [`egcl` branch](https://github.com/atgreen/evergreen/tree/egcl)
contains the development history leading up to the transition.

Both compiler tiers generate native code and use the same calling convention.
A call between tiers needs no bytecode interpreter.

> [!WARNING]
> EGCL is under development. ANSI Common Lisp coverage is incomplete, existing
> libraries may need changes, and performance varies by workload. Use trusted
> source, images and FASLs. See [Authorship & governance](#authorship--governance)
> for how the project uses AI.

[Try it](#try-it) · [Documentation](#documentation) ·
[Report a bug](https://github.com/atgreen/evergreen/issues)

## Try it

### Build from source on x86-64 Linux

Install Git, GNU Make, Bash, a C compiler and linker, a Rust toolchain with
Cargo and Rust 2024 support, and SBCL for the initial bootstrap.

Run `make` to build EGCL with ASDF and UIOP. The build runs Cargo offline,
so fetch the locked dependencies before the first build.

```sh
git clone https://github.com/atgreen/evergreen.git
cd evergreen
cargo fetch --locked
make
target/release/egcl --version
echo '(+ 40 2)' | target/release/egcl
```

The last command prints `42`. Copy `target/release/egcl` anywhere on a
compatible system. The bundled session needs no source tree, separate core
file or SBCL. After editing the source, run `make` again to rebuild.

### Choose a build on x86-64 Linux

| Command | Code bundled in `target/release/egcl` |
|---|---|
| `make` | T1 with automatic T2 promotion of hot REPL and FASL functions |
| `make profile` | Instrument the saved image for explicit promotion and profiling experiments |
| `make release` | All linked Lisp definitions compiled ahead of time with T2 |
| `make packages` | Release build for the DEB, plus the source RPM |

The release builder optimizes the resident compiler, libraries, ASDF,
UIOP and REPL before saving the image. It uses no speculative type
assumptions. A failed T2 compilation stops the build. New REPL
definitions and later COMPILE-FILE calls still start with T1.

Each build replaces the same executable. Plain `make` keeps an up-to-date
binary. Use `make -B build` to force a return to the development build.
To check a release build, evaluate
`(egcl-ext:function-tier 'asdf:asdf-version)`. It returns `2`.

### Run your first Lisp function

Run `make repl` from the checkout to build if needed and start the REPL.
You can also run `target/release/egcl` directly.

```lisp
CL-USER> (defun bump (x) (+ x 1))
BUMP
CL-USER> (values (bump 41) (bump 0))
42
1
CL-USER> (egcl-ext:function-invoke-count 'bump)
2
CL-USER> (egcl-ext:function-tier 'bump)
1
```

The prompt shows the current package or its shortest nickname. A terminal
session starts with a banner; `--noinform` suppresses it. Piped input has no
banner or prompts. Exit with EOF or `:quit` on its own line. To start without
ASDF, run `target/release/egcl --repl build/compiler.cold`.

Like SBCL with `~/.sbclrc`, the REPL loads `/etc/egclrc` and then
`~/.egclrc` before reading input. Use `--no-sysinit`, `--no-userinit`,
`--sysinit FILE` or `--userinit FILE` to change that. The ASDF-free
`--repl` session has no `LOAD` yet, so it does not read init files.

Use `--no-init` to skip both init files. The bundled executable also
accepts repeated `--load FILE` and `--eval FORM` (or `-e FORM`) options.
Batch mode skips init files and runs these actions in order in the same
ASDF session. It loads Lisp source or native FASLs, prints the final
values of each eval option and exits on the first unhandled error.

```sh
egcl --load setup.lisp
egcl --no-init --eval '(defparameter *x* 40)' --eval '(+ *x* 2)'
```

### Load a library with ASDF

Try `(asdf:asdf-version)` in the REPL. It returns `"3.3.7"`. For a local
project under `~/common-lisp/`, use `(asdf:load-system "my-system")`.
You can also register a file with `(asdf:load-asd (truename "my-system.asd"))`.

When EGCL compiles a file, it prints the source path, the FASL it wrote
and the elapsed time. Loading a cached FASL skips these messages. To
silence them, use `(compile-file "demo.lisp" :verbose nil)` or bind
`*compile-verbose*` to `nil` around `asdf:load-system`. For a short summary of
each top-level form, use `(compile-file "demo.lisp" :print t)` or bind
`*compile-print*` to `t`. This works even with `:verbose nil`.

For a working example, install the pinned library ports with ocicl
from the repository root.

```sh
mkdir -p build/babel-ports
cp -f tests/asdf/ports/ocicl.csv build/babel-ports/
(cd build/babel-ports && OCICL_LOCAL_ONLY=1 ocicl install)
target/release/egcl
```

```lisp
CL-USER> (asdf:load-system :babel)
T
CL-USER> (defparameter *bytes* (babel:string-to-octets "Héλ🌲" :encoding :utf-8))
*BYTES*
CL-USER> (babel:octets-to-string *bytes* :encoding :utf-8)
"Héλ🌲"
```

The checkout executable finds these ports relative to its location.
Explicit ASDF registries take precedence. If you move the executable,
[register the ports with ASDF](tests/asdf/README.md#babel-in-the-saved-repl).

## What you can explore

- **Native compilation.** T1 translates Lisp to machine code using templates.
  The default REPL runs user definitions in T1. T2 uses SSA and
  runtime observations to specialize supported functions. A guard checks an
  assumption such as “both arguments are small integers.” If it fails,
  deoptimization lets T1 resume with the original Lisp values.
- **Profiling.** Ask `(egcl-ext:explain-optimization 'bump)` why a definition
  stayed in T1. Inspect which classes reach generic functions, record events,
  [sample Lisp call stacks](docs/runtime-tools.md#sample-lisp-call-stacks)
  with EGCL-PROFILE or [profile native Lisp code with Linux perf](docs/runtime-tools.md#linux-perf).
- **Application delivery.** [Carry files and shared libraries](docs/runtime-tools.md)
  inside an executable. On Linux the loader can open embedded ELF libraries
  from memory.
- **Interoperability.** Use the optional [Java and Python bridges](docs/runtime-tools.md#optional-in-process-bridges).

### Inspect optimized code

The explicit compiler modes `--script` and `--tier T1 --eval` use SBCL at run time. On Linux x86-64,
compare T1 with the general T2 compiler by selecting `--tier allocated`.
This forces T2 to assign registers and emit native code without waiting
for the loop to get hot.

```sh
target/release/egcl --tier T1 --disassemble --script tests/preview/sum.lisp
target/release/egcl --tier allocated --disassemble --script tests/preview/sum.lisp
```

Disassembly prints the entry without running it. To sum the integers from
0 through 99, run the program with an argument. Both tiers return `4950`.

```sh
target/release/egcl --tier T1 --script tests/preview/sum.lisp 100
target/release/egcl --tier allocated --script tests/preview/sum.lisp 100
```

For comparison, `--tier T2` still selects the older optimizer for user
functions. Both forced modes fail if they encounter unsupported code.
See the [compiler guide](docs/preview.md) for the differences.

### Automatic promotion

On x86-64 Linux the normal REPL starts named functions in T1. At input
boundaries it checks recent calls and loop activity, starts a compiler
thread on demand and installs completed T2 code for subsequent calls.
The first long-running input can finish entirely in T1. For example,
enter each form separately and repeat the last query if the worker
is still compiling.

```lisp
(defun bump (x) (+ x 1))
(dotimes (i 20000) (bump i))
(egcl-ext:explain-optimization 'bump)
```

Use `EGCL_AUTO_T2=0` to disable promotion. The default worker keeps a
second compiler image in memory after the first job. See the
[selection rules](docs/tiering.md#default-repl-promotion) for details.

### Profiling the saved image

The [instrumented REPL](docs/tiering.md#automatic-promotion-in-the-saved-repl)
counts calls and loop iterations. A background thread waits until work
arrives before loading its own compiler image. The REPL installs optimized
code between inputs in background mode. To prewarm the worker, set
`EGCL_WORKER_START=eager`. See [worker startup](docs/tiering.md#worker-startup-on-linux-x86-64-eg2-xa8m)
for the tradeoffs.

```sh
make profile
EGCL_AUTO_T2=background target/release/egcl
```

You can also run the [automatic promotion experiment](bench/arithmetic/README.md#automatic-entry-pilot)
outside the REPL.
The [early SBCL comparison](bench/early.md)
covers selected kernels on one machine. See the [validation plan](docs/validation.md)
for broader performance and FASL loading goals.

The Ironclad port can use EGCL-EXT block operations for AES, GHASH, SHA-2
and Keccak. The AES implementation uses secret-dependent table lookups.
Avoid these primitives where timing or cache side channels are a concern.

`(egcl-ext:os-random-bytes n)` returns a fresh `(unsigned-byte 8)` vector of
`n` bytes from the operating system's cryptographic generator.
`(egcl-ext:fill-random-bytes vector :start s :end e)` fills part of an
existing one. `(make-random-state t)` seeds from the same source. The
`*random-state*` a process starts with is the same in every run.

## Garbage collection

**Timber** is the default generational collector. It pauses Lisp during
collection. **Grove** is an experimental Linux x86-64 collector that marks
older objects on a background thread. Both move live objects during pauses.

Run `EGCL_GC=grove target/release/egcl` to try Grove. Leave `EGCL_GC`
unset or set it to `timber` for Timber. The choice applies at startup.
Both collectors use the same saved images and FASLs.

Use `(egcl-ext:gc :full t)` to request a full collection. Explicit
`egcl-ext:gc` calls also run pending zero-argument callbacks registered
with `egcl-ext:finalize`. Keep the watched object out of its callback's
closure. Use `egcl-ext:cancel-finalization` to cancel registrations.

`make-hash-table` accepts `:weakness` of `:key`, `:value` or
`:key-and-value`. Inspect it with `egcl-ext:hash-table-weakness`.
An entry disappears from lookup when a weak slot dies. Counting,
enumeration and growth reclaim its storage. A strong partner that points
back to the weak object can keep it alive. Weak associations and finalizer
registrations are local to the running heap, including when `:dont-save`
is omitted.

## Platform support

Linux x86-64 is the development and self-hosting target. AArch64, s390x
and ppc64le have separate backends and tests. AArch64 and ppc64le have
the baseline tier only. Cross-build and emulation results do not
establish hardware performance or feature parity. See the
[target guide](docs/targets.md) and [release milestones](docs/compiler.md#milestones-and-exit-criteria).

## Documentation

| Start here | What it covers |
| --- | --- |
| [Compiler preview](docs/preview.md) | Commands, examples and current limits |
| [ASDF compatibility](tests/asdf/README.md) | Source discovery, pinned ports and FASL tests |
| [Runtime tools](docs/runtime-tools.md) | Diagnostics, profiling, embedded files and bridges |
| [Bootstrap](docs/bootstrap.md) | Target symbols, macros and self-hosting |
| [Compiler tiers](docs/tiering.md) and [register allocation](docs/register-allocation.md) | Inlining, deoptimization and on-stack replacement |
| [Object representation](docs/representation.md) and [Lisp ABI](docs/abi.md) | Tags, native calls and multiple values |
| [Runtime design](docs/concurrency.md) and [FASLs](docs/fasl.md) | Moving GC, stacks, fibers and native files |
| [Timber and Grove](docs/concurrent-gc.md) | Concurrent marking and selective evacuation on Linux x86-64 |
| [Conditions](docs/conditions.md) and [tooling](docs/tooling.md) | Error handling, debugging and native listings |
| [Extensions](docs/extensions.md), [FFI](docs/ffi.md), [sockets](docs/sockets.md) and [terminal control](docs/terminal.md) | Compatibility plans and implementation boundaries |

## Development

The compiler lives in `compiler/`, the Lisp library in `lisp/`, and the Rust
runtime in `runtime/`. `make` builds `target/release/egcl`, `make test` runs
the quick checks before a pull request, and `make help` lists every target.
The workspace version in [Cargo.toml](Cargo.toml) supplies both
`egcl --version` and `(lisp-implementation-version)`.

```sh
cargo test --release --lib
make test-asdf
python3 tests/asdf/diagnostics.py
tests/selfhost/rebuild.sh
```

When reporting a bug, include the version, OS, architecture, build command
and a small Lisp program with expected and actual results.

<details>
<summary>Bootstrap walkthrough and additional validation commands</summary>

### Compile a lambda without SBCL

The `make` build above also creates `build/compiler.cold`. Give EGCL a new
lambda using that image.

```sh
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

### Check the native baseline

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

### Run the controls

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

The Lisp programs test reference behavior under SBCL. The assembly probes test candidate conventions on static binaries. Neither demonstrates EGCL throughput or tier transitions.

</details>

## Authorship & governance

Anthony Green is the creator and maintainer of Evergreen Common Lisp.
AI assistants generated most of the code, tests and documentation under
human direction. Human work focuses on architecture, project direction and
coordination, with limited line-by-line review. Commit history records
agent contributions. Regression tests, comparisons with other Lisps and GC
stress tests help uncover defects. They cannot establish full conformance.

## License

Evergreen Common Lisp uses the [GNU General Public License, version 3 or later](LICENSE)
with the [Classpath Exception](LICENSE.classpath-exception).

```text
GPL-3.0-or-later WITH Classpath-exception-2.0
```

Third-party material retains its own terms, including [ASDF](lisp/asdf.lisp)
and the [Unicode data](lisp/UNICODE-LICENSE.txt).
