// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#[cfg(target_family = "wasm")]
use egcl_runtime::host as std;
#[cfg(target_family = "wasm")]
use std::{eprint, eprintln, println};
use super::*;
use std::io::IsTerminal;

pub(super) fn dump(compiler: &mut Window, entry: usize, path: &str) -> Result<(), String> {
    let mut image = Window::interactive().map_err(load_error)?;
    let data = bootstrap(compiler, entry, &mut image)?;
    let mut file = std::fs::File::create_new(path).map_err(|e| e.to_string())?;
    compiler.dump_window(&mut file, &data)?;
    image.dump_window(&mut file, &[])
}

fn bootstrap(compiler: &mut Window, entry: usize, image: &mut Window) -> Result<Vec<u8>, String> {
    compiler.record_helpers();
    let nil = compiler.conses.nil();
    // A NIL source initializes the libraries without starting a user session.
    let result = unsafe { compiler.invoke_compiler(entry, &[nil, 4, nil]) }
        .map_err(|e| format!("core compilation failed ({e})"))?;
    let [4, _, fields, _, _, _] = result.as_slice() else {
        if let [_, class, detail] = result.as_slice() {
            return Err(format!(
                "core initialization failed: {} {}",
                display(compiler, *class, 0)?,
                compiler.string_value(*detail).unwrap_or_default()
            ));
        }
        return Err("invalid core reply".into());
    };
    let data = cold_unit(compiler, *fields)?;
    initialize(image, &data, None)?;
    Ok(data)
}

// Publish a complete adjacent cache. Only replace a recognized old core.
// Existing private mappings must retain the old inode through shutdown.
fn publish_core(
    path: &str,
    old: Option<&fs::File>,
    compiler: &Window,
    image: &Window,
    data: &[u8],
) -> Result<(), String> {
    #[cfg(unix)]
    use std::os::unix::fs::MetadataExt;
    let tmp = format!("{path}.{}.tmp", process::id());
    let mut out = private_output(false)
        .open(&tmp)
        .map_err(|e| e.to_string())?;
    let _cleanup = TempProgram(PathBuf::from(&tmp));
    compiler.dump_window(&mut out, data)?;
    image.dump_window(&mut out, &[])?;
    let Some(old) = old else {
        // A concurrent builder or dangling symlink must win over this writer.
        return fs::hard_link(tmp, path).map_err(|e| e.to_string());
    };
    #[cfg(any(windows, target_family = "wasm"))]
    {
        // Without the Unix device/inode comparison, leave a stale
        // optional cache alone instead of clobbering a racing builder.
        let _ = old;
        Ok(())
    }
    #[cfg(unix)]
    {
        let before = old.metadata().map_err(|e| e.to_string())?;
        let now = fs::symlink_metadata(path).map_err(|e| e.to_string())?;
        if now.is_file() && (now.dev(), now.ino()) == (before.dev(), before.ino()) {
            fs::rename(tmp, path).map_err(|e| e.to_string())?;
        }
        Ok(())
    }
}

fn initialize(
    image: &mut Window,
    data: &[u8],
    restore: Option<&mut std::fs::File>,
) -> Result<(), String> {
    let mut installed = false;
    execute(
        data,
        "T1",
        &[],
        false,
        None,
        false,
        Some(Image::Interactive(Interactive {
            window: image,
            initialized: false,
            installed: &mut installed,
            transcript: None,
            restore,
        })),
    )?
    .map_or(Ok(()), |code| {
        Err(format!("unexpected exit {code} during core initialization"))
    })
}

pub(super) fn run(
    compiler: &mut Window,
    entry: usize,
    unhandled: Option<usize>,
    path: &str,
    optional: bool,
) -> Completion {
    let tty = std::io::stdin().is_terminal();
    let mut image = Window::interactive().map_err(load_error)?;
    let mut initialized = false;
    let mut missing = false;
    match std::fs::File::open(path) {
        Ok(mut file) => match unsafe { compiler.restore_window(&mut file) } {
            Ok(data) => {
                initialize(&mut image, &data, Some(&mut file))?;
                initialized = true
            }
            Err(e) if optional && e == "incompatible core" => {
                use std::io::{Seek, Read};
                let mut magic = [0; 8];
                if file.rewind().and_then(|_| file.read_exact(&mut magic)).is_ok()
                    && matches!(&magic, b"EGHEAP02" | b"EGHEAP03" | b"EGHEAP04" | b"EGHEAP05" | b"EGHEAP0S" | b"EGHEAP06" | b"EGHEAP07")
                    && fs::symlink_metadata(path).is_ok_and(|m| m.is_file())
                {
                    let data = bootstrap(compiler, entry, &mut image)?;
                    // Read-only deployments can still use this initialized session.
                    let _ = publish_core(path, Some(&file), compiler, &image, &data);
                    compiler.stop_recording_helpers();
                    initialized = true;
                }
            }
            Err(e) => return Err(e),
        },
        Err(e) if optional && e.kind() == std::io::ErrorKind::NotFound => missing = true,
        Err(e) => return Err(e.to_string()),
    }
    // The same banner as the bundled REPL, for terminals only.
    if tty && !super::arguments().iter().any(|a| a == "--noinform") {
        let os = std::env::consts::OS;
        println!(
            "Evergreen Common Lisp {} ({}, {}{})",
            env!("CARGO_PKG_VERSION"),
            std::env::consts::ARCH.replace('_', "-"),
            os[..1].to_uppercase(),
            &os[1..]
        );
        println!("Copyright (C) 2026 Anthony Green.");
        println!(
            "Licensed under the GNU GPL version 3 or later, with the Classpath Exception. No warranty."
        );
        println!();
        println!("Type :quit or press Ctrl-D to exit.");
        println!();
    }
    let mut source = String::new();
    let mut package = String::new();
    let mut prompt = "CL-USER".to_string();
    let mut continuation = false;
    let mut discarding = false;
    let mut refresh = false;
    loop {
        if !refresh && (source.trim().is_empty() || continuation) {
            if !continuation {
                source.clear();
            }
            if tty {
                if continuation {
                    eprint!("  ... ");
                } else {
                    eprint!("{prompt}> ");
                }
                std::io::stderr().flush().map_err(|e| e.to_string())?;
            }
            if std::io::stdin()
                .read_line(&mut source)
                .map_err(|e| e.to_string())?
                == 0
            {
                if tty {
                    eprintln!();
                }
                return if continuation && !discarding {
                    Err("incomplete form at EOF".into())
                } else {
                    Ok(None)
                };
            }
            if !continuation && source.trim() == ":quit" {
                return Ok(None);
            }
        }
        if missing {
            // Delay until the first request, but snapshot before reading its form.
            let data = bootstrap(compiler, entry, &mut image)?;
            let _ = publish_core(path, None, compiler, &image, &data);
            compiler.stop_recording_helpers();
            initialized = true;
            missing = false;
        }
        let text = compiler
            .conses
            .string(&source)
            .ok_or("source allocation failed")?;
        let pkg = if package.is_empty() {
            compiler.conses.nil()
        } else {
            compiler
                .conses
                .string(&package)
                .ok_or("package allocation failed")?
        };
        // The compiler roots its session in global cells. Both inputs are
        // consumed here and all result fields are copied before reentry.
        let result = unsafe { compiler.invoke_compiler(entry, &[text, 4, pkg]) };
        continuation = false;
        refresh = false;
        let values = match result {
            Ok(v) => v,
            Err(code) => {
                eprintln!("egcl: compiler error ({code})");
                source.clear();
                continue;
            }
        };
        if let Some(status) = exit_status(compiler, unhandled, &values) {
            return Ok(Some(status));
        }
        if let (Some(index), [tag, class, detail]) = (unhandled, values.as_slice())
            && compiler.symbol(index) == Some(*tag)
        {
            eprintln!(
                "egcl: {} {}",
                display(compiler, *class, 0)?,
                compiler.string_value(*detail).unwrap_or_default()
            );
            source.clear();
            continue;
        }
        let [kind, label, tail @ ..] = values.as_slice() else {
            return Err("invalid compiler reply".into());
        };
        prompt = compiler
            .string_value(*label)
            .ok_or("invalid package prompt")?
            .chars()
            .filter(|c| !c.is_control())
            .collect();
        match (*kind, tail) {
            (0, []) => source.clear(),
            (2, []) => continuation = true,
            (6, [used, diagnostic]) => {
                // A failed read and the end of its discarded tail are
                // separate replies. Keep any following top-level input.
                source = source.chars().skip(used >> 1).collect();
                discarding = *diagnostic != compiler.conses.nil();
                if discarding {
                    let message = compiler
                        .string_value(*diagnostic)
                        .ok_or("invalid reader diagnostic")?;
                    eprintln!("egcl: {message}");
                    continuation = source.trim().is_empty();
                }
            }
            (4, [fields, transcript, reader_package, used]) => {
                let data = cold_unit(compiler, *fields)?;
                let mut installed = false;
                let result = execute(
                    &data,
                    "T1",
                    &[],
                    false,
                    None,
                    false,
                    Some(Image::Interactive(Interactive {
                        window: &mut image,
                        initialized,
                        installed: &mut installed,
                        transcript: Some(transcript >> 1),
                        restore: None,
                    })),
                );
                if !installed || matches!(result, Ok(Some(_))) {
                    return result;
                }
                initialized = true;
                if let Err(message) = result {
                    eprintln!("egcl: {message}");
                }
                let current = image.global_string(reader_package >> 1).unwrap_or_default();
                source = source.chars().skip(used >> 1).collect();
                // SETF can change *PACKAGE* without an IN-PACKAGE form.
                // Ask the Lisp reader for the new nickname before prompting.
                refresh = tty && current != package && source.trim().is_empty();
                package = current;
                std::io::stdout().flush().map_err(|e| e.to_string())?;
            }
            _ => return Err("invalid interactive response".into()),
        }
    }
}
