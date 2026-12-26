// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A fixed read-only report. In particular, never serialize a Lisp message,
//! printed object, thread name, function name, argument or environment.
use super::*;

#[cfg(target_os = "linux")]
use crate::diagnostic_protocol::{self as wire, LIMIT, Query, Sample};
#[cfg(not(target_os = "linux"))]
const LIMIT: usize = 64 * 1024;
static STARTS: AtomicU64 = AtomicU64::new(0);
static DISPATCHES: AtomicU64 = AtomicU64::new(0);
static COLLECTIONS: AtomicU64 = AtomicU64::new(0);
static PROMOTIONS: AtomicU64 = AtomicU64::new(0);

pub(in crate::code) fn count(kind: &str) {
    let counter = match kind {
        "start" => &STARTS,
        "dispatch" => &DISPATCHES,
        "gc-moved" => &COLLECTIONS,
        "promotion" => &PROMOTIONS,
        _ => return,
    };
    counter.fetch_add(1, Ordering::Relaxed);
}

pub(super) fn json(
    snapshot: Option<&Snapshot>,
    ctx: Option<&PollContext<'_>>,
    condition: Option<&str>,
    restarts: &[String],
) -> String {
    let mut s = format!(
        "{{\"version\":1,\"pid\":{},\"uptime_us\":{},\"counters_enabled\":{},\"counters\":{{\"starts\":{},\"dispatches\":{},\"collections\":{},\"promotions\":{}}}",
        std::process::id(),
        micros(),
        crate::code::flight::observing(),
        STARTS.load(Ordering::Relaxed),
        DISPATCHES.load(Ordering::Relaxed),
        COLLECTIONS.load(Ordering::Relaxed),
        PROMOTIONS.load(Ordering::Relaxed)
    );
    #[cfg(target_os = "linux")]
    if let Ok(fds) = std::fs::read_dir("/proc/self/fd") {
        let _ = write!(s, ",\"open_fds\":{}", fds.count().saturating_sub(1));
    }
    #[cfg(target_os = "linux")]
    if let Some([_, _, _, live, _, majors, _]) = *LAST_GC.lock().unwrap() {
        if majors > 0 {
            let _ = write!(
                s,
                ",\"major_collections\":{majors},\"live_at_last_major_bytes\":{live}"
            );
        }
    }
    fn identifier(name: &str) -> String {
        name.chars()
            .take(64)
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                    c
                } else {
                    '?'
                }
            })
            .collect()
    }
    if let Some(name) = condition {
        let _ = write!(s, ",\"condition\":\"{}\"", identifier(name));
    }
    s.push_str(",\"restarts\":[");
    for (i, name) in restarts.iter().take(16).enumerate() {
        if i != 0 {
            s.push(',');
        }
        let _ = write!(s, "\"{}\"", identifier(name));
    }
    s.push(']');
    let Some(snapshot) = snapshot else {
        s.push_str(",\"unavailable\":true}");
        return s;
    };
    let [threads, fibers, ready, timers] = snapshot.scheduler;
    let _ = write!(
        s,
        ",\"threads\":{threads},\"fibers\":{fibers},\"ready\":{ready},\"timers\":{timers},\"executions\":["
    );
    let mut truncated = fibers > FIBERS;
    for (i, row) in snapshot.rows.iter().enumerate() {
        // At most 16 numeric frames plus fixed scalar fields per row.
        if s.len() > LIMIT - 2048 {
            truncated = true;
            break;
        }
        if i != 0 {
            s.push(',');
        }
        let _ = write!(
            s,
            "{{\"id\":{},\"state\":\"{:?}\",\"wait\":\"{}\"",
            row.id >> 1,
            row.state,
            row.wait
        );
        if let Some(carrier) = row.carrier {
            let _ = write!(s, ",\"carrier\":{}", carrier >> 1);
        }
        if let Some(edge) = snapshot.waits.get(&row.id) {
            let _ = write!(
                s,
                ",\"elapsed_us\":{},\"timed\":{}",
                snapshot.at.saturating_sub(edge.wait.since),
                edge.wait.timed
            );
            if let Some(target) = edge.target {
                let _ = write!(s, ",\"target\":{}", target >> 1);
            }
        }
        let (source, stack) = row.stack(ctx, &snapshot.symbols);
        let _ = write!(s, ",\"source\":\"{}\",\"frames\":[", source);
        if let Some(stack) = stack {
            for (i, f) in stack.iter().enumerate() {
                if i != 0 {
                    s.push(',');
                }
                let _ = write!(s, "[{},{}]", f.definition, f.tier);
            }
        }
        s.push_str("]}");
    }
    let _ = write!(s, "],\"truncated\":{truncated}}}");
    debug_assert!(s.len() <= LIMIT);
    s
}

#[cfg(target_os = "linux")]
fn allowed(uid: libc::uid_t, expected: libc::uid_t) -> bool {
    uid == expected
}

#[cfg(target_os = "linux")]
static LAST_GC: Mutex<Option<[usize; 7]>> = Mutex::new(None);

// Only the collector reads the heap. The socket thread copies these
// numbers, even if the application is blocked in foreign code.
#[cfg(target_os = "linux")]
pub(in crate::code) fn collected(heap: &ConsSpace) {
    if ENABLED.load(Ordering::Relaxed) {
        *LAST_GC.lock().unwrap() = Some(heap.memory_summary());
    }
}

#[cfg(target_os = "linux")]
fn memory() -> String {
    let mut text = String::new();
    if let Ok(status) = std::fs::read_to_string("/proc/self/status") {
        for line in status.lines() {
            if matches!(
                line.split_whitespace().next(),
                Some("VmSize:" | "VmRSS:" | "VmHWM:" | "VmSwap:")
            ) {
                let _ = writeln!(text, "{line}");
            }
        }
    }
    let sample = *LAST_GC.lock().unwrap();
    if let Some([allocated, committed, reserved, live, gcs, majors, us]) = sample {
        let _ = writeln!(
            text,
            "Heap at GC #{gcs} (major collections {majors}, total GC pause {us} us)"
        );
        let _ = writeln!(
            text,
            "Cumulative allocation {allocated} bytes, live at last major GC {live} bytes"
        );
        let _ = writeln!(
            text,
            "Heap arenas {committed} committed, {reserved} reserved bytes"
        );
    } else {
        text.push_str("Heap sample unavailable until first GC\n");
    }
    text
}

#[cfg(target_os = "linux")]
fn serve(mut stream: std::os::unix::net::UnixStream, uid: u32) -> std::io::Result<()> {
    use std::io::Write;
    if !allowed(wire::peer(&stream)?.uid, uid) || unsafe { libc::geteuid() } != uid {
        return Ok(());
    }
    let timeout = Some(Duration::from_millis(250));
    stream.set_read_timeout(timeout)?;
    stream.set_write_timeout(timeout)?;
    let query = Query::read(&mut stream)?;
    let data = match query {
        Query::Counters => String::new(),
        Query::Memory => memory(),
        Query::Recording => crate::code::flight::snapshot(false),
        Query::Report => {
            let (requests, _) = super::requests();
            json(requests.first(), None, None, &[])
        }
        Query::Threads => {
            let (requests, mut text) = super::requests();
            if let Some(snapshot) = requests.first() {
                text = snapshot.render(None, true);
            } else if text.is_empty() {
                text.push_str("No active Lisp team");
            }
            text
        }
    };
    if data.len() > query.limit() {
        return Ok(());
    }
    Sample {
        us: micros(),
        values: [&STARTS, &DISPATCHES, &COLLECTIONS, &PROMOTIONS]
            .map(|c| c.load(Ordering::Relaxed)),
    }
    .write(&mut stream)?;
    stream.write_all(data.as_bytes())
}

#[cfg(target_os = "linux")]
pub(super) fn start() -> std::io::Result<()> {
    use std::os::unix::net::UnixListener;
    if std::env::var("EGCL_DIAGNOSTICS").as_deref() != Ok("1") {
        return Ok(());
    }
    let uid = unsafe { libc::geteuid() };
    let listener = UnixListener::bind_addr(&wire::address(uid, std::process::id())?)?;
    crate::code::flight::enable_counters();
    ENABLED.store(true, Ordering::Release);
    thread::Builder::new()
        .name("egcl-report".into())
        .spawn(move || {
            for stream in listener.incoming().flatten() {
                let _ = serve(stream, uid);
            }
        })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    #[cfg(target_os = "linux")]
    fn deny_other_users() {
        assert!(!allowed(1001, 1000));
        assert!(allowed(1000, 1000));
    }
    #[test]
    fn bound_and_redact() {
        let mut state = State::default();
        for id in 0..4096 {
            let mut r = Record::default();
            r.dump.name = Some("private".into());
            state.threads.insert(id * 2, r);
        }
        let snap = Snapshot::begin(&mut state, Instant::now());
        let data = json(Some(&snap), None, Some("x\"y"), &[]);
        assert!(data.len() <= LIMIT && data.contains("\"truncated\":true"));
        assert!(!data.contains("private"));
    }
}
