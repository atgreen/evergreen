# Introspection, profiling and debugging

Maintain one immutable registry entry per code version with address ranges, definition ID, package and symbol identity, source and macro origins, lexical scopes, inline tree, local location ranges, entry layout, tier, dependencies, safepoints and unwind rows. Register baseline templates, adapters, FASL code, optimized versions and transition stubs. Retain until frames, fibers, compiler jobs, debugger views and queued samples release ownership. Address reuse requires generation-aware attribution.

## Native listings in the preview

The Linux x86-64 CLI supports `--disassemble` with either `--script`
or `--eval`. It installs the unit and reads the selected function's
RX bytes without invoking the function or its runtime initializers.
Normal compile-time macro expansion still runs. The listing uses the
Evergreen iced-x86 decoder and NASM formatter. Return PCs, polls, OSR
entries and resume sites come from that version's verified maps.
When a library adds a wrapper, `--entry` still selects the source body.

```sh
target/release/egcl --disassemble --entry add --script tests/preview/sum.lisp
target/release/egcl --tier allocated --disassemble --script tests/preview/sum.lisp
```

On the cross-compiler host load `lisp/disasm-a64.lisp` and call
`(egcl-disasm:list-a64 (a64-unit-text unit) (a64-unit-maps unit))`
from EGCL.XC. The first argument can also be a raw vector of AArch64
code bytes. The optional third argument selects the output stream.
`decode-a64` returns the mnemonic and operands, a branch target offset
when available, and a recognition flag. Unknown words print as `.inst`.
For saved bytes run
`sbcl --script compiler/disassemble-a64.lisp FILE.text FILE.maps`.
Omit the second filename for code without metadata. The AArch64 suite
uses this command on a relocated pair of installed T2 and T1 bodies.
These are compiler and CLI tools. The running Lisp image still needs
CL:DISASSEMBLE and live AArch64 version lookup.

## Naming and DWARF

Use [DWARF 5](https://dwarfstd.org/doc/DWARF5.pdf) compilation units with provisional private language code 0xe702. There is no Common Lisp entry in the [DWARF 5 language table](https://dwarfstd.org/languages.html). Emit a DW_TAG_subprogram per concrete body. DW_AT_name carries a readable Lisp name such as MY-PKG::FOO. DW_AT_linkage_name names a unique ELF function such as eg2_d42_t1_v3. Keep the runtime definition ID unique across loads. Emit an additional readable ELF alias when unambiguous. GDB 18.1 resolved the linkage name but missed the display name alone in the minimal fixture. The alias allowed `break 'MY-PKG::FOO'` on both static targets. Use explicit version names for ambiguity and a helper to track current or all bodies through redefinition.

Preserve case and escape package and symbol components independently. Distinguish setters, lexical functions, methods, lambdas and uninterned names by structured IDs. A symbol object is a tagged runtime value, separate from a function name. Describe tagged words with a named 64-bit type. Use DW_TAG_variable and DW_TAG_formal_parameter with register or frame location lists. A GDB helper reads the versioned layout to decode tags, symbol name, package and global cells and consults the selected fiber for dynamic values. Never evaluate Lisp or dereference stale heap addresses during a moving collection. Report unavailable or optimized-out locations explicitly.

Generate line tables, ranges, lexical blocks, inline call sites and CFI through prologues, epilogues and transitions. Keep precise GC maps separate. Use the [GDB JIT interface](https://sourceware.org/gdb/current/onlinedocs/gdb.html/JIT-Interface.html) with a version-one __jit_debug_descriptor and retained __jit_debug_register_code notification hook. Serialize linked-list changes, register an in-memory target ELF with final addresses before execution and unregister before freeing its bytes. Preserve late attach. Batch by installation unit. [Transient compiler code](fasl.md) keeps mandatory registry metadata but may defer GDB symbol registration while debugging is disabled. Measure symbol generation and registration costs separately.

## Runtime tools

Expose Lisp operations for describing a function and its versions, disassembling by source form, walking physical and inline frames, inspecting live lexical and dynamic bindings, selecting workers and parked fibers, listing handlers and restarts and stepping at mapped forms. Pause a fiber through the scheduler before inspecting it. Walk parked stacks from saved cursors. A GDB helper presents fibers separately from OS threads. High-debug policy retains extra homes and source stops. Support condition debugger entry without losing the signaling context.

Use preallocated per-worker sample rings. Capture time, worker, fiber, PC, code generation and bounded physical PCs at sample time. Never allocate, lock, signal Lisp conditions or follow moving objects in asynchronous capture. Do not assume prebuilt Rust std has frame pointers. Use frame-pointer builds through std for full-chain profiling or capture bounded registers and stack bytes for offline DWARF or Windows unwind. Stop at unknown frames and mark truncation. Verify a known call chain through std on each build. Mark transitions and dropped records. Symbolize later against retained metadata and expand inline frames. Expose inclusive and exclusive CPU time, allocations, GC pauses, blocked time and tier events separately. Keep statistical profiling independent of PGO. Export symbolized folded stacks and a Linux perf map for the active code set.

Require native GDB attach before and after registration, source breakpoints, mixed Rust/Lisp backtraces, tagged locals, old and new definitions, parked fiber inspection, inline recovery and retirement. Verify DWARF with LLVM and compare profiler attribution to known loops across promotion. Static tests in tests/targets do not exercise live JIT registration.
