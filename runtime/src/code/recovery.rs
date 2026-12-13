//! Deterministic recovery probes and native loop admission.
//! Resolve and validate every landing while both code ranges are pinned.
use super::{Execution, LoadError, Phase, PollContext, Window, poll};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transition {
    pub to: usize,
    pub operation: u32,
    pub phase: Phase,
    /// One-based occurrence in the current body since the last switch.
    pub visit: usize,
}

#[derive(Debug)]
pub struct Event {
    pub from: usize,
    pub step: Transition,
    pub moved: usize,
    pub packet_depth: usize,
    pub packet_moves: usize,
}

#[derive(Debug)]
pub struct Run {
    pub result: Result<Vec<usize>, usize>,
    pub events: Vec<Event>,
}

struct Prepared {
    from: usize,
    step: Transition,
    pc: usize,
    landing: usize,
    remaining: usize,
}

#[derive(Default)]
pub(super) struct Route {
    pub(super) rebind: Option<(usize, u32, usize)>,
    osr: Option<Osr>,
    steps: Vec<Prepared>,
    events: Vec<Event>,
}

impl Window {
    /// Replace a named binding at the first visit to a body's first
    /// mapped poll. The bool records whether publication took place.
    ///
    /// # Safety
    /// The requirements of [Window::invoke_with_gc] apply to both
    /// the original and the replacement call graphs.
    pub unsafe fn invoke_rebinding(
        &mut self,
        id: usize,
        args: &[usize],
        external: &mut [usize],
        polling_body: usize,
        slot: u32,
        replacement: usize,
    ) -> Result<(Result<Vec<usize>, usize>, bool), LoadError> {
        self.slot(slot)?;
        self.callable(id)?;
        let body = self.bodies.get(polling_body).ok_or(LoadError::Bounds)?;
        let offset = body.metadata.polls.first().ok_or(LoadError::Resume)?;
        let pc = self.base.as_ptr().addr() + body.start + *offset as usize;
        let mut route = Route {
            rebind: Some((pc, slot, self.callable(replacement)?)),
            ..Default::default()
        };
        let result = unsafe { self.enter(id, args, Some(external), Some(&mut route), true) }
            .map(|prefix| self.copy_values(prefix));
        Ok((result, route.rebind.is_none()))
    }

    /// Force transitions between trusted native probes using the same
    /// canonical tagged frame. Evacuate the nursery at every switch.
    ///
    /// # Safety
    /// The requirements of [Window::invoke_with_gc] apply. The generated
    /// bodies must agree on the meaning of each home, dynamic extent and
    /// packet at corresponding checkpoints. Machine code is trusted.
    pub unsafe fn invoke_transitions(
        &mut self,
        id: usize,
        args: &[usize],
        external: &mut [usize],
        plan: &[Transition],
    ) -> Result<Run, LoadError> {
        let mut route = Route {
            rebind: None,
            osr: None,
            steps: Vec::with_capacity(plan.len()),
            events: Vec::with_capacity(plan.len()),
        };
        let mut from = id;
        let original = self.bodies.get(id).ok_or(LoadError::Bounds)?;
        for &step in plan {
            let source = &self.bodies[from];
            let target = self.bodies.get(step.to).ok_or(LoadError::Bounds)?;
            let a = &original.metadata;
            let b = &target.metadata;
            if step.to == from
                || step.visit == 0
                || a.definition != b.definition
                || a.revision != b.revision
                || a.frame.size != b.frame.size
                || a.arity != b.arity
                || a.rest_start != b.rest_start
                || a.frame.tagged_end != b.frame.tagged_end
            {
                return Err(LoadError::Resume);
            }
            let lookup = |body: &super::Body| {
                body.metadata
                    .checkpoints
                    .iter()
                    .find(|p| p.operation == step.operation && p.phase == step.phase)
                    .map(|p| (p.return_pc, p.landing))
                    .ok_or(LoadError::Resume)
            };
            let (pc, _) = lookup(source)?;
            let (_, landing) = lookup(target)?;
            route.steps.push(Prepared {
                from,
                step,
                pc: self.base.as_ptr().addr() + source.start + pc as usize,
                landing: self.base.as_ptr().addr() + target.start + landing as usize,
                remaining: step.visit,
            });
            from = step.to;
        }
        let result = unsafe { self.enter(id, args, Some(external), Some(&mut route), true) }
            .map(|prefix| self.copy_values(prefix));
        Ok(Run {
            result,
            events: route.events,
        })
    }
}

// Return 0 to stay, 1 for a pending transfer or a prevalidated landing.
// The generated caller jumps only after returning from this Rust frame.
pub(super) unsafe extern "C" fn checkpoint(exec: *mut Execution, fp: usize, pc: usize) -> usize {
    let ctx = unsafe { (*exec).context.cast::<PollContext>() };
    {
        let Some(route) = (unsafe { &mut *ctx }).route.as_deref_mut() else {
            return unsafe { poll(exec, fp, pc) };
        };
        if route.osr.is_some() {
            return unsafe { admit(exec, fp, pc) };
        }
        let Some(next) = route.steps.get_mut(route.events.len()) else {
            return 0;
        };
        if next.pc != pc {
            return 0;
        }
        next.remaining -= 1;
        if next.remaining != 0 {
            return 0;
        }
    }
    // Release the context borrow while the walker stages and rewrites
    // every root, including the packet published by the returning callee.
    if unsafe { poll(exec, fp, pc) } != 0 {
        return 1;
    }
    let ctx = unsafe { &mut *ctx };
    let route = ctx.route.as_deref_mut().unwrap();
    let next = &route.steps[route.events.len()];
    let packet_depth = unsafe { (*(*exec).packets.cast::<super::Packets>()).depth() };
    route.events.push(Event {
        from: next.from,
        step: next.step,
        moved: ctx.moved,
        packet_moves: ctx.packet_moves,
        packet_depth,
    });
    next.landing
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    WrongBaseline,
    MissingEntry,
    PacketDepth,
    StackSpace,
    Revoked,
    Pending,
    DifferentFrame,
}

#[derive(Default, Debug)]
pub struct OsrStats {
    pub visits: usize,
    pub entries: usize,
    pub moved: usize,
    pub packet_moves: usize,
    pub refused: Option<Refusal>,
}

struct Osr {
    pc: usize,
    target: usize,
    landing: usize,
    depth: usize,
    first_visit: usize,
    fp: Option<usize>,
    stats: OsrStats,
}

impl Window {
    /// Force OSR at a natural header on and after a chosen visit. Each
    /// deoptimization can be followed by another admission in the same call.
    ///
    /// # Safety
    /// The trusted bodies must originate from the same Core revision and
    /// meet the rooting and stack requirements of Window::invoke_with_gc.
    pub unsafe fn invoke_osr(
        &mut self,
        base: usize,
        args: &[usize],
        target: usize,
        operation: u32,
        first_visit: usize,
    ) -> Result<(Result<Vec<usize>, usize>, OsrStats), LoadError> {
        let original = self.bodies.get(base).ok_or(LoadError::Bounds)?;
        let candidate = self.bodies.get(target).ok_or(LoadError::Bounds)?;
        let start = self.base.as_ptr().addr();
        let source = original
            .metadata
            .osr_sources
            .iter()
            .find(|s| s.operation == operation)
            .ok_or(LoadError::Resume)?;
        let checkpoint = original
            .metadata
            .checkpoints
            .iter()
            .find(|p| p.operation == operation && p.phase == Phase::Before)
            .ok_or(LoadError::Resume)?;
        let mut state = Osr {
            pc: start + original.start + checkpoint.return_pc as usize,
            target,
            landing: 0,
            depth: source.depth as usize,
            first_visit,
            fp: None,
            stats: OsrStats::default(),
        };
        if candidate.osr_baseline != Some(base) {
            state.stats.refused = Some(Refusal::WrongBaseline);
        } else if let Some(entry) = candidate
            .metadata
            .osr_entries
            .iter()
            .find(|e| e.operation == operation)
        {
            state.landing = start + candidate.start + entry.pc as usize;
        } else {
            state.stats.refused = Some(Refusal::MissingEntry);
        }
        let mut route = Route {
            osr: Some(state),
            ..Default::default()
        };
        let result = unsafe { self.enter(base, args, Some(&mut []), Some(&mut route), true) }
            .map(|prefix| self.copy_values(prefix));
        Ok((result, route.osr.unwrap().stats))
    }
}

// The checkpoint frame is removed before the jump. Admit only an extent
// already covered by the running stack. No new stack segment is allocated.
#[inline(never)]
fn import_fits(fp: usize, size: u32) -> bool {
    let reserve = std::hint::black_box([0u8; 512]);
    let low = std::hint::black_box(&reserve).as_ptr().addr();
    fp.checked_sub(size as usize).is_some_and(|sp| sp >= low)
}

unsafe fn admit(exec: *mut Execution, fp: usize, pc: usize) -> usize {
    if unsafe { poll(exec, fp, pc) } != 0 {
        return 1;
    }
    let exec = unsafe { &*exec };
    let ctx = unsafe { &mut *exec.context.cast::<PollContext>() };
    let osr = ctx.route.as_deref_mut().unwrap().osr.as_mut().unwrap();
    // The poll validated the frame chain. Ignore recursive invocations
    // of the same header while forcing the outer activation.
    if pc != osr.pc || unsafe { (fp as *const usize).read() } != exec.host_fp {
        return 0;
    }
    osr.stats.visits += 1;
    if osr.stats.refused.is_some() || osr.stats.visits < osr.first_visit {
        return 0;
    }
    let target = &ctx.bodies[osr.target];
    let depth = unsafe { (*exec.packets.cast::<super::Packets>()).depth() };
    osr.stats.refused = if exec.pending != 0 {
        Some(Refusal::Pending)
    } else if *osr.fp.get_or_insert(fp) != fp {
        Some(Refusal::DifferentFrame)
    } else if depth != osr.depth {
        Some(Refusal::PacketDepth)
    } else if target.revocation.is_some_and(|(word, _)| {
        unsafe { word.as_ref() }.load(std::sync::atomic::Ordering::Acquire) != 0
    }) {
        Some(Refusal::Revoked)
    } else if !import_fits(fp, target.metadata.frame.size) {
        Some(Refusal::StackSpace)
    } else {
        None
    };
    if osr.stats.refused.is_some() {
        return 0;
    }
    osr.stats.entries += 1;
    osr.stats.moved += ctx.moved;
    osr.stats.packet_moves += ctx.packet_moves;
    osr.landing
}
