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
| `egs` | Evergreen Scheme | R7RS-small, including proper tail recursion and first-class continuations |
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
