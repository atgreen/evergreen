//! Invocation-boundary feedback for the stage-zero script driver.
use super::{Completion, Profile, Window, execute, load_error, verify};
use std::io::{Read, Write};

pub(super) struct Owner<'a> {
    input: &'a mut dyn Write,
    output: &'a mut dyn Read,
    slots: Vec<usize>,
    min_samples: u32,
    offset: usize,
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
        for &slot in &self.slots {
            let name = names.get(slot).ok_or("invalid profile slot")?;
            let Some((job, site, heat, batch)) = w
                .sampled_compilation(slot as u32, slot, &[], self.min_samples)
                .map_err(load_error)?
            else {
                continue;
            };
            let started = std::time::Instant::now();
            writeln!(self.input, "({} {batch})", site.definition).map_err(|e| e.to_string())?;
            self.input.flush().map_err(|e| e.to_string())?;
            let size = word(self.output)?;
            if size == 0 {
                if trace {
                    eprintln!("declined={name} heat={heat}");
                }
                continue;
            }
            let bytes = frame(self.output, size)?;
            let candidate = verify(&bytes).map_err(load_error)?;
            let exits = candidate.frame_exits();
            let id = w
                .install_compilation_at_offset(&job, candidate, self.offset)
                .map_err(load_error)?;
            w.promote(job, id).map_err(load_error)?;
            if trace {
                eprintln!(
                    "promoted={name} heat={heat} exits={exits} text={} compile-ns={}",
                    w.text(id).unwrap().len(),
                    started.elapsed().as_nanos()
                );
            }
            if std::env::var_os("EGCL_DUMP_PROMOTIONS").as_deref() == Some("1".as_ref()) {
                super::disassemble(w, id, name, "T2", std::io::stderr().lock())?;
            }
        }
        Ok(())
    }
}
