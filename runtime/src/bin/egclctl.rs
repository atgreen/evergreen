// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#[cfg(not(any(target_os = "linux", target_os = "macos")))]
fn main() -> std::process::ExitCode {
    eprintln!("egclctl requires Linux or macOS");
    std::process::ExitCode::FAILURE
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
fn main() -> std::process::ExitCode {
    match client::run() {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) if e.kind() == std::io::ErrorKind::BrokenPipe => std::process::ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("egclctl: {e}");
            std::process::ExitCode::FAILURE
        }
    }
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
mod client {
    use egcl_runtime::diagnostic_protocol::{self as wire, COUNTERS, Query, Sample};
    use std::{
        io::{self, Read, Write},
        time::Duration,
    };

    const HELP:&str="Usage: egclctl PID [report [--json] | threads | memory | counters [--watch [SECONDS]] | recording]
       egclctl PID --rates SECONDS

Start egcl with EGCL_DIAGNOSTICS=1 under the same user.
The default report and flight recording are JSON. Recording needs EGCL_FLIGHT=1.
--rates adds rates to a report. --watch prints counter rates every second by default.";

    fn invalid(message: &str) -> io::Error {
        io::Error::new(io::ErrorKind::InvalidInput, message)
    }

    fn interval(s: &str) -> io::Result<Duration> {
        s.parse::<f64>()
            .ok()
            .filter(|s| (0.01..=3600.0).contains(s))
            .map(Duration::from_secs_f64)
            .ok_or_else(|| invalid("interval must be 0.01 to 3600 seconds"))
    }

    fn fetch(pid: u32, query: Query) -> io::Result<(Sample, String)> {
        let uid = unsafe { libc::geteuid() };
        let mut stream = wire::connect(uid, pid).map_err(|e| {
            io::Error::new(
                e.kind(),
                format!("cannot connect to {pid}: {e}. Start egcl with EGCL_DIAGNOSTICS=1"),
            )
        })?;
        let peer = wire::peer(&stream)?;
        if peer.uid != uid || peer.pid != pid {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "unexpected EGCL peer identity",
            ));
        }
        stream.set_read_timeout(Some(Duration::from_secs(2)))?;
        stream.write_all(&[wire::VERSION, query as u8])?;
        let sample = Sample::read(&mut stream)?;
        let mut payload = String::new();
        stream
            .take(query.limit() as u64 + 1)
            .read_to_string(&mut payload)?;
        if payload.len() > query.limit() {
            return Err(invalid("oversized diagnostic response"));
        }
        Ok((sample, payload))
    }

    fn rates(before: &Sample, after: &Sample) -> io::Result<[f64; 4]> {
        if before.us >= after.us {
            return Err(invalid("process restarted or clock did not advance"));
        }
        let mut values = [0.; 4];
        for (i, value) in values.iter_mut().enumerate() {
            let delta = after.values[i]
                .checked_sub(before.values[i])
                .ok_or_else(|| invalid("counter reset"))?;
            *value = delta as f64 * 1e6 / (after.us - before.us) as f64;
        }
        Ok(values)
    }

    pub(super) fn run() -> io::Result<()> {
        let args: Vec<_> = std::env::args().skip(1).collect();
        let mut out = io::stdout().lock();
        match args.first().map(String::as_str) {
            Some("--help" | "-h") => return writeln!(out, "{HELP}"),
            Some("--version") => return writeln!(out, "egclctl {}", env!("CARGO_PKG_VERSION")),
            _ => {}
        }
        let pid = args
            .first()
            .and_then(|p| p.parse::<u32>().ok())
            .filter(|&p| p > 0 && p <= i32::MAX as u32)
            .ok_or_else(|| invalid(HELP))?;
        let tail: Vec<_> = args[1..].iter().map(String::as_str).collect();
        let mut previous = None;
        let query = match tail.as_slice() {
            [] | ["report"] | ["report", "--json"] => Query::Report,
            ["threads"] => Query::Threads,
            ["memory"] => Query::Memory,
            ["recording"] => Query::Recording,
            ["counters"] => Query::Counters,
            ["--rates", secs] => {
                let delay = interval(secs)?;
                previous = Some(fetch(pid, Query::Counters)?.0);
                std::thread::sleep(delay);
                Query::Report
            }
            ["counters", "--watch"] | ["counters", "--watch", _] => {
                let delay = interval(tail.get(2).copied().unwrap_or("1"))?;
                let mut last = fetch(pid, Query::Counters)?.0;
                writeln!(
                    out,
                    "{:<16} {:>12} {:>14} {:>14}",
                    "starts/s", "dispatches/s", "collections/s", "promotions/s"
                )?;
                loop {
                    std::thread::sleep(delay);
                    let next = fetch(pid, Query::Counters)?.0;
                    let [a, b, c, d] = rates(&last, &next)?;
                    writeln!(out, "{a:<16.2} {b:>12.2} {c:>14.2} {d:>14.2}")?;
                    last = next;
                }
            }
            _ => return Err(invalid(HELP)),
        };
        let (sample, mut payload) = fetch(pid, query)?;
        if query == Query::Counters {
            for (name, value) in COUNTERS.iter().zip(sample.values) {
                writeln!(out, "{name} {value}")?;
            }
            return Ok(());
        }
        if let Some(before) = previous {
            let rate = rates(&before, &sample)?;
            if payload.pop() != Some('}') {
                return Err(invalid("invalid JSON report"));
            }
            let entries = COUNTERS
                .iter()
                .zip(rate)
                .map(|(key, r)| format!("\"{key}\":{r}"))
                .collect::<Vec<_>>()
                .join(",");
            return writeln!(out, "{payload},\"rates_per_second\":{{{entries}}}}}");
        }
        if payload.is_empty() {
            return Err(invalid("no diagnostic data"));
        }
        writeln!(out, "{}", payload.trim_end())
    }

    #[test]
    fn rate_checks() {
        assert!(interval("NaN").is_err());
        let a = Sample {
            us: 10,
            values: [0; 4],
        };
        let b = Sample {
            us: 500010,
            values: [1; 4],
        };
        assert_eq!(rates(&a, &b).unwrap(), [2.; 4]);
        assert!(rates(&b, &a).is_err());
    }
}
