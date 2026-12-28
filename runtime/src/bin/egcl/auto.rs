// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! Invocation-boundary feedback for the stage-zero script driver.
#[cfg(target_family = "wasm")]
use egcl_runtime::host as std;
#[cfg(target_family = "wasm")]
use std::eprintln;
use super::{Completion, Profile, Window, execute, load_error, verify};
use std::io::{Read, Write};

pub(super) struct Owner<'a> {
    input: &'a mut dyn Write,
    output: &'a mut dyn Read,
    slots: Vec<usize>,
    min_samples: u32,
    offset: usize,
    pair: Option<Pair>,
}

struct Pair {
    order: std::vec::IntoIter<u8>,
    bodies: Option<(usize, [usize; 2])>,
}

impl Pair {
    fn new(order: String, args: &[String]) -> Result<Self, String> {
        if order.len() != args.iter().filter(|s| *s == "--next").count()
            || !order.contains('A')
            || !order.contains('B')
            || !order.bytes().all(|v| matches!(v, b'A' | b'B'))
        {
            return Err("EGCL_T2_PAIR requires both A and B and one letter per --next".into());
        }
        Ok(Self {
            order: order.into_bytes().into_iter(),
            bodies: None,
        })
    }
}

fn word(pipe: &mut dyn Read) -> Result<usize, String> {
    let mut bytes = [0; 4];
    pipe.read_exact(&mut bytes).map_err(|e| e.to_string())?;
    Ok(u32::from_le_bytes(bytes) as usize)
}

fn frame(pipe: &mut dyn Read, size: usize) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::new();
    pipe.take(size as u64)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() != size {
        return Err("truncated compiler frame".into());
    }
    Ok(bytes)
}

pub(super) fn start(
    input: &mut dyn Write,
    output: &mut dyn Read,
    args: &[String],
    trace: bool,
) -> Completion {
    let size = word(output)?;
    if size == u32::from_le_bytes(*b"EXIT") as usize {
        let mut status = [0];
        output.read_exact(&mut status).map_err(|e| e.to_string())?;
        return Ok(Some(status[0]));
    }
    let unit = frame(output, size)?;
    let count = word(output)?;
    let mut slots = Vec::new();
    for _ in 0..count {
        slots.push(
            word(output)?
                .checked_sub(1)
                .ok_or("invalid profile definition")?,
        );
    }
    let min_samples = word(output)? as u32;
    let offset = std::env::var("EGCL_T2_OFFSET")
        .unwrap_or_else(|_| "0".into())
        .parse()
        .map_err(|_| "invalid EGCL_T2_OFFSET")?;
    let owner = Owner {
        input,
        output,
        slots,
        min_samples,
        offset,
        pair: std::env::var("EGCL_T2_PAIR")
            .ok()
            .map(|order| Pair::new(order, args))
            .transpose()?,
    };
    execute(
        &unit,
        "T1",
        args,
        trace,
        Some(Profile::Auto(owner)),
        false,
        None,
    )
}

impl Owner<'_> {
    pub(super) fn promote(
        &mut self,
        w: &mut Window,
        names: &[String],
        trace: bool,
    ) -> Result<(), String> {
        let selection = match &mut self.pair {
            Some(pair) => pair.order.next().ok_or("paired order exhausted")?,
            None => b'A',
        };
        let index = usize::from(selection == b'B');
        if let Some((slot, bodies)) = self.pair.as_ref().and_then(|p| p.bodies) {
            // Revalidate the binding and candidate outside each timed call.
            let job = w
                .begin_compilation(slot as u32, slot, &[])
                .map_err(load_error)?;
            w.promote(job, bodies[index]).map_err(load_error)?;
            if trace {
                eprintln!("selected={}", char::from(selection));
            }
            return Ok(());
        }
        'slots: for &slot in &self.slots {
            let name = names.get(slot).ok_or("invalid profile slot")?;
            let Some((job, site, heat, batch)) = w
                .sampled_compilation(slot as u32, slot, &[], self.min_samples)
                .map_err(load_error)?
            else {
                continue;
            };
            // In paired mode only the first hot definition is promoted.
            // Compile both bodies from the same snapshot and alternate
            // installation order with the first invocation.
            #[cfg(target_arch = "x86_64")]
            let mut job = job;
            let mut bodies = [0; 2];
            let count = if self.pair.is_some() { 2 } else { 1 };
            for &i in &[index, 1 - index][..count] {
                let started = std::time::Instant::now();
                let defaults = match (self.pair.is_some(), i) {
                    (true, 0) => " nil t",
                    (true, _) => " t t",
                    _ => "",
                };
                writeln!(self.input, "({} {batch}{defaults})", site.definition)
                    .and_then(|()| self.input.flush())
                    .map_err(|e| e.to_string())?;
                let size = word(self.output)?;
                if size == 0 {
                    if self.pair.is_some() {
                        return Err(format!("T2 declined paired definition {name}"));
                    }
                    if trace {
                        eprintln!("declined={name} heat={heat}");
                    }
                    continue 'slots;
                }
                let bytes = frame(self.output, size)?;
                let candidate = verify(&bytes).map_err(load_error)?;
                let exits = candidate.frame_exits();
                #[cfg(target_arch = "x86_64")]
                w.capture_linked_guards(&mut job, &candidate)
                    .map_err(load_error)?;
                let id = w
                    .install_compilation_at_offset(&job, candidate, self.offset)
                    .map_err(load_error)?;
                bodies[i] = id;
                if trace {
                    let text = w.text(id).unwrap();
                    let elapsed = started.elapsed().as_nanos();
                    if self.pair.is_some() {
                        let label = if i == 0 { "A" } else { "B" };
                        eprintln!(
                            "paired={label} name={name} heat={heat} exits={exits} text={} compile-ns={elapsed} offset={}",
                            text.len(),
                            text.as_ptr().addr() % 4096
                        );
                    } else {
                        eprintln!(
                            "promoted={name} heat={heat} exits={exits} text={} compile-ns={elapsed}",
                            text.len()
                        );
                    }
                }
                if std::env::var_os("EGCL_DUMP_PROMOTIONS").as_deref() == Some("1".as_ref()) {
                    super::disassemble(w, id, name, "T2", std::io::stderr().lock())?;
                }
            }
            w.promote(job, bodies[index]).map_err(load_error)?;
            if let Some(pair) = &mut self.pair {
                pair.bodies = Some((slot, bodies));
                if trace {
                    eprintln!("selected={}", char::from(selection));
                }
                return Ok(());
            }
        }
        if self.pair.is_some() {
            return Err("no definition reached paired promotion threshold".into());
        }
        Ok(())
    }
}
