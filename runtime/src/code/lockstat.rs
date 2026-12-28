// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! EGCL_LOCK_TRACE: heap lock contention by call site. Each acquisition
//! counts against its site (a `locked!` helper's name, or the caller's
//! source location), with whether it had to wait, how long it waited and
//! how long it held the lock. The table prints to stderr, busiest holder
//! first, each time a team leaves parallel mode, and then resets.
//! Without the variable, acquiring costs one relaxed load more.
#[cfg(target_family = "wasm")]
use crate::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
use std::collections::HashMap;
use std::panic::Location;
use std::sync::{Mutex, MutexGuard, OnceLock};
use crate::time::Instant;

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub(super) enum Site {
    Named(&'static str),
    Caller(&'static Location<'static>),
    /// An environment access: its mode and first argument.
    Access(u32, usize),
    /// A symbol cell operation: its mode.
    Symbol(u32),
}

impl std::fmt::Display for Site {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Site::Named(name) => f.write_str(name),
            Site::Caller(at) => write!(f, "{}:{}", at.file(), at.line()),
            Site::Access(mode, first) => write!(f, "access-{mode}/{first:#x}"),
            Site::Symbol(mode) => write!(f, "symbol-{mode}"),
        }
    }
}

#[derive(Default)]
struct Stat {
    acquired: u64,
    contended: u64,
    wait_ns: u64,
    held_ns: u64,
}

fn enabled() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| std::env::var_os("EGCL_LOCK_TRACE").is_some())
}

fn stats() -> &'static Mutex<HashMap<Site, Stat>> {
    static STATS: OnceLock<Mutex<HashMap<Site, Stat>>> = OnceLock::new();
    STATS.get_or_init(Default::default)
}

/// The heap lock, held. With tracing, records the hold time on drop.
pub(super) struct HeapGuard<'a> {
    _guard: MutexGuard<'a, ()>,
    traced: Option<(Site, Instant)>,
}

impl Drop for HeapGuard<'_> {
    fn drop(&mut self) {
        if let Some((site, start)) = self.traced.take() {
            let held = start.elapsed().as_nanos() as u64;
            stats().lock().unwrap().entry(site).or_default().held_ns += held;
        }
    }
}

fn relock<'a>(result: std::sync::LockResult<MutexGuard<'a, ()>>) -> MutexGuard<'a, ()> {
    result.unwrap_or_else(std::sync::PoisonError::into_inner)
}

pub(super) fn acquire(heap: &Mutex<()>, site: Site) -> HeapGuard<'_> {
    if !enabled() {
        return HeapGuard { _guard: relock(heap.lock()), traced: None };
    }
    let (guard, waited) = match heap.try_lock() {
        Ok(guard) => (guard, None),
        Err(std::sync::TryLockError::Poisoned(p)) => (p.into_inner(), None),
        Err(std::sync::TryLockError::WouldBlock) => {
            let start = Instant::now();
            let guard = relock(heap.lock());
            (guard, Some(start.elapsed().as_nanos() as u64))
        }
    };
    {
        let mut table = stats().lock().unwrap();
        let stat = table.entry(site).or_default();
        stat.acquired += 1;
        if let Some(ns) = waited {
            stat.contended += 1;
            stat.wait_ns += ns;
        }
    }
    HeapGuard { _guard: guard, traced: Some((site, Instant::now())) }
}

/// Print and reset the table.
pub(super) fn report() {
    if !enabled() {
        return;
    }
    let mut rows: Vec<(Site, Stat)> = stats().lock().unwrap().drain().collect();
    if rows.is_empty() {
        return;
    }
    rows.sort_by_key(|(_, s)| std::cmp::Reverse(s.held_ns + s.wait_ns));
    eprintln!("lock-trace {:>10} {:>10} {:>10} {:>10}  site", "acquired", "contended", "wait-ms", "held-ms");
    for (site, s) in rows {
        eprintln!(
            "lock-trace {:>10} {:>10} {:>10.1} {:>10.1}  {site}",
            s.acquired,
            s.contended,
            s.wait_ns as f64 / 1e6,
            s.held_ns as f64 / 1e6
        );
    }
}
