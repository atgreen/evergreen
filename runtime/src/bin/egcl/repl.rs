use super::*;
use std::io::IsTerminal;

pub(super) fn run(
    compiler: &mut Window,
    entry: usize,
    unhandled: Option<usize>,
) -> Result<(), String> {
    let tty = std::io::stdin().is_terminal();
    let mut image = Window::interactive().map_err(load_error)?;
    let mut initialized = false;
    let mut source = String::new();
    let mut package = String::new();
    let mut prompt = "CL-USER".to_string();
    let mut continuation = false;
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
                return if continuation {
                    Err("incomplete form at EOF".into())
                } else {
                    Ok(())
                };
            }
            if !continuation && source.trim() == ":quit" {
                return Ok(());
            }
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
                    Some(Interactive {
                        window: &mut image,
                        initialized,
                        installed: &mut installed,
                        transcript: transcript >> 1,
                    }),
                );
                if !installed {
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
