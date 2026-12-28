// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Clocks. Those in std::time panic on bare WebAssembly, so there the
//! host supplies milliseconds, as performance.now and Date.now do.
#[cfg(not(target_family = "wasm"))]
pub(crate) use std::time::{Instant, SystemTime, UNIX_EPOCH};

#[cfg(target_family = "wasm")]
mod host {
    use std::ops::{Add, Sub};
    use std::time::Duration;

    #[link(wasm_import_module = "egcl")]
    unsafe extern "C" {
        safe fn now() -> f64;
        safe fn unix_time() -> f64;
    }
    fn milliseconds(ms: f64) -> Duration {
        Duration::from_nanos((ms * 1e6) as u64)
    }

    /// Time since the host's origin.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
    pub struct Instant(Duration);

    impl Instant {
        pub fn now() -> Self {
            Self(milliseconds(now()))
        }
        /// The host reports no processor time, so this stands in for it.
        pub fn since_origin(&self) -> Duration {
            self.0
        }
        pub fn elapsed(&self) -> Duration {
            Self::now().saturating_duration_since(*self)
        }
        pub fn duration_since(&self, earlier: Self) -> Duration {
            self.saturating_duration_since(earlier)
        }
        pub fn saturating_duration_since(&self, earlier: Self) -> Duration {
            self.0.saturating_sub(earlier.0)
        }
    }
    impl Add<Duration> for Instant {
        type Output = Self;
        fn add(self, d: Duration) -> Self {
            Self(self.0 + d)
        }
    }
    impl Sub for Instant {
        type Output = Duration;
        fn sub(self, earlier: Self) -> Duration {
            self.saturating_duration_since(earlier)
        }
    }

    /// Time since 1970. Hosts here have no clock set before that.
    #[derive(Clone, Copy)]
    pub struct SystemTime(Duration);
    pub const UNIX_EPOCH: SystemTime = SystemTime(Duration::ZERO);

    #[derive(Debug)]
    pub struct Earlier(Duration);
    impl Earlier {
        pub fn duration(&self) -> Duration {
            self.0
        }
    }
    impl SystemTime {
        pub fn now() -> Self {
            Self(milliseconds(unix_time().max(0.0)))
        }
        pub fn duration_since(&self, earlier: Self) -> Result<Duration, Earlier> {
            self.0.checked_sub(earlier.0).ok_or_else(|| Earlier(earlier.0 - self.0))
        }
    }
}
#[cfg(target_family = "wasm")]
pub use host::{Instant, SystemTime, UNIX_EPOCH};
