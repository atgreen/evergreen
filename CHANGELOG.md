# Changelog

## Unreleased

- Foreign calls take about 40% less time per integer argument, so
  `egcl-ffi:foreign-call` with a pointer and two integers costs 1.9 us
  rather than 3.4 us on x86-64. `egcl-ext:bridge-request` and the CLI's
  `EGCL_JVM_BRIDGE` and `EGCL_PYTHON_BRIDGE` variables are gone; the
  Java and Python bridges use EGCL-FFI. `(py:call "math.sqrt" x)` no
  longer searches for a module named `math.sqrt` on every call, which
  made it about four times slower than other calls. `java:define-call`
  checks its receiver inside the call instead of three extra requests,
  and `java:call` finds public methods a class inherits from a
  package-private class, such as `StringBuilder.length`. The event
  recorder logs each foreign call as a `foreign` event with its duration.

- The Java and Python bridges load through EGCL-FFI and make one foreign
  call per request, so `EGCL_JVM_BRIDGE` and `EGCL_PYTHON_BRIDGE` are no
  longer needed. As with any foreign library, Lisp can no longer set
  environment variables once a bridge has loaded its library. Java calls with doubles or overloaded methods take about
  half as long. `egcl-python` loads again: `py:call-method` no longer
  collides with `cl:call-method`. It finds libpython and the virtual
  environment's `sys.path` from `python3` or `EGCL_PYTHON`, needs no
  Python headers, and its shim is optional. `py:call` and
  `py:call-method` take Python keyword arguments, and integers of any
  size and `bytes` pass by value. Very cheap Python calls are slower
  than before.

- LOOP accepts a standard atomic type name such as `single-float`,
  `double-float`, `integer` or `string` after a variable without
  `of-type`, as SBCL does. For example, `(loop for x single-float = ...)`
  no longer fails with "Unsupported LOOP driver".
  ([#1774](https://github.com/atgreen/evergreen/pull/1774))

- `EXP` and `EXPT` return the rounded zero, including its sign, when a
  nonzero result is too small to represent, as SBCL does by default.
  Add the new `:underflow` trap to `egcl-ext:set-float-traps` to make
  them signal `floating-point-underflow` instead.
  ([#1775](https://github.com/atgreen/evergreen/pull/1775))

## 0.1.1 (2026-12-24)

### Smaller applications

- EGCL packs `(signed-byte 16)` arrays into two bytes per element. On
  64-bit systems this saves six bytes per sample for applications that
  keep PCM audio in memory. Compiled files and saved images preserve the
  signed element type.
- Release builds omit native debug information from the launcher before
  attaching the Lisp image. Do not run `strip` on a saved executable.
  It can remove the application along with the debug information.
- Together these changes reduced a Linux x86-64 build of Low Water from
  571 MiB to 180 MiB with the same audio assets.

### Array fixes

- EGCL expands `deftype` aliases supplied at run time when choosing and
  testing array element types. This fixes the byte buffers used by
  Drakma when reading chunked HTTP responses in `ocicl`.
- On s390x and ppc64le, Lisp handlers can catch type errors from invalid
  indexed stores, including out-of-range writes to packed vectors.

### Upgrading

Recompile Lisp systems from source and rebuild saved applications with
0.1.1. The array layout and primitive ABI have changed.

## 0.1.0 (2026-12-23)

This is the first release of the rewritten Evergreen Common Lisp. The
compiler is written in Lisp and the runtime in Rust. One executable
contains the compiler, REPL, ASDF and UIOP.

### Upgrading from 0.0.11

The executable and Linux package are still named `egcl`. Keep a separate
installation if you need the [legacy implementation](https://github.com/atgreen/evergreen/tree/legacy).
Recompile Lisp systems from source and rebuild saved images and standalone
applications. Check any implementation-specific code against the
[manual](docs/manual.md) before switching.

### Highlights

- EGCL compiles directly to native code. On Linux x86-64, the T1 compiler
  handles new code and T2 specializes hot functions using runtime profiles.
  A failed assumption transfers execution back to T1. Use `disassemble`
  and `egcl-ext:explain-optimization` to inspect the result.
- The x86-64 Linux release build precompiles the compiler, REPL and
  bundled libraries with T2. SBCL is only needed for the initial bootstrap.
- Native threads run in parallel on a shared heap. Timber is the default
  moving, generational collector. Grove adds experimental concurrent marking.
- Save applications with `egcl-ext:save-lisp-and-die` and embed files and
  shared libraries in the executable. Declare files and filtered directory
  trees in ASDF with [egcl-embed-asdf](lib/egcl-embed/README.md).
- Ordinary strings support Unicode. `base-string` stores one byte per
  Latin-1 character. The [readtable preference](docs/representation.md)
  controls how the reader handles string literals.
- Library interfaces include the metaobject protocol, Gray streams,
  sockets, foreign calls, CLtL2 environments and code walking.
- Build a signed NativeActivity APK with `egcl-apk-asdf` from the
  [Android host package](packaging/linux/README.md#android)
  and the external API 4 Android runtime.

### Compatibility and testing

- On Linux x86-64 the default configuration passed 21,950 of 21,954
  ANSI tests. Four disputed cases concern the index visible to `finally`
  after an arithmetic `loop`. EGCL retains the exhausted index for
  compatibility with existing libraries. Setting `egcl-ext:*loop-final-index*`
  to `:last` before macroexpansion passed all 21,954 tests. See the
  [results and reproduction commands](docs/ansi.md).
- Linux x86-64 is the self-hosting target. The Linux AArch64, ppc64le
  and s390x builds are tested under QEMU. AArch64 and ppc64le use T1.
  See [Linux packages](packaging/linux/README.md).
- The [Windows x64 preview](packaging/windows/README.md) includes a native
  executable and per-user installer. Windows and Linux use separate FASLs.
- Use trusted source, FASLs and images.

## Earlier releases

See the [legacy changelog through 0.0.11](https://github.com/atgreen/evergreen/blob/v0.0.11/CHANGELOG.md).
