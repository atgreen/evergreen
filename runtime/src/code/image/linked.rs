// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A page-aligned run of x86-64 helper text and its original verification
//! records. Displacements are relative to the start of the helper window.
use super::*;
use helpers::POOL_BYTES;
use std::os::fd::RawFd;

pub(super) const PREPARED: usize = usize::from_le_bytes(*b"EGLINK07");
pub(super) const MAGIC: usize = usize::from_le_bytes(*b"EGLINK01");

fn word(output: &mut Vec<u8>, value: usize) {
    output.extend_from_slice(&value.to_le_bytes());
}

pub(super) fn save(
    mut input: &[u8],
    offset: usize,
    prepared: bool,
    mut report: Option<&mut crate::size::Report>,
) -> Result<Vec<u8>, String> {
    let count = next(&mut input)?;
    let mut metadata = Vec::new();
    word(&mut metadata, count);
    // Bytes of the records by part, and the bodies that keep their Core.
    let (mut maps, mut indices, mut cores, mut promotable) = (0, 0, 0, 0);
    let mut text = Vec::new();
    let mut profiles = Vec::new();
    let mut counters = Vec::new();
    let mut fixes = relocations::Writer::default();
    for ordinal in 0..count {
        let len = next(&mut input)?;
        let (bytes, rest) = input.split_at_checked(len).ok_or("short object")?;
        input = rest;
        let object = crate::object::verify(bytes).map_err(|_| "bad saved object")?;
        let prefix = &bytes[..len - object.text.len()];
        if let Some(report) = report.as_deref_mut() {
            report.function(object.text);
        }
        let record = metadata.len();
        if prepared {
            let short = fixes.extract(prefix, object.text.len())?;
            word(&mut metadata, short.len());
            metadata.extend_from_slice(&short);
            let facts = crate::object::saved::encode(&object);
            let copy = crate::object::saved::decode(&short, object.text, &facts, &fixes.tables.bytes, None)
                .map_err(|e| format!("invalid saved helper facts: {e:?}"))?;
            let profiles = object.patches.iter().filter_map(|(pos, d)| match d {
                Destination::Profile { kind, operation } => Some((*pos, *kind, *operation)),
                _ => None,
            });
            if copy.metadata != object.metadata
                || !profiles.eq(copy.patches.iter().map(|(pos, d)| {
                    let Destination::Profile { kind, operation } = d else {
                        unreachable!()
                    };
                    (*pos, *kind, *operation)
                }))
            {
                return Err("inconsistent saved helper metadata".into());
            }
            word(&mut metadata, facts.len());
            metadata.extend_from_slice(&facts);
        } else {
            word(&mut metadata, prefix.len());
            metadata.extend_from_slice(prefix);
        }
        maps += metadata.len() - record;
        word(&mut metadata, object.text.len());
        let begin = text.len();
        let plan = metadata.len();
        text.extend_from_slice(object.text);
        text.resize(text.len().next_multiple_of(16), 0);
        let mut slots = next(&mut input)?;
        word(&mut metadata, slots);
        for (pos, dest) in object.patches {
            let at = begin + pos as usize;
            let target = match dest {
                Destination::Local(off) => POOL_BYTES + begin + off as usize,
                Destination::Profile { kind, operation } => {
                    if prepared {
                        let site = profile::Site {
                            definition: u32::try_from(ordinal + 1).map_err(|_| "profile definition")?,
                            revision: object.metadata.revision,
                            operation,
                            kind,
                        };
                        counters.extend_from_slice(&site.initial().bytes());
                    }
                    profiles.push(at);
                    continue;
                }
                Destination::Slot(_)
                | Destination::String(_)
                | Destination::Symbol(_)
                | Destination::Literal(_) => {
                    slots = slots.checked_sub(1).ok_or("short slot plan")?;
                    let slot = next(&mut input)?;
                    if prepared {
                        let index = u32::try_from(slot).map_err(|_| "invalid slot")?;
                        metadata.extend_from_slice(&index.to_le_bytes());
                    } else {
                        word(&mut metadata, slot);
                    }
                    slot.checked_mul(8)
                        .filter(|&n| n < POOL_BYTES)
                        .ok_or("invalid slot")?
                }
                _ => return Err("unsupported helper displacement".into()),
            };
            relative_field(POOL_BYTES + at, target, &mut text[at..])
                .map_err(|_| "bad displacement")?;
        }
        if slots != 0 {
            return Err("long slot plan".into());
        }
        indices += metadata.len() - plan;
        word(&mut metadata, next(&mut input)?);
        let core = core_span(&mut input)?;
        cores += core.len();
        promotable += usize::from(core[..8] != [0; 8]);
        metadata.extend_from_slice(core);
    }
    metadata.extend_from_slice(input);
    let records = metadata.len();
    if prepared {
        fixes.append(&mut metadata)?;
    }
    text.resize(text.len().next_multiple_of(PAGE), 0);
    for (i, at) in profiles.into_iter().enumerate() {
        let target = POOL_BYTES + text.len() + i * size_of::<profile::Counts>();
        relative_field(POOL_BYTES + at, target, &mut text[at..]).map_err(|_| "bad profile")?;
        // Independently decode the signed x64 displacement using the
        // address just after the field, as the processor does.
        let delta = i32::from_le_bytes(text[at..at + 4].try_into().unwrap());
        if (POOL_BYTES + at + 4).checked_add_signed(delta as isize) != Some(target) {
            return Err("invalid linked counter address".into());
        }
    }
    let mut output = Vec::new();
    word(&mut output, if prepared { PREPARED } else { MAGIC });
    word(&mut output, text.len());
    word(&mut output, metadata.len());
    if prepared {
        word(&mut output, counters.len());
    }
    output.resize((offset + output.len()).next_multiple_of(PAGE) - offset, 0);
    output.extend_from_slice(&text);
    output.extend_from_slice(&counters);
    output.extend_from_slice(&metadata);
    if let Some(report) = report {
        report.section("code", "native text", text.len(), Some(count));
        report.section("code", "profile counters", counters.len(), None);
        report.section("code", "maps and resume tables", maps, None);
        report.section("code", "slot indices", indices, None);
        report.section("code", "Core kept for T2 promotion", cores, Some(promotable));
        report.section("code", "relocation tables", metadata.len() - records, None);
        report.section("code", "record headers", records - maps - indices - cores, None);
        let parts = text.len() + counters.len() + metadata.len();
        report.section("code", "section header and page padding", output.len() - parts, None);
    }
    Ok(output)
}

// Recover the archive only when re-saving an embedded application.
// Separate images have ordinary prefixes and no archive.
pub(super) fn saved_fixes(mut framed: &[u8]) -> Result<Option<relocations::Rows<'_>>, String> {
    if next(&mut framed)? != PREPARED {
        return Ok(None);
    }
    let text_len = next(&mut framed)?;
    let packed = relocations::split(&mut framed)?;
    relocations::Rows::read(packed, text_len).map(Some)
}

pub(super) fn original(prefix: &[u8], text: &[u8]) -> Result<Vec<u8>, String> {
    let obj = crate::object::verify_x64(prefix, Some(text)).map_err(|_| "bad linked object")?;
    let mut bytes = [prefix, text].concat();
    for (pos, _) in obj.patches {
        let i = prefix.len() + pos as usize;
        bytes[i..i + 4].fill(0);
    }
    Ok(bytes)
}

// Executable text, body records and optional initial counter bytes.
// These slices borrow disjoint regions of the same image.
type Sections<'a> = (&'a [u8], &'a [u8], Option<&'a [u8]>);

pub(super) fn prepare<'a>(
    window: &mut Window,
    input: &mut &'a [u8],
    offset: usize,
    prepared: bool,
) -> Result<Sections<'a>, String> {
    let len = next(input)?;
    let size = next(input)?;
    let data_size = if prepared { next(input)? } else { 0 };
    let header = if prepared { 32 } else { 24 };
    let file_start = (offset + header).next_multiple_of(PAGE);
    let rest = input
        .get(file_start - offset - header..)
        .ok_or("short code padding")?;
    let (text, rest) = rest.split_at_checked(len).ok_or("short linked text")?;
    let (data, rest) = rest.split_at_checked(data_size).ok_or("short counters")?;
    let (records, rest) = rest.split_at_checked(size).ok_or("short linked records")?;
    *input = rest;
    if len == 0 || !len.is_multiple_of(PAGE) || window.next != POOL_BYTES {
        return Err("invalid linked text size".into());
    }
    window
        .begin_protection_batch(len)
        .map_err(|_| "linked code space")?;
    window.protection_batch.as_mut().unwrap().mapped = true;
    Ok((text, records, prepared.then_some(data)))
}

// All bodies and displacements have passed verification. Try a separate
// RX view before moving it over the window's reserved text. A filesystem
// mounted noexec can still provide a trusted external image to the loader.
pub(super) fn publish(
    window: &Window,
    text: &[u8],
    fd: RawFd,
    offset: usize,
    counters: Option<&[u8]>,
    ready: bool,
) -> Result<(), String> {
    let len = text.len();
    let batch = window
        .protection_batch
        .as_ref()
        .ok_or("missing helper batch")?;
    if !batch.mapped
        || batch.data_begin != POOL_BYTES + len
        || window.next.next_multiple_of(PAGE) != batch.data_begin
    {
        return Err("helper extent mismatch".into());
    }
    let header = if counters.is_some() { 32 } else { 24 };
    let file_start = (offset + header).next_multiple_of(PAGE);
    if let Some(bytes) = counters {
        let start = batch.data_begin;
        if bytes.len() != batch.data_next - start || !bytes.len().is_multiple_of(64) {
            return Err("counter extent mismatch".into());
        }
        if !bytes.is_empty() {
            if ready {
                // MAP_PRIVATE keeps samples local to this launch. The last
                // page is exclusively ours through the end of the batch.
                place_region(window, start, bytes, fd, file_start + len, RW)?;
            } else {
                // SAFETY: open_batched initialized this entire writable range.
                let dst = unsafe { window.base.as_ptr().add(start) };
                // Strict loads independently reconstruct every counter.
                let expected = unsafe { std::slice::from_raw_parts(dst, bytes.len()) };
                if bytes != expected {
                    return Err("incorrect saved counters".into());
                }
            }
        }
    }
    place(window, POOL_BYTES, text, fd, file_start)
}

pub(super) fn place(
    window: &Window,
    first: usize,
    text: &[u8],
    fd: RawFd,
    file_start: usize,
) -> Result<(), String> {
    place_region(window, first, text, fd, file_start, RX)
}

fn place_region(
    window: &Window,
    first: usize,
    text: &[u8],
    fd: RawFd,
    file_start: usize,
    protection: i32,
) -> Result<(), String> {
    let len = text.len();
    // SAFETY: these pages belong to this unpublished batch. They
    // contain no live objects. The backing executable stays immutable.
    unsafe {
        let base = window.base.as_ptr().add(first);
        let view = mmap(
            std::ptr::null_mut(),
            len,
            protection,
            libc::MAP_PRIVATE,
            fd,
            file_start as i64,
        );
        if view.addr() == usize::MAX {
            // Only text needs sealing before publication. Counters stay RW.
            window
                .protect(first, len.next_multiple_of(PAGE), RW)
                .map_err(|_| "code copy space")?;
            base.copy_from_nonoverlapping(text.as_ptr(), len);
        } else {
            let flags = libc::MREMAP_MAYMOVE | libc::MREMAP_FIXED;
            if libc::mremap(view.cast(), len, len, flags, base) == libc::MAP_FAILED {
                munmap(view, len);
                return Err("cannot install linked text".into());
            }
        }
    }
    Ok(())
}

#[test]
fn saved_counter_pages_are_private_and_bounded() {
    use std::io::Write;
    use std::os::fd::AsRawFd;
    let path = std::env::temp_dir().join(format!("egcl-counters-{}", std::process::id()));
    let mut file = std::fs::File::options().create_new(true).read(true).write(true)
        .open(&path).unwrap();
    std::fs::remove_file(path).unwrap();
    let text = vec![0xc3; PAGE];
    let site = profile::Site { definition: 3, revision: 2, operation: 7, kind: PROFILE_CALL };
    let bytes = site.initial().bytes();
    file.write_all(&[0; PAGE]).unwrap();
    file.write_all(&text).unwrap();
    file.write_all(&bytes).unwrap();
    for fd in [file.as_raw_fd(), file.as_raw_fd(), -1] {
        let mut parent = Window::reserve(1).unwrap();
        parent.enable_compiler().unwrap();
        let code = &mut parent.helpers.as_mut().unwrap().code;
        code.begin_protection_batch(PAGE).unwrap();
        let data = POOL_BYTES + PAGE;
        let batch = code.protection_batch.as_mut().unwrap();
        batch.mapped = true;
        batch.data_next += bytes.len();
        code.open_batched(POOL_BYTES, PAGE, data, bytes.len()).unwrap();
        code.next += PAGE;
        code.seal_body(POOL_BYTES, PAGE).unwrap();
        assert!(publish(code, &text, fd, 0, Some(&bytes[..63]), true).is_err());
        // The strict path compares independently initialized counters.
        unsafe { code.initialize_profiles(&[(site, data)]) };
        let mut damaged = bytes;
        damaged[60] ^= 1;
        assert!(publish(code, &text, fd, 0, Some(&damaged), false).is_err());
        publish(code, &text, fd, 0, Some(&bytes), true).unwrap();
        code.end_protection_batch().unwrap();
        // SAFETY: one initialized, aligned counter in a private RW page.
        let counts = unsafe { &mut *code.base.as_ptr().add(data).cast::<profile::Counts>() };
        assert_eq!(*counts, site.initial());
        counts.heat = 1234;
    }
}

#[test]
fn failed_file_mapping_uses_a_private_copy() {
    let mut parent = Window::reserve(1).unwrap();
    parent.enable_compiler().unwrap();
    let code = &mut parent.helpers.as_mut().unwrap().code;
    code.begin_protection_batch(PAGE).unwrap();
    code.protection_batch.as_mut().unwrap().mapped = true;
    code.next += PAGE;
    code.seal_body(POOL_BYTES, PAGE).unwrap();
    let bytes = vec![0xc3; PAGE];
    publish(code, &bytes, -1, 0, None, false).unwrap();
    code.end_protection_batch().unwrap();
    let start = unsafe { code.base.as_ptr().add(POOL_BYTES) };
    assert_eq!(unsafe { std::slice::from_raw_parts(start, PAGE) }, bytes);
}

// Prepared images use the same index width as the in-memory slot plan.
// Separate images retain their machine-word representation.
fn slot_plan(bytes: &[u8], prepared: bool, used: u32) -> Result<Vec<u32>, String> {
    if used as usize > POOL_BYTES / 8 {
        return Err("bad slot extent".into());
    }
    let width = if prepared { 4 } else { 8 };
    bytes.chunks_exact(width).map(|v| {
        let slot = if prepared {
            u32::from_le_bytes(v.try_into().unwrap())
        } else {
            u32::try_from(usize::from_le_bytes(v.try_into().unwrap()))
                .map_err(|_| "invalid slot")?
        };
        if slot >= used {
            return Err("invalid helper slot".into());
        }
        Ok(slot)
    }).collect()
}

#[test]
fn slot_indices_must_fit_the_saved_extent() {
    let slot = 70_000u32;
    for (bytes, prepared) in [(&slot.to_le_bytes()[..], true), (&(slot as usize).to_le_bytes()[..], false)] {
        assert_eq!(slot_plan(bytes, prepared, slot + 1).unwrap(), [slot]);
        assert!(slot_plan(bytes, prepared, slot).is_err());
        assert!(slot_plan(bytes, prepared, u32::MAX).is_err());
    }
}

struct Plan<'a> {
    prefix: &'a [u8],
    code: &'a [u8],
    facts: Option<&'a [u8]>,
    slots: &'a [u8],
    used: u32,
    core: &'a [u8],
}

fn take<'a>(input: &mut &'a [u8], len: usize) -> Result<&'a [u8], String> {
    let (part, rest) = input.split_at_checked(len).ok_or("short linked record")?;
    *input = rest;
    Ok(part)
}

pub(super) fn visit<'a>(
    count: usize,
    mut text: &'a [u8],
    meta: &mut &'a [u8],
    workers: usize,
    prepared: bool,
    archive: Option<&crate::object::saved::Archive>,
    mut publish: impl FnMut(&[u8], crate::object::Verified<'a>, Vec<u32>, u32, &[u8]) -> Result<(), String>,
) -> Result<(), String> {
    if count > meta.len() / 32 {
        return Err("invalid linked count".into());
    }
    let mut tables = &[][..];
    let fixes = if prepared {
        let packed = relocations::split(meta)?;
        tables = packed.tables;
        if archive.is_none() {
            Some(relocations::Rows::read(packed, text.len())?)
        } else {
            None
        }
    } else {
        None
    };
    let mut plans = Vec::with_capacity(if archive.is_some() { 0 } else { count });
    for _ in 0..count {
        let size = next(meta)?;
        let prefix = take(meta, size)?;
        let facts = if prepared {
            let n = next(meta)?;
            Some(take(meta, n)?)
        } else {
            None
        };
        let len = next(meta)?;
        let span = len
            .checked_next_multiple_of(16)
            .ok_or("invalid linked length")?;
        let code = &take(&mut text, span)?[..len];
        let n = next(meta)?.checked_mul(if prepared { 4 } else { 8 }).ok_or("invalid slot count")?;
        let slots = take(meta, n)?;
        let used = u32::try_from(next(meta)?).map_err(|_| "invalid slot extent")?;
        let core = core_span(meta)?;
        if archive.is_some() && let Some(facts) = facts {
            let slots = slot_plan(slots, true, used)?;
            let obj = crate::object::saved::decode(prefix, code, facts, tables, archive)
                .map_err(|e| format!("invalid helper metadata: {e:?}"))?;
            publish(prefix, obj, slots, used, core)?;
            continue;
        }
        plans.push(Plan {
            prefix,
            facts,
            code,
            slots,
            used,
            core,
        });
    }
    if text.len() >= PAGE {
        return Err("trailing linked code".into());
    }
    if plans.is_empty() {
        return Ok(());
    }
    let check = |p: &Plan<'a>| {
        let restored;
        let prefix = if let Some(rows) = &fixes {
            restored = rows.restore(p.prefix, p.code.len())?;
            &restored[..]
        } else {
            p.prefix
        };
        let obj = crate::object::verify_x64(prefix, Some(p.code))?;
        // A diagnostic launch must check both representations, including
        // facts not used by the ordinary verifier.
        if p.facts
            .is_some_and(|saved| saved != crate::object::saved::encode(&obj))
        {
            return Err(LoadError::Format);
        }
        // Verification borrowed a temporary prefix. Only the original
        // mapped instructions need to outlive this check.
        Ok(crate::object::Verified { text: p.code, ..obj })
    };
    let mut install = |plan: &Plan<'a>, object: Result<_, LoadError>| {
        let object = object.map_err(|e| format!("bad linked body: {e:?}"))?;
        let slots = slot_plan(plan.slots, prepared, plan.used)?;
        publish(plan.prefix, object, slots, plan.used, plan.core)
    };
    if workers < 2 || count < 1024 {
        return plans.iter().try_for_each(|p| install(p, check(p)));
    }
    const CHUNK: usize = 128;
    std::thread::scope(|scope| {
        let mut channels = Vec::new();
        for i in 0..workers {
            let (tx, rx) = std::sync::mpsc::sync_channel(1);
            let chunks = plans.chunks(CHUNK).skip(i).step_by(workers);
            scope.spawn(move || {
                for batch in chunks {
                    if tx
                        .send(batch.iter().map(check).collect::<Vec<_>>())
                        .is_err()
                    {
                        break;
                    }
                }
            });
            channels.push(rx);
        }
        for (i, batch) in plans.chunks(CHUNK).enumerate() {
            let checked = channels[i % workers]
                .recv()
                .map_err(|_| "helper worker stopped")?;
            for (plan, obj) in batch.iter().zip(checked) {
                install(plan, obj)?;
            }
        }
        Ok(())
    })
}
