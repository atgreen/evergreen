// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Stack exhaustion in Lisp code signals STORAGE-CONDITION instead of
//! aborting the process (Linux x86-64, AArch64, s390x and ppc64le).
//!
//! Each thread that enters Lisp protects one trip page some distance above
//! the low end of its stack, leaving an emergency area below it. Fiber
//! stacks have their own zone, which the carrier swaps in while the fiber
//! runs. A SIGSEGV
//! on the trip page, or on the thread's own guard below the stack, is a
//! stack overflow. When the faulting instruction is Lisp code at a point
//! where nothing needs undoing, the handler makes the innermost Lisp frame
//! transfer out with the storage error pending, exactly as if a callee had
//! failed (docs/developer/abi.md, "CF set means transfer"):
//!
//! * a Lisp CALL whose return address could not be pushed resumes after
//!   the call with carry set, so the caller unwinds its own records;
//! * PUSH RBP at entry returns to the caller with carry set;
//! * any other stack access in a frame that owns no dynamic records leaves
//!   that frame as its LEA RSP,[RBP]; POP RBP; RET epilogue would.
//!
//! On ppc64le no call writes the stack, so only the two link stores of a
//! prologue (`std r31,-16(r1)` and `std r0,-8(r1)` after `mflr r0`) and
//! accesses within a linked frame can trip. A link store returns to LR
//! with r11 = 1 (the transfer status); any other access leaves the frame
//! as its epilogue would. Pages are the kernel's, often 64 KiB.
//!
//! The pending storage error reaches the nearest frame with handlers,
//! which signals STORAGE-CONDITION there, far above the trip page.
//!
//! A trip in Rust code, such as a runtime helper or a collection started
//! deep in the stack, cannot be unwound. The trip page then moves a step
//! further down, leaving that code room to finish, so that the Lisp code
//! after it trips next, and the storage error is left pending for helper
//! callers that check it. Below the first trip page the control helper
//! also refuses one new dynamic record (a binding, CATCH, UNWIND-PROTECT
//! or block) as if storage had run out, since its own frame is deeper than
//! the Lisp frames that call it. After a transfer the page is unprotected, since
//! unwinding may run the runtime below it. The page is protected again at
//! its first place at the next Lisp entry or poll once the stack is back
//! above it. Any other fault goes to the previously installed handler,
//! which reports the overflow as before.
//!
//! On s390x a call leaves the return address in R14 and stores nothing,
//! so only the prologue's STG of R11 and R14, after AGHI R15,-16, or a
//! later access in a linked frame can fault. The first returns to R14
//! with R15 restored; the second leaves the frame as its epilogue would.
//! R9 = 1 is the transfer status, R13 the execution.
//!
//! AArch64 BL and BLR keep the return PC in X30. A fault saving the
//! frame record leaves SP unchanged. Later faults use the linked record
//! at X29. In both cases X8 carries transfer status back to the caller.
use super::{Execution, WINDOW, control::Chain};
#[cfg(target_arch = "x86_64")]
use iced_x86::{Decoder, DecoderOptions, Mnemonic, OpKind, Register};
use std::cell::Cell;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicUsize, Ordering};

/// Room below the trip page for the runtime and the unwinding code.
const EMERGENCY: usize = 512 * 1024;
/// Stacks smaller than this keep only their own guard.
const SMALLEST_TRIPPED_STACK: usize = 2 * 1024 * 1024;
/// The fault of a refused stack extension lies just below the stack.
const BELOW_STACK: usize = 64 * 1024;
/// How far above the trip page the stack must be to protect it again.
const REARM_MARGIN: usize = 64 * 1024;
/// How far the trip page moves down after a trip outside Lisp code.
const STEP: usize = 64 * 1024;

/// The protection granule: 4 KiB on x86-64, the kernel's page size,
/// often 64 KiB, on Power.
fn page() -> usize {
    #[cfg(target_arch = "x86_64")]
    {
        super::PAGE
    }
    #[cfg(not(target_arch = "x86_64"))]
    {
        static SIZE: AtomicUsize = AtomicUsize::new(0);
        match SIZE.load(Ordering::Relaxed) {
            0 => {
                let size = super::protection_granule();
                SIZE.store(size, Ordering::Relaxed);
                size
            }
            size => size,
        }
    }
}

#[derive(Clone, Copy)]
struct Zone {
    /// The lowest usable stack address.
    low: usize,
    /// The end of the thread's stack. Fiber stacks lie elsewhere.
    top: usize,
    /// The trip page's first place, or 0 for none.
    home: usize,
    /// The protected trip page, or 0.
    trip: usize,
}

fn protect(at: usize, prot: i32) -> bool {
    // SAFETY: the page lies in this thread's stack mapping, below SP.
    unsafe { libc::mprotect(at as *mut _, page(), prot) == 0 }
}

thread_local! {
    static ZONE: Cell<Option<Zone>> = const { Cell::new(None) };
    /// The execution this thread last entered Lisp with.
    static EXEC: Cell<usize> = const { Cell::new(0) };
    /// A storage error already reports this exhaustion.
    static REPORTED: Cell<bool> = const { Cell::new(false) };
    /// Unprotects the trip page when the thread exits, since the C
    /// library may hand the same stack to another thread.
    static RELEASE: Release = const { Release };
}

struct Release;

impl Drop for Release {
    fn drop(&mut self) {
        if let Ok(Some(zone)) = ZONE.try_with(Cell::get)
            && zone.trip != 0
        {
            protect(zone.trip, libc::PROT_READ | libc::PROT_WRITE);
            let _ = ZONE.try_with(|z| z.set(Some(Zone { trip: 0, ..zone })));
        }
    }
}

/// Code windows, as base addresses. Zero marks a free slot.
static WINDOWS: [AtomicUsize; 512] = [const { AtomicUsize::new(0) }; 512];

pub(super) fn register_window(base: usize) {
    for slot in &WINDOWS {
        if slot
            .compare_exchange(0, base, Ordering::AcqRel, Ordering::Relaxed)
            .is_ok()
        {
            return;
        }
    }
}

pub(super) fn unregister_window(base: usize) {
    for slot in &WINDOWS {
        if slot
            .compare_exchange(base, 0, Ordering::AcqRel, Ordering::Relaxed)
            .is_ok()
        {
            return;
        }
    }
}

fn lisp_code(pc: usize) -> bool {
    WINDOWS.iter().any(|slot| {
        let base = slot.load(Ordering::Acquire);
        base != 0 && (base..base + WINDOW).contains(&pc)
    })
}

/// A return address Lisp code may transfer to: Lisp code or the host
/// entry trampoline, which consumes transfer status.
fn return_site(pc: usize) -> bool {
    let enter = super::egcl_enter_asm as *const () as usize;
    // The ppc64le entry saves every host register before its call.
    let length = if cfg!(target_arch = "powerpc64") { 1024 } else { 512 };
    lisp_code(pc) || (enter..enter + length).contains(&pc)
}

static PREVIOUS: OnceLock<libc::sigaction> = OnceLock::new();

fn install() {
    PREVIOUS.get_or_init(|| {
        // SAFETY: the handler only reads thread-local and atomic state,
        // calls mprotect and edits the interrupted context.
        unsafe {
            let mut previous: libc::sigaction = std::mem::zeroed();
            let mut action: libc::sigaction = std::mem::zeroed();
            action.sa_sigaction = on_fault as *const () as usize;
            action.sa_flags = libc::SA_SIGINFO | libc::SA_ONSTACK | libc::SA_NODEFER;
            libc::sigemptyset(&mut action.sa_mask);
            libc::sigaction(libc::SIGSEGV, &action, &mut previous);
            previous
        }
    });
}

fn current_sp() -> usize {
    let marker = 0u8;
    std::ptr::from_ref(&marker).addr()
}

/// Before entering Lisp on this thread: install the handler, find the
/// stack and protect its trip page when the stack is above it.
pub(super) fn prepare(exec: *mut Execution) {
    EXEC.with(|e| e.set(exec.addr()));
    rearm();
}

/// Protect the trip page at its first place again once the stack is back.
pub(super) fn rearm() {
    let zone = ZONE.with(Cell::get).unwrap_or_else(|| {
        install();
        // A stack that cannot be located has no zone (LOW is zero).
        let zone = locate().unwrap_or(Zone { low: 0, top: 0, home: 0, trip: 0 });
        ZONE.with(|z| z.set(Some(zone)));
        // Register the exit hook before any page is protected.
        RELEASE.with(|_| ());
        zone
    });
    if zone.home != 0
        && (zone.trip != zone.home || REPORTED.with(Cell::get))
        && (zone.home + page() + REARM_MARGIN..zone.top).contains(&current_sp())
    {
        REPORTED.with(|r| r.set(false));
        if zone.trip == zone.home {
            return;
        }
        if zone.trip != 0 {
            protect(zone.trip, libc::PROT_READ | libc::PROT_WRITE);
        }
        let trip = if protect(zone.home, libc::PROT_NONE) { zone.home } else { 0 };
        ZONE.with(|z| z.set(Some(Zone { trip, ..zone })));
    }
}

/// Whether this thread runs below its trip page, in the emergency area,
/// and no storage error reports that yet. Answers true once, so that the
/// code signalling the error can use the emergency area.
pub(super) fn exhausted() -> bool {
    let below = ZONE
        .try_with(Cell::get)
        .ok()
        .flatten()
        .is_some_and(|zone| zone.home != 0 && (zone.low..zone.home + page()).contains(&current_sp()));
    below && !REPORTED.with(|r| r.replace(true))
}

/// The guard state of one stack. A fiber keeps its own while it is
/// suspended; its carrier thread swaps it in for as long as the fiber runs
/// (see `switch`), so a fault, a trip or a rearm sees the stack in use.
pub(super) struct StackState {
    zone: Option<Zone>,
    reported: bool,
    exec: usize,
}

/// The state of a fresh fiber stack from LOW, its lowest usable address,
/// to TOP. The page just below LOW must be its inaccessible guard. The
/// trip page is protected at the fiber's first entry into Lisp.
pub(super) fn fiber_state(low: usize, top: usize) -> StackState {
    install();
    let home = (low + EMERGENCY).next_multiple_of(page());
    let tripped = top - low >= SMALLEST_TRIPPED_STACK && home + page() + REARM_MARGIN < top;
    StackState {
        zone: Some(Zone { low, top, home: if tripped { home } else { 0 }, trip: 0 }),
        reported: false,
        exec: 0,
    }
}

/// Exchange this thread's guard state with STATE: once before switching
/// to a fiber's stack, and again when the carrier's stack resumes.
pub(super) fn switch(state: &mut StackState) {
    state.zone = ZONE.with(|z| z.replace(state.zone));
    state.reported = REPORTED.with(|r| r.replace(state.reported));
    state.exec = EXEC.with(|e| e.replace(state.exec));
}

fn locate() -> Option<Zone> {
    // SAFETY: glibc fills the attribute record for the calling thread.
    let (low, size) = unsafe {
        let mut attr: libc::pthread_attr_t = std::mem::zeroed();
        if libc::pthread_getattr_np(libc::pthread_self(), &mut attr) != 0 {
            return None;
        }
        let mut addr = std::ptr::null_mut();
        let mut size = 0;
        let ok = libc::pthread_attr_getstack(&attr, &mut addr, &mut size) == 0;
        libc::pthread_attr_destroy(&mut attr);
        if !ok {
            return None;
        }
        (addr.addr(), size)
    };
    let sp = current_sp();
    if low == 0 || !(low..low + size).contains(&sp) || size > 1 << 30 {
        return None;
    }
    let mut zone = Zone {
        low,
        top: low + size,
        home: 0,
        trip: 0,
    };
    let trip = (low + EMERGENCY).next_multiple_of(page());
    if size >= SMALLEST_TRIPPED_STACK && trip + page() + REARM_MARGIN < sp {
        // The main thread's stack grows on demand. Touch the trip page so
        // the stack mapping covers it before protecting it.
        // SAFETY: the address lies within this thread's stack limit.
        #[cfg(not(target_arch = "powerpc64"))]
        unsafe { std::ptr::read_volatile(trip as *const u8) };
        // Older Power kernels grow a stack only for a store with update
        // of r1 that far below it (entry-ppc64le.S).
        #[cfg(target_arch = "powerpc64")]
        unsafe {
            unsafe extern "C" {
                fn egcl_touch_stack(addr: usize);
            }
            egcl_touch_stack(trip)
        };
        zone.home = trip;
    }
    Some(zone)
}

extern "C" fn on_fault(sig: i32, info: *mut libc::siginfo_t, ctx: *mut libc::c_void) {
    // SAFETY: SA_SIGINFO supplies a live signal record and ucontext.
    let addr = unsafe { (*info).si_addr() }.addr();
    if let Ok(Some(zone)) = ZONE.try_with(Cell::get)
        && zone.low != 0
    {
        let ctx = unsafe { &mut *ctx.cast::<libc::ucontext_t>() };
        if zone.trip != 0 && (zone.trip..zone.trip + page()).contains(&addr) {
            // Unprotect first: unwinding may run the runtime below here.
            protect(zone.trip, libc::PROT_READ | libc::PROT_WRITE);
            let mut trip = 0;
            if !unsafe { recover(ctx) } {
                // Let the code finish, and trip again further down. The
                // read extends a stack that grows on demand. A runtime
                // helper's caller checks for a pending failure when it
                // returns and then transfers from there.
                if let Ok(exec) = EXEC.try_with(Cell::get)
                    && exec != 0
                {
                    let exec = exec as *mut Execution;
                    // SAFETY: this thread's execution outlives its entries.
                    unsafe {
                        if (*exec).pending == 0 {
                            (*exec).pending = (*exec).storage_error;
                        }
                    }
                }
                let lower = zone.trip - STEP;
                if lower >= zone.low + STEP {
                    unsafe { std::ptr::read_volatile(lower as *const u8) };
                    if protect(lower, libc::PROT_NONE) {
                        trip = lower;
                    }
                }
            }
            let _ = ZONE.try_with(|z| z.set(Some(Zone { trip, ..zone })));
            return;
        }
        if (zone.low.saturating_sub(BELOW_STACK)..zone.low + page()).contains(&addr)
            && unsafe { recover(ctx) }
        {
            return;
        }
    }
    previous(sig, info, ctx);
}

fn previous(sig: i32, info: *mut libc::siginfo_t, ctx: *mut libc::c_void) {
    let Some(action) = PREVIOUS.get() else {
        return;
    };
    // SAFETY: forward to the handler this one replaced, as it expects.
    unsafe {
        match action.sa_sigaction {
            libc::SIG_DFL => {
                // The fault is fatal: leave the terminal as it was.
                super::terminal::restore_saved();
                libc::signal(sig, libc::SIG_DFL);
            }
            libc::SIG_IGN => {}
            f if action.sa_flags & libc::SA_SIGINFO != 0 => {
                let f: extern "C" fn(i32, *mut libc::siginfo_t, *mut libc::c_void) =
                    std::mem::transmute(f);
                f(sig, info, ctx);
            }
            f => {
                let f: extern "C" fn(i32) = std::mem::transmute(f);
                f(sig);
            }
        }
    }
}

/// Make the faulting Lisp frame transfer with the storage error pending.
#[cfg(target_arch = "x86_64")]
unsafe fn recover(ctx: &mut libc::ucontext_t) -> bool {
    let gregs = &mut ctx.uc_mcontext.gregs;
    let pc = gregs[libc::REG_RIP as usize] as usize;
    let sp = gregs[libc::REG_RSP as usize] as usize;
    let fp = gregs[libc::REG_RBP as usize] as usize;
    let exec = gregs[libc::REG_R15 as usize] as usize as *mut Execution;
    if !lisp_code(pc) || exec.is_null() || !exec.addr().is_multiple_of(8) {
        return false;
    }
    // SAFETY: published Lisp code is readable, and an instruction is at
    // most 15 bytes. Every window ends far beyond its last instruction.
    let bytes = unsafe { std::slice::from_raw_parts(pc as *const u8, 15) };
    let instruction = Decoder::with_ip(64, bytes, pc as u64, DecoderOptions::NONE).decode();
    if instruction.is_invalid() {
        return false;
    }
    let (resume, new_sp, new_fp) = match instruction.mnemonic() {
        // A runtime helper is called through R15 and reports failure
        // its own way. Every other call is a Lisp call.
        Mnemonic::Call => {
            if instruction.op0_kind() == OpKind::Memory
                && instruction.memory_base() == Register::R15
            {
                return false;
            }
            (instruction.next_ip() as usize, sp, fp)
        }
        Mnemonic::Push
            if instruction.op0_kind() == OpKind::Register
                && instruction.op0_register() == Register::RBP =>
        {
            // SAFETY: at entry [RSP] holds the return address.
            (unsafe { *(sp as *const usize) }, sp + 8, fp)
        }
        _ => {
            // The frame must be this function's own, above SP, and own
            // no dynamic records that would need undoing.
            if fp < sp || !fp.is_multiple_of(8) || fp - sp > 1 << 20 {
                return false;
            }
            // SAFETY: R15 is the execution in Lisp code, and the fault
            // interrupted Lisp code, not a chain update.
            let chain = unsafe { &*(*exec).chain.cast::<Chain>() };
            if chain.owns_records(fp) {
                return false;
            }
            // SAFETY: the frame holds the saved RBP and the return PC.
            unsafe { (*((fp + 8) as *const usize), fp + 16, *(fp as *const usize)) }
        }
    };
    if !return_site(resume) {
        return false;
    }
    // SAFETY: as above.
    unsafe { (*exec).pending = (*exec).storage_error };
    let _ = REPORTED.try_with(|r| r.set(true));
    gregs[libc::REG_RIP as usize] = resume as i64;
    gregs[libc::REG_RSP as usize] = new_sp as i64;
    gregs[libc::REG_RBP as usize] = new_fp as i64;
    gregs[libc::REG_EFL as usize] |= 1; // carry: a transfer
    true
}


/// STG %r11,0(%r15) and STG %r14,8(%r15): the prologue linking a frame.
#[cfg(target_arch = "s390x")]
const LINK: [[u8; 6]; 2] = [[0xe3, 0xb0, 0xf0, 0x00, 0x00, 0x24], [0xe3, 0xe0, 0xf0, 0x08, 0x00, 0x24]];

/// Make the faulting Lisp frame transfer with the storage error pending.
#[cfg(target_arch = "s390x")]
unsafe fn recover(ctx: &mut libc::ucontext_t) -> bool {
    let m = &mut ctx.uc_mcontext;
    // A translation or protection fault nullifies the instruction, so
    // the PSW addresses the instruction itself.
    let pc = m.psw.addr as usize;
    let sp = m.gregs[15] as usize;
    let fp = m.gregs[11] as usize;
    let exec = m.gregs[13] as usize as *mut Execution;
    if !lisp_code(pc) || exec.is_null() || !exec.addr().is_multiple_of(8) {
        return false;
    }
    // SAFETY: published Lisp code is readable, and every window ends far
    // beyond its last instruction.
    let bytes = unsafe { std::slice::from_raw_parts(pc as *const u8, 6) };
    let (resume, new_sp, new_fp) = if LINK.iter().any(|link| bytes == link) {
        // The frame is not linked yet: R14 is the caller's return address.
        (m.gregs[14] as usize, sp + 16, fp)
    } else {
        if fp < sp || !fp.is_multiple_of(8) || fp - sp > 1 << 20 {
            return false;
        }
        // SAFETY: R13 is the execution in Lisp code, and the fault
        // interrupted Lisp code, not a chain update.
        let chain = unsafe { &*(*exec).chain.cast::<Chain>() };
        if chain.owns_records(fp) {
            return false;
        }
        // SAFETY: the frame holds the saved R11 and the return PC.
        unsafe { (*((fp + 8) as *const usize), fp + 16, *(fp as *const usize)) }
    };
    if !return_site(resume) {
        return false;
    }
    // SAFETY: as above.
    unsafe { (*exec).pending = (*exec).storage_error };
    let _ = REPORTED.try_with(|r| r.set(true));
    m.psw.addr = resume as u64;
    m.gregs[15] = new_sp as u64;
    m.gregs[11] = new_fp as u64;
    m.gregs[9] = 1; // a transfer
    true
}

/// Resume as if the interrupted Lisp invocation returned a transfer.
#[cfg(target_arch = "aarch64")]
unsafe fn recover(ctx: &mut libc::ucontext_t) -> bool {
    const SAVE_FRAME: u32 = 0xa9bf7bfd; // stp x29, x30, [sp, #-16]!
    let m = &mut ctx.uc_mcontext;
    let pc = m.pc as usize;
    let sp = m.sp as usize;
    let fp = m.regs[29] as usize;
    let exec = m.regs[28] as usize as *mut Execution;
    if !lisp_code(pc) || !pc.is_multiple_of(4) || !sp.is_multiple_of(16)
        || exec.is_null() || EXEC.try_with(Cell::get).ok() != Some(exec.addr())
    {
        return false;
    }
    // SAFETY: PC is the aligned faulting instruction in readable Lisp text.
    let (resume, new_sp, new_fp) = if unsafe { *(pc as *const u32) } == SAVE_FRAME {
        // Faulting pre-indexed STP has not written back SP or linked X29.
        (m.regs[30] as usize, sp, fp)
    } else {
        let Ok(Some(zone)) = ZONE.try_with(Cell::get) else {
            return false;
        };
        if fp < sp || !fp.is_multiple_of(16) || fp < zone.low || fp > zone.top.saturating_sub(16) {
            return false;
        }
        // SAFETY: X28 is the active execution. Lisp code cannot be
        // interrupted partway through a runtime update of the chain.
        let chain = unsafe { &*(*exec).chain.cast::<Chain>() };
        if chain.owns_records(fp) {
            return false;
        }
        // SAFETY: the aligned frame record lies in the current stack.
        unsafe { (*((fp + 8) as *const usize), fp + 16, *(fp as *const usize)) }
    };
    if !resume.is_multiple_of(4) || !return_site(resume) {
        return false;
    }
    // SAFETY: the interrupted invocation owns the execution until return.
    unsafe { (*exec).pending = (*exec).storage_error };
    let _ = REPORTED.try_with(|r| r.set(true));
    m.pc = resume as u64;
    m.sp = new_sp as u64;
    m.regs[29] = new_fp as u64;
    m.regs[30] = resume as u64;
    m.regs[8] = 1; // STATUS_TRANSFER
    true
}

/// Make the faulting Lisp frame transfer with the storage error pending.
#[cfg(target_arch = "powerpc64")]
unsafe fn recover(ctx: &mut libc::ucontext_t) -> bool {
    // ELFv2 gp_regs: r0-r31, then NIP at 32 and LR at 36.
    const NIP: usize = 32;
    const LINK: usize = 36;
    /// mflr r0; std r31,-16(r1); std r0,-8(r1): the start of every
    /// Lisp prologue (template-ppc64le.lisp).
    const MFLR_R0: u32 = 0x7c0802a6;
    const SAVE_FP: u32 = 0xfbe1fff0;
    const SAVE_LR: u32 = 0xf801fff8;
    let gregs = &mut ctx.uc_mcontext.gp_regs;
    let pc = gregs[NIP] as usize;
    let sp = gregs[1] as usize;
    let fp = gregs[31] as usize;
    let exec = gregs[30] as usize as *mut Execution;
    if !lisp_code(pc) || !pc.is_multiple_of(4) || exec.is_null() || !exec.addr().is_multiple_of(8) {
        return false;
    }
    // SAFETY: published Lisp code is readable, and every window starts
    // well before its first prologue.
    let word = |at: usize| unsafe { *(at as *const u32) };
    let linking = match word(pc) {
        SAVE_FP => word(pc - 4) == MFLR_R0,
        SAVE_LR => word(pc - 4) == SAVE_FP && word(pc - 8) == MFLR_R0,
        _ => false,
    };
    let (resume, new_sp, new_fp) = if linking {
        // Nothing is linked yet: return to the caller from LR.
        (gregs[LINK] as usize, sp, fp)
    } else {
        // The frame must be this function's own, at or above SP (a frame
        // whose homes are not yet reserved has SP at FP+16), and own no
        // dynamic records that would need undoing.
        if sp > fp + 16 || !fp.is_multiple_of(8) || fp.saturating_sub(sp) > 1 << 20 {
            return false;
        }
        // SAFETY: r30 is the execution in Lisp code, and the fault
        // interrupted Lisp code, not a chain update.
        let chain = unsafe { &*(*exec).chain.cast::<Chain>() };
        if chain.owns_records(fp) {
            return false;
        }
        // SAFETY: the frame holds the saved FP and the return PC.
        unsafe { (*((fp + 8) as *const usize), fp + 16, *(fp as *const usize)) }
    };
    if !return_site(resume) {
        return false;
    }
    // SAFETY: as above.
    unsafe { (*exec).pending = (*exec).storage_error };
    let _ = REPORTED.try_with(|r| r.set(true));
    gregs[NIP] = resume as u64;
    gregs[1] = new_sp as u64;
    gregs[31] = new_fp as u64;
    gregs[11] = 1; // r11 = 1: a transfer
    true
}
