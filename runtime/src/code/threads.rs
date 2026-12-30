// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Native entry for a zero-argument Lisp callable under exclusive heap ownership.
use super::{PollMode, Window};
use crate::abi;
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

use super::{Execution, Packets, PollContext, control::Chain};

pub(super) enum Handoff {
    Queued(usize),
    Finished(usize),
}

impl Handoff {
    pub(super) fn root(&mut self) -> &mut usize {
        match self {
            Self::Queued(value) | Self::Finished(value) => value,
        }
    }
}

// A buffer-call PC has no stack map. Queue the callable here and only
// relinquish the heap at the next mapped poll. Completion stays rooted
// until the caller consumes it, including across additional collections.
pub(super) unsafe fn request(exec: &mut Execution, mode: u32, args: &[usize]) -> usize {
    let Some(ctx) = (unsafe { exec.context.cast::<PollContext>().as_mut() }) else {
        exec.pending = exec.storage_error;
        return exec.nil;
    };
    if exec.thread_id != 0
        || unsafe { exec.team.cast::<super::team::Team>().as_ref() }.is_some_and(|t| t.busy())
    {
        exec.pending = exec.storage_error;
        return exec.nil;
    }
    match (mode, args) {
        (abi::ENV_STAGE_WORKER, &[callable]) if ctx.handoff.is_none() && ctx.route.is_none() => {
            if !callable_value(exec, ctx, callable) {
                exec.pending = exec.type_error;
                return exec.nil;
            }
            ctx.handoff = Some(Handoff::Queued(callable));
            exec.poll = Some(super::poll);
            exec.poll_requested = true;
            exec.nil
        }
        (abi::ENV_WORKER_RESULT, []) if matches!(ctx.handoff, Some(Handoff::Finished(_))) => {
            let Some(Handoff::Finished(value)) = ctx.handoff.take() else {
                unreachable!()
            };
            value
        }
        _ => {
            exec.pending = exec.type_error;
            exec.nil
        }
    }
}

/// A closure, or the callable of an installed body.
pub(super) fn callable_value(exec: &Execution, ctx: &PollContext, callable: usize) -> bool {
    let heap = unsafe { &*exec.heap.cast::<super::ConsSpace>() };
    heap.objects.layout(callable) == Some(crate::abi::CALLABLE_LAYOUT)
        || ctx
            .bodies
            .iter()
            .chain(ctx.helpers.iter().flat_map(|a| a.code.bodies.iter()))
            .any(|b| {
                std::ptr::from_ref(&*b.callable).addr() | crate::abi::CALLABLE_TAG as usize == callable
            })
}

/// Thread operation 35: the Lisp function the runtime calls, nested at the
/// caller's call site, when a body is entered with the wrong number of
/// arguments. Kept for this invocation and traced like a handshake.
pub(super) fn set_arity_signaller(exec: &mut Execution, callable: usize) -> usize {
    let Some(ctx) = (unsafe { exec.context.cast::<PollContext>().as_mut() }) else {
        return exec.nil;
    };
    if !callable_value(exec, ctx, callable) {
        exec.pending = exec.type_error;
        return exec.nil;
    }
    ctx.arity_signaller = Some(callable);
    exec.nil
}

/// Thread operation 36: the Lisp function foreign callbacks enter
/// (callback.rs). Kept for this invocation and traced like the arity
/// signaller.
pub(super) fn set_callback_dispatcher(exec: &mut Execution, callable: usize) -> usize {
    let Some(ctx) = (unsafe { exec.context.cast::<PollContext>().as_mut() }) else {
        return exec.nil;
    };
    if !callable_value(exec, ctx, callable) {
        exec.pending = exec.type_error;
        return exec.nil;
    }
    ctx.callback_dispatcher = Some(callable);
    exec.nil
}

/// Thread operation 30: run a callable on this thread at its next poll,
/// nested below the interrupted code (INTERRUPT-THREAD). Returns NIL, or
/// 0 when an interrupt is already queued. Stage 0 of eg2-ynwn.19: this
/// thread only, while no worker runs and outside another interrupt.
pub(super) unsafe fn handshake(exec: &mut Execution, args: &[usize]) -> usize {
    let (Some(ctx), &[abi::thread_op::HANDSHAKE, callable]) = (unsafe { exec.context.cast::<PollContext>().as_mut() }, args) else {
        exec.pending = exec.type_error;
        return exec.nil;
    };
    let busy = unsafe { exec.team.cast::<super::team::Team>().as_ref() }.is_some_and(|t| t.busy());
    if !super::INTERRUPTS_SUPPORTED || busy || !exec.boundary.is_null() || !callable_value(exec, ctx, callable) {
        exec.pending = exec.type_error;
        return exec.nil;
    }
    if ctx.handshake.is_some() {
        return 0;
    }
    ctx.handshake = Some(callable);
    exec.poll = Some(super::poll);
    exec.poll_requested = true;
    exec.nil
}

struct Active<'a> {
    exec: &'a mut Execution,
    callable: usize,
}

// SAFETY: dispatch builds a new execution, borrowing shared runtime data
// exclusively for the scope. The parent is suspended with all roots
// copied out. No parent stack cursor or live compiler callback is reused.
unsafe impl Send for Active<'_> {}

impl Active<'_> {
    fn run(self) -> Result<usize, usize> {
        let mut prefix = [0; 4];
        let args = [0; 6];
        let status = unsafe {
            super::egcl_enter(
                self.exec,
                self.callable,
                0,
                args.as_ptr(),
                prefix.as_mut_ptr(),
            )
        };
        if status != 0 {
            return Err(self.exec.pending);
        }
        Ok(if prefix[0] == 0 {
            self.exec.nil
        } else {
            prefix[1]
        })
    }
}

// Called only after the safepoint walker verified the entire parent chain.
pub(super) unsafe fn dispatch(
    exec: &mut Execution,
    ctx: &mut PollContext,
    slots: &mut [usize],
) -> usize {
    let Some(Handoff::Queued(callable)) = ctx.handoff.take() else {
        unreachable!()
    };
    let parent = unsafe { &mut *exec.chain.cast::<Chain>() };
    let packets = unsafe { &mut *exec.packets.cast::<Packets>() };
    let mut roots = slots.to_vec();
    roots.extend_from_slice(ctx.external);
    roots.extend(packets.roots().chain(parent.local_roots()).map(|v| *v));
    // The synchronous child has no team of its own. Publish the
    // parent's quiescent handles with the other external roots.
    let team_start = roots.len();
    let team = unsafe { exec.team.cast::<super::team::Team>().as_ref() };
    if let Some(team) = team {
        team.trace(|root| roots.push(*root));
    }
    // The child runs as this thread. Lend it this thread's handle, or a
    // slot where CURRENT-THREAD can install the first one.
    let team_end = roots.len();
    let handle = match team {
        Some(team) => team.thread_handle(exec.thread_id),
        None => ctx.thread_handle.map(|i| ctx.external[i]),
    };
    roots.push(handle.unwrap_or(exec.nil));
    let mut child_chain = parent.child();
    let mut child_packets = Packets::default();
    let mut context = PollContext {
        before_env_write: ctx.before_env_write,
        handoff: None,
        handshake: None,
        arity_signaller: None,
        callback_dispatcher: None,
        live: None,
        closure_bindings: ctx.closure_bindings,
        bodies: ctx.bodies,
        bindings: ctx.bindings,
        epochs: ctx.epochs,
        dependents: ctx.dependents,
        route: None,
        moved: 0,
        packet_moves: 0,
        callers: 0,
        registry: ctx
            .registry
            .iter()
            .copied()
            .chain(ctx.live.iter().flat_map(super::live::Live::ranges))
            .collect(),
        helpers: ctx.helpers.as_deref_mut(),
        force: ctx.force,
        keep_armed: true,
        external: &mut roots,
        thread_handle: Some(team_end),
        literal_roots: ctx.literal_roots,
        profiles: ctx.profiles,
        profile_base: ctx.profile_base,
    };
    let mut child = Execution {
        team: std::ptr::null(),
        scratch: child_packets.scratch.as_mut_ptr(),
        capacity: 0,
        packets: std::ptr::from_mut(&mut child_packets).cast(),
        chain: std::ptr::from_mut(&mut child_chain).cast(),
        context: std::ptr::from_mut(&mut context).cast(),
        pending: 0,
        host_fp: 0,
        inline_entry: 0,
        deopts: 0,
        boundary: std::ptr::null(),
        interrupted: false.into(),
        stack_request: Default::default(),
        foreign_errno: 0,
        ..*exec
    };
    // The only thread runs the child itself, on another stack.
    #[cfg(target_family = "wasm")]
    let outcome = super::wasm::Stack::new(8 << 20).ok_or(()).map(|stack| {
        child.wasm_reset();
        let below = super::wasm::mount(stack);
        let result = Active { exec: &mut child, callable }.run();
        super::wasm::mount(below).free();
        result
    });
    #[cfg(not(target_family = "wasm"))]
    let outcome = std::thread::scope(|scope| {
        let job = Active {
            exec: &mut child,
            callable,
        };
        Builder::new()
            .stack_size(8 << 20)
            .spawn_scoped(scope, move || job.run())
            .map(|handle| handle.join().expect("native Lisp worker panicked"))
    });
    // A failed transfer can still have moved every single root.
    exec.cons_start = child.cons_start;
    exec.cons_next = child.cons_next;
    exec.cons_end = child.cons_end;
    exec.poll_requested = child.poll_requested;
    exec.deopts += child.deopts;
    if let Some(team) = team {
        let mut updated = roots[team_start..team_end].iter();
        team.trace(|root| *root = *updated.next().unwrap());
        assert!(updated.next().is_none());
    }
    let handle = roots[team_end];
    let (homes, rest) = roots[..team_start].split_at(slots.len());
    slots.copy_from_slice(homes);
    let (external, private) = rest.split_at(ctx.external.len());
    ctx.external.copy_from_slice(external);
    for (root, value) in packets.roots().chain(parent.local_roots()).zip(private) {
        *root = *value;
    }
    if handle != exec.nil {
        match (team, ctx.thread_handle) {
            (Some(team), _) => team.adopt_thread_handle(exec.thread_id, handle),
            (None, Some(i)) => ctx.external[i] = handle,
            (None, None) => {}
        }
    }
    match outcome {
        Ok(Ok(value)) => {
            ctx.handoff = Some(Handoff::Finished(value));
            0
        }
        Ok(Err(token)) => token,
        Err(_) => exec.storage_error,
    }
}
