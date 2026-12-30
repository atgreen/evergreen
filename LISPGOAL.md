# One Evergreen compiler, three standalone Lisps

```text
/goal Read LISPGOAL.md and follow it on eg-lisp. Build standalone Evergreen
Common Lisp, Evergreen Scheme and Evergreen Clojure on one native compiler
and runtime. Protect EGCL throughout. Start with a reproducible baseline,
then get real Scheme and Clojure source through Core. Keep going through
the acceptance tests and clean builds. Explain every step ELI18, celebrate
verified victories with banners and icons, and commit and push each small
tested improvement to eg-lisp. Leave main alone.
```

## What a user gets

Build three executables from one checkout. Each starts its own REPL,
runs source files, prints values in its own syntax and reports errors with
the source name and location. A user can copy any one executable to a
compatible machine and use it without the others, a source tree, SBCL,
a JVM, a separate compiler service or a loose image file.

| Executable | Language | First release target |
| --- | --- | --- |
| `egcl` | Evergreen Common Lisp | Preserve the existing ANSI implementation, bootstrap and applications |
| `egscm` | Evergreen Scheme | R7RS-small, including proper tail recursion and first-class continuations |
| `egclj` | Evergreen Clojure | A documented native dialect with persistent data, functions, macros and concurrency |

Start on native Linux x86-64. Preserve existing EGCL ports. Keep shared
interfaces portable. Cross-language calls in one image, Java interop and
running arbitrary JVM libraries are outside this goal. Publish an honest
compatibility matrix for each new language.

## How to work

Read [AGENTS.md](AGENTS.md). Inspect the checkout, upstream and current
changes. Resume the existing `eg-lisp` branch and preserve other people's
work. If only the remote branch exists, track it. Create the branch from
verified upstream main only on a fresh start where neither exists.
Use this goal's branch and completion criteria. Other goal files describe
independent projects.

Run `bd ready` and `bd prime`. Look up the Core exploration, the Scheme
tail-call probe and the Clojure persistence probe by title or by local IDs
`eg2-3jk7`, `eg2-siqx` and `eg2-2lnm`. Verify their identity before reuse.
Track work continuously in Beads. Claim the current issue, file discoveries
as they arise, connect blockers, record evidence and close verified work.
Sync to the matching project. A previous checkout had different local and
remote Beads identities (`eg2-p2n9`). If that recurs, preserve local work,
report it and continue independent engineering. Never overwrite an unrelated
tracker to get a clean sync.

**Explain it like I'm 18, every step of the way.** Assume a curious
programmer who can read code and hasn't built a compiler. Before each step,
say what the user will gain, what you're changing and how you'll know it
worked. Define technical terms on first use. Afterwards, show a tiny program
or a measurement, explain the result, name any uncertainty and say what
comes next. When a test fails, give the expected and actual behavior and
the next experiment. During longer work, send short progress notes at
natural checkpoints. Keep the explanations in the conversation.

**Celebrate real wins.** Use a compact banner with an icon whenever a new
capability passes its check. Use 🌱 for a first working example, 🧪 for a
regression caught, 🌲 for a milestone and 🏆 for the verified finish. For
example, after the corresponding test passes, a progress message could read

```text
🌱 ━━━ SCHEME RUNS ITS FIRST CLOSURE ━━━
((lambda (x) ((lambda (y) (+ x y)) 2)) 40)  ⇒  42
The inner function found x in the surrounding function. Next we'll
return that inner function, collect garbage and call it again.
```

**Commit and push frequently.** Split work into small changes with
independent tests. Reproduce a failure before fixing it. Run the relevant
checks, inspect the staged diff and commit each coherent passing change.
Push it immediately to `origin` on `eg-lisp` and verify the remote SHA.
Set tracking on the first push. Use the repository's commit trailers,
name the bead and state what ran and what remains unverified. Report the
short SHA and push status with the win. Split large milestones into several
such checkpoints. Keep generated files and unrelated edits out of commits.
If the remote advances, inspect and reconcile safely, then retest. Never
force-push, merge to main, open a PR or publish a release under this goal.

## Where the languages meet

Keep writing the compiler in Common Lisp. SBCL can host the bootstrap.
The implementation language does not dictate what source programs mean.

- Each frontend owns reading, expansion, binding, evaluation order,
  truth, literal identities, error semantics and source locations. Lower
  resolved programs directly to Evergreen Core, the intermediate operations
  consumed by the native compilers. Keep each language's library and
  startup code separate.
- Start with [Core operations](compiler/core.lisp) and the `core-function`
  record in [front.lisp](compiler/front.lisp). Trace `emit-core-t1` for
  the fast baseline compiler and `build-assigned-machine` for the optimizing
  T2 compiler. Extract only what a second frontend actually needs. Permit
  CL-specific operations to coexist with the shared subset.
- Share native code generation, profiling, optimization, fallback from T2
  to T1, the [calling convention](docs/developer/abi.md), tagged values,
  allocation, garbage collection (GC), threads, fibers and code installation.
  Keep [the ABI schema](abi/schema.sexp) authoritative. Preserve GC maps
  that identify live references when objects move.
- Inspect [cold image assembly](compiler/bootstrap/build-cold.sh). Separate
  compiler support from application startup. Measure the dependencies
  bundled into each executable. Keep the EGCL build working at every
  checkpoint.

Prove the common path with compiler traces and tests. Reject designs that
fork the backends, translate user programs into CL source, shell out to
another language, interpret the program instead of compiling it, or start
the EGCL REPL behind a different executable name.

## Build in this order

Work through the milestones autonomously. Each demonstration establishes
one capability. Continue until the complete exit criteria hold. At each
restart read this file, inspect the branch log and open beads, reproduce
the last passing check and continue from the first missing result.

### 1. Establish the baseline and prove the boundary

Record the starting SHA, hardware, toolchain and build flags. Run
`make`, `make test`, `make test-selfhost` and the available ANSI tests.
Record failures, skips and unavailable prerequisites separately. Measure
cold startup, executable size, allocation and warmed execution on repeatable
EGCL workloads using the [validation guide](docs/developer/validation.md).
Keep inputs, checksums and run conditions for the final comparison.

Turn the earlier experiment into a repository test. Follow
[the Core fixtures](tests/targets/core-ops.lisp) and
[the native runner](runtime/examples/core_ops.rs). Compile each case in
T1 and assigned T2. Compare results to these independent expectations.

| Language | False branch | True branch |
| --- | --- | --- |
| Common Lisp | `nil` | `0` |
| Scheme | `#f` | `'()`, `0` |
| Clojure | `nil`, `false` | `[]`, `0` |

That's nine cases and eighteen native results. Distinct placeholder objects
are fine for this first test. Repeat all nine through the real readers with
real values as each frontend lands. Keep the machine operation that compares
a value with NIL separate from each language's decision about truth.

### 2. Get Scheme through the whole compiler

Read a Scheme file into syntax with source positions. Resolve lexical
bindings in one namespace and lower literals, variables, `if`, `lambda`,
application, definitions and arithmetic into Core. Build `egscm` early.
Run this file and verify it prints `42` followed by a newline.

```scheme
(import (scheme base) (scheme write))
(define (make-adder x) (lambda (y) (+ x y)))
(define add40 (make-adder 40))
(write (if '() (add40 2) 0))
(newline)
```

Force a moving collection after the outer function returns and before
calling the closure. A closure remembers the surrounding variables it
needs. Verify that two adders retain different captures and that two
closures sharing a mutable variable observe each other's updates.
Check wrong arity, unbound names and a malformed form at the REPL, then
evaluate a valid form in the same session.

### 3. Make Scheme's control flow reliable

A tail call hands the final result back to the caller directly. Scheme
programs use this to loop indefinitely. Read `frame-replacing-calls`
and the ABI's stack argument rules. Ordinary native jumps cover only some
cases. Provide a bounded-space fallback for the others, including indirect
calls and `apply`. Preserve GC roots and opportunities to pause for GC.

Run mutual recursion through closures alternating one and seven arguments.
Argument seven crosses the x86-64 register limit. Compare stack high-water
marks and live memory after GC for ten thousand and ten million calls.
Require bounded growth, identical answers and no lost captures on a small
stack under T1, T2 and automatic tiering. Include a non-tail control to
show that the stack measurement detects growth.

Implement `call/cc`, which lets a program save where to resume. Invoke the
same saved continuation multiple times after its original call returns,
across GC and tier changes. Check exact `dynamic-wind` entry and exit order,
exceptions and multiple values. Document the lifetime and rooting of saved
state. Exercise EGCL unwinding and dynamic bindings after shared changes.

### 4. Bring up Clojure while the boundary is still easy to change

Build `egclj` with a reader for native forms, lexical bindings, functions,
conditionals, namespaces, Vars and a small collection library. Run this
source and require `[40 42 :ok]` with the original vector intact.

```clojure
(let [a [40] b (assoc a 0 (+ 2 (nth a 0)))]
  (println [(nth a 0) (nth b 0) (if [] :ok :bad)]))
```

Keep both versions alive across moving GC. Check updates at internal
tree boundaries, hash collisions, equal keys and retained old versions
against an independent reference. Measure allocation as collections grow
to detect copying the entire collection on every update.

Lower `loop/recur` to a checked back edge with a GC poll. Test parallel
rebinding, wrong argument counts and rejection outside tail position.
A ten-million-step loop must run in bounded stack space. Exercise closures
capturing per-iteration bindings. Compare portable cases against a pinned
reference Clojure on a test host.

### 5. Finish both language surfaces

Keep a tested feature matrix with links to programs, expected behavior
and any differences. Use independent suites plus small regressions for
each bug. Record suite versions, licenses, commands, counts and exclusions.

- **Scheme.** Cover the required R7RS-small syntax and libraries. Include
  hygienic `syntax-rules` with shadowing and ellipses, library imports,
  numeric exactness, pairs, strings, vectors, bytevectors, records,
  parameters, promises, ports and file I/O. Test macro capture, cyclic
  data and error recovery. Identify optional features separately. Compare
  specified results with a reference Scheme. Allow the choices the standard
  leaves open.
- **Clojure.** Support symbols, keywords, quoting, syntax quote, unquote,
  macros, destructuring, multi-arity and variadic functions, namespaces,
  dynamic Vars, persistent lists, vectors, maps and sets, sequence operations,
  laziness, metadata, value equality, hashing, protocols, records, exceptions,
  atoms, refs with transactions, agents and futures. Test concurrent updates,
  retries, binding isolation and failure propagation. Document the supported
  core API and native host differences. Give useful diagnostics for
  unavailable Java facilities.
- **All three.** Run a shared workload such as word frequency over the
  same UTF-8 file in idiomatic source for each language. Verify sorted
  results against a separate oracle. Add a Scheme macro and continuation
  example and a Clojure concurrent aggregation example. Ship runnable
  examples and a short build, REPL and debugging guide per executable.

## Definition of done

Provide one documented clean build command and one automated acceptance
command for all three languages. Wire them into CI. Finish only when the
following evidence is reproducible from a fresh checkout of `eg-lisp`.

1. Test each binary alone outside the build tree, with an empty home,
   no toolchain on PATH and only documented system libraries. Exercise
   the REPL, file input, command-line arguments, exit codes and diagnostics.
   Compile a new function interactively and call it in the next form.
2. For each language show the same source function entering T1, becoming
   hot, reaching T2 and recovering correctly after a failed type assumption.
   A side effect must happen exactly once. Verify live captures, source
   locations and return values across GC and recovery. Include a trace
   proving that both tiers and the runtime came from the common sources.
3. Pass the language checks above. Rerun EGCL's baseline suites,
   `make test-all`, `make test-golden` and the relevant Rust and target tests.
   Require no new EGCL failures or unexplained skips. Compare startup,
   throughput, allocation and size to baseline. Investigate and fix
   reproducible regressions. Explain any necessary golden changes.
4. Publish the verification report on the branch with exact revisions,
   commands, results and limitations. Reconcile the beads, check the
   working tree and verify the pushed tip. Report what remains untested.
   If blocked, describe the reproducible failure and continue any
   independent work. Reserve the final 🏆 banner for all three working
   standalone implementations.
