// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// OS and toolchain smoke test, independent of the eventual Lisp runtime.
use std::sync::mpsc::{sync_channel, TrySendError};
use std::thread;

fn main() {
    let (jobs, incoming) = sync_channel::<u64>(1);
    let (started, running) = sync_channel(0);
    let (resume, paused) = sync_channel(0);
    let (done, results) = sync_channel(2);
    let worker = thread::Builder::new().name("eg2-compiler".into()).spawn(move || {
        for revision in incoming {
            if revision == 1 {
                started.send(thread::current().id()).unwrap();
                paused.recv().unwrap();
            }
            done.send(revision).unwrap();
        }
    }).unwrap();
    jobs.try_send(1).unwrap();
    assert_ne!(running.recv().unwrap(), thread::current().id());
    // Redefinition and queue pressure while the compiler is paused.
    let current = 2;
    jobs.try_send(current).unwrap();
    assert!(matches!(jobs.try_send(3), Err(TrySendError::Full(3))));
    drop(jobs);
    resume.send(()).unwrap();
    let accepted: Vec<_> = results.iter().filter(|v| *v == current).collect();
    worker.join().unwrap();
    assert_eq!(accepted, vec![2]);
    println!("native thread probe passed on {}-{}-{}", std::env::consts::ARCH,
        std::env::consts::OS, if cfg!(target_env = "musl") { "musl" } else { "gnu" });
}
