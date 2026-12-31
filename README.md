<p align="center">
  <img src="docs/assets/evergreen-banner2x.png" alt="Evergreen Common Lisp" width="1280">
</p>

# Evergreen Common Lisp (EGCL)

Evergreen Common Lisp is an experimental native implementation of ANSI
Common Lisp. Its compiler is written in Lisp and its runtime in Rust. One
executable holds the compiler, the REPL, ASDF and UIOP, and needs no
separate core file.

EGCL compiles every function to machine code. New code starts in T1, a
fast template compiler. Hot functions move to T2, an optimizing SSA
compiler that specializes on the types and calls it sees at run time. A
failed guard drops back to T1 with the same Lisp values. Both tiers use
one calling convention, so there is no bytecode interpreter between
them. Lisp threads run in parallel on one heap, and the default
collector is generational and moving. On x86-64, AArch64 and s390x Linux, EGCL
rebuilds its own T1 compiler without SBCL.

The same compiler and runtime also run two other Lisps, each as its
own standalone executable: **Evergreen Scheme** (`egscm`), which
targets R7RS-small, and a preview of a native **Clojure** dialect
(`egclj`). Their code goes through the same two tiers. See
[Scheme and Clojure](#scheme-and-clojure).

<p align="center">
  <img src="docs/assets/evergreen-architecture.svg" width="760"
       alt="Common Lisp, Scheme and Clojure on one Evergreen compiler and runtime: a tiered JIT with a template and an optimizing compiler and on-stack replacement, a moving generational collector with concurrent options, and native threads with fibers. It runs on Linux for x86-64, ARM64, Power and s390x, on Windows x86-64, on Android, and as WebAssembly in a browser or Node.">
</p>

EGCL is distributed under the GPL, version 3 or later, with the Classpath
Exception. It is built with AI assistance, and comes with no warranty.

> [!WARNING]
> EGCL is under development. ANSI Common Lisp coverage is incomplete,
> existing libraries may need changes, and performance varies by
> workload. Use trusted source, images and FASLs. See
> [Authorship & governance](#authorship--governance).

[Getting EGCL](#getting-egcl) · [Using EGCL](#using-egcl) ·
[Scheme and Clojure](#scheme-and-clojure) ·
[Manual](docs/user/manual.md) · [Changelog](CHANGELOG.md) · [Report a bug](https://github.com/atgreen/evergreen/issues)

## Try it in your browser

Each REPL runs on your own machine, in the experimental
[WebAssembly port](docs/user/browser.md). Nothing is installed and nothing
is sent to a server.

<p align="center">
  <a href="https://atgreen.github.io/evergreen/repl/"><img src="docs/assets/repl-common-lisp.svg" alt="Evergreen Common Lisp: open the REPL" width="32%"></a>
  <a href="https://atgreen.github.io/evergreen/repl/scheme/"><img src="docs/assets/repl-scheme.svg" alt="Evergreen Scheme: open the REPL" width="32%"></a>
  <a href="https://atgreen.github.io/evergreen/repl/clojure/"><img src="docs/assets/repl-clojure.svg" alt="Evergreen Clojure: open the REPL" width="32%"></a>
</p>

Each page is a terminal with a Lisp line editor: Enter runs a complete
form and otherwise starts an indented line, matching brackets are
highlighted, and history is kept between visits. They need a recent Chrome
or Firefox and download 10 to 13 MB. Safari has not been tested.

[Open EGCL with ICL's interface](https://atgreen.github.io/evergreen/icl/) for
an editor, a package browser, an inspector and notebooks. It downloads about
30 MB.

[Play Low Water](https://atgreen.github.io/low-water/), a first-person
shooter written in Common Lisp. It runs in the browser on the WebAssembly
port of EGCL. Its source is at
[atgreen/low-water](https://github.com/atgreen/low-water).

## Getting EGCL

For binary RPMs, DEBs, source RPMs and checksums, see
[Linux packages](packaging/linux/README.md). Common Lisp, Scheme and
Clojure are separate packages there. The
[Windows x64 preview](packaging/windows/README.md) uses a per-user installer.
To build from source on x86-64 or AArch64 Linux, follow the steps below.

Install Git, GNU Make, Bash, a C compiler and linker, Rust 2024 with
Cargo, and SBCL for the first bootstrap. The build runs Cargo offline,
so fetch the locked dependencies first:

```sh
git clone https://github.com/atgreen/evergreen.git
cd evergreen
cargo fetch --locked
make
echo '(+ 40 2)' | target/release/egcl
```

The last command prints `42`. `target/release/egcl` is the only file
you need. Copy it anywhere on a compatible system. On Linux x86-64,
`make lisps` also builds `target/release/egscm` and
`target/release/egclj`. See [Building](#building) for the other builds.

## Using EGCL

```
egcl [--noinform] [--no-init] [--no-sysinit] [--no-userinit] [--sysinit FILE] [--userinit FILE]
egcl [--no-init] {--load FILE | --eval FORM | -e FORM} ...
egcl --image APPLICATION [-- ARGUMENT ...]
egcl --version
```

With no arguments, `egcl` runs the REPL. It loads `/etc/egclrc` and then
`~/.egclrc` first. Exit with `(exit)`, `:quit` or Ctrl-D.

| Option | Meaning |
|---|---|
| `--load FILE` | Load Lisp source or a FASL. |
| `--eval FORM`, `-e FORM` | Evaluate `FORM` and print its values. |
| `--image FILE` | Run a saved image. |
| `--noinform` | Do not print the banner. |
| `--no-init`, `--no-sysinit`, `--no-userinit` | Do not load the init files. |
| `--sysinit FILE`, `--userinit FILE` | Load `FILE` in place of an init file. |
| `--help`, `--version` | Print usage or the version and exit. |

`--load` and `--eval` run in order in one session, skip the init files
and then exit. An unhandled error prints its message and exits with
status `1`. See [Running EGCL](docs/user/manual.md#running-egcl) for details.
The other options in `egcl --help` are for compiler development. The
[compiler preview](docs/developer/preview.md) describes them.

```lisp
CL-USER> (defun bump (x) (+ x 1))
BUMP
CL-USER> (dotimes (i 20000) (bump i))
NIL
CL-USER> (egcl-ext:function-tier 'bump)
2
CL-USER> (egcl-ext:explain-optimization 'bump)
(:TIER 2 :INVOCATIONS 20000 :CODE-BYTES 253 :REASON :OPTIMIZED :ARITY (1 . 1))
```

Promotion happens in a background compiler thread between inputs. If
the tier is still 1, ask again. `EGCL_AUTO_T2=0` turns promotion off.
`(disassemble 'bump)` shows the code that calls run now.

`egcl-ext:save-lisp-and-die` makes a standalone program that needs no
source, SBCL or EGCL installation:

```lisp
(defun main () (write-line "Hello, world!"))
(egcl-ext:save-lisp-and-die "hello" :executable t :application t :toplevel #'main)
```

Declare files and directory trees in your ASDF system with
[egcl-embed-asdf](lib/egcl-embed/README.md). You can also call
`egcl-ext:embed-file` and `egcl-ffi:embed-foreign-library` directly. See
[Delivering programs](docs/user/manual.md#delivering-programs).

### Inspect a running process on Linux

Linux packages include `egclctl`. A Linux source build puts it beside
`egcl` in `target/release/`. Start a REPL with live diagnostics enabled
and ask it for its process ID.

```sh
EGCL_DIAGNOSTICS=1 egcl --no-init
```

```lisp
CL-USER> (egcl-posix:getpid)
12345
```

In another terminal, run these commands as the same user, replacing
`12345` with the ID the REPL printed.

```sh
egclctl 12345 threads
egclctl 12345 memory
egclctl 12345 --rates 1
```

Any process running as that user can request a report while diagnostics
are enabled. See `man egclctl` or the
[runtime tools guide](docs/user/runtime-tools.md#read-a-live-support-report)
for JSON reports, live counters and flight recordings.

## Scheme and Clojure

Both are built on the Common Lisp compiler and runtime described
above, and each is one executable with its own REPL. They are
developed on Linux x86-64. [ARM64 Android archives](packaging/linux/README.md#android)
include command-line executables and examples for both languages.

```sh
egscm examples/scheme/escape.scm     # prints (42 100)
egclj examples/clojure/vector.clj    # prints [40 42 :ok]
```

| | Scheme | Clojure |
|---|---|---|
| Executable | `egscm` | `egclj` |
| Status | R7RS-small, with SRFIs and libraries | Preview of a native dialect |
| Run a file | `egscm FILE` | `egclj FILE` |
| REPL | `egscm` | `egclj` |
| Standalone program | `egscm --build OUTPUT FILE` | Not yet |
| Choose a tier | `--tier auto`, `t1` or `t2` | `--tier auto`, `t1` or `t2` |

Code in either language starts in T1 and is promoted to T2 from what
T1 recorded, as Common Lisp code is. To have optimized code ready
early, these two executables start the T2 compiler thread at launch,
which costs memory: about twice that of a process that never needs it.
Set `EGCL_WORKER_START=lazy` to start it at the first hot function
instead.

[Three standalone Lisps](docs/user/lisps.md) shows the same small
programs in all three languages. The
[Evergreen Scheme guide](docs/user/scheme.md) covers building an
executable, using SRFIs and running in Node or a browser.

## Beyond ANSI

The [manual](docs/user/manual.md) shows how to use the extensions, and
[ANSI conformance](docs/user/ansi.md) lists the known gaps. These packages are
built in:

- `EGCL-EXT`: saving images and executables, embedded files; the
  environment, the current directory and running programs; GC control,
  finalizers and weak hash tables; `CAS` and atomic counters; tiering,
  profiling and event diagnostics; backtraces and debugger hooks; OS
  random bytes.
- `EGCL-THREAD`: native threads, mutexes, condition variables,
  semaphores and interrupts, with the names of SBCL's `SB-THREAD`.
- `EGCL-CONCURRENCY`: mailboxes, queues, gates and semaphores, like
  `SB-CONCURRENCY`.
- `EGCL-FIBER`: fibers and scheduler groups.
- `EGCL-PROFILE`: a [statistical profiler](docs/user/runtime-tools.md#sample-lisp-call-stacks)
  with flat and graph reports and Speedscope output. Lisp functions
  also show up in [Linux perf](docs/user/runtime-tools.md#linux-perf).
- `EGCL-MOP`: the metaobject protocol, as closer-mop expects it.
- `EGCL-GRAY-STREAMS`: Gray streams.
- `EGCL-FFI`: [calls into C](docs/user/ffi.md), foreign memory and shared
  libraries. A pinned CFFI fork loads on it. Foreign callbacks are
  supported on Linux x86-64, AArch64, s390x and ppc64le and on Windows x86-64.
- `EGCL-SOCKETS`: [TCP, UDP and name lookup](docs/user/sockets.md).
- `EGCL-TERMINAL`: [raw mode, keys and window size](docs/user/terminal.md).
- `EGCL-JS`: [calls to and from JavaScript](docs/user/browser.md#call-javascript),
  in the experimental WebAssembly port only.
- `EGCL-POSIX`, `EGCL-CLTL2`, `EGCL-MACROEXPAND-ALL`: system calls,
  CLtL2 environments and code walking for library ports.
- ASDF 3.3.7 and UIOP. Many libraries install with
  [ocicl](https://github.com/ocicl/ocicl). Some need small ports, which
  [ASDF compatibility](tests/asdf/README.md) lists.

**Timber** is the default collector. It is generational and pauses Lisp
while it works. **Grove** (`EGCL_GC=grove`) is an experimental collector
that marks older objects on a background thread. Both move objects and
read the same images and FASLs. See [Timber and Grove](docs/developer/concurrent-gc.md).

The Ironclad port uses EGCL-EXT block operations for AES, GHASH, SHA-2
and Keccak. Its AES uses secret-dependent table lookups. Do not use it
where timing or cache side channels matter.

Build signed Android applications with `egcl-apk-asdf` from the
[Android host package](packaging/linux/README.md#android)
and the separate NativeActivity runtime. For apps with a Jetpack Compose and
Material 3 interface written in Lisp, see
[Evergreen Compose](https://github.com/atgreen/evergreen-compose).

## Platforms

Linux x86-64 is the development target. AArch64 and s390x also rebuild
natively and match the SBCL-built image byte for byte. AArch64, s390x
and ppc64le have their own backends. The cross-builds use QEMU. Native
Linux tests cover FFI calls, sockets, saved images and thread interrupts,
including kernels with 64 KiB pages on Arm and Power. On Linux AArch64,
`make release` builds the bundled compiler and libraries using the
register-allocated T2 backend. See the
[target guide](docs/developer/targets.md).

## Building

| Command | Result in `target/release/egcl` |
|---|---|
| `make` | T1, with automatic T2 promotion of hot REPL and FASL code (the default) |
| `make release` | The compiler, libraries, ASDF, UIOP and REPL compiled ahead of time with T2 |
| `make profile` | An instrumented image for promotion and profiling experiments |
| `make packages` | A release build packaged as x86-64 DEBs and archives, and the shared source RPM ([packaging](packaging/linux/README.md)) |
| `make lisps` | The default build, plus `target/release/egscm` and `target/release/egclj` |
| `make aarch64`, `make s390x`, `make ppc64le` | Cross-builds under `target/<triple>/release/egcl` (needs QEMU) |

Each build replaces the same executable. `make -B build` returns to the
default build. In a release build,
`(egcl-ext:function-tier 'asdf:asdf-version)` returns `2`. Your own code
still starts in T1. `make help` lists every target. The workspace
version in [Cargo.toml](Cargo.toml) gives both `egcl --version` and
`(lisp-implementation-version)`.

The compiler is in `compiler/`, the Lisp library in `lisp/` and the
runtime in `runtime/`. [Bootstrap](docs/developer/bootstrap.md) explains how EGCL
compiles and rebuilds itself without SBCL.

## Testing

`make test` runs the quick checks to run before a pull request, and
`make lint` runs Clippy. `make test-all` runs every suite, including
`test-threads`, `test-ffi`, `test-sockets`, `test-asdf` and
`test-selfhost`. `tests/selfhost/rebuild.sh` checks that EGCL rebuilds
its T1 compiler byte for byte. `make test-egscm` and `make test-egclj`
run the Scheme and Clojure checks, and [their README](tests/languages/README.md)
describes the reference suites.

Run the [ANSI test suite](docs/user/ansi.md#how-conformance-is-checked) from
a local checkout with `make test-ansi`.

When you report a bug, include the version, OS, architecture, build
command and a small Lisp program with the expected and actual results.

## Documentation

| Audience | Start here | Covers |
| --- | --- | --- |
| End users | [End-user documentation](docs/user/README.md) | Installing and using EGCL, writing programs, supported behavior, and runtime facilities |
| EGCL developers | [Developer documentation](docs/developer/README.md) | Compiler and runtime internals, implementation contracts, and validation |

The [documentation index](docs/README.md) explains how the sections are
organized. Application programmers should use the end-user section; compiler
and runtime contributors should use the developer section.

## Releases and history

See the [latest published release](https://github.com/atgreen/evergreen/releases/latest)
and the [changelog](CHANGELOG.md). The previous implementation is on
[`legacy`](https://github.com/atgreen/evergreen/tree/legacy), and its last
release is [Evergreen 0.0.11](https://github.com/atgreen/evergreen/releases/tag/v0.0.11).
The [`egcl` branch](https://github.com/atgreen/evergreen/tree/egcl) holds
the history that led to the change.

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

Third-party material retains its own terms, including [ASDF](lisp/asdf.lisp),
the [Unicode data](lisp/UNICODE-LICENSE.txt) and the
[SRFI implementations](languages/scheme/srfi/SRFI-NOTICES.txt) that ship
with Scheme.
