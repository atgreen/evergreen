// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Copy a run of Lisp frames into heap objects and put it back later.
//!
//! A language frontend that keeps its continuations on the native stack
//! uses this for a continuation that is entered after its frames have
//! returned. Frames hold absolute stack addresses, so a copy only ever
//! goes back to the addresses it came from. The collector does not trace
//! the copied bytes. Capture stores the tagged values of every root slot
//! in an ordinary vector, and reinstatement writes them back.
//!
//! The native ports put the frames back with a stub that returns into
//! them, as the capturing wrapper's own epilogue would.
//! WebAssembly keeps Lisp frames in linear memory in the same shape, but
//! its engine hides the frames that say where each body was. There the
//! helper only prepares the copy and marks the execution as suspended.
//! Every body then returns to the entry loop in wasm.rs, as for any
//! suspension, and the loop writes the frames back and resumes the
//! innermost one at its call site with the value.
//!
//! A segment is a simple-vector:
//!
//! ```text
//! 0 LO       lowest address copied: the wrapper frame's saved FP
//! 1 HI       one past the highest address copied
//! 2 TOP      where the capturing frame's caller begins
//! 3 BYTES    octet vector holding [LO, HI)
//! 4 DEPTH    saved-packet depth at capture
//! 5 BELOW    saved-packet depth below the copied frames
//! 6 N        root count, then N pairs of (offset, value)
//!   M        CATCH count, then M groups of (owner, depth, landing, tag)
//!   K        code count, then the K callables whose bodies the frames
//!            return into, so a full collection keeps that code
//! ```
//!
//! Addresses are stored as the words themselves. They are even, so Lisp
//! sees them as fixnums.
use super::control::Chain;
use super::packets::Packets;
use super::{Execution, PollContext, allocation_result};
use crate::heap::ConsSpace;
use crate::walk::Boundary;

// Refusals, as fixnums. Lisp reports them and keeps the continuation
// usable for an escape.
const UNSUPPORTED: usize = 1 << 1;
const NO_CALLER: usize = 2 << 1;
const NOT_REACHED: usize = 3 << 1;
const DYNAMIC_STATE: usize = 4 << 1;
const PACKETS: usize = 5 << 1;
const MALFORMED: usize = 6 << 1;
const MOVED: usize = 7 << 1;
const STORAGE: usize = 8 << 1;

// A run of frames longer than this is a runaway recursion, not a
// continuation worth keeping.
const LIMIT: usize = 64 << 20;

/// Whether this target can put a run of frames back.
const SUPPORTED: bool = cfg!(any(
    all(any(target_os = "linux", windows), target_arch = "x86_64"),
    all(any(target_os = "linux", target_os = "android", target_os = "macos"), target_arch = "aarch64"),
    all(target_os = "linux", any(target_arch = "s390x", target_arch = "powerpc64")),
    target_family = "wasm"
));

/// The wrapper frame that called this helper, and its caller's frame and
/// return PC.
unsafe fn caller(exec: &mut Execution) -> Option<(usize, usize, usize)> {
    let wrapper = std::mem::take(&mut exec.helper_fp);
    if wrapper == 0 || exec.parallel {
        return None;
    }
    let (fp, pc) = unsafe { (*(wrapper as *const usize), *((wrapper + 8) as *const usize)) };
    (fp != exec.host_fp).then_some((wrapper, fp, pc))
}

/// The saved-packet depth, for the base of a capture.
pub(super) unsafe fn packet_depth(exec: &mut Execution) -> usize {
    unsafe { &*exec.packets.cast::<Packets>() }.depth() << 1
}

/// Where the frames called by the wrapper's caller end: that caller's
/// stack pointer at each of its calls.
pub(super) unsafe fn mark(exec: &mut Execution) -> usize {
    let Some((_, fp, pc)) = (unsafe { caller(exec) }) else {
        return exec.nil;
    };
    let ctx = unsafe { &*exec.context.cast::<PollContext>() };
    let size = crate::walk::sorted_lookup(&ctx.registry, pc)
        .or_else(|| ctx.helpers.as_deref().and_then(|a| a.lookup(pc)))
        .or_else(|| ctx.live.as_ref().and_then(|l| l.lookup(pc)))
        .map(|range| range.metadata.frame.size as usize);
    match size {
        Some(size) => fp - size,
        None => exec.nil,
    }
}

/// Copy the frames from the wrapper's caller up to the address LIMIT.
/// BELOW is the saved-packet depth those frames started from.
pub(super) unsafe fn capture(exec: &mut Execution, limit: usize, below: usize) -> usize {
    if !SUPPORTED {
        return UNSUPPORTED;
    }
    let Some((lo, fp, pc)) = (unsafe { caller(exec) }) else {
        return NO_CALLER;
    };
    if limit & 15 != 0 || limit <= lo || limit - lo > LIMIT {
        return MALFORMED;
    }
    let ctx = unsafe { &*exec.context.cast::<PollContext>() };
    let registry = ctx
        .registry
        .iter()
        .copied()
        .chain(ctx.helpers.iter().flat_map(|a| a.ranges()))
        .chain(ctx.live.iter().flat_map(super::live::Live::ranges));
    // A return address is never the first byte of its body, but it can be
    // the first byte of the next one. Search for the byte before it, or
    // the walker scans every body in the image for that frame.
    let lookup = |pc: usize| {
        let inside = pc.wrapping_sub(1);
        crate::walk::sorted_lookup(&ctx.registry, inside)
            .or_else(|| ctx.helpers.as_deref().and_then(|a| a.lookup(inside)))
            .or_else(|| ctx.live.as_ref().and_then(|l| l.lookup(inside)))
    };
    let boundary = Boundary {
        prev: std::ptr::null(),
        fp,
        pc,
        host_fp: exec.host_fp,
        at_call: true,
    };
    SCRATCH.with_borrow_mut(|scratch| {
        let Scratch { roots, pcs, catches, words } = scratch;
        roots.clear();
        pcs.clear();
        pcs.push(pc);
        let (mut top, mut reached) = (0, false);
        let walked = unsafe {
            crate::walk::frames_until(
                &boundary,
                registry,
                lookup,
                |_, pc| pcs.push(pc),
                |slot| roots.push(slot.addr()),
                |end| {
                    if top == 0 {
                        top = end;
                    }
                    reached = end == limit;
                    end >= limit
                },
            )
        };
        if walked.is_err() || !reached {
            return NOT_REACHED;
        }
        let chain = unsafe { &*exec.chain.cast::<Chain>() };
        if !chain.catches_in(lo, limit, catches) {
            return DYNAMIC_STATE;
        }
        // A suspended call that keeps every result reserves an empty packet.
        // Those can be reserved again. A packet holding values cannot.
        let packets = unsafe { &*exec.packets.cast::<Packets>() };
        if below & 1 != 0 {
            return MALFORMED;
        }
        let (depth, below) = (packets.depth(), below >> 1);
        if !packets.empty_above(below) || catches.iter().any(|c| c[1] < below || c[1] > depth) {
            return PACKETS;
        }
        let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
        let Some(bytes) = heap.objects.octets(limit - lo, 0) else {
            return STORAGE;
        };
        let Some(image) = heap.objects.octet_slice_mut(bytes) else {
            return STORAGE;
        };
        // SAFETY: [lo, limit) is live stack of this thread below the helper's
        // own caller chain, validated frame by frame above.
        image.copy_from_slice(unsafe { std::slice::from_raw_parts(lo as *const u8, limit - lo) });
        words.clear();
        words.extend([lo, limit, top, bytes, depth << 1, below << 1, roots.len() << 1]);
        for &slot in roots.iter() {
            // SAFETY: the walker reported this slot of a suspended frame.
            words.extend([(slot - lo) << 1, unsafe { *(slot as *const usize) }]);
        }
        words.push(catches.len() << 1);
        for &[owner, saved, landing, tag] in catches.iter() {
            words.extend([owner, saved << 1, landing << 1, tag]);
        }
        // The last frame returns into the caller of the limit as well. That
        // frame is live whenever these are put back.
        let count = words.len();
        words.push(0);
        for &pc in pcs.iter() {
            let code = ctx.helpers.as_deref().and_then(|arena| arena.callable_at(pc));
            if let Some(code) = code.filter(|code| words.len() == count + 1 || words.last() != Some(code)) {
                words.push(code);
            }
        }
        words[count] = (words.len() - count - 1) << 1;
        let result = heap.objects.vector(words.iter().copied());
        allocation_result(exec, result, heap.objects.due())
    })
}

// Capture runs for every call/cc. Its working lists keep their storage
// between calls.
#[derive(Default)]
struct Scratch {
    roots: Vec<usize>,
    pcs: Vec<usize>,
    catches: Vec<[usize; 4]>,
    words: Vec<usize>,
}

thread_local! {
    static SCRATCH: std::cell::RefCell<Scratch> = std::cell::RefCell::default();
}

struct Plan {
    // (source, destination, length) for the stub.
    copies: Vec<[usize; 3]>,
    catches: Vec<[usize; 4]>,
    lo: usize,
    // Saved-packet depth the innermost frame expects.
    depth: usize,
}

/// Check SEGMENTS, innermost first, against the live stack and write the
/// current root values into their images.
unsafe fn plan(exec: &mut Execution, segments: usize, limit: usize) -> Result<Plan, usize> {
    let heap = unsafe { &mut *exec.heap.cast::<ConsSpace>() };
    let current = unsafe { &*exec.packets.cast::<Packets>() }.depth();
    let list: Vec<usize> = heap.objects.vector_elements(segments).ok_or(MALFORMED)?.collect();
    let mut plan = Plan { copies: Vec::new(), catches: Vec::new(), lo: 0, depth: 0 };
    // Each outer segment starts from the depth the next inner one saw.
    let mut expected = None;
    // Each outer segment was captured with its innermost frame still
    // running. The next inner segment holds that frame as it was later,
    // so an outer segment contributes only what lies above FROM.
    let mut from = 0;
    for (index, &segment) in list.iter().enumerate() {
        let words: Vec<usize> = heap.objects.vector_elements(segment).ok_or(MALFORMED)?.collect();
        let &[lo, hi, top, bytes, saved, below, count, ..] = words.as_slice() else {
            return Err(MALFORMED);
        };
        let count = count >> 1;
        let records = 7 + 2 * count;
        let catches = *words.get(records).ok_or(MALFORMED)? >> 1;
        let code = records + 1 + 4 * catches;
        let kept = *words.get(code).ok_or(MALFORMED)? >> 1;
        if words.len() != code + 1 + kept || (lo | hi) & 15 != 0 || lo >= hi {
            return Err(MALFORMED);
        }
        let (saved, below) = (saved >> 1, below >> 1);
        if index == 0 {
            plan.depth = saved;
        } else if expected != Some(saved) {
            return Err(PACKETS);
        }
        expected = Some(below);
        // The inner capture stopped where this segment's capturing
        // frame ends.
        let start = if index == 0 { lo } else { from };
        if index != 0 && start != top {
            return Err(MALFORMED);
        }
        // An outer segment whose capturing frame was called straight
        // from the base has nothing left to contribute.
        if start < lo || start > hi {
            return Err(MALFORMED);
        }
        let image = heap.objects.octet_slice_mut(bytes).ok_or(MALFORMED)?;
        if image.len() != hi - lo {
            return Err(MALFORMED);
        }
        for pair in words[7..records].chunks_exact(2) {
            let offset = pair[0] >> 1;
            let slot = image.get_mut(offset..offset + 8).ok_or(MALFORMED)?;
            slot.copy_from_slice(&pair[1].to_ne_bytes());
        }
        if index == 0 {
            plan.lo = lo;
        }
        if start < hi {
            plan.copies.push([image.as_ptr().addr() + (start - lo), start, hi - start]);
        }
        // Outermost first within a segment, and inner segments are later
        // records. Collect inner to outer, then reverse once.
        for group in words[records + 1..code].chunks_exact(4).rev() {
            if group[0] >= start {
                plan.catches.push([group[0], group[1] >> 1, group[2] >> 1, group[3]]);
            }
        }
        from = hi;
    }
    if list.is_empty() || from != limit {
        return Err(MOVED);
    }
    // The outermost segment started from the depth this call sees.
    if expected != Some(current) {
        return Err(PACKETS);
    }
    plan.catches.reverse();
    Ok(plan)
}

/// Put SEGMENTS back and return VALUE from the wrapper that captured the
/// innermost one. LIMIT is the caller's current mark. Returns only to
/// refuse.
pub(super) unsafe fn reinstate(exec: &mut Execution, segments: usize, limit: usize, value: usize) -> usize {
    if !SUPPORTED {
        return UNSUPPORTED;
    }
    if unsafe { caller(exec) }.is_none() || exec.pending != 0 {
        return NO_CALLER;
    }
    // The entry loop that resumes the frames is the innermost one. It can
    // only resume frames of its own entry, which lie below its host FP.
    #[cfg(target_family = "wasm")]
    if limit >= exec.host_fp {
        return NO_CALLER;
    }
    // Nothing between this call and the frames being replaced may own a
    // dynamic record. Lisp unwinds to its base before asking.
    if !unsafe { &*exec.chain.cast::<Chain>() }.clear_below(limit) {
        return DYNAMIC_STATE;
    }
    let plan = match unsafe { plan(exec, segments, limit) } {
        Ok(plan) => plan,
        Err(code) => return code,
    };
    if !unsafe { &mut *exec.packets.cast::<Packets>() }.restore_empty(plan.depth) {
        return STORAGE;
    }
    let chain = unsafe { &mut *exec.chain.cast::<Chain>() };
    for catch in &plan.catches {
        if !chain.restore_catch(*catch) {
            return STORAGE;
        }
    }
    let Plan { copies, catches, lo, .. } = plan;
    drop(catches);
    // The copies overwrite this frame. Leak the short list: nothing on
    // the stack can own it once the stub starts.
    #[cfg(any(
        all(any(target_os = "linux", windows), target_arch = "x86_64"),
        all(any(target_os = "linux", target_os = "android", target_os = "macos"), target_arch = "aarch64"),
        all(target_os = "linux", any(target_arch = "s390x", target_arch = "powerpc64"))
    ))]
    unsafe {
        let copies = copies.leak();
        resume(exec, copies.as_ptr(), copies.len(), lo, value)
    }
    // Nothing allocates between here and the entry loop: each body sees
    // the status and returns. So the sources in the heap stay where they
    // are, and VALUE needs no root.
    #[cfg(target_family = "wasm")]
    {
        RESTORE.set(Some((copies, lo, value)));
        exec.lisp_status = super::wasm::SUSPENDED;
        0
    }
    #[cfg(not(any(
        all(any(target_os = "linux", windows), target_arch = "x86_64"),
        all(any(target_os = "linux", target_os = "android", target_os = "macos"), target_arch = "aarch64"),
        all(target_os = "linux", any(target_arch = "s390x", target_arch = "powerpc64")),
        target_family = "wasm"
    )))]
    {
        let _ = (copies, lo, value);
        UNSUPPORTED
    }
}

// X0 exec, X1 copies, X2 count, X3 the innermost LO, X4 the value. As
// the x86-64 stub: move below everything that will be written, copy, then
// return from the capturing wrapper as its epilogue would. A normal
// one-value return has the value in X0, the count in X6 and a zero
// status in X8. X28 holds the execution.
#[cfg(all(any(target_os = "linux", target_os = "android", target_os = "macos"), target_arch = "aarch64"))]
#[unsafe(naked)]
unsafe extern "C" fn resume(
    _exec: *mut Execution,
    _copies: *const [usize; 3],
    _count: usize,
    _lo: usize,
    _value: usize,
) -> ! {
    core::arch::naked_asm!(
        "mov x28,x0",
        "mov x9,x3",
        "mov x10,x4",
        "sub x11,x3,#4096",
        "mov x12,sp",
        "cmp x11,x12",
        "csel x11,x11,x12,lo",
        "and x11,x11,#-16",
        "mov sp,x11",
        "2:",
        "cbz x2,5f",
        "ldp x13,x14,[x1]",
        "ldr x15,[x1,#16]",
        "3:",
        "cbz x15,4f",
        "ldrb w16,[x13],#1",
        "strb w16,[x14],#1",
        "sub x15,x15,#1",
        "b 3b",
        "4:",
        "add x1,x1,#24",
        "sub x2,x2,#1",
        "b 2b",
        "5:",
        "mov sp,x9",
        "ldp x29,x30,[sp],#16",
        "mov x0,x10",
        "mov x6,#1",
        "mov x8,#0",
        "ret"
    )
}

// R2 exec, R3 copies, R4 count, R5 the innermost LO, R6 the value. A
// normal one-value return has the value in R2, the count in R0 and a zero
// status in R9. R13 holds the execution.
#[cfg(all(target_os = "linux", target_arch = "s390x"))]
#[unsafe(naked)]
unsafe extern "C" fn resume(
    _exec: *mut Execution,
    _copies: *const [usize; 3],
    _count: usize,
    _lo: usize,
    _value: usize,
) -> ! {
    core::arch::naked_asm!(
        "lgr %r13,%r2",
        "lgr %r1,%r5",
        "lgr %r12,%r6",
        "lay %r7,-4096(%r5)",
        "clgr %r7,%r15",
        "jl 1f",
        "lgr %r7,%r15",
        "1:",
        "nill %r7,0xfff0",
        "lgr %r15,%r7",
        "2:",
        "ltgr %r4,%r4",
        "jz 5f",
        "lg %r8,0(%r3)",
        "lg %r9,8(%r3)",
        "lg %r10,16(%r3)",
        "3:",
        "ltgr %r10,%r10",
        "jz 4f",
        "llgc %r0,0(%r8)",
        "stc %r0,0(%r9)",
        "la %r8,1(%r8)",
        "la %r9,1(%r9)",
        "aghi %r10,-1",
        "j 3b",
        "4:",
        "la %r3,24(%r3)",
        "aghi %r4,-1",
        "j 2b",
        "5:",
        "lgr %r15,%r1",
        "lg %r14,8(%r15)",
        "lg %r11,0(%r15)",
        "aghi %r15,16",
        "lgr %r2,%r12",
        "lghi %r0,1",
        "lghi %r9,0",
        "br %r14"
    )
}

// entry-ppc64le.S has this port's stub.
#[cfg(all(target_os = "linux", target_arch = "powerpc64"))]
unsafe extern "C" {
    #[link_name = "egcl_resume_frames"]
    fn resume(exec: *mut Execution, copies: *const [usize; 3], count: usize, lo: usize, value: usize) -> !;
}

#[cfg(target_family = "wasm")]
thread_local! {
    /// The copies REINSTATE prepared, the innermost LO and the value to
    /// return there, until the entry loop takes them.
    static RESTORE: std::cell::Cell<Option<(Vec<[usize; 3]>, usize, usize)>> =
        const { std::cell::Cell::new(None) };
}

/// Write back the frames REINSTATE prepared, once no body is running in
/// them. Answers the SP of the call to resume at and the value it returns,
/// or nothing if this suspension is not a reinstatement.
#[cfg(target_family = "wasm")]
pub(super) unsafe fn restore() -> Option<(usize, usize)> {
    let (copies, lo, value) = RESTORE.take()?;
    for &[source, destination, length] in copies.iter() {
        // SAFETY: PLAN checked each image against the stack it came from,
        // and nothing has run since that could move either.
        unsafe {
            std::ptr::copy_nonoverlapping(source as *const u8, destination as *mut u8, length);
        }
    }
    // LO holds the resumed frame's FP and return PC, as the link just
    // below a caller's SP does.
    Some((lo + 16, value))
}

// RDI exec, RSI copies, RDX count, RCX the innermost LO, R8 the value.
// Move below everything that will be written, copy, then return from the
// capturing wrapper: LO holds its saved frame pointer and return address.
// A normal one-value return has RAX, RCX = 1 and carry clear. Generated
// code treats every other register as dead after a call.
// Windows passes these as Linux does: the helper that calls it is SysV.
#[cfg(all(any(target_os = "linux", windows), target_arch = "x86_64"))]
#[unsafe(naked)]
unsafe extern "sysv64" fn resume(
    _exec: *mut Execution,
    _copies: *const [usize; 3],
    _count: usize,
    _lo: usize,
    _value: usize,
) -> ! {
    core::arch::naked_asm!(
        "mov r15,rdi",
        "mov r9,rcx",
        "mov r10,r8",
        "mov r11,rsi",
        "lea rax,[rcx-4096]",
        "cmp rax,rsp",
        "cmova rax,rsp",
        "and rax,-16",
        "mov rsp,rax",
        "cld",
        "2:",
        "test rdx,rdx",
        "jz 3f",
        "mov rsi,[r11]",
        "mov rdi,[r11+8]",
        "mov rcx,[r11+16]",
        "rep movsb",
        "add r11,24",
        "dec rdx",
        "jmp 2b",
        "3:",
        "mov rsp,r9",
        "pop rbp",
        "mov rax,r10",
        "mov ecx,1",
        "clc",
        "ret"
    )
}
