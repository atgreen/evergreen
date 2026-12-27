# Evergreen features worth carrying forward

See [the implementation plans](extensions.md) for proposed interfaces, dependencies and acceptance tests.

Source review of sibling checkout evergreen at c0926876a9811675b1a02722547c18692b59b303. Paths below are relative to that checkout. These are implementation and documentation findings, not fresh Evergreen test results. Use the pinned ports in docs/library-forks.md as compatibility fixtures. A port's existence does not imply complete support.

## Decisions that affect early designs

| Capability and evidence | eg2 decision and acceptance example |
|---|---|
| MOP, custom metaclasses and callable instances. lib/boot.lisp near 5488 and crates/egcl/tests/egcl_mop_cli.rs | Expose class, slot and method metaobjects. Give a callable instance the public entry prefix. Track class layout, effective method and dispatch-function versions in SSA dependencies. Test closer-mop with a method changed while a fiber is parked, redefinition of a live instance and custom slot access. |
| Weak hash tables and finalizers. crates/egcl/tests/spec_cli_acceptance.rs and string_table_reclaim_cli.rs | Define weak-key, weak-value, key-and-value and key-or-value liveness before finalizing object scanning. Trace conditional reachability to a fixed point for weak-key maps. Process weak references and finalization after strong tracing and before reclaim. Queue callbacks for normal Lisp execution outside GC locks. Cover cycles, minor collection with old weak owners, cancellation, resurrection and at-most-once delivery with trivial-garbage. |
| Atomic places and synchronization. lib/boot.lisp near 6136 and docs/egcl-lisp-api.md | Give CAS and atomic updates their own effectful core operations. Preserve evaluation order, memory ordering and card marking on successful pointer updates. Test relocation and concurrent publication through atomics and bordeaux-threads. Distinguish native-thread ownership from fiber ownership. |
| Package-local nicknames and Gray streams. lib/boot.lisp near 4836 and 6082 | Use local nicknames in the target reader and preserve them across images. A package-name cache must include current package and revision. Define extensible stream operations for character, binary, bulk and positioning paths. Exercise ASDF/UIOP, trivial-gray-streams and chipz. |
| Saved worlds, standalone executables, assets and tree shaking. docs/manual/user/how-to/save-executable.md and crates/egcl/tests/shake_cli.rs | Distinguish native FASLs from whole images. Give the linker an explicit reachability graph for code, literals, inline dependencies, macro helpers, callback exports, methods, restore hooks and embedded resources. Permit declared dynamic roots for reflective lookup. Compare saved and shaken application results from clean processes. Keep baseline and core IR for every surviving optimizable function. |
| FFI and embedding. lib/boot.lisp near 5184 and docs/embedding.md | Keep host process ownership explicit. Test exit, cleanup, attached threads, callback roots and library reopening. Preserve the [CFFI backend contract](../user/ffi.md). Evergreen labels the embedded root and iOS scaffolding unverified. Treat these as design inputs. |

## Ecosystem and deployment experiments

* **Fiber-aware I/O.** Evergreen's README documents parking established TCP reads and writes but blocking connect, accept and DNS. Plan cancellable waits, readiness, deadlines and a bounded blocking service. Test usocket and subprocess pipes with many fibers on one worker. Include readiness racing close and cancellation.
* **Interactive development.** docs/library-forks.md records Swank and Slynk backends. Select one early as a consumer of the inspection API. Test compile-region, package selection, source location, live redefinition, interrupt, restart and stepping through inlined calls. Preserve macro expansion origins and cross-reference IDs in native FASLs.
* **Packaging.** docs/cross-compilation.md and the README describe QEMU and Wine distribution workflows. Keep architecture, byte order, OS ABI and executable-memory policy explicit. The Linux static build's optional custom ELF loading in Evergreen has limits. Start with registered symbols in eg2. Evaluate standalone delivery, resource embedding and build reproducibility before committing to another loader.
* **Optional integrations.** Evergreen documents Java, opt-in CPython and Android application tooling. Reserve host lifecycle and foreign-thread protocols now. Evaluate adapters separately. Other candidates include Linux RISC-V, ppc64le and big-endian s390x, and Apple Silicon macOS. Validate target byte order, FFI classification and executable-memory restrictions before promising ports.

Keep these independent of the tiny compiler experiment. The concrete implementation issues and their ordering live in Beads.
