# Mandatory backend parity

Start with x86-64 and AArch64, both 64-bit little endian. Linux supports both and Windows supports x86-64. Begin the smallest call proof on x86-64. Require both at R3. See the [release stages](compiler.md). Do not accept a backend that implements only baseline compilation. Common core uses abstract roles, typed locations, effects, control edges and symbolic fixups. A backend supplies register masks, parallel moves, instruction templates, branch expansion, relocation validation, prologue and epilogue, CFI, stack switching, publication barriers and cache maintenance.

| Role | x86-64 | AArch64 |
|---|---|---|
| Six arguments | RDI RSI RDX R8 R9 R10 | X0–X5 |
| Count in and out | RCX | X6 |
| Tagged callable | RAX | X7 |
| Primary, second, third | RAX RDX R8 | X0 X1 X2 |
| Normal / transfer | CF clear / set | X8 = 0 / 1 |
| Execution | R15 | X28 |
| Transition pointer | R11 | X9 |
| Additional caller-saved | RBX R12–R14 | X19–X27 |
| Frame, stack, return | RBP, RSP, pushed PC | X29, SP, X30 |
| Host adapter | System V AMD64 or Windows x64 | AAPCS64 |

On Arm use X10–X15 as additional volatile temporaries. Reserve X16–X17 for veneers and leave X18 untouched. Treat vector registers and flags as volatile in the private ABI. Lisp has no allocatable callee-saved registers. Host bridges save all host-preserved state, including required SIMD lanes. Use BL or BLR, branch on X8 immediately after return and preserve X8 through tail forwarding. Save X29 and X30 as a pair at SP minus 16 and set X29 to that address before allocating locals. Argument seven starts at incoming SP. After the prologue both targets have old FP at FP+0, return PC at FP+8 and argument seven at FP+16. Stack alignment is 16 at calls. Use the same prefix and root ownership rules on both.

The AArch64 target suite also compiles fixed-arity Core functions with
`compiler/assigned-arm64.lisp` and links them to a freestanding harness.
It exercises a named call with seven arguments, three return registers,
failure propagation, and arithmetic across a branch with zero, one and
three allocatable registers. The harness supplies a static callable and
execution record. These bodies cannot collect or enter Rust.

A second harness, `tests/targets/moving.rs`, links the release runtime
for the native GNU target when running directly on GNU/Linux AArch64.
SSH, emulated and full cross-target runs require the additional
`aarch64-unknown-linux-musl` Rust target.
The [A64 writer](../../compiler/a64.lisp) compiles literal instruction
templates into Lisp field writes when the cross-compiler loads. During
T1 and T2 emission it writes little-endian instruction words, binds
labels, checks displacement ranges and resolves local branches after
the last paired body. The returned A64-UNIT holds two octet vectors.
A64-UNIT-TEXT contains code and A64-UNIT-MAPS contains the records
formerly extracted from an ELF `.egcl` section. Its little-endian words
give magic, target, five ABI versions, definition, revision, arity
and canonical home count. The runtime loader still owns external
relocations and publication.

Run `tests/targets/run.sh --arm-direct` to exercise only the moving
runtime, including feedback compilation and disassembly of installed
code. This path disables compiler listings for both tiers and needs
no external assembler, Clang or objcopy. Rust embeds the handwritten
entry adapter with constants from the generated `abi.inc`. Direct
GNU/Linux AArch64 runs use the host linker. Static cross builds use
rust-lld.

The freestanding harness uses Clang for static linkage. For installable
units the tests enable *A64-LISTING*, assemble that optional listing
with Clang and compare both sections to the direct output. The loader
receives the Lisp vectors. An independent [decoder](../../lisp/disasm-a64.lisp)
reads their bytes and emits a second listing with PC and map comments.
The suite rejects unknown instructions and checks the reassembled
listing against every code byte, including the profile feedback units.

For fixed entries the arity word is the argument count. For optional
and rest entries bits 0–15 count positional homes plus one tagged
count home, bits 16–30 hold the minimum plus one, and bit 31 indicates
rest capture. X6 supplies the actual count. Save it untagged at SP and
initialize every tagged home before any poll. Above 256 arguments,
read overflow positions from the packed vector. The noncollecting
rest helper takes a temporary copy of X0–X5, the overflow address,
the count and the number of positional parameters. The loader checks
the entire sequence, including restoration of SP after that call.

Inline recovery still requires fixed arity.
Inline units follow the header with one kind 7 triple per pinned T1
body, outermost first. The first word packs the arity in the high 16
bits and canonical home count in the low 16 bits. The last word gives
the definition ID. Each subsequent triple gives a unit-relative byte
offset, kind and payload.
Kind 0 starts a body with its tagged word count. Kind 1 names a linkage
slot. Kind 2 requests a revocation word. Kinds 3 and 4 mark managed return
and poll PCs. A body requesting revocation must check the word after
each kind 4 poll, including nursery refill. The loader checks that the
ADRP and load immediately follow the status test and all root reloads
at the join with the disabled path. Kind 5 marks a return that captures
a result packet.
The loader checks the transfer branch and distinguishes capture from
a primary or forwarded result. Kind 6 records the original Core site
before a T1 arithmetic operation or register-only named call. Kinds
8 and 9 load a guard slot and its expected callable by definition ID.
Kinds 10 and 11 specify the parent call site for a primary or packet
consumer. Kind 12 names the innermost before-site. These last three
patch ADRP/ADD pairs targeting pinned T1 code through X16. The loader
checks the original slot, consumer, argument count, child FP stride
and final stack adjustment before publishing the unit.

Kind 26 resolves a linkage slot for FUNCTION and stores the tagged
callable from X7 into a mapped home. A computed call reloads X7,
checks the callable tag and resolves symbol designators on the cold
path using X8 and X9 as scratch. The loader verifies the home bounds,
the symbol layout and linkage loads, both error paths and the branch
back to the original entry load before accepting BLR X9.
Both computed and named dispatch use the same kind 3 or 5 return map.

For APPLY and MULTIPLE-VALUE-CALL, packing can poll between batches
of 256 values while the source packets and initialized vector prefix
are traced. After the noncollecting combine helper returns, load X6
with the count, copy stack arguments or place the packed vector at SP,
then load X0–X5 and dispatch without polling. Restore SP from X29 and
the frame size after a normal return. Transfer handling discards the
outgoing area before any local landing. The [callback probes](../../tests/targets/callable.rs)
exercise both tier directions and check that a caller root moves during
rest binding in the callee.

Direct T2 exits and their paired T1 labels carry matching records.
Kind 21 means entry after argument setup (operation zero). Kinds 22,
23 and 24 name a Core operation before execution, after a call and
after a poll respectively. The loader decodes each outgoing B and
checks its unit-relative destination against the unique T1 label for
that operation and phase. Multiple optimized copies can share a label.
Immediately before B, restore SP from X29 using the canonical T1 frame
size. Ranged entries also move the raw count from old SP to new SP
through X9. Regenerate earlier paired units that lack these records.

Paired OSR units use kinds 13, 14 and 15 for the assigned loop header,
its import stub and the canonical checkpoint return PC. Each payload
names the same Core operation. The initial kind 15 checkpoint uses
operation zero to record caller packet depth. For a recursive pair,
the loader can resolve one explicitly selected empty linkage slot to
the canonical body after both bodies are ready. Later changes to the
slot follow ordinary invalidation. The loader verifies each checkpoint as a
poll, compares packet depths, decodes the SP adjustment and checks every
import from a canonical home to an allowed register or fresh spill. The
final branch must return to the matching header. The harness imports
either loop of a nested DOTIMES, forces guard misses across 128 repeated
entries and checks that collection relocates saved values. On x86-64
hosts this runs under QEMU. Physical Arm validation is still required.

Kind 16 names a pinned symbol root by pool index. Patch the page
displacement in ADRP X9 and the scaled word offset in LDR X0,[X9].
Kinds 10–12 and 17–20 use unscaled byte offsets for ADD. The T1 and T2
bodies share one symbol pool so keyword identity survives OSR during
argument scanning. The Lisp front end owns duplicate precedence,
supplied-p variables and the rules for unknown keys.

Standalone T1 templates in detailed profiling mode use kind 17 for
binary branch outcomes, 18 for completed counted loops, 19 for resolved
callable versions and 20 for arithmetic tag pairs. Relocate
ADRP/ADD through X17 to a writable, non-executable 64-byte record keyed
by definition, revision, operation and profile kind. Reinstalling the
same revision shares these records. Validate the increment sequence and
the forward BL to the appropriate sampling stub before publishing the
records. The noncollecting leaf preserves the argument registers,
count, resolved callable in X7 and branch result in W15. The caller's
return address is already saved in the T1 frame. The call sampler runs
between loading X7 and fetching its entry. The loader derives the saved
return address from the actual BLR. Dynamic tokens claim one of four
bins with LDXR/STXR. Further distinct observations increment the overflow
count. Both targets use the same [profile format](tiering.md).

The Arm harness trains a caller and leaf, then rebinds the callee across
six revisions. The host Lisp optimizer reads both numeric batches. It
emits the inline candidate selected from the first batch and checks that
the second makes the site too diffuse to inline. A fresh Arm process
installs that candidate against the original T1 bodies and tests guard
failure after a visible special-variable update.

The runtime checks the frame prologue and initialization, derives expected
records from instruction sequences, verifies maps, patches ADRP/LDR pairs,
cleans data and invalidates instruction caches, then seals and publishes
the text. This bootstrap path trusts the compiler and assumes one mutator.
The execution tests use the shared Rust arithmetic helper, GC and stack
walker. The native CLI remains x86-64 only.

Check immediate ranges and branch reach after final layout. Use reserved veneers or fail installation before publication. Validate paired Arm page and low-offset relocations together. Seal text RX, perform target-required instruction cache synchronization across executing cores and publish the entry with release ordering. Use acquire reads for independent metadata and the narrowly scoped dependent path below for generated Arm calls. Reject CPU feature mismatches. Test far branches, negative offsets, stale code after replacement, relocation at alternate bases and precise interrupted prologue unwinding.

Run `tests/targets/run.sh` with Clang, rustc and both Linux GNU Rust targets installed, Rust's bundled linker, GDB, LLVM tools and QEMU user mode for the non-host target. Freestanding assembly probes test the first overflow slot, result registers, transfer indicator and a Rust call back into assembly on the same stack. They do not construct Lisp objects or implement unwinding. Run full native tests and performance gates on real machines for each ISA. Emulation is for correctness smoke tests only.

## Native Linux checks

See the [AArch64 Linux comparison](aarch64-linux.md) for a recorded
baseline and the double-vector allocation measurements.

Use a matching glibc build of the ASDF-enabled REPL at
`target/release/egcl`. The socket tests also use
`target/release/egcl-bootstrap` and `build/compiler.cold`. If you built
elsewhere, copy all three files and the complete `tests` directory,
including `.expected` files. Run these checks from the repository root
on the target with a C compiler and Python 3.
Leave `EGCL` and `QEMU_LD_PREFIX` unset so the socket suite also runs
its native checks.

```bash
set -e
uname -m
getconf PAGESIZE
for suite in scalars aggregates embedded callbacks; do
    python3 "tests/ffi/$suite.py"
done
python3 tests/sockets/sockets.py
bash tests/ports/run.sh
for suite in allocation atomic-places backtraces basic concurrency fiber-roots \
             interrupts library profiler terminate; do
    actual=$(timeout 90 target/release/egcl --no-init \
        --load "tests/threads/$suite.lisp" --eval '(uiop:quit)')
    diff -u "tests/threads/$suite.expected" <(printf '%s\n' "$actual")
done
```

Include a 64 KiB page kernel on Power or Arm. The runtime must keep
writable counters and executable text on separate kernel pages.
The fiber test forces collections while other stacks hold live objects.

This is a subset of the release checks. The callback suite reports a
skip outside Linux x86-64, AArch64, s390x and ppc64le. The full
`tests/threads/run.sh` also tests stack exhaustion in
`call-on-worker.lisp` and `stack-exhaustion.lisp`. On Linux AArch64
a fault at the frame-saving STP returns through X30. A fault in a
linked frame without dynamic records uses the saved X29 and X30.
Both paths set X8 to transfer status so the caller can unwind and
signal STORAGE-CONDITION. A fiber carries its own stack guard state
when it yields and resumes.

### Checking differences from the AArch64 SBCL reference

Run `tests/library/run.sh` on the target first and keep its full log.
The test compares two implementations. To isolate a difference, repeat
the failing cases from the same checkout on Linux x86-64, with the
reference SBCL running locally and the same Evergreen executable still
running on the AArch64 machine. In the example below set `ARM_HOST` to
the SSH destination and adjust the path to the remote checkout.

```bash
set -eu
export ARM_HOST
wrapper=$(mktemp)
trap 'rm -f -- "$wrapper"' EXIT
cat >"$wrapper" <<'SH'
#!/usr/bin/env bash
set -eu
[[ $# == 2 && $1 == --no-sysinit && $2 == --no-userinit ]]
exec ssh -o BatchMode=yes -- "$ARM_HOST" '
  set -eu
  binary=$HOME/work/evergreen/target/release/egcl
  work=$(mktemp -d)
  trap "rm -rf -- \"$work\"" EXIT
  cd "$work"
  "$binary" --no-sysinit --no-userinit'
SH
chmod +x "$wrapper"
EGCL="$wrapper" tests/library/run.sh \
    tests/library/{double-loops,file-binary-elements,float-powers,floats,printer}.lisp
```

Record both SBCL versions and the results of both comparisons. On
cfarm31, Debian SBCL 2.6.4 reported no enabled floating-point traps,
signaled internal errors printing integers and reported stream errors
on the mixed-width binary sequence cases. AArch64 Evergreen matched
x86-64 SBCL 2.6.11 on all five files. This comparison cannot distinguish
SBCL version differences from host differences. Keep the native failures
visible until the local comparison passes.

## WebAssembly (experimental)

EGCL runs on `wasm64-unknown-unknown`, in a browser worker or in Node. It
needs 64-bit memory: Chrome 133, Firefox 134, Safari 27.3 or Node 24, or
later. Nobody has tested Safari. Every function is compiled code, as on the
other targets. Build it on a host that SBCL supports, with a nightly Rust
that has `rust-src`:

```bash
runtime/wasm/build.sh
node runtime/wasm/egcl.mjs target/wasm64-unknown-unknown/release/egcl
```

The build also makes a page in `build/wasm64/web`. Copy it to any static
server that uses HTTPS, or try it on localhost.

### Calling convention

[`runtime/src/code/wasm.rs`](../../runtime/src/code/wasm.rs) defines it.
These rules let the stack walker, root maps and poll handler run without
change:

- Lisp frames live in linear memory and keep the native shape. The caller
  stores the return PC and its FP below its SP.
- WebAssembly hides real return addresses, so a return PC is a number. A
  body's octets are in the code window, where nothing executes them. Its
  call sites and polls are offsets in them.
- The entry in a callable is an index in the function table.
- The primary value is the WebAssembly result. The count, the next two
  values and the transfer status are in the execution record. Test the
  status after every call.
- A value that lives across a call or a poll must be in a home.
  Helpers do not collect, so they need no extra rules.

An object's text is its least and greatest argument counts, then one
function body. The loader fills 5-octet LEB128 fields with window offsets.
`Window::install_module` puts all new bodies in one module and asks the
host to compile it. `compiler/wasm.lisp` turns labels and branches in any
direction into nested blocks and loops.

### Recursion

The engine's stack is small and no page can enlarge it. A body whose frame
does not fit in the current segment suspends. It saves its arguments, sets
the status to 2 and returns, and so does every caller, leaving its frame in
linear memory. The entry loop in `wasm.rs` calls the body again on an empty
engine stack, and later resumes each caller at its call site. An argument
count of -1 asks for that, so a normal call pays nothing. The Lisp stack is
256 MiB. When it is full, Lisp signals `STORAGE-CONDITION`.

### T2

[`assigned-wasm64.lisp`](../../compiler/assigned-wasm64.lisp) uses the shared
SSA passes and register assignment. Its registers are WebAssembly locals, and
the engine allocates the machine's own. The T1 templates emit most operations.
They ask where each home's value is and find it in a local.

WebAssembly cannot jump from one function into another, so a T2 body carries a
plain T1 copy of its operations in the same frame. A failed guard stores the
live values in their homes and branches to the copy of its own operation. A
loop limit that is not a fixnum also goes there, because the shared range
analysis assumes one after the test. Bodies with `CATCH`, `BLOCK`, `TAGBODY` or
`UNWIND-PROTECT` landings stay in T1. There is no OSR and no inlining, so a
loop that is already running stays in T1 until its function is called again.

No second thread can compile. Instead, T1 counts calls and loop trips in the
execution record. Every 4,093 of them, the runtime takes a sample of the body
that is running. At 16 samples it calls `PROMOTE-WASM64`, nested at the next
poll or at a suspended call, where every root is known. The old callable then
enters the new body.

T2 adds, subtracts and multiplies two doubles inline, in functions with a
constant that may be a double. The runtime boxes each result. Zeros, subnormals,
infinities and NaNs go to the arithmetic helper, which also raises the traps.

Lisp waits while it compiles T2, so bodies of more than 1,000 Core operations
stay in T1.

`EGCL_AUTO_T2=off` keeps everything in T1. `EGCL_AUTO_T2=eager` compiles every
new function as T2 at once, which is how to test it with the usual suites.

### Threads

There is one native thread, so threads and fibers are tasks that take turns
([`team/tasks.rs`](../../runtime/src/code/team/tasks.rs)). The rest of the
scheduler is the shared one, with a single queue. The carrier of a fiber is
only what Lisp sees.

Nothing can switch the engine's stack. A task gives way at a poll, which
returns 1 with the status 2, as a suspended call does. Every frame returns and
stays in linear memory. Each poll is a resume point like a call site, so the
entry loop can later call the body again, and the poll then returns 0.

The main thread never gives way like that. It runs the others above itself
until its own wait ends. So does a task with runtime or JavaScript frames
below its Lisp, such as one in a handler that the runtime called.

T1 calls and loop trips look at the clock every 4,093, and T2 loops every
65,536. After 5 ms a task gives way if another can run. Fibers have small
stacks, so their hot functions wait for a larger one to be compiled as T2.

### Memory

`host.mjs` makes the memory, with the largest maximum that the engine allows:
16 GiB in V8 and Firefox, and 4 GiB in WebKit. Without a maximum, Firefox copies
all of it to grow, which touches every reserved page. Most of the memory in use
at the prompt is only reserved.

A session reserves about 4.5 GiB, or 3 GiB when the maximum is 4 GiB, because
each heap then reserves 256 MiB for old conses instead of 1 GiB.
`runtime/tests/wasm/small-memory.mjs` gives Node the lower maximum.

### Host

[`host.mjs`](../../runtime/wasm/host.mjs) has the imports in module `egcl`.
[`node.mjs`](../../runtime/wasm/node.mjs) and
[`web/files.mjs`](../../runtime/wasm/web/files.mjs) supply files, streams
and arguments for Node and for a page. On this target `crate::host`
replaces `std::fs`, `std::io`, `std::env` and `std::process`.

A page runs EGCL in a worker, which blocks while Lisp waits for input or
sleeps. The two share memory, so the page needs the headers for
cross-origin isolation. The service worker in `web/isolate.js` adds them
where a static server cannot. Interrupts use the same memory. Compiled
loops look for one every 65,536 iterations, and so does every slow poll.
A computation with neither loops nor allocation cannot be interrupted, as
on other targets. Files outside `/tmp` persist in the browser.

### JavaScript

[`lisp/javascript.lisp`](../../lisp/javascript.lisp) is the `EGCL-JS` package,
which the [user guide](../user/browser.md#call-javascript) describes. Foreign
operation 28 passes one string to `runtime/wasm/javascript.mjs` and returns
another. JavaScript calls Lisp through the export `egcl_enter_javascript`, which
runs the callback dispatcher nested, as a C callback does.

### Limits

Sockets, child processes, the profiler and C calls signal errors.
`DISASSEMBLE` has no listing. Run time is real time.

### Tests

```bash
runtime/tests/wasm/run.sh
EGCL=./egcl-wasm tests/library/run.sh
python3 tests/ansi.py --egcl ./egcl-wasm
node runtime/tests/wasm/browser.mjs build/wasm64/web chrome /usr/bin/google-chrome
```

The first line runs the Rust tests and compares T1 with T2 on random
functions. `egcl-wasm` stands for a script that runs the `node` command above.
The last line needs `puppeteer-core`.

`EGCL_GC_STRESS=1` collects at every poll, which makes a whole REPL too slow to
use. The random functions in `run.sh` always run that way.
[`bench/wasm/tiers.sh`](../../bench/wasm/tiers.sh) times T1 and T2.

## Distribution matrix

Each Linux ISA has a dynamic glibc build (Rust target suffix unknown-linux-gnu) and a fully static musl build (unknown-linux-musl). Require no PT_INTERP or DT_NEEDED entries in static binaries, including delivered applications. Run in an empty runtime filesystem with only explicit application resources. Static refers to host dependencies. Template generation and OSR still need executable memory. Use [registered foreign symbols](../user/ffi.md) for standalone builds. Dynamic glibc builds support the system loader. Include OS, object format, host ABI, linkage capabilities and architecture in the artifact compatibility key. Rebuild for a different target.

Windows x86-64 ships at R4. Keep private Lisp roles and use a [Windows x64 adapter](https://learn.microsoft.com/en-us/cpp/build/x64-calling-convention) at every host boundary. Respect RCX/RDX/R8/R9 argument positions, XMM arguments, caller-provided 32-byte home space, 16-byte alignment, stack probes, preserved RDI/RSI and nonvolatile SIMD state. Use LLP64 foreign types. Emit PE/COFF tooling records and compatible prologues with unwind metadata. Register generated ranges via [RtlAddFunctionTable](https://learn.microsoft.com/en-us/windows/win32/api/winnt/nf-winnt-rtladdfunctiontable) and retain through retirement. Use writable allocation, [VirtualProtect](https://learn.microsoft.com/en-us/windows/win32/api/memoryapi/nf-memoryapi-virtualprotect) and FlushInstructionCache before publication. Honor platform control-flow protection. Do not unwind host exceptions through Lisp.

Use OS-supported Windows fiber stack bookkeeping and guard handling. Test thread-local state, callback pinning and migration. Native CI must cover Windows path and Unicode handling, DLLs, callbacks, worker shutdown, stack walking, debugger registration, FASL relocation, both tiers and live transitions. The first cross-build probe uses MinGW. Wine is a smoke check only. Keep common source and scope records independent of ELF so Windows tools can consume them.

Run `tests/platform/run.sh` on the Linux x86-64 build host for OS thread and linkage checks. It requires the Rust GNU and musl targets, Zig for Arm GNU linking, QEMU user mode, MinGW and readelf. Set ARM_GNU_SYSROOT to an AArch64 glibc runtime for execution. Set RUN_WINE=1 for the Windows run. Missing foreign runtimes give compile-only results and cannot pass release validation.

## Publication and epilogues

Separate data dependency from [cross-core instruction visibility](https://developer.arm.com/community/arm-community-blogs/b/architectures-and-processors-blog/posts/caches-self-modifying-code-working-with-threads). For fresh Arm code, finish relocations and perform platform cache maintenance over all touched lines, equivalent where required to DC CVAU, DSB ISH, IC IVAU, DSB ISH, ISB on the writer. Seal pages RX. Before making code reachable, require a successful registered Linux [PRIVATE_EXPEDITED_SYNC_CORE](https://man7.org/linux/man-pages/man2/membarrier.2.html) operation or a coordinated handshake with ISB on each executing worker and an epoch check with ISB before late attachment or native reentry. Batch by installation. If neither succeeds, do not publish. Test immediate execution from other cores and address reuse on physical Arm.

Publish initialized callable slots and entries with release stores. Only the generated, aligned, address-dependent slot → entry path can use plain LDR then LDUR. Keep the dependency intact. Independent data such as literal pools or metadata needs its own happens-before edge via the installation handshake or explicit acquire. If the fast path cannot establish this, require the acquire variant. Never patch live instructions in place. Cache synchronization alone is not reclamation.

Follow the [Windows x64 epilogue rules](https://learn.microsoft.com/en-us/cpp/build/prolog-and-epilog). Establish carry before LEA RSP,[RBP], POP RBP, RET. Both Linux x86-64 and Windows probes use this sequence. tests/targets/run.sh checks the COFF frame records. On Windows run RtlVirtualUnwind from every epilogue instruction and both return paths before accepting the backend.

## First independently linked calls

Run `tests/targets/run.sh` to exercise Rust → host adapter → Lisp caller →
Lisp callee on both Linux targets. The fixture passes tagged 1 through 7.
The callee destroys the overflow slot and a caller-live register. The caller
recovers 3 from a stack spill and adds it to 7. Rust checks all five results
(10, 6, 1, 6, 5), including both scratch words. A zero-argument invocation
propagates a transfer with a sentinel pending field and leaves the destination
untouched.

These bootstrap adapters require a noncollecting body, a checked stack
budget, an already valid count, at least six initialized argument words
and sufficient scratch capacity. The caller owns a four-word output buffer.
Only the count and supplied prefix are meaningful on success. Scratch must
be consumed immediately. The adapters do not yet install a GC transition,
guard stack growth or handle foreign floating-point environments.
