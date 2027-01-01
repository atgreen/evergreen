# Changelog

## 0.5.2 (2027-01-01)

As in 0.5.0, macOS is not supported: some tests fail there.

### Scheme

- A Scheme call is now a native call on every port. The earlier build
  returned to a dispatch loop for each call, and is gone. On the 20
  programs of [the benchmark log](bench/scheme/README.md) the geometric
  mean run time on Linux x86-64 fell to 0.20 of what it was. Tail calls
  still run in constant stack.
- `call/cc` copies the frames it needs, and a continuation can be
  entered again after its procedure has returned, also from a later
  top-level form.
- `case-lambda` chooses its clause in compiled code.
- Arithmetic and comparisons on fixnums run in line in a program with
  no `import`, and in a program piped to `egscm` or typed at the REPL.
  A three-loop test program read from a pipe went from 26.65 s to
  0.49 s.
- `read` no longer formats a source position for every token, and file
  and string ports read through a buffer. `read1` in the benchmark log
  went from 24.93 ms to 6.72 ms.
- The reader and port procedures the executable was built with can now
  be promoted to T2 on Linux x86-64. A `peek-char` loop ran in 0.69 of
  its earlier time.
- A ppc64le `egscm` no longer prints "T2 worker failed" as it starts.

### Clojure preview

- Added `clojure.data`, `clojure.zip` navigation, UTF-8 file I/O and an
  Evergreen TCP extension with an echo example. The reader, records,
  collections and numeric operations cover more of Clojure.
- The [compatibility checks](tests/languages/README.md#native-clojure)
  now require 346 of 369 cross-dialect test namespaces, up from 267 in
  0.5.1. These cover 9,488 assertions per execution mode on Linux
  x86-64.
- `inc`, `dec`, integer arithmetic and comparisons test for a fixnum
  first and run in line when both operands are fixnums.

### Scheme and Clojure debugging

- With `EGCL_GDB_JIT=1`, GDB can stop in a Scheme or Clojure function
  by name or by source line, and shows the function's argument names.
- A perf map, a Core dump and a tiering trace name each compiled body
  after its function and source position, such as `user/run@a.clj:1:1`.

### Common Lisp

- A standalone application on Linux x86-64 maps its saved code and heap
  instead of rebuilding them. `ocicl version` reached its first output
  in 162 ms where it took 1,949 ms, and later changes brought the median
  to about 80 ms. The executable is larger: OCICL is 338 MB. See
  [the startup measurements](bench/startup/README.md). Set
  `EGCL_VERIFY_IMAGE=1` to verify the whole image at launch.
- Comparing a fixnum with a bignum, or two bignums, no longer allocates.
  In T1 on x86-64 such a comparison takes about 13 ns where it took 70.
  `(<= low x high)` with three operands compiles to two comparisons.
- A method may specialize on a class defined later in the same file.
  A reader macro that reads from another stream keeps its place in the
  source. `LOOP` no longer treats a variable name in an initializer as
  an operator.
- Redefining a condition type with a compatible layout keeps the class.
  Reader, package, `LOOP` and file errors name the offending characters,
  names and UTF-8 offsets.

## 0.5.1 (2026-12-31)

### Android

- Run Scheme and Clojure scripts or start a REPL on ARM64 Android
  (API 28 or later). The new `egscm-aarch64-android` and
  `egclj-aarch64-android` archives each contain a standalone executable,
  examples and license notices. Clojure runs without a JVM.
- The x86-64 Linux `egcl-target-aarch64-android` DEB and RPM now include
  QEMU launchers for all three Lisps. See the
  [Android installation and smoke tests](packaging/linux/README.md#android).
  The separate NativeActivity APK runtime still starts Common Lisp.

### Clojure preview

- Added records, typed arrays, protocol operations, numeric and string
  conversions, output capture and more reader and macro support.
- Added forward declarations, Var bindings, watches and validators.
  Lazy sequences and transducers now support `sequence`, `cat`, `mapcat`,
  `drop-last` and `drop-while`. Single-input `map` and `filter` process
  chunks on vectors and bounded ranges, so callbacks may run ahead.
- The [compatibility checks](tests/languages/README.md#native-clojure)
  now require 267 of 369 cross-dialect test namespaces, up from 168 in
  0.5.0. These cover 7,897 assertions per execution mode on Linux x86-64.
  The runner also checks 132 example programs against JVM Clojure 1.12.5.

### Browser and build fixes

- The browser REPL retries a page load that missed the service worker.
  The documentation site can pick up newer released REPL images.
- The AArch64 instruction selection test checks the shared stack emitter
  after the architecture-specific emitter was removed. The T2 preview
  test now expects a loop entry guard only on x86-64 and s390x.

## 0.5.0 (2026-12-31)

Two more Lisps now build on the Common Lisp compiler and runtime:
Evergreen Scheme (`egscm`) and a preview of a Clojure dialect
(`egclj`). Each has Linux x86-64 packages, a WebAssembly archive and a
REPL that runs in a browser. See
[Three standalone Lisps](docs/user/lisps.md). The rest of this section
is about Common Lisp and the parts all three share.

As in 0.4.0, macOS is not supported: some tests fail there.

### Compiler

- T1 and T2 on x86-64 add, subtract, multiply, divide and compare two
  boxed doubles without calling the runtime, and store the result in a
  block reserved for the thread. Generic arithmetic on doubles in code
  with no declarations gets this.
- `(zerop (mod x d))`, `(= (rem x d) 0)` and their negations test
  divisibility by a literal `d` directly on x86-64, without computing
  the remainder.
- AArch64, s390x and ppc64le now compile `TRUNCATE`, `FLOOR`, `REM` and
  `MOD` by a literal, and `LOGCOUNT` and `INTEGER-LENGTH` of a fixnum,
  in line. Only x86-64 did before.
- Range analysis bounds `LOGAND`, `LOGIOR` and `LOGXOR` exactly, also
  for inputs that may be negative, so more results are known to be
  fixnums.
- A loop no longer reuses a floating-point result when that would lose
  a trap or a signal that the program can resume from.
- `--tier T2` now selects the register-allocating T2 that automatic
  promotion uses. The older specializing T2 is removed.
- Much of each port's code generator is now one shared implementation:
  the T1 emitter for AArch64, s390x and ppc64le, the T2 bridge, on-stack
  replacement entry and the object verifiers.

### Library and runtime

- Generic functions that dispatch on structure objects find the
  structure's class by its layout. A call that rotates among nine
  structure types took half the time on Linux x86-64.
- `READ-LINE` from a UTF-8 file takes a complete line from the file
  buffer, and fills the string four ASCII characters at a time.
- `GCD` of two fixnums, `LOGCOUNT` when it is called and not open-coded,
  and bignum division by a one-word divisor are faster. Printing a
  bignum in decimal uses the last of these.
- `REMOVE-DUPLICATES` with `:test #'eql`, `#'equal` or `#'equalp` hashes.
  It did so only when the test was given as a symbol.
- `EQUALP` hash tables hash arrays and structures by their contents.
- `OPEN`, `LOAD` and `COMPILE-FILE` read and write Latin-1 with
  `:external-format :latin-1`. `EGCL-EXT:*DEFAULT-EXTERNAL-FORMAT*`
  sets what `:default` means.
- `EGCL-EXT:WITHOUT-PACKAGE-LOCKS` and
  `EGCL-EXT:WITH-UNLOCKED-PACKAGES` lift package locks, as in SBCL.
- `FUNCALLABLE-STANDARD-OBJECT` exists, in `EGCL-EXT` and `EGCL-MOP`,
  and generic functions inherit from it.
- A class with a user metaclass is an instance of that metaclass, with
  the metaclass's slots.
- `COERCE`, `MAP`, `CONCATENATE` and `MERGE` accept a type that
  `DEFTYPE` names, and `COERCE` accepts a compound float type.
- An `ASH` whose result cannot be stored signals `STORAGE-CONDITION`.
  It aborted the process.
- A full collection frees compiled code that nothing can reach, such as
  functions made by `COMPILE` and then dropped.
- A saved image keeps the weak links whose two ends both survive.
- Grove, the experimental collector, can trace incrementally and can
  use several threads while Lisp is paused. Timber is still the
  default.
- `EGCL_TRACE_LIVE=1` reports each promotion to T2, each refusal and
  each return to T1.
- ACL2 builds, boot-straps and proves theorems. cl-form-types loads.

### WebAssembly (experimental)

- `MAKE-THREAD` and fibers work. There is one native thread, so they
  take turns: locks, condition variables, joins, sleep and interrupts
  behave as elsewhere, without parallelism.
- The REPL page is a terminal with a line editor for Lisp: entries of
  several lines, indentation, matching brackets, and history with
  search. See [Running EGCL in a browser](docs/user/browser.md).
- [ICL](https://github.com/atgreen/icl)'s browser interface runs on
  the port: an editor, a package browser, an inspector, class graphs
  and notebooks.

### Fixes

- The REPL does not print a continuation prompt for each line of an
  entry that was pasted whole.
- `EVAL` of a `PROGN` that defines a variable with `DEFPARAMETER` or
  `DEFCONSTANT` and then uses it no longer warns that it is undefined.

### Upgrading

- EGCL 0.5.0 does not load images made by 0.4.0. Compile your code
  again; ASDF does this for its cache. Saved executables carry their
  own runtime and still run.
- `--tier T2` means the register-allocating T2. Scripts that used it
  to select the older optimizer get different code.

## 0.4.0 (2026-12-28)

This release adds an experimental WebAssembly port. Nothing else changes
for the platforms that 0.3.1 supports. As in 0.3.1, macOS is not
supported: some tests fail there. Use 0.3.0 on a Mac.

### WebAssembly (experimental)

- EGCL runs in web browsers and in Node: the compiler, the REPL and the
  bundled libraries. Lisp code compiles to WebAssembly while the program
  runs, and code that becomes hot is compiled again with T2. The ANSI
  suite's 21,954 tests pass under Node.
- It needs 64-bit WebAssembly memory: Chrome 133, Firefox 134 or Node 24,
  or later. Safari has not been tested. The heap can grow to 16 GiB, or
  4 GiB where the engine allows no more.
- `egcl-wasm64-0.4.0.tar.gz` holds the program for Node and a page with a
  REPL that keeps your files in the browser's storage. Any static web
  server can serve the page, over HTTPS or on localhost. See
  [Running EGCL in a browser](docs/user/browser.md).
- The `EGCL-JS` package calls JavaScript and lets JavaScript call Lisp.
  `JS-TYPED-ARRAY` and `JS-REPLACE` copy numeric vectors to and from typed
  arrays in one step, fast enough for graphics and sound in every frame.
- Threads, sockets, child processes and calls to C signal errors, and
  `DISASSEMBLE` prints no listing.

### Upgrading

- EGCL 0.4.0 cannot load compiled files or images made by 0.3.1.
  Compile your code again; ASDF does this for its cache. Saved
  executables carry their own runtime and still run.

## 0.3.1 (2026-12-28)

This release does not support macOS. EGCL still builds on Apple silicon,
but tests in `system.lisp` and `types.lisp` that passed in 0.3.0 now fail
there. Use 0.3.0 on a Mac.

### Fixes

- A program that ran fibers on several carriers could stop with a panic,
  or corrupt memory, when a carrier finished. It returned its allocation
  buffers after the main thread had already started to use the heap
  without a lock, or after a collection had moved the heap. All targets
  share this code. On a loaded 12-core AArch64 machine a race test failed
  in 78 of 96 runs before and in none after.
- `EXPT` with a float power is accurate to one unit in the last place.
  Integral powers, and powers of exact squares such as `(EXPT 4D0 1.5D0)`,
  are rounded once: `(EXPT 2 3D0)` is `8.0D0`, not `7.999999999999998D0`.
  A float power that is too large always signals
  `FLOATING-POINT-OVERFLOW` when that trap is enabled.
- A negative base with an integral float power gives an exact complex
  result: `(EXPT -2D0 3D0)` is `#C(-8.0D0 0.0D0)`. An integer power
  still gives a real.
- On AArch64 and s390x, forced T2 code (`--tier T2`) accepts `LENGTH` of
  a value that may be a list or a vector. The compiler stopped with an
  internal error. On s390x it also stopped where it had removed an
  unused result.
- `(format nil "~A" x)` and other literal control strings with a single
  `~A` or `~S` honour the pretty printer dispatch table and the starting
  column.

### Performance

- On x86-64, `FLOOR`, `TRUNCATE`, `MOD` and `REM` of a fixnum by a
  literal divisor from 2 to 2^30-1 compile to a multiply or a shift.
  `FLOOR` by 7 in a hot loop takes 1.2 ns instead of 37 ns.
- On x86-64, division of a fixnum by a positive fixnum variable is
  inline, with a 32-bit divide when both operands are small. Euclid's
  algorithm on small numbers runs 4.5 times faster.
- `LOGCOUNT` and `INTEGER-LENGTH` of fixnums are inline on x86-64, and
  `LOGBITP` and `ABS` of fixnums are inline on every target. In a hot
  x86-64 loop they are 9 to 15 times faster.
- On x86-64, `STRING=` and `EQUAL` with a literal string of up to 16
  Latin-1 characters compare whole words inline. Such a test takes
  5.4 ns instead of 39 ns in a hot loop.
- `MULTIPLE-VALUE-BIND` of an `IF` whose arms end in `VALUES` assigns the
  variables in each arm, without storing the values in memory. Taking
  the quotient and remainder of a fixnum by 10 is 3 times faster.
- `LOGNOT`, `LOGANDC1`, `LOGANDC2`, `LOGORC1`, `LOGORC2`, `LOGNAND`,
  `LOGNOR`, `SIGNUM`, `DPB` with a literal byte and `(EXPT 2 N)` are
  inline for fixnums. `EXPT` of 2 takes 1.2 ns instead of 210 ns in a
  hot loop, and `DPB` 0.9 ns instead of 149 ns.
- On x86-64, a tail call to a global function reuses the caller's stack
  frame. Functions that call each other run in constant stack space
  instead of failing after about 60,000 calls, and 2.5 times faster.
  Such a caller no longer appears in backtraces. Compile it with
  `(debug 2)` to keep it.
- A pure expression whose variables do not change in a loop is computed
  once per loop, at its first use, so its value and the time of any error
  stay the same. This covers arithmetic, numeric functions, character
  functions and the `LENGTH` of simple vectors and strings, in any
  combination and on every target. In a hot x86-64 loop a repeated
  `TRUNCATE` takes 1.3 ns instead of 3.4 ns, `ISQRT` 1.3 ns instead of
  93 ns and `LENGTH` of a string 1.1 ns instead of 5 ns.
  This also works through variables that the loop binds to copies or to
  other unchanged expressions, and for `MULTIPLE-VALUE-BIND`: a repeated
  `TRUNCATE` with two results takes 1.9 ns instead of 4.9 ns.
- `PRINC` of a character no longer rescans the current output line.
- T1 code on x86-64 loads small constants with 2 to 7 bytes instead of
  10.

### AArch64 Linux

- Hot functions move to T2 automatically on AArch64 Linux, in the REPL,
  scripts, FASLs and the library, including a loop that is already
  running. T2 specializes arithmetic, structure and slot access, array
  reads and stores, and calls to small functions on what T1 has seen, and
  returns to T1 when a guess is wrong. `make release` compiles the whole
  image with T2 there.
- Loops that sum, compare, scan or widen octets use NEON.
- Errors reach Lisp handlers as conditions, as on x86-64: a wrong number
  of arguments, a type error with its datum and expected type, an
  exhausted heap, and an exhausted stack on threads and fibers. Before,
  several of these ended the process.
- `egcl-ffi:make-callback` and `cffi:defcallback` work with scalar
  arguments and results.
- `egcl-ext:set-float-traps` works, and `DISASSEMBLE` lists AArch64 code.
- All 21,954 ANSI tests pass on AArch64 Linux.
- The experimental Grove collector runs on AArch64 Linux. Timber remains
  the default.

### s390x Linux

- Foreign callbacks work on s390x. `MAKE-CALLBACK` entries follow the
  zSeries ELF ABI, including singles and narrow integers passed on the
  stack.
- Running out of stack on s390x signals `STORAGE-CONDITION` in the main
  thread, native threads and fibers, as on x86-64, instead of ending
  the process.
- A call with the wrong number of arguments, and an error code still
  pending when a frame with handlers is left, become Lisp conditions on
  s390x. Handlers catch them in the caller's dynamic context.
- `DISASSEMBLE` lists s390x code with the same annotations as on x86-64.
- s390x Linux builds `egcl` natively with `make` when SBCL is installed
  or `EGCL_HOST_LISP` names another bootstrap Lisp.
- Loops on s390x run two to four times faster. They called the runtime
  on every iteration, in T1 and in T2.
- Hot REPL, FASL and library code moves to T2 automatically on s390x,
  including a loop that is already running. T2 specializes array reads
  on the array type it has seen.
- Declared double-float vector loops on s390x keep sums and products
  unboxed: a 4,097-element dot product allocates 16 bytes instead of
  about 262,000. Other float arithmetic is about 2.6 times faster.
- Type errors from `CHAR-CODE` and `CODE-CHAR` on s390x name the
  offending value.

### ppc64le Linux

- On ppc64le Linux, running out of stack signals `STORAGE-CONDITION`,
  on threads and fibers too, instead of ending the process. A wrong
  argument count, a type error from a runtime helper and an exhausted
  stack now reach Lisp handlers as conditions there, as on x86-64.
  Before, `handler-case` could not catch them, and EGCL stopped with
  "wrong argument count" or "storage exhausted". Foreign callbacks
  (`egcl-ffi:make-callback`, `cffi:defcallback`) now work on ppc64le
  too.
- The optimizing tiers run on ppc64le: `egcl --tier ssa`, `--tier
  allocated` and `--tier T2` compile through register-assigned and
  specialized T2 bodies that leave for the pinned T1 body on a failed
  guard, as on AArch64.
- `--profile`, `--tier osr` and `--tier auto` work on ppc64le with an
  installed SBCL. T1 counts entries, loops, branches, calls and operand
  types, and a running loop can enter optimized code and return to T1 when a guard
  fails. The REPL, `--load` and scripts still run in T1 there.
- On ppc64le, a type error from `CHAR-CODE`, `CODE-CHAR` or `LENGTH`
  carries its datum and expected type, and optimized comparisons,
  divisions and bit operations report theirs too. Before, handlers saw
  `NIL` or an `ARITHMETIC-ERROR`.
- `egcl-ext:set-float-traps` works on ppc64le. With a trap disabled,
  overflow, invalid operations and division by zero give infinities and
  NaNs instead of signalling, in T1 and in T2, as on x86-64.
- A ppc64le session can compile many more functions before it runs out
  of code space. Each one took 128 KiB with 64 KiB pages, so
  `STORAGE-CONDITION` came after about 14,000 of them. Now they share
  pages.
- T1 frames on ppc64le are compacted as on x86-64, so deep recursion
  needs less stack. READ handles about 12,300 nested lists in the
  default stack, up from about 2,700.

### Upgrading

- EGCL 0.3.1 cannot load compiled files or images made by 0.3.0.
  Compile your code again; ASDF does this for its cache. Saved
  executables carry their own runtime and still run.

## 0.3.0 (2026-12-27)

### macOS on Apple silicon

- EGCL builds and runs natively on Apple silicon Macs. `make build` and
  the test targets work there unchanged, and CI runs every suite on
  macOS 15. There is no macOS package yet, so build from source. This
  is a preview: macOS has the same gaps as AArch64 Linux. A call with
  the wrong number of arguments or an exhausted heap ends the process
  instead of signalling an error, there is no recovery from stack
  exhaustion, and `tests/known-failures/aarch64.txt` lists the tests
  that still fail.
- Sockets, `EGCL-SOCKETS` and usocket work on macOS. Fibers park on
  sockets and child processes through kqueue, as they park through
  epoll on Linux. Timed waits and sleeps use kevent and wake within
  about 2 ms. A plain 10 ms condition-variable wait on a GitHub macOS
  runner woke 20 to 30 ms late.
- `EGCL-FFI` follows Apple's arm64 call ABI, and an image can embed
  Mach-O dylibs and bundles and load them.
- A saved executable stays inside its code signature. EGCL signs it
  again with the hardened runtime, ad hoc or with the identity in
  `EGCL_CODESIGN_IDENTITY`. `codesign --verify --strict` accepts the
  result, so a Developer ID can sign and notarize it.
- `*FEATURES*` contains `:DARWIN` and `:BSD` instead of `:LINUX`, and
  `SOFTWARE-TYPE` returns `"Darwin"`.
- `egclctl` works on macOS. The diagnostics socket is a file in the
  user's private temporary directory, because macOS has no abstract
  socket namespace.

### Fibers

- Fibers cost much less when many of them wait. The skynet benchmark
  (one fiber spawns 10, down six levels, and each joins its children)
  ran 100,000 fibers in about 3.9 s instead of 10.6 s on one carrier,
  and in about 4.4 s instead of 19.3 s on four. `FIBER-JOIN` now wakes
  only when the joined fiber exits, not at every fiber's exit. Finished
  stacks are reused, and a new fiber takes 513 heap bytes instead of
  1,177. A parked fiber no longer holds allocation buffers, so many
  parked fibers no longer force collections.
- A consing loop in a fiber took 0.5 s instead of 6.3 s. The same loop
  takes 0.63 s on the main thread.
- On Windows, a fiber that reads or writes a pipe to a child process,
  or waits in `PROCESS-WAIT`, now parks. Before, it held its carrier,
  so the other fibers on that carrier stopped.

### Inspecting a running process

- Linux packages now include the read-only `egclctl` client and its
  `egclctl(1)` manual page. Start EGCL with `EGCL_DIAGNOSTICS=1`, then
  run `egclctl PID threads` as the same user to inspect threads, fibers
  and waits. See the [quick start](README.md#inspect-a-running-process-on-linux)
  and [runtime tools guide](docs/user/runtime-tools.md#read-a-live-support-report)
  for memory reports, counters and flight recordings.

### Compiler diagnostics

- EGCL now reports the mistakes its compiler can see, as SBCL does. Before,
  it reported only undefined variables, and without saying where. It
  reports a call with the wrong number of arguments and an undefined
  variable (`WARNING`), and a call to an undefined function, a variable that
  is never used or only assigned, and a variable declared `IGNORE` that is
  used (`STYLE-WARNING`). Each report names its definition and, for a file,
  shows the line with a caret under the mistake:

  ```text
  ; in DEFUN TOO-MANY, bad.lisp line 8, column 20:
  ;   8 | (defun too-many () (cons 1 2 3))
  ;     |                    ^
  ; caught WARNING:
  ;   CONS is called with 3 arguments, but it takes exactly 2 arguments.
  ```

  Undefined functions are reported at the end of the compilation unit, so
  a function defined later in the file or ASDF system is fine. Only code
  you wrote is reported, not what macros expand into, and a `DOTIMES`,
  `DOLIST` or `LOOP` variable the body ignores is not reported, as in
  SBCL. Handlers see each report as a condition of a new `EGCL-EXT` class,
  such as `egcl-ext:unused-variable-warning`, and can muffle it. Code with
  these mistakes now makes `COMPILE` and `COMPILE-FILE` return true for
  *warnings-p*. Compiling takes about 8% longer. Compiling Hunchentoot and
  its libraries gave two reports, both real faults. See
  [compiler diagnostics](docs/developer/diagnostics.md).

### Language and libraries

- An uninterned symbol is now one symbol across the top-level forms of a
  compiled file, as CLHS 3.2.4.4 requires. Before, a `DEFUN` of a
  `GENSYM` name loaded from a FASL defined a different symbol from the
  one a later form quoted, so the quoted one stayed undefined. This
  stopped misc-extensions' `GMAP`, and so fset, from loading (GitHub
  #1832). Loading the source was not affected.
- `CLASS-SLOTS` of a metaclass such as `STANDARD-CLASS` now lists the
  metaclass's own slots, and `SLOT-VALUE` on a class reads them, as in
  SBCL. Before, it returned `NIL`, so an inspector showed nothing for a
  class object. There is one slot for each AMOP class reader (name,
  superclasses, subclasses, precedence list, slots, default initargs,
  finalized-p and documentation), computed from the class. They cannot
  be written with `SLOT-VALUE`. A user metaclass's own slots follow them.
  `SLOT-VALUE` of a missing slot on a class now calls `SLOT-MISSING`, as
  for other objects, instead of signalling a `TYPE-ERROR`.
- `COMPUTE-CLASS-PRECEDENCE-LIST`, `CLASS-PROTOTYPE`,
  `CLASS-DEFAULT-INITARGS`, `CLASS-DIRECT-DEFAULT-INITARGS`,
  `SLOT-DEFINITION-INITFUNCTION` and `SLOT-DEFINITION-LOCATION` in
  `EGCL-MOP` are now generic functions, as AMOP makes them, so a library
  can define methods on them. Before, `DEFMETHOD` on one signalled an
  error.
- `egcl-thread:barrier` is SBCL's `sb-thread:barrier`: `(barrier (:write))`,
  `(:read)`, `(:memory)`, `(:compiler)` or `(:data-dependency)`, then any
  forms, whose values it returns. Libraries that publish data to other
  threads without a lock, such as fset, need it. See
  [concurrency](docs/developer/concurrency.md#atomics).
- The REPL colours its prompt, warnings, errors and debugger on a
  terminal. `NO_COLOR`, `--no-color` and `TERM=dumb` turn colour off,
  `FORCE_COLOR` turns it on elsewhere, and `egcl-ext:*repl-color*` sets
  it from Lisp. Only the 16 standard colours are used, so a light or
  dark terminal theme decides how they look.

### Faster code

- `FORMAT` with a literal control string that contains `~&` is compiled
  when the output goes to a private buffer. On Linux x86-64, writing
  20,000 lines took 6.80 ms instead of 67.41 ms and allocated 2.80 MB
  instead of 38.64 MB.
- `SEARCH` on simple strings with the default test first filters on the
  first character. Scanning the CL symbol names took 1.63 ms instead of
  4.25 ms.
- On Linux x86-64, a two-argument integer sum in a hot function that
  T2 cannot flatten compiles to a checked machine add. A loop of
  helper calls over array reads took 2.99 ms instead of 7.95 ms.
- Native AArch64 T2 code is smaller. Arithmetic writes its result
  directly instead of copying an input first, and `+`, `-` and
  `LOGAND` with a suitable constant use AArch64 immediate operands
  instead of loading the constant into a register.
- On AArch64 cores such as Neoverse N1 and later, whose `CTR_EL0`
  reports that the cache loops are not needed, installing new code
  skips them, as the Linux kernel does.

### Building

- T2 compilation no longer fails with a distribution SBCL whose default
  heap is small, such as Ubuntu 24.04's 1GB build. EGCL now asks the
  cross-compiler's SBCL for an 8GB heap, which only reserves address
  space.

### Upgrading

- EGCL 0.3.0 cannot load compiled files or images made by 0.2.0.
  Compile your code again; ASDF does this for its cache. Saved
  executables carry their own runtime and still run.

## 0.2.0 (2026-12-25)

### Fibers for network servers

- A fiber that waits on a socket now gives its carrier back, so the
  other fibers on that carrier keep running. Accept, read, write,
  connect, name lookups, UDP, `WAIT-FOR-INPUT`, reads and writes of a
  child's pipes and `PROCESS-WAIT` all park. The design follows
  OpenJDK's virtual threads: an epoll poller on Linux, and a pool of up
  to 16 workers for calls such as `getaddrinfo` that have no
  nonblocking form. `CANCEL-FIBER`, `INTERRUPT-THREAD`, timeouts and
  closing the socket each wake a waiting fiber, and a race test checks
  that none of them loses a wakeup or a byte.
- Plain threads park the same way while other threads run. Before, a
  thread blocked in a socket call held a lock that every other thread
  needed, which serialized all socket I/O and could hang a
  thread-per-connection server.
- `%SOCKET-WAIT-FOR-ANY` waits for any of a list of sockets with one
  park. A fiber waiting on 200 idle sockets noticed the one that became
  ready in 2–3 ms, so a library such as usocket can wait for several
  sockets at once instead of polling each in turn.
- The fiber scheduler keeps a run queue and a deadline queue per
  carrier instead of scanning every fiber. With 1,000 fibers on four
  carriers, yielding took 0.52 s instead of 6.18 s, and contended mutex
  increments 0.65 s instead of 54.6 s.
- A loopback echo benchmark (64-byte messages, 1,000 connections) went
  from 1.75k to 9.0k round trips per second with threads and runs at
  14.9k with fibers on four carriers.

### Windows

- `EGCL-SOCKETS`, and usocket on top of it, work on Windows. Before,
  Windows had no sockets at all. Error kinds are the same as on Linux;
  the errno numbers are Winsock's.
- Fibers park on Windows sockets too. The poller follows OpenJDK's
  Windows poller and the wepoll library: readiness polls through the
  AFD driver and a completion port. Unlike OpenJDK, a writer wakes as
  soon as the socket can take more data, instead of retrying after a
  sleep.
- `EGCL-EXT:LAUNCH-PROGRAM`, the `PROCESS-*` functions,
  `EGCL-EXT:RUN-PROGRAM` and UIOP's `LAUNCH-PROGRAM` and `RUN-PROGRAM`
  work on Windows. A string command runs through `cmd.exe` exactly as
  typed. `PROCESS-KILL` ends the process, and its status then reports
  the signal, as on Unix. A fiber that reads or writes a child's pipe,
  or waits for a child to end, still blocks its carrier on Windows.
- `(make-random-state t)` and `EGCL-EXT:OS-RANDOM-BYTES` work on
  Windows. They read `/dev/urandom`, which Windows does not have; the
  runtime now asks the operating system directly on every platform.
- A process that a signal ends now has status 2^32 plus the signal,
  instead of 256 plus the signal, because Windows exit codes use all
  32 bits. `PROCESS-WAIT` and `PROCESS-STATUS` answer as before.

### Android

- EGCL runs inside Android apps again. The new `egcl-target-android`
  package (.deb and .rpm) holds the NativeActivity runtime for arm64-v8a
  and x86_64, with the same runtime API 4 that `egcl-apk`, its
  templates and existing apps already use. On the Android 14 x86_64
  emulator an example app draws, takes touches and survives leaving and
  returning. The arm64-v8a runtime has not yet run on a device.

### Debugging

- An error at the interactive REPL now stops in a debugger before the
  stack unwinds. You can list and select frames on any thread or parked
  fiber, see their arguments and their lexical and dynamic bindings,
  and see which tier (T1 or T2) each frame runs in.
- In code compiled with `(debug 3)` you can set breakpoints on source
  lines, step into, over and out of calls, and retry a selected frame.
  Source lines survive `COMPILE-FILE`.
- With `EGCL_GDB_JIT=1`, GDB sees compiled Lisp functions with their
  names, source lines, variables and stack frames on Linux.

### Language and libraries

- `DEFPACKAGE` accepts `:LOCAL-NICKNAMES`, and EGCL-EXT has the usual
  functions to query and change package-local nicknames. They work in
  source, compiled files and saved images, and UIOP uses them.
- Arrays of signed and unsigned integers, fixnums and single floats are
  stored packed, as `(signed-byte 16)` arrays already were.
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
- A `LABELS` function that calls itself in tail position after `=` or
  `/=` no longer runs out of stack after a few million calls.
- Two threads making the first call to the same generic function at
  once could fail inside CLOS. This is fixed.
- A backtrace requested from an interrupt handler or a foreign callback
  no longer hangs.

### Foreign calls, Java and Python

- Foreign calls take about 40% less time per integer argument, so
  `egcl-ffi:foreign-call` with a pointer and two integers costs 1.9 us
  rather than 3.4 us on x86-64. Packed vectors are passed to C without
  copying when their storage cannot move, also across callbacks.
- The Java and Python bridges load through EGCL-FFI and make one foreign
  call per request. `egcl-ext:bridge-request` and the CLI's
  `EGCL_JVM_BRIDGE` and `EGCL_PYTHON_BRIDGE` variables are gone. As
  with any foreign library, Lisp can no longer set environment
  variables once a bridge has loaded its library.
- Java calls with doubles or overloaded methods take about half as
  long. `java:define-call` checks its receiver inside the call, and
  `java:call` finds public methods a class inherits from a
  package-private class, such as `StringBuilder.length`.
- `egcl-python` loads again: `py:call-method` no longer collides with
  `cl:call-method`. It finds libpython and the virtual environment's
  `sys.path` from `python3` or `EGCL_PYTHON`, needs no Python headers,
  and its shim is optional. `py:call` and `py:call-method` take Python
  keyword arguments, and integers of any size and `bytes` pass by
  value. `(py:call "math.sqrt" x)` no longer searches for a module named
  `math.sqrt` on every call. Very cheap Python calls are slower than
  before.
- The event recorder logs each foreign call as a `foreign` event with
  its duration.

### Faster code

- Long-running loops in scripts run with `--load` or `--eval` switch to
  the optimizing T2 compiler while they run, on Linux x86-64.
- Floating-point code is much faster on Linux x86-64. Square roots use
  the hardware instruction (a 20-million-iteration loop: 14.8 s to
  1.0 s). Double-float arithmetic avoids the general numeric path
  (0.97 s to 0.37 s). Short-lived double floats no longer force a
  collection every 64 KiB (294 collections to 5 in one script).
  Squares, truncation, comparisons and `INTEGER-LENGTH` are faster too.
- Bit-vector access, `READ`, reading decimal floats and `MAKE-INSTANCE`
  are faster. A 20-million-element sieve takes 0.32 s instead of
  0.68 s.

### Faster loading and file I/O

- Compiled files load several times faster. On Linux x86-64 a file of
  4,096 small functions loads in about 68 ms, against about 350 ms
  before.
- Writing an octet slice or another sequence to a file makes one write
  call instead of one per element: 64 KiB took 32 us instead of 131 ms.
  `READ-SEQUENCE` into an adjustable or displaced octet vector reads in
  bulk: 256 KiB took 12 us instead of 51 ms.

### Other Linux targets

- On s390x, ppc64le and AArch64 Linux, native execution is fixed and
  fibers work. Foreign callbacks and recovery from stack exhaustion are
  still x86-64 only.

### Upgrading

- EGCL 0.2.0 cannot load compiled files or images made by 0.1.1.
  Compile your code again; ASDF does this for its cache. Saved
  executables carry their own runtime and still run.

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
[manual](docs/user/manual.md) before switching.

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
  Latin-1 character. The [readtable preference](docs/developer/representation.md)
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
  [results and reproduction commands](docs/user/ansi.md).
- Linux x86-64 is the self-hosting target. The Linux AArch64, ppc64le
  and s390x builds are tested under QEMU. AArch64 and ppc64le use T1.
  See [Linux packages](packaging/linux/README.md).
- The [Windows x64 preview](packaging/windows/README.md) includes a native
  executable and per-user installer. Windows and Linux use separate FASLs.
- Use trusted source, FASLs and images.

## Earlier releases

See the [legacy changelog through 0.0.11](https://github.com/atgreen/evergreen/blob/v0.0.11/CHANGELOG.md).
