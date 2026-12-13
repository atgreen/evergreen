//! Linux AArch64 bootstrap transport. Clang resolves local branches.
//! The window owns named linkage, revocation and executable publication.
use super::*;
use crate::verify::{Frame, Location, Map, Site, Target, maps};
use std::collections::BTreeSet;

// Single mutator on Linux. Clean writes to the point of unification,
// then invalidate each instruction line and synchronize this thread.
unsafe fn sync_text(begin: *mut u8, end: *mut u8) {
    use std::arch::asm;
    let ctr: usize;
    unsafe {
        asm!("mrs {}, ctr_el0", out(reg) ctr);
        let dline = 4usize << ((ctr >> 16) & 15);
        let iline = 4usize << (ctr & 15);
        for p in ((begin.addr() & !(dline - 1))..end.addr()).step_by(dline) {
            asm!("dc cvau, {}", in(reg) p);
        }
        asm!("dsb ish");
        for p in ((begin.addr() & !(iline - 1))..end.addr()).step_by(iline) {
            asm!("ic ivau, {}", in(reg) p);
        }
        asm!("dsb ish", "isb");
    }
}

fn words(bytes: &[u8]) -> Result<Vec<u32>, LoadError> {
    if !bytes.len().is_multiple_of(4) {
        return Err(LoadError::Format);
    }
    Ok(bytes
        .chunks_exact(4)
        .map(|w| u32::from_le_bytes(w.try_into().unwrap()))
        .collect())
}

const fn helper_load(offset: u32) -> u32 {
    0xf9400389 | ((offset / 8) << 10) // LDR X9,[X28,#offset]
}

// Move the three results and count to the C ABI without losing X0-X2.
const CAPTURE: [u32; 7] = [
    0xaa0203e4,
    0xaa0603e3,
    0xaa0103e2,
    0xaa0003e1,
    0xaa1c03e0,
    helper_load(EXEC_CAPTURE),
    0xd63f0120,
];

struct Unit {
    definition: u32,
    revision: u32,
    arity: u32,
    homes: u32,
}

// Derive the required maps independently from the emitted call sequences.
// Offsets in .egcl are relative to the whole unit, PCs in Metadata to one body.
impl Unit {
    fn metadata(
        &self,
        code: &[u32],
        base: u32,
        total: u32,
        records: &[u32],
    ) -> Result<Metadata, LoadError> {
        if total < self.homes || total > 32 {
            return Err(LoadError::Bounds);
        }
        let size = (8 * total).next_multiple_of(16);
        if !code.starts_with(&[
            0xa9bf7bfd,
            0x910003fd,
            0xd10003ff | size << 10,
            0xf10000df | self.arity << 10,
        ]) || !code.ends_with(&[0x910003bf, 0xa8c17bfd, 0xd65f03c0])
        {
            return Err(LoadError::Format);
        }
        // Padding can hide an extra root word. Match the initialization
        // sequence for each tagged home, including caller overflow inputs.
        if code[4] & 0xff00001f != 0x54000001 {
            return Err(LoadError::Format);
        }
        let mut init = code[5..].iter().copied();
        for i in 0..total {
            let src = if i >= self.arity {
                31
            } else if i < 6 {
                i
            } else {
                if init.next() != Some(0xf94003a9 | ((i - 4) << 10)) {
                    return Err(LoadError::Format);
                }
                9
            };
            let disp = 512 - (i + 1) * 8;
            if init.next() != Some(0xf80003a0 | (disp << 12) | src) {
                return Err(LoadError::Format);
            }
        }
        let mut sites = Vec::new();
        let mut required = Vec::new();
        for (i, &insn) in code.iter().enumerate() {
            let pc = i as u32 * 4;
            if insn == 0x90000009 {
                let kind = match code.get(i + 1) {
                    Some(0xf9400127) if code[i + 2..].starts_with(&[0xf84050e9, 0xd63f0120]) => 1,
                    Some(0xf9400129)
                        if base == 0
                            && code
                                .get(i + 2)
                                .is_some_and(|op| op & 0xff00001f == 0xb4000009) =>
                    {
                        2
                    }
                    _ => return Err(LoadError::Fixup),
                };
                required.push((pc + base, kind));
            }
            if insn != 0xd63f0120 {
                continue;
            }
            let before = &code[..i];
            let (site, kind) = if before.ends_with(&[0x90000009, 0xf9400127, 0xf84050e9]) {
                // A transfer must escape before either result consumer runs.
                let Some((&status, mut after)) = code[i + 1..].split_first() else {
                    return Err(LoadError::Format);
                };
                if status & 0xff00001f != 0xb5000008 {
                    return Err(LoadError::Format);
                }
                if after
                    .first()
                    .is_some_and(|op| op & 0xffc003ff == 0x910003ff)
                {
                    after = &after[1..]; // reclaim stack arguments
                }
                (
                    Site::Return,
                    if after.starts_with(&CAPTURE) { 5 } else { 3 },
                )
            } else if before
                .ends_with(&[0xf9402b89, 0xb40000e9, 0xaa1c03e0, 0xaa1d03e1, 0x10000042])
            {
                (Site::Poll, 4)
            } else if before.ends_with(&[0xaa1c03e0, helper_load(EXEC_CONTROL)]) {
                // Control records use the native frame pointer as owner.
                let [.., 0xaa1d03e1, action, _, _] = before else {
                    return Err(LoadError::Format);
                };
                if action & !0x1fffe0 != 0xd2800002
                    || !(CTRL_CATCH..=CTRL_WRITE).contains(&((action >> 5) & 0xffff))
                {
                    return Err(LoadError::Format);
                }
                continue;
            } else if code[..=i].ends_with(&CAPTURE) {
                continue;
            } else if [EXEC_PREPARE, EXEC_RESTORE]
                .into_iter()
                .any(|offset| before.ends_with(&[0xaa1c03e0, helper_load(offset)]))
            {
                continue; // packet helpers cannot poll
            } else if before.ends_with(&[0xf9403389]) {
                continue; // noncollecting arithmetic helper
            } else {
                return Err(LoadError::Format);
            };
            required.push((base + pc + 4, kind));
            sites.push((pc + 4, site));
        }
        if !required
            .into_iter()
            .eq(records.chunks_exact(3).map(|r| (r[0], r[1])))
        {
            return Err(LoadError::Fixup);
        }
        let frame = Frame {
            tagged_end: total * 8,
            scalar_end: total * 8,
            control_end: total * 8,
            outgoing_bytes: 0,
            size,
            incoming_words: self.arity.saturating_sub(6),
        };
        let live: Vec<_> = (1..=total)
            .map(|n| (Location::Stack(-8 * n as i32), MAP_TAGGED))
            .collect();
        let entries: Vec<_> = sites
            .iter()
            .map(|&(pc, site)| Map {
                pc,
                site,
                live: &live,
            })
            .collect();
        maps(
            Target::LinuxArm64,
            frame,
            code.len() as u32 * 4,
            &sites,
            &entries,
        )
        .map_err(LoadError::Abi)?;
        let pcs = |kind| {
            sites
                .iter()
                .filter_map(|&(pc, s)| (kind == s).then_some(pc))
                .collect()
        };
        Ok(Metadata {
            definition: self.definition,
            revision: self.revision,
            arity: self.arity..=self.arity,
            frame,
            polls: pcs(Site::Poll),
            returns: pcs(Site::Return),
            rest_start: None,
            checkpoints: vec![],
            resumes: vec![],
        })
    }
}

impl Window {
    /// Install one trusted compiler unit and its optional canonical fallback.
    /// This validates transport and maps, not arbitrary native instructions.
    pub fn install_arm64(&mut self, text: &[u8], section: &[u8]) -> Result<usize, LoadError> {
        let table = words(section)?;
        let &[
            OBJECT_MAGIC,
            target,
            a,
            b,
            c,
            d,
            e,
            definition,
            revision,
            arity,
            homes,
            ref records @ ..,
        ] = table.as_slice()
        else {
            return Err(LoadError::Format);
        };
        Target::LinuxArm64
            .check_versions(target, [a, b, c, d, e])
            .map_err(LoadError::Abi)?;
        if definition == 0
            || revision == 0
            || arity > homes
            || homes > 32
            || !records.len().is_multiple_of(3)
        {
            return Err(LoadError::Format);
        }
        let start = self.next;
        let granule = protection_granule();
        let size = text
            .len()
            .checked_next_multiple_of(granule)
            .filter(|&n| n != 0 && n <= WINDOW - start)
            .ok_or(LoadError::Bounds)?;
        let mut code = words(text)?;
        let unit = Unit {
            definition,
            revision,
            arity,
            homes,
        };
        let mut parts = vec![];
        let mut rest = records;
        let mut slots = BTreeSet::new();
        let mut revocable = false;
        while !rest.is_empty() {
            let (header, tail) = rest.split_at(3);
            let base = header[0] as usize;
            if header[1] != 0
                || !base.is_multiple_of(4)
                || (base == 0) != parts.is_empty()
                || parts.len() >= 2
                || (base != 0 && header[2] != homes)
            {
                return Err(LoadError::Format);
            }
            let count = tail.chunks_exact(3).take_while(|r| r[1] != 0).count();
            let (sites, next) = tail.split_at(count * 3);
            let end = next.first().map_or(text.len(), |&pc| pc as usize);
            let body = code.get(base / 4..end / 4).ok_or(LoadError::Bounds)?;
            let meta = unit.metadata(body, header[0], header[2], sites)?;
            parts.push((base, end - base, meta));
            for r in sites.chunks_exact(3) {
                if r[1] != 1 && r[2] != 0 {
                    return Err(LoadError::Format);
                }
                let offset = match r[1] {
                    1 => {
                        let slot = self.slot(r[2])?;
                        if slot.load(Ordering::Acquire) == 0 {
                            return Err(LoadError::Undefined(r[2]));
                        }
                        slots.insert(r[2]);
                        r[2] as usize * 8
                    }
                    2 => {
                        revocable = true;
                        start + size
                    }
                    _ => continue,
                };
                // ADRP uses signed 4 KiB page deltas even on larger kernels.
                // The entire window lies within its +/-4 GiB reach.
                let pc = r[0] as usize;
                let delta = ((offset >> 12) as i64 - ((start + pc) >> 12) as i64) as u32;
                code[pc / 4] |= ((delta & 3) << 29) | (((delta >> 2) & 0x7ffff) << 5);
                code[pc / 4 + 1] |= ((offset as u32 & 4095) >> 3) << 10;
            }
            rest = next;
        }
        let extent = size + if revocable { granule } else { 0 };
        if parts.is_empty() || extent > WINDOW - start || (revocable && parts.len() != 2) {
            return Err(LoadError::Bounds);
        }
        self.protect(start, extent, RW)?;
        let entry = unsafe { self.base.as_ptr().add(start) };
        // One mutator. No entry can be observed until after cache maintenance.
        unsafe {
            entry
                .cast::<u32>()
                .copy_from_nonoverlapping(code.as_ptr(), code.len());
            sync_text(entry, entry.add(text.len()));
        }
        if let Err(err) = self.protect(start, size, RX) {
            self.protect(start, extent, NONE)?;
            return Err(err);
        }
        let id = self.bodies.len();
        let revocation = revocable.then(|| {
            for slot in slots {
                self.dependents.entry(slot).or_default().push(id);
            }
            let word = unsafe { NonNull::new_unchecked(entry.add(size).cast::<AtomicUsize>()) };
            unsafe {
                word.as_ptr().write(AtomicUsize::new(0));
            }
            (word, entry.addr() + parts[1].0)
        });
        let paired = parts.len() == 2;
        for (offset, len, metadata) in parts {
            let callable = Box::new(Callable {
                header: header(CALLABLE_LAYOUT, 4).unwrap(),
                entry: AtomicUsize::new(entry.addr() + offset),
                environment: 0,
                version: (u64::from(definition) << 32) | u64::from(revision),
            });
            self.bodies.push(Body {
                start: start + offset,
                len,
                specialized: paired && offset == 0,
                revocation: if offset == 0 { revocation } else { None },
                callable,
                metadata,
            });
        }
        self.next += extent;
        Ok(id)
    }
}
