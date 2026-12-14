// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Native entry for a zero-argument Lisp callable under exclusive heap ownership.
use super::{PollMode, Window};
use std::thread::{Builder, Scope, ScopedJoinHandle};

struct Entry<'a> {
    window: &'a mut Window,
    callable: usize,
    external: &'a mut [usize],
}

// SAFETY: Constructed only by spawn_scoped for an idle window. Its raw
// pointers reference owned mappings and heap storage, not the old native
// stack. The scope holds both unique borrows until the worker exits. No
// live compilation callback, recovery route or Execution crosses threads.
unsafe impl Send for Entry<'_> {}

impl Entry<'_> {
    fn run(self) -> Result<usize, usize> {
        // SAFETY: The caller supplied a trusted callable and all outside
        // roots. Build the execution and GC stack boundary on this thread.
        let [count, primary, ..] = unsafe {
            self.window.enter_callable(
                self.callable,
                &[],
                Some(self.external),
                None,
                PollMode::Forced,
                None,
            )
        }?;
        Ok(if count == 0 {
            self.window.conses.nil()
        } else {
            primary
        })
    }
}

impl Window {
    /// Start a native worker with exclusive use of this idle window.
    /// Join returns the primary Lisp value or a pending transfer token.
    /// The owner must root the result before another collection.
    ///
    /// # Safety
    /// The callable must be a valid zero-argument function of this window.
    /// Follow [Self::invoke_with_gc] for root and stack requirements.
    /// All reachable native resources and callbacks must permit execution
    /// on a different OS thread. No other execution may use this heap.
    pub unsafe fn spawn_scoped<'scope, 'env: 'scope>(
        &'scope mut self,
        scope: &'scope Scope<'scope, 'env>,
        name: &str,
        callable: usize,
        external: &'scope mut [usize],
    ) -> std::io::Result<ScopedJoinHandle<'scope, Result<usize, usize>>> {
        if name.contains('\0') {
            return Err(std::io::ErrorKind::InvalidInput.into());
        }
        let entry = Entry {
            window: self,
            callable,
            external,
        };
        Builder::new()
            .name(name.into())
            .stack_size(8 << 20)
            .spawn_scoped(scope, move || entry.run())
    }
}
