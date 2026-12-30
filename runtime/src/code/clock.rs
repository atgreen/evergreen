// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Clocks, sleep and the local time zone for EGCL-PRIM:CLOCK (runtime
//! mode 37), under GET-INTERNAL-REAL-TIME, GET-INTERNAL-RUN-TIME,
//! GET-UNIVERSAL-TIME, SLEEP and the local defaults of ENCODE- and
//! DECODE-UNIVERSAL-TIME in lisp/integers.lisp. Results are fixnums.
//!
//! | op | argument     | result                                            |
//! |----|--------------|---------------------------------------------------|
//! | 0  |              | monotonic microseconds since the first call       |
//! | 1  |              | process CPU microseconds                          |
//! | 2  |              | seconds since the Unix epoch                      |
//! | 3  | microseconds | NIL, after sleeping at least that long            |
//! | 4  | Unix seconds | UTC offset in seconds east * 2 + 1 if DST applies |
//! | 5  |              | allocated bytes on the current heap              |
//! | 6  |              | cumulative collection pause microseconds         |
//! | 7  |              | wall clock nanoseconds since the Unix epoch      |
//! | 8  |              | monotonic nanoseconds since the first call        |
//!
//! Internal time units are microseconds.
use super::Execution;
use std::sync::OnceLock;
use crate::time::{Instant, SystemTime, UNIX_EPOCH};
use std::time::Duration;

/// struct tm on every 64-bit Linux C library: nine ints, then the
/// glibc, musl and bionic extensions tm_gmtoff and tm_zone.
#[cfg(unix)]
#[repr(C)]
#[derive(Default)]
struct Tm {
    fields: [i32; 8],
    isdst: i32,
    gmtoff: i64,
    zone: usize,
}

#[cfg(unix)]
unsafe extern "C" {
    fn clock_gettime(clock: i32, out: *mut [i64; 2]) -> i32;
    fn localtime_r(time: *const i64, out: *mut Tm) -> *mut Tm;
    fn tzset();
}

#[cfg(unix)]
const CLOCK_PROCESS_CPUTIME_ID: i32 = 2;

fn micros(d: Duration) -> usize {
    (d.as_micros().min(isize::MAX as u128 >> 1) as usize) << 1
}

#[cfg(target_family = "wasm")]
use super::wasm::local_offset;
#[cfg(windows)]
use super::windows::local_offset;

/// The local offset east of UTC in seconds, and whether DST applies.
#[cfg(unix)]
fn local_offset(unix: i64) -> Option<(i64, bool)> {
    let mut tm = Tm::default();
    unsafe { tzset() };
    let result = unsafe { localtime_r(&unix, &mut tm) };
    (!result.is_null()).then_some((tm.gmtoff, tm.isdst > 0))
}

pub(super) unsafe fn operation(exec: &mut Execution, args: &[usize]) -> usize {
    static START: OnceLock<Instant> = OnceLock::new();
    let fixnum = |v: usize| crate::data::fixnum_value(v).map(|n| n as isize);
    match (
        args.first().copied().and_then(fixnum),
        &args[args.len().min(1)..],
    ) {
        (Some(0), []) => micros(START.get_or_init(Instant::now).elapsed()),
        (Some(mode @ (7 | 8)), []) => {
            let ns = if mode == 7 {
                match SystemTime::now().duration_since(UNIX_EPOCH) {
                    Ok(d) => d.as_nanos() as i128,
                    Err(e) => -(e.duration().as_nanos() as i128),
                }
            } else {
                START.get_or_init(Instant::now).elapsed().as_nanos() as i128
            };
            if (-(1i128 << 62)..(1i128 << 62)).contains(&ns) {
                return (ns as usize) << 1;
            }
            let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
            let result =
                crate::data::integer_value(&mut heap.objects, &crate::bignum::Int::from_i128(ns));
            super::allocation_result(exec, result, heap.objects.due())
        }
        #[cfg(windows)]
        (Some(1), []) => micros(Duration::from_nanos(super::process_cpu_ns())),
        #[cfg(unix)]
        (Some(1), []) => {
            // A timespec: seconds and nanoseconds.
            let mut t = [0i64; 2];
            if unsafe { clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &mut t) } != 0 {
                return exec.nil;
            }
            micros(Duration::new(t[0] as u64, t[1] as u32))
        }
        // The engine reports no CPU time, so run time is real time.
        #[cfg(target_family = "wasm")]
        (Some(1), []) => micros(START.get_or_init(Instant::now).elapsed()),
        (Some(5), []) => {
            let heap = unsafe { &mut *exec.heap.cast::<super::ConsSpace>() };
            heap.advance(exec.cons_next);
            heap.allocated_bytes().min(isize::MAX as usize >> 1) << 1
        }
        (Some(6), []) => micros(unsafe { &*exec.heap.cast::<super::ConsSpace>() }.gc_pause),
        (Some(2), []) => match SystemTime::now().duration_since(UNIX_EPOCH) {
            Ok(d) => (d.as_secs() as usize) << 1,
            Err(e) => (-(e.duration().as_secs() as isize) as usize) << 1,
        },
        (Some(3), &[us]) => match fixnum(us).and_then(|n| u64::try_from(n).ok()) {
            Some(us) => {
                super::precise::sleep(Duration::from_micros(us));
                exec.nil
            }
            None => {
                exec.pending = exec.type_error;
                0
            }
        },
        (Some(4), &[unix]) => match fixnum(unix).and_then(|n| local_offset(n as i64)) {
            Some((offset, dst)) => ((offset as isize * 2 + isize::from(dst)) as usize) << 1,
            None => exec.nil,
        },
        _ => {
            exec.pending = exec.type_error;
            0
        }
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[test]
    fn utc_has_no_offset_and_tm_matches_the_c_layout() {
        assert_eq!(std::mem::size_of::<Tm>(), 56);
        // SAFETY: tests in this binary do not touch TZ concurrently.
        unsafe { std::env::set_var("TZ", "UTC") };
        assert_eq!(local_offset(0), Some((0, false)));
        unsafe { std::env::set_var("TZ", "EST5EDT,M3.2.0,M11.1.0") };
        // 2026-07-01 is in daylight time, 2026-01-01 is not.
        assert_eq!(local_offset(1_782_864_000), Some((-4 * 3600, true)));
        assert_eq!(local_offset(1_767_225_600), Some((-5 * 3600, false)));
        unsafe { std::env::remove_var("TZ") };
    }
}
