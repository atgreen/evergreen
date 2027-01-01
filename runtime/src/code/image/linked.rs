// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! A page-aligned run of x86-64 helper text and its original verification
//! records. Displacements are relative to the start of the helper window.
use super::*;
use helpers::POOL_BYTES;
use std::os::fd::RawFd;

pub(super) const PREPARED: usize = usize::from_le_bytes(*b"EGLINK03");
pub(super) const MAGIC: usize = usize::from_le_bytes(*b"EGLINK01");

fn word(output: &mut Vec<u8>, value: usize) {
    output.extend_from_slice(&value.to_le_bytes());
}

pub(super) fn save(mut input: &[u8], offset: usize, prepared: bool) -> Result<Vec<u8>, String> {
    let count = next(&mut input)?;
    let mut metadata = Vec::new();
    word(&mut metadata, count);
    let mut text = Vec::new();
    let mut profiles = Vec::new();
    for _ in 0..count {
        let len = next(&mut input)?;
        let (bytes, rest) = input.split_at_checked(len).ok_or("short object")?;
        input = rest;
        let object = crate::object::verify(bytes).map_err(|_| "bad saved object")?;
        let prefix = &bytes[..len - object.text.len()];
        word(&mut metadata, prefix.len());
        metadata.extend_from_slice(prefix);
        if prepared {
            let facts = crate::object::saved::encode(&object);
            let copy = crate::object::saved::decode(prefix, object.text, &facts, None)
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
        }
        word(&mut metadata, object.text.len());
        let begin = text.len();
        text.extend_from_slice(object.text);
        text.resize(text.len().next_multiple_of(16), 0);
        let mut slots = next(&mut input)?;
        word(&mut metadata, slots);
        for (pos, dest) in object.patches {
            let at = begin + pos as usize;
            let target = match dest {
                Destination::Local(off) => POOL_BYTES + begin + off as usize,
                Destination::Profile { .. } => {
                    profiles.push(at);
                    continue;
                }
                Destination::Slot(_)
                | Destination::String(_)
                | Destination::Symbol(_)
                | Destination::Literal(_) => {
                    slots = slots.checked_sub(1).ok_or("short slot plan")?;
                    let slot = next(&mut input)?;
                    word(&mut metadata, slot);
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
        word(&mut metadata, next(&mut input)?);
    }
    metadata.extend_from_slice(input);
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
    output.resize((offset + output.len()).next_multiple_of(PAGE) - offset, 0);
    output.extend_from_slice(&text);
    output.extend_from_slice(&metadata);
    Ok(output)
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

pub(super) fn prepare<'a>(
    window: &mut Window,
    input: &mut &'a [u8],
    offset: usize,
) -> Result<(&'a [u8], &'a [u8]), String> {
    let len = next(input)?;
    let size = next(input)?;
    let file_start = (offset + 24).next_multiple_of(PAGE);
    let rest = input
        .get(file_start - offset - 24..)
        .ok_or("short code padding")?;
    let (text, rest) = rest.split_at_checked(len).ok_or("short linked text")?;
    let (records, rest) = rest.split_at_checked(size).ok_or("short linked records")?;
    *input = rest;
    if len == 0 || !len.is_multiple_of(PAGE) || window.next != POOL_BYTES {
        return Err("invalid linked text size".into());
    }
    window
        .begin_protection_batch(len)
        .map_err(|_| "linked code space")?;
    window.protection_batch.as_mut().unwrap().mapped = true;
    Ok((text, records))
}

// All bodies and displacements have passed verification. Try a separate
// RX view before moving it over the window's reserved text. A filesystem
// mounted noexec can still provide a trusted external image to the loader.
pub(super) fn publish(
    window: &Window,
    text: &[u8],
    fd: RawFd,
    offset: usize,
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
    let file_start = (offset + 24).next_multiple_of(PAGE);
    place(window, POOL_BYTES, text, fd, file_start)
}

pub(super) fn place(
    window: &Window,
    first: usize,
    text: &[u8],
    fd: RawFd,
    file_start: usize,
) -> Result<(), String> {
    let len = text.len();
    // SAFETY: the bounded interval belongs to this fresh window and
    // contains no accessible pages. The caller keeps the file immutable.
    unsafe {
        let base = window.base.as_ptr().add(first);
        let view = mmap(
            std::ptr::null_mut(),
            len,
            RX,
            libc::MAP_PRIVATE,
            fd,
            file_start as i64,
        );
        if view.addr() == usize::MAX {
            // The caller seals this private copy before publishing it.
            window
                .protect(first, len, RW)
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
fn failed_file_mapping_uses_a_private_copy() {
    let mut parent = Window::reserve(1).unwrap();
    parent.enable_compiler().unwrap();
    let code = &mut parent.helpers.as_mut().unwrap().code;
    code.begin_protection_batch(PAGE).unwrap();
    code.protection_batch.as_mut().unwrap().mapped = true;
    code.next += PAGE;
    code.seal_body(POOL_BYTES, PAGE).unwrap();
    let bytes = vec![0xc3; PAGE];
    publish(code, &bytes, -1, 0).unwrap();
    code.end_protection_batch().unwrap();
    let start = unsafe { code.base.as_ptr().add(POOL_BYTES) };
    assert_eq!(unsafe { std::slice::from_raw_parts(start, PAGE) }, bytes);
}

struct Plan<'a> {
    prefix: &'a [u8],
    code: &'a [u8],
    facts: Option<&'a [u8]>,
    slots: &'a [u8],
    used: u32,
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
    mut publish: impl FnMut(&[u8], crate::object::Verified<'a>, Vec<u32>, u32) -> Result<(), String>,
) -> Result<(), String> {
    if count > meta.len() / 32 {
        return Err("invalid linked count".into());
    }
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
        let n = next(meta)?.checked_mul(8).ok_or("invalid slot count")?;
        let slots = take(meta, n)?;
        let used = u32::try_from(next(meta)?).map_err(|_| "invalid slot extent")?;
        if archive.is_some() && let Some(facts) = facts {
            if used as usize > POOL_BYTES / 8 {
                return Err("bad slot extent".into());
            }
            let slots = slots
                .chunks_exact(8)
                .map(|v| {
                    let slot = usize::from_le_bytes(v.try_into().unwrap());
                    if slot >= used as usize {
                        return Err("invalid helper slot");
                    }
                    Ok(slot as u32)
                })
                .collect::<Result<Vec<_>, _>>()?;
            let obj = crate::object::saved::decode(prefix, code, facts, archive)
                .map_err(|e| format!("invalid helper metadata: {e:?}"))?;
            publish(prefix, obj, slots, used)?;
            continue;
        }
        plans.push(Plan {
            prefix,
            facts,
            code,
            slots,
            used,
        });
    }
    if text.len() >= PAGE {
        return Err("trailing linked code".into());
    }
    if plans.is_empty() {
        return Ok(());
    }
    let check = |p: &Plan<'a>| {
        let obj = crate::object::verify_x64(p.prefix, Some(p.code))?;
        // A diagnostic launch must check both representations, including
        // facts not used by the ordinary verifier.
        if p.facts
            .is_some_and(|saved| saved != crate::object::saved::encode(&obj))
        {
            return Err(LoadError::Format);
        }
        Ok(obj)
    };
    let mut install = |plan: &Plan<'a>, object: Result<_, LoadError>| {
        let object = object.map_err(|e| format!("bad linked body: {e:?}"))?;
        let slots = plan
            .slots
            .chunks_exact(8)
            .map(|s| {
                u32::try_from(usize::from_le_bytes(s.try_into().unwrap()))
                    .map_err(|_| "invalid slot")
            })
            .collect::<Result<Vec<_>, _>>()?;
        publish(plan.prefix, object, slots, plan.used)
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
