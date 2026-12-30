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

EGCL is distributed under the GPL, version 3 or later, with the Classpath
Exception. It is built with AI assistance, and comes with no warranty.

> [!WARNING]
> EGCL is under development. ANSI Common Lisp coverage is incomplete,
> existing libraries may need changes, and performance varies by
> workload. Use trusted source, images and FASLs. See
> [Authorship & governance](#authorship--governance).

[Getting EGCL](#getting-egcl) · [Using EGCL](#using-egcl) ·
[Manual](docs/user/manual.md) · [Changelog](CHANGELOG.md) · [Report a bug](https://github.com/atgreen/evergreen/issues)

On `eg-lisp`, see [Three standalone Lisps](docs/user/lisps.md) to build
and try Common Lisp, Scheme and native Clojure on Linux x86-64.
The [Evergreen Scheme guide](docs/user/scheme.md) covers building an
executable, using SRFIs and running in Node or a browser.

The latest release is
[EGCL 0.4.0](https://github.com/atgreen/evergreen/releases/tag/v0.4.0), and
the `main` branch develops the next one. The previous implementation is on
[`legacy`](https://github.com/atgreen/evergreen/tree/legacy), and its last
release is [Evergreen 0.0.11](https://github.com/atgreen/evergreen/releases/tag/v0.0.11).
The [`egcl` branch](https://github.com/atgreen/evergreen/tree/egcl) holds
the history that led to the change.

## Try it in your browser

[Open the EGCL REPL](https://atgreen.github.io/evergreen/repl/). It is the
experimental [WebAssembly port](docs/user/browser.md), which runs on your own
machine. It needs a recent Chrome or Firefox and downloads about 10 MB. Safari
has not been tested.

[Open EGCL with ICL's interface](https://atgreen.github.io/evergreen/icl/) for
an editor, a package browser, an inspector and notebooks. It downloads about
30 MB.

[Play Low Water](https://atgreen.github.io/low-water/), a first-person
shooter written in Common Lisp. It runs in the browser on the WebAssembly
port of EGCL. Its source is at
[atgreen/low-water](https://github.com/atgreen/low-water).

## Getting EGCL

For binary RPMs, DEBs, source RPMs and checksums, see
[Linux packages](packaging/linux/README.md). The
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
you need. Copy it anywhere on a compatible system. See
[Building](#building) for the other builds.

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
| `make packages` | A release build packaged as a `.deb`, and a source RPM ([packaging](packaging/linux/README.md)) |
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
its T1 compiler byte for byte.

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
