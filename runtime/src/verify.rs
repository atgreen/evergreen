// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Structural checks for trusted compiler metadata before code publication.
//! Map inputs include non-roots so lowering cannot silently drop provenance.
use crate::abi::*;
use std::collections::HashSet;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Version,
    Target,
    Header,
    Count,
    Frame,
    Site,
    Location,
    Interior,
    Kind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum Target {
    LinuxX64 = LINUX_X64,
    LinuxArm64 = LINUX_ARM64,
    WindowsX64 = WINDOWS_X64,
    LinuxS390x = LINUX_S390X,
    LinuxPpc64le = LINUX_PPC64LE,
    Wasm64 = WASM64,
}

impl Target {
    /// The two x64 ports share the code verifier, but their object files
    /// are not interchangeable.
    pub(crate) const X64: Self = if cfg!(windows) {
        Self::WindowsX64
    } else {
        Self::LinuxX64
    };

    pub fn root_mask(self) -> u32 {
        match self {
            Self::LinuxArm64 => ARM64_ROOT_MASK,
            Self::LinuxX64 | Self::WindowsX64 => X64_ROOT_MASK,
            Self::LinuxS390x => S390X_ROOT_MASK,
            Self::LinuxPpc64le => PPC64LE_ROOT_MASK,
            // Lisp values live in homes, never in engine locals.
            Self::Wasm64 => 0,
        }
    }

    pub fn check_versions(self, target: u32, versions: [u32; 5]) -> Result<(), Error> {
        if target != self as u32 {
            return Err(Error::Target);
        }
        if versions
            != [
                ABI_VERSION,
                TAG_VERSION,
                CALL_VERSION,
                MAP_VERSION,
                PRIMITIVE_VERSION,
            ]
        {
            return Err(Error::Version);
        }
        Ok(())
    }
}

pub fn header(layout: u32, words: u32) -> Result<u64, Error> {
    if layout == 0 || words == 0 {
        return Err(Error::Header);
    }
    Ok((u64::from(words) << SIZE_SHIFT) | u64::from(layout))
}

/// Full register width is checked before computing any allocation size.
pub fn overflow_bytes(count: u64) -> Result<u64, Error> {
    if count >= u64::from(COUNT_LIMIT) {
        return Err(Error::Count);
    }
    let bytes = count.saturating_sub(6) * u64::from(WORD);
    Ok(bytes.next_multiple_of(u64::from(ALIGNMENT)))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Location {
    Register(u8),
    Stack(i32),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Site {
    Return,
    Poll,
}

#[derive(Debug)]
pub struct Map<'a> {
    pub pc: u32,
    pub site: Site,
    pub live: &'a [(Location, u32)],
}

/// Depths below FP in bytes, measured to the end of each region.
/// The outgoing area occupies the bottom of the frame.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Frame {
    pub tagged_end: u32,
    pub scalar_end: u32,
    pub control_end: u32,
    pub outgoing_bytes: u32,
    pub size: u32,
    /// Incoming overflow words proven supplied at this entry.
    pub incoming_words: u32,
}

impl Frame {
    fn check(self) -> Result<(), Error> {
        if !self.size.is_multiple_of(ALIGNMENT)
            || !self.outgoing_bytes.is_multiple_of(ALIGNMENT)
            || self.size > i32::MAX as u32
            || self.incoming_words >= COUNT_LIMIT - 6
            || [self.tagged_end, self.scalar_end, self.control_end]
                .iter()
                .any(|n| !n.is_multiple_of(WORD))
            || self.tagged_end > self.scalar_end
            || self.scalar_end > self.control_end
            || self.control_end
                > self
                    .size
                    .checked_sub(self.outgoing_bytes)
                    .ok_or(Error::Frame)?
        {
            return Err(Error::Frame);
        }
        Ok(())
    }

    fn permits(self, offset: i32, kind: u32) -> bool {
        let depth = offset.unsigned_abs();
        if !depth.is_multiple_of(WORD) {
            return false;
        }
        if offset >= 0 {
            return kind == MAP_TAGGED
                && depth >= INCOMING
                && (depth - INCOMING) / WORD < self.incoming_words;
        }
        // Control records are traced separately, never as ordinary spill slots.
        match kind {
            MAP_TAGGED => depth <= self.tagged_end,
            MAP_SCALAR => depth > self.tagged_end && depth <= self.scalar_end,
            _ => false,
        }
    }
}

/// Sites come independently from emitted call and poll instructions.
/// Both directories must be in strictly increasing text-offset order.
pub fn maps(
    target: Target,
    frame: Frame,
    text_len: u32,
    sites: &[(u32, Site)],
    maps: &[Map<'_>],
) -> Result<(), Error> {
    frame.check()?;
    if text_len == 0 || sites.len() != maps.len() {
        return Err(Error::Site);
    }
    let mut previous = None;
    // T1 shares one live slice across a body's safepoints. Its validity
    // depends on this frame and target, plus the site's register rules.
    let (mut poll_live, mut return_live) = (None, None);
    for (&(pc, site), map) in sites.iter().zip(maps) {
        if pc >= text_len
            || (pc == 0 && site == Site::Return)
            || previous.is_some_and(|p| p >= pc)
            || (pc, site) != (map.pc, map.site)
            || (matches!(target, Target::LinuxArm64 | Target::LinuxPpc64le)
                && !pc.is_multiple_of(4))
            || (target == Target::LinuxS390x && !pc.is_multiple_of(2))
        {
            return Err(Error::Site);
        }
        previous = Some(pc);
        let checked = match site {
            Site::Poll => &mut poll_live,
            Site::Return => &mut return_live,
        };
        if checked.is_some_and(|live| std::ptr::eq(live, map.live)) {
            continue;
        }
        // T1 homes and sparse T2 subsets are numbered down from FP.
        // Strict order proves uniqueness, including across gaps. For any
        // other layout restart at the first entry with the general checks.
        let mut last = 0;
        if map.live.iter().all(|&(loc, kind)| match loc {
            Location::Stack(offset) if kind == MAP_TAGGED && offset < last => {
                last = offset;
                frame.permits(offset, kind)
            }
            _ => false,
        }) {
            *checked = Some(map.live);
            continue;
        }
        let mut occupied = HashSet::new();
        for &(loc, kind) in map.live {
            match kind {
                MAP_INTERIOR => return Err(Error::Interior),
                MAP_TAGGED | MAP_SCALAR => (),
                _ => return Err(Error::Kind),
            }
            let allowed = match loc {
                Location::Stack(offset) => frame.permits(offset, kind),
                Location::Register(r) => {
                    site == Site::Poll && r < 32 && target.root_mask() & (1 << r) != 0
                }
            };
            if !allowed || !occupied.insert(loc) {
                return Err(Error::Location);
            }
        }
        *checked = Some(map.live);
    }
    Ok(())
}
