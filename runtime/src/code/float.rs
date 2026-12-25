// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A synchronous FP fault resumes at a local machine-code landing pad.
//! No allocation, Lisp, unwinding or code registry lookup in the handler.
use super::Execution;
use crate::{
    abi::SINGLE_TAG,
    data::{Real, double_bits, small_parts},
};
use std::arch::asm;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering::Relaxed};

// The JIT writes this thread's descriptor only inside a noncalling,
// nonpolling region. No raw value or recovery address crosses a yield.
#[repr(C)]
struct Region {
    start: AtomicUsize,
    landing: AtomicUsize,
    mode: AtomicU32,
    saved: AtomicU32,
    status: AtomicU32,
    hardware: AtomicU32,
}

// Shared with x64-enter-fp-region and the inline scalar instructions.
const _: () = {
    use std::mem::offset_of;
    assert!(offset_of!(Region, start) == 0);
    assert!(offset_of!(Region, landing) == 8);
    assert!(offset_of!(Region, mode) == 16);
    assert!(offset_of!(Region, saved) == 20);
    assert!(offset_of!(Region, status) == 24);
    assert!(offset_of!(Region, hardware) == 28);
};

thread_local! {
    static REGION: Region = const { Region {
        start: AtomicUsize::new(0), landing: AtomicUsize::new(0),
        mode: AtomicU32::new(0), saved: AtomicU32::new(0),
        status: AtomicU32::new(0), hardware: AtomicU32::new(0),
    } };
    static AVAILABLE: bool = available();
}

extern "C" fn trap(sig: i32, info: *mut libc::siginfo_t, ctx: *mut libc::c_void) {
    // Linux FPE_FLTDIV, FPE_FLTOVF and FPE_FLTINV. Reject SI_USER,
    // integer faults, and any PC outside the current floating-point run.
    // SAFETY: SA_SIGINFO supplies a live signal record and ucontext.
    let code = unsafe { (*info).si_code };
    if matches!(code, 3 | 4 | 7) {
        let ip = unsafe {
            &mut (*ctx.cast::<libc::ucontext_t>()).uc_mcontext.gregs[libc::REG_RIP as usize]
        };
        let handled = REGION.try_with(|r| {
            let start = r.start.load(Relaxed);
            let end = r.landing.load(Relaxed);
            if start != 0 && (start..end).contains(&(*ip as usize)) {
                *ip = end as _;
                true
            } else {
                false
            }
        });
        if handled == Ok(true) {
            return;
        }
    }
    // Installation only replaces SIG_DFL. Preserve that disposition
    // for foreign code and asynchronous signals, including core dumps.
    unsafe {
        libc::signal(sig, libc::SIG_DFL);
        libc::raise(sig);
    }
}

fn available() -> bool {
    static INSTALLED: OnceLock<bool> = OnceLock::new();
    // SAFETY: libc fills both output records. No signal mask is changed.
    unsafe {
        let mut blocked = std::mem::zeroed();
        if libc::pthread_sigmask(libc::SIG_SETMASK, std::ptr::null(), &mut blocked) != 0
            || libc::sigismember(&blocked, libc::SIGFPE) != 0
        {
            return false;
        }
        *INSTALLED.get_or_init(|| {
            let mut action: libc::sigaction = std::mem::zeroed();
            if libc::sigaction(libc::SIGFPE, std::ptr::null(), &mut action) != 0
                || action.sa_sigaction != libc::SIG_DFL
            {
                return false;
            }
            action.sa_sigaction = trap as *const () as usize;
            action.sa_flags = libc::SA_SIGINFO | libc::SA_RESTART;
            libc::sigemptyset(&mut action.sa_mask);
            libc::sigaction(libc::SIGFPE, &action, std::ptr::null_mut()) == 0
        })
    }
}

fn configure(mask: u32) -> *const Region {
    let native = mask == 0 || AVAILABLE.with(|v| *v);
    REGION.with(|r| {
        r.mode.store(
            if native {
                0x1f80 & !(mask << 7)
            } else {
                0x1f80
            },
            Relaxed,
        );
        r.hardware.store(native as u32, Relaxed);
        std::ptr::from_ref(r)
    })
}

// Called with the normal runtime FP environment, before any JIT operand
// is loaded. R10 holds the returned thread-local pointer until the exit.
pub(super) unsafe extern "C" fn region(exec: *const Execution) -> *const () {
    configure(unsafe { (*exec).fp_traps } & super::HARDWARE_FP_TRAPS).cast()
}

pub(super) fn calculate(mask: u32, op: usize, a: u64, b: u64, double: bool) -> Result<u64, u32> {
    let r = configure(mask);
    // The signal return PC and the success path both read the sticky
    // status, then restore the exact incoming mode before Rust resumes.
    // On an embedding host that owns SIGFPE, masked SSE sets the same
    // flags without delivering a signal.
    macro_rules! binary {
        ($insn:literal) => {{
            let mut result = a;
            let status: u32;
            // SAFETY: the TLS record is live for this synchronous region;
            // only the instruction between labels 2 and 3 can fault.
            unsafe {
                asm!(
                    "lea rax, [rip + 3f]", "mov [{r} + 8], rax",
                    "lea rax, [rip + 2f]", "mov [{r}], rax",
                    "stmxcsr [{r} + 20]", "ldmxcsr [{r} + 16]",
                    "2:", concat!($insn, " {x}, {y}"),
                    "3:", "stmxcsr [{r} + 24]", "ldmxcsr [{r} + 20]",
                    "mov qword ptr [{r}], 0", "mov {flags:e}, [{r} + 24]",
                    r = in(reg) r, x = inout(xmm_reg) result, y = in(xmm_reg) b,
                    out("rax") _, flags = lateout(reg) status,
                    options(nostack),
                );
            }
            let fault = status & mask;
            if fault == 0 { Ok(result) } else { Err(fault) }
        }};
    }
    match (op, double) {
        (0, true) => binary!("addsd"),
        (1, true) => binary!("subsd"),
        (2, true) => binary!("divsd"),
        (5, true) => binary!("mulsd"),
        (0, false) => binary!("addss"),
        (1, false) => binary!("subss"),
        (2, false) => binary!("divss"),
        (5, false) => binary!("mulss"),
        _ => unreachable!(),
    }
}

/// Decode two floats directly or round a small ratio once at its peer's precision.
/// Both inputs to the division must be exact. A positive denominator
/// and the size bounds exclude overflow, underflow and division by zero.
/// EGCL_ENTER installs masked nearest-even rounding. Only inexact can
/// be raised here, so this conversion needs no separate trap region.
///
/// # Safety
/// Both inputs must be live tagged Lisp values inside managed execution.
#[inline(always)]
pub(super) unsafe fn arithmetic_pair(l: usize, r: usize) -> Option<(Real, Real)> {
    let float = |v: usize| {
        if v as u32 == SINGLE_TAG {
            Some(Real::Single((v >> 32) as u32))
        } else {
            // SAFETY: both inputs are live tagged values.
            unsafe { double_bits(v) }.map(Real::Double)
        }
    };
    let (f, ratio, swap) = match (float(l), float(r)) {
        (Some(x), Some(y)) => return Some((x, y)),
        (Some(x), None) => (x, r, false),
        (None, Some(y)) => (y, l, true),
        (None, None) => return None,
    };
    let (n, d) = unsafe { small_parts(ratio) }?;
    let n = n as i64;
    let d = d as i64;
    let largest = n.unsigned_abs().max(d as u64);
    let value = match f {
        Real::Single(_) if largest <= 1 << f32::MANTISSA_DIGITS => {
            Real::Single(((n as f32) / (d as f32)).to_bits())
        }
        Real::Double(_) if largest <= 1 << f64::MANTISSA_DIGITS => {
            Real::Double(((n as f64) / (d as f64)).to_bits())
        }
        _ => return None,
    };
    Some(if swap { (value, f) } else { (f, value) })
}

#[cfg(test)]
mod tests {
    use super::*;
    // Signal dispositions are process-wide. Exercise the embedding case
    // before any other test can initialize the runtime's OnceLock.
    #[test]
    fn host_owns_sigfpe() {
        const CHILD: &str = "EGCL_TEST_HOST_SIGFPE";
        if std::env::var_os(CHILD).is_none() {
            assert!(
                std::process::Command::new(std::env::current_exe().unwrap())
                    .args(["--exact", "code::float::tests::host_owns_sigfpe"])
                    .env(CHILD, "1")
                    .status()
                    .unwrap()
                    .success()
            );
            return;
        }
        extern "C" fn host(_: i32) {}
        let handler = host as *const () as usize;
        // SAFETY: this test process is isolated and the handler is static.
        unsafe { libc::signal(libc::SIGFPE, handler) };
        assert_eq!(calculate(13, 2, 1f64.to_bits(), 0, true), Err(4));
        assert!(!AVAILABLE.with(|v| *v));
        assert_eq!(
            unsafe { libc::signal(libc::SIGFPE, libc::SIG_DFL) },
            handler
        );
    }

    #[test]
    fn scalar_traps_restore_host_state() {
        let mut before: u32 = 0;
        let mut after: u32 = 0;
        // SAFETY: the two stack words are valid MXCSR destinations.
        unsafe { asm!("stmxcsr [{}]", in(reg) &mut before) };
        assert!(AVAILABLE.with(|v| *v));
        let run = |mask, op, x: f64, y: f64| calculate(mask, op, x.to_bits(), y.to_bits(), true);
        assert_eq!(run(13, 5, f64::MAX, 2.), Err(8));
        assert_eq!(run(13, 5, f64::INFINITY, 0.), Err(1));
        assert_eq!(run(13, 2, 1., -0.), Err(4));
        assert_eq!(run(13, 2, 0., 0.), Err(1));
        assert_eq!(run(13, 0, f64::INFINITY, 1.), Ok(f64::INFINITY.to_bits()));
        assert_eq!(run(0, 5, f64::MAX, 2.), Ok(f64::INFINITY.to_bits()));
        assert_eq!(run(13, 0, 1., 2.), Ok(3f64.to_bits()));
        unsafe { asm!("stmxcsr [{}]", in(reg) &mut after) };
        assert_eq!(before, after);
    }

    #[test]
    fn float_pairs_keep_precision_order_and_payloads() {
        use crate::{
            abi::{DOUBLE_LAYOUT, HEAP_TAG},
            data::Words,
            verify::header,
        };
        let single = |bits: u32| ((bits as usize) << 32) | SINGLE_TAG as usize;
        let boxed = |bits: u64| Words([header(DOUBLE_LAYOUT, 2).unwrap() as usize, bits as usize]);
        let zero = boxed((-0.0f64).to_bits());
        let nan = boxed(0x7ff8_1234_5678_abcd);
        let words = [
            single((-0.0f32).to_bits()),
            single(0x7fc0_1234),
            zero.0.as_ptr().expose_provenance() + HEAP_TAG as usize,
            nan.0.as_ptr().expose_provenance() + HEAP_TAG as usize,
        ];
        for l in words {
            for r in words {
                // SAFETY: ZERO and NAN own the live boxed inputs.
                let (x, y) = unsafe { arithmetic_pair(l, r) }.unwrap();
                for (v, raw) in [(x, l), (y, r)] {
                    if raw as u32 == SINGLE_TAG {
                        assert!(matches!(v, Real::Single(bits) if bits == (raw >> 32) as u32));
                    } else {
                        assert!(
                            matches!(v, Real::Double(bits) if Some(bits) == unsafe { double_bits(raw) })
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn ratio_rounds_once_or_keeps_exact_components() {
        use crate::{
            abi::{DOUBLE_LAYOUT, HEAP_TAG},
            data::{Numbers, Words},
            verify::header,
        };
        let storage = Words([
            header(DOUBLE_LAYOUT, 2).unwrap() as usize,
            2.5f64.to_bits() as usize,
        ]);
        let double = storage.0.as_ptr().expose_provenance() + HEAP_TAG as usize;
        let single = ((2.5f32.to_bits() as usize) << 32) | SINGLE_TAG as usize;
        let mut pins = Numbers::default();
        for (peer, wide, limit) in [(single, false, 1i128 << 24), (double, true, 1i128 << 53)] {
            for (n, d) in [
                (1, 3),
                (-2, 5),
                (limit, 3),
                (-limit, 3),
                (3, limit),
                (limit + 3, 3),
                (-limit - 3, 3),
                (3, limit + 3),
            ] {
                let ratio = pins.rational(n, d).unwrap();
                for (l, r) in [(ratio, peer), (peer, ratio)] {
                    // SAFETY: STORAGE and PINS remain live. The test runs
                    // under the default masked nearest-even environment.
                    let pair = unsafe { arithmetic_pair(l, r) };
                    if n.abs() > limit || d > limit {
                        assert!(pair.is_none());
                        continue;
                    }
                    let (x, y) = pair.unwrap();
                    for (value, raw) in [(x, l), (y, r)] {
                        let expected = unsafe { Real::decode(raw) }.unwrap().widened(wide);
                        assert_eq!(value.widened(wide), expected);
                    }
                }
            }
        }
    }
}
