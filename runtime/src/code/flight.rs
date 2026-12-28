// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Process-wide timeline. Producers never wait for another producer or
//! for formatting. A single bounded ring keeps history after thread exit.
#[cfg(target_family = "wasm")]
use crate::host as std;
use crate::time::Instant;
use std::{
    cell::Cell,
    collections::VecDeque,
    fmt::Write,
    sync::{
        Mutex, OnceLock,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::Duration,
};

const CAP: usize = 4096;
// Fixed at startup. A live client needs counters without recording.
static OBSERVE: AtomicBool = AtomicBool::new(false);
static RECORDER: OnceLock<Recorder> = OnceLock::new();
thread_local! { static IDS: Cell<(usize,usize)> = const { Cell::new((0,0)) }; }

#[derive(Clone, Copy)]
struct Event {
    us: u64,
    duration: u64,
    kind: &'static str,
    value: usize,
    thread: usize,
    fiber: usize,
}

#[derive(Clone, Default)]
struct History {
    events: VecDeque<Event>,
    dropped: usize,
}

impl History {
    fn append(&mut self, event: Event) {
        if self.events.len() == CAP {
            self.events.pop_front();
            self.dropped += 1;
        }
        self.events.push_back(event);
    }

    fn json(&self, trigger: &'static str) -> String {
        let mut out = format!(
            "{{\"version\":1,\"trigger\":\"{trigger}\",\"dropped\":{},\"events\":[",
            self.dropped
        );
        for (i, e) in self.events.iter().enumerate() {
            if i != 0 {
                out.push(',');
            }
            let _ = write!(
                out,
                "{{\"us\":{},\"duration_us\":{},\"kind\":\"{}\",\"value\":{},\"thread\":{},\"fiber\":{}}}",
                e.us, e.duration, e.kind, e.value, e.thread, e.fiber
            );
        }
        out.push_str("]}");
        out
    }
}

struct State {
    live: History,
    frozen: History,
    cause: &'static str,
    next: Instant,
    kick: Instant,
    fired: bool,
}

struct Recorder {
    origin: Instant,
    state: Mutex<State>,
    missed: AtomicUsize,
    threshold: Option<Duration>,
    watchdog: Option<Duration>,
    cooldown: Duration,
    repeat: bool,
}

fn setting(key: &str) -> Option<Duration> {
    let ms: u64 = std::env::var(key).ok()?.parse().ok()?;
    (1..=86_400_000)
        .contains(&ms)
        .then(|| Duration::from_millis(ms))
}

pub(super) fn enable_counters() {
    OBSERVE.store(true, Ordering::Release);
}

#[inline]
pub(super) fn observing() -> bool {
    OBSERVE.load(Ordering::Relaxed)
}

pub(super) fn configure() -> Option<Duration> {
    let watchdog = setting("EGCL_WATCHDOG_MS");
    let threshold = setting("EGCL_SLOW_MS");
    if watchdog.is_none()
        && threshold.is_none()
        && std::env::var("EGCL_FLIGHT").as_deref() != Ok("1")
    {
        return None;
    }
    let origin = Instant::now();
    RECORDER.get_or_init(|| Recorder {
        origin,
        threshold,
        watchdog,
        cooldown: setting("EGCL_COOLDOWN_MS").unwrap_or(Duration::from_secs(10)),
        repeat: std::env::var("EGCL_WATCHDOG_REPEAT").as_deref() == Ok("1"),
        missed: AtomicUsize::new(0),
        state: Mutex::new(State {
            live: History {
                events: VecDeque::with_capacity(CAP),
                dropped: 0,
            },
            frozen: History {
                events: VecDeque::with_capacity(CAP),
                dropped: 0,
            },
            cause: "none",
            next: origin,
            kick: origin,
            fired: false,
        }),
    });
    enable_counters();
    watchdog
}

#[inline]
pub(super) fn active() -> bool {
    RECORDER.get().is_some()
}

pub(super) fn mount(thread: usize, fiber: usize) {
    if active() {
        IDS.set((thread >> 1, fiber >> 1));
    }
}

impl Recorder {
    fn freeze(&self, s: &mut State, now: Instant, cause: &'static str) {
        s.next = now + self.cooldown;
        s.cause = cause;
        s.frozen.events.clone_from(&s.live.events);
        s.frozen.dropped = s.live.dropped + self.missed.load(Ordering::Relaxed);
    }
}

#[inline]
pub(super) fn emit(kind: &'static str, value: usize, start: Option<Instant>) {
    if observing() {
        record(kind, value, start);
    }
}

fn record(kind: &'static str, value: usize, start: Option<Instant>) {
    super::team::diagnostics::report::count(kind);
    let Some(rec) = RECORDER.get() else { return };
    let Ok(mut s) = rec.state.try_lock() else {
        rec.missed.fetch_add(1, Ordering::Relaxed);
        return;
    };
    let now = Instant::now();
    let duration = now.duration_since(start.unwrap_or(now));
    let (thread, fiber) = IDS.get();
    s.live.append(Event {
        us: now.duration_since(rec.origin).as_micros() as u64,
        duration: duration.as_micros() as u64,
        kind,
        value,
        thread,
        fiber,
    });
    if now >= s.next && rec.threshold.is_some_and(|t| duration >= t) {
        rec.freeze(&mut s, now, kind);
    }
}

pub(super) fn kick() {
    if let Some(rec) = RECORDER.get() {
        let mut s = rec.state.lock().unwrap();
        s.kick = Instant::now();
        s.fired = false;
    }
}

#[cfg(unix)]
pub(super) fn expired() -> bool {
    let Some(rec) = RECORDER.get() else {
        return false;
    };
    let mut s = rec.state.lock().unwrap();
    let now = Instant::now();
    if (!s.fired || rec.repeat)
        && now >= s.next
        && rec
            .watchdog
            .is_some_and(|d| now.duration_since(s.kick) >= d)
    {
        s.fired = true;
        rec.freeze(&mut s, now, "watchdog");
        return true;
    }
    false
}

pub(super) fn snapshot(frozen: bool) -> String {
    let Some(rec) = RECORDER.get() else {
        return History::default().json("disabled");
    };
    let (history, trigger) = {
        let s = rec.state.lock().unwrap();
        if frozen {
            (s.frozen.clone(), s.cause)
        } else {
            let mut h = s.live.clone();
            h.dropped += rec.missed.load(Ordering::Relaxed);
            (h, "explicit")
        }
    };
    history.json(trigger)
}

#[test]
fn bounded_stream_preserves_order() {
    let mut history = History::default();
    for i in 0..CAP + 10 {
        history.append(Event {
            us: i as u64,
            duration: 0,
            kind: "test",
            value: i,
            thread: 1,
            fiber: 2,
        });
    }
    assert_eq!(history.dropped, 10);
    assert_eq!(history.events.len(), CAP);
    assert_eq!(history.events[0].value, 10);
    assert!(history.json("explicit").len() < 1024 * 1024);
}
