// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#[cfg(target_family = "wasm")]
use egcl_runtime::host as std;
#[cfg(target_family = "wasm")]
use std::{eprintln, print, println};
use egcl_runtime::{
    abi::SINGLE_TAG,
    code::{ImageKind, Window},
    data::{character_text, exact},
    object::{LoadError, verify},
};
use std::{
    env, fs,
    io::{Read, Write},
    path::PathBuf,
    process::{self, Child, ChildStdin, Command, Stdio},
    time::{SystemTime, UNIX_EPOCH},
};

fn private_output(executable: bool) -> fs::OpenOptions {
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(if executable { 0o700 } else { 0o600 });
    }
    #[cfg(windows)]
    let _ = executable;
    options
}

macro_rules! compiler {
    ($($path:literal),+) => {
        concat!(include_str!(concat!(env!("OUT_DIR"), "/abi.lisp")), "\n",
            $(include_str!(concat!("../../../../compiler/", $path,".lisp")), "\n",)+)
    }
}

const COMPILER: &str = compiler!(
    "core",
    "template",
    "bootstrap/world",
    "bootstrap/literals",
    "bootstrap/reader",
    "bootstrap/expand",
    "bootstrap/environment",
    "bootstrap/places",
    "bootstrap/cltl2",
    "bootstrap/structures",
    "bootstrap/conditions",
    "bootstrap/generics",
    "bootstrap/loop",
    "bootstrap/control",
    "bootstrap/packages",
    "front",
    "interface",
    "regalloc",
    "facts"
);
const GRAPH_CHECK: &str = concat!(
    include_str!("../../../../compiler/cfg.lisp"),
    "\n",
    include_str!("../../../../compiler/pruned.lisp"),
    "\n",
    include_str!("../../../../compiler/loops.lisp"),
    "\n",
    include_str!("../../../../compiler/ranges.lisp"),
    "\n",
    include_str!("../../../../compiler/select.lisp"),
    "\n",
    include_str!("../../../../compiler/live.lisp"),
    "\n",
    include_str!("../../../../compiler/assign.lisp"),
    "\n",
    include_str!("../../../../compiler/assigned.lisp"),
    "\n",
    include_str!("../../../../compiler/rewrites.lisp"),
    "\n(setf *graph-check* #'build-assigned-machine *graph-emitter* #'emit-selected-stack)\n"
);
const PREVIEW: &str = concat!(
    "(in-package #:egcl.xc)\n(defun %require (ok) (assert ok))\n",
    include_str!("../../../../lisp/numbers.lisp"),
    include_str!("../../../../lisp/classes.lisp"),
    include_str!("../../../../lisp/characters.lisp"),
    include_str!("../../../../lisp/pathnames.lisp"),
    include_str!("../../../../lisp/case-table.lisp"),
    include_str!("../../../../lisp/case.lisp"),
    include_str!("../../../../compiler/preview.lisp")
);
const HELP: &str = "Evergreen Common Lisp (EGCL) native compiler
Usage: egcl [--repl [IMAGE [CORE]]] [--noinform] [--no-color] [--no-init] [--no-sysinit] [--no-userinit]
            [--sysinit FILE] [--userinit FILE]
       egcl [--no-init] {--load FILE | --eval FORM} ... [-- ARG ...]
       egcl --dump-core IMAGE CORE
       egcl --image APPLICATION [-- ARG ...]
       egcl [--profile] [--provider FILE]... [--tier T1|T2|ssa|allocated|osr] [--trace] [--entry NAME] --script FILE [NUMBER ...]
       egcl [--profile] [--provider FILE]... [--tier T1|T2|ssa|allocated|osr] [--trace] --eval FORM
       egcl --build-cold SOURCE IMAGE
       egcl [--trace] --rebuild-cold IMAGE SOURCE NEW-IMAGE
       egcl [--trace] --cold IMAGE LAMBDA [NUMBER ...]
       egcl [--trace] --cold-file IMAGE SOURCE [NUMBER ...]
       egcl --version
Use -- after script or cold-file operands to supply application arguments.
The REPL loads /etc/egclrc and then ~/.egclrc unless told otherwise, as SBCL
loads its sysinit and userinit files. --noinform suppresses the banner.
On a terminal the REPL colours prompts, errors and warnings; --no-color or
NO_COLOR turns that off, and FORCE_COLOR turns it on elsewhere.
--no-init skips both init files. Bundled --load FILE and --eval FORM (or -e)
run in order in one ASDF session, skip init files and exit without prompting.
On Linux x86-64 and AArch64 the REPL starts named functions in T1 and promotes
hot functions to T2 in the background. Check (egcl-ext:function-tier 'foo)
at a later prompt to see which version is installed.
--profile collects a T1 sample batch on stderr.
--tier auto starts scripts in T1. Separate calls with --next to promote
hot definitions between calls. auto-generic disables arithmetic and self-call speculation.
EGCL_DISABLE_DIRECT_SELF_CALLS=1 retains arithmetic speculation alone in auto.
EGCL_DISABLE_FRAMELESS_RETURNS=1 keeps the framed early return in auto.
EGCL_DISABLE_ENTRY_REUSE=1 repeats the full comparison after frame setup in auto.
EGCL_KEEP_ENTRY_LITERAL=1 stores the entry literal before the tag check in auto.
EGCL_DENSE_RETURNS=1 initializes and scans the full T2 frame in auto.
EGCL_DISABLE_ARGUMENT_OFFSETS=1 keeps arithmetic and argument moves separate in auto.
EGCL_STORE_CALL_RESULTS=1 publishes all primary results to stack homes in auto.
EGCL_T2_OFFSET selects a byte offset within the page for promotion experiments.
EGCL_T2_PAIR=ABBA selects configured (A) or default (B) T2 for each --next.
--disassemble prints installed code for the requested entry without invoking it.
EGCL_DUMP_PROMOTIONS=1 prints newly installed automatic T2 code to stderr.
T2 (alias allocated) uses global register assignment. --tier ssa keeps stack homes.
Use --tier osr to enter assigned T2 on the third visit to a loop header.
Default entry MAIN. Bundled Linux x86-64 scripts start in T1 and can enter T2
in a hot loop. Use --tier T1 to stay in T1. Cold modes run without SBCL.
The cross-compiler needs SBCL, or the bootstrap Lisp named by EGCL_HOST_LISP.
Use trusted sources and images only.";

// None means normal completion. An explicit zero must also stop a REPL.
type Completion = Result<Option<u8>, String>;

// Under the 1 GiB bound the stack guard accepts for a thread's stack.
#[cfg(all(target_os = "linux", target_pointer_width = "64"))]
const LANGUAGE_STACK: usize = 512 << 20;

fn exit_status(window: &Window, boundary: Option<usize>, values: &[usize]) -> Option<u8> {
    if let [tag, code] = values
        && window.symbol(boundary?) == Some(*tag)
        && code & 1 == 0
    {
        return Some((code >> 1) as u8);
    }
    None
}

/// The machine a compiled unit targets.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Port {
    X64,
    S390x,
    Aarch64,
    Ppc64le,
    Wasm64,
}

/// The host's own port, or the one EGCL_COLD_TARGET names for a saved
/// cold unit or an EGCL_DUMP_UNIT stream. Both run only the compiler, so
/// an x86-64 host can build every port's code; tests/golden relies on it.
fn compiler_port(save: bool) -> Port {
    let dump = env::var_os("EGCL_DUMP_UNIT").is_some();
    let named = (save || dump).then(|| env::var("EGCL_COLD_TARGET").ok()).flatten();
    match named.as_deref() {
        Some("wasm64") => Port::Wasm64,
        Some("s390x") => Port::S390x,
        Some("aarch64") => Port::Aarch64,
        Some("ppc64le") => Port::Ppc64le,
        Some("x64") => Port::X64,
        _ if cfg!(target_arch = "s390x") => Port::S390x,
        _ if cfg!(target_arch = "aarch64") => Port::Aarch64,
        _ if cfg!(target_arch = "powerpc64") => Port::Ppc64le,
        _ => Port::X64,
    }
}

fn compiler_program(tier: &str, profile: bool, save: bool) -> Vec<u8> {
    let mut program = Vec::new();
    program.extend_from_slice(COMPILER.as_bytes());
    if tier == "T1-live" {
        program.extend_from_slice(include_bytes!("../../../../compiler/bootstrap/metadata.lisp"));
    }
    let port = compiler_port(save);
    match port {
        // Each replaces the x86-64 T1 templates and object target. The
        // world's features follow the target setting, so target code read
        // here (#+x86-64, #+arm64, #+big-endian) matches the image.
        Port::S390x => program.extend_from_slice(concat!(
            include_str!("../../../../compiler/template-risc.lisp"), "\n",
            include_str!("../../../../compiler/template-s390x.lisp"), "\n",
            "(setf egcl.abi::*target-architecture* :s390x)\n").as_bytes()),
        Port::Aarch64 => program.extend_from_slice(concat!(
            include_str!("../../../../compiler/template-risc.lisp"), "\n",
            include_str!("../../../../compiler/template-arm64.lisp"), "\n",
            "(setf egcl.abi::*target-architecture* :aarch64)\n").as_bytes()),
        Port::Ppc64le => program.extend_from_slice(concat!(
            include_str!("../../../../compiler/template-risc.lisp"), "\n",
            include_str!("../../../../compiler/template-ppc64le.lisp"), "\n",
            "(setf egcl.abi::*target-architecture* :ppc64le)\n").as_bytes()),
        // Any host builds the unit. The WebAssembly runtime has no SBCL.
        Port::Wasm64 => program.extend_from_slice(concat!(
            include_str!("../../../../compiler/wasm.lisp"), "\n",
            include_str!("../../../../compiler/template-wasm64.lisp"), "\n",
            "(setf egcl.abi::*target-architecture* :wasm64 egcl.abi::*target-os* :wasm)\n").as_bytes()),
        Port::X64 => {}
    }
    if cfg!(windows) || (save && env::var("EGCL_COLD_OS").as_deref() == Ok("windows")) {
        program.extend_from_slice(
            b"(setf egcl.abi::*target-os* :windows egcl.abi::*object-target* egcl.abi::+windows-x64+)\n",
        );
    }
    if cfg!(target_os = "android") {
        program.extend_from_slice(b"(setf egcl.abi::*target-os* :android)\n");
    }
    // The optimizing tiers of each port. WebAssembly has its own T2 build
    // (runtime/wasm/build.sh), so here it keeps the x86-64 files as before.
    let assigned: &[u8] = match port {
        Port::S390x => include_bytes!("../../../../compiler/assigned-s390x.lisp"),
        Port::Aarch64 => concat!(
            include_str!("../../../../compiler/assigned-risc.lisp"), "\n",
            include_str!("../../../../compiler/assigned-aarch64.lisp")).as_bytes(),
        Port::Ppc64le => concat!(
            include_str!("../../../../compiler/assigned-risc.lisp"), "\n",
            include_str!("../../../../compiler/assigned-ppc64le.lisp")).as_bytes(),
        Port::X64 | Port::Wasm64 => include_bytes!("../../../../compiler/assigned-x64.lisp"),
    };
    let emitter = match port {
        Port::S390x => "s390x",
        Port::Aarch64 => "aarch64",
        Port::Ppc64le => "ppc64le",
        Port::X64 | Port::Wasm64 => "x64",
    };
    if matches!(tier, "T2-stack" | "T2-assigned" | "T2-osr") {
        // GRAPH_CHECK's EMIT-SELECTED-STACK serves every port.
        program.extend_from_slice(GRAPH_CHECK.as_bytes());
    }
    if matches!(tier, "T2-assigned" | "T2-osr") {
        program.extend_from_slice(assigned);
        program.extend_from_slice(format!("\n(setf *graph-emitter* #'emit-assigned-{emitter})\n").as_bytes());
    }
    if tier == "T2-osr" {
        // osr.lisp sets *osr-compiler* from the port's T2-TARGET.
        program.extend_from_slice(include_bytes!("../../../../compiler/osr.lisp"));
    }
    if profile || adaptive(tier) {
        program.extend_from_slice(GRAPH_CHECK.as_bytes());
        program.extend_from_slice(assigned);
        program.extend_from_slice(include_bytes!("../../../../compiler/inline.lisp"));
        if port == Port::S390x {
            program.push(b'\n');
            program.extend_from_slice(include_bytes!("../../../../compiler/inline-s390x.lisp"));
        }
        program.extend_from_slice(include_bytes!("../../../../compiler/profiles.lisp"));
        program.extend_from_slice(
            b"\n(setf egcl.abi::*profile-t1* t *profile-receiver* #'receive-profile)\n",
        );
        // tests/golden also checks the T1 profile modes that the cold
        // builds choose for each body: entry and backedge counts, operand
        // tags, and a list of sampled sites (here every other one).
        if profile && env::var_os("EGCL_DUMP_UNIT").is_some() {
            let mode: Option<&[u8]> = match env::var("EGCL_DUMP_PROFILE").as_deref() {
                Ok("heat") => Some(b":heat"),
                Ok("arithmetic") => Some(b":arithmetic"),
                Ok("sites") => Some(b"(loop for id from 1 below 1024 by 2 collect id)"),
                _ => None,
            };
            if let Some(mode) = mode {
                program.extend_from_slice(b"(setf egcl.abi::*profile-t1* ");
                program.extend_from_slice(mode);
                program.extend_from_slice(b")\n");
            }
        }
        if adaptive(tier) {
            program.extend_from_slice(b"(setf *profile-receiver* #'serve-hot-entries)\n");
            for (flag, symbol) in [
                (
                    "EGCL_DISABLE_FRAMELESS_RETURNS",
                    "egcl.abi::*frameless-returns*",
                ),
                ("EGCL_DISABLE_ENTRY_REUSE", "egcl.abi::*reuse-entry-test*"),
                ("EGCL_KEEP_ENTRY_LITERAL", "egcl.abi::*defer-entry-literal*"),
                ("EGCL_DENSE_RETURNS", "*sparse-return-roots*"),
                ("EGCL_STORE_CALL_RESULTS", "*register-call-results*"),
                ("EGCL_DISABLE_ARGUMENT_OFFSETS", "*argument-offsets*"),
                ("EGCL_DISABLE_DIRECT_SELF_CALLS", "*direct-self-calls*"),
            ] {
                if env::var(flag).as_deref() == Ok("1") {
                    program.extend_from_slice(
                        format!("(push '{symbol} *profile-controls*)\n").as_bytes(),
                    );
                }
            }
        }
    }
    for (name, source) in [
        (
            "condition",
            include_str!("../../../../lisp/conditions.lisp"),
        ),
        (
            "number",
            concat!(
                include_str!("../../../../lisp/numbers.lisp"),
                "\n",
                include_str!("../../../../lisp/integers.lisp"),
                "\n",
                include_str!("../../../../lisp/floats.lisp")
            ),
        ),
        (
            "package",
            concat!(
                include_str!("../../../../lisp/packages.lisp"),
                "\n",
                include_str!("../../../../lisp/fibers.lisp"),
                "\n",
                include_str!("../../../../lisp/pathnames.lisp"),
                "\n",
                include_str!("../../../../lisp/system.lisp")
            ),
        ),
        (
            "mop",
            concat!(
                include_str!("../../../../lisp/classes.lisp"),
                "\n",
                include_str!("../../../../lisp/characters.lisp"),
                "\n",
                include_str!("../../../../lisp/types.lisp"),
                "\n",
                include_str!("../../../../lisp/mop.lisp"),
                "\n",
                include_str!("../../../../lisp/mop-api.lisp")
            ),
        ),
        ("reader", include_str!("../../../../lisp/reader.lisp")),
        (
            "syntax",
            include_str!("../../../../compiler/bootstrap/reader.lisp"),
        ),
        ("input", include_str!("../../../../lisp/input.lisp")),
        (
            "stream",
            concat!(
                include_str!("../../../../lisp/streams.lisp"),
                include_str!("../../../../lisp/format.lisp"),
                "\n",
                include_str!("../../../../lisp/directives.lisp"),
                "\n",
                include_str!("../../../../lisp/pprint.lisp")
            ),
        ),
        (
            "sequence",
            concat!(
                include_str!("../../../../lisp/case-table.lisp"),
                include_str!("../../../../lisp/case.lisp"),
                include_str!("../../../../lisp/sequences.lisp"),
                "\n",
                include_str!("../../../../lisp/lists.lisp"),
                "\n",
                include_str!("../../../../lisp/strings.lisp")
            ),
        ),
        (
            "vector",
            concat!(
                include_str!("../../../../lisp/vectors.lisp"),
                "\n",
                include_str!("../../../../lisp/arrays.lisp")
            ),
        ),
        ("hash", include_str!("../../../../lisp/hash-tables.lisp")),
    ] {
        // The AArch64 package library carries its disassembler.
        let package;
        let source = if port == Port::Aarch64 && name == "package" {
            package = concat!(include_str!("../../../../lisp/disasm-arm64.lisp"), "\n").to_owned() + source;
            &package
        } else {
            source
        };
        let source = source.replace('\\', "\\\\").replace('"', "\\\"");
        if save {
            writeln!(
                program,
                "(defun egcl.xc::cold-{name}-source () \"{source}\")"
            )
            .unwrap();
        } else {
            writeln!(
                program,
                "(defparameter egcl.xc::*{name}-source* \"{source}\")"
            )
            .unwrap();
        }
    }
    if save {
        program.extend_from_slice(include_bytes!(
            "../../../../compiler/bootstrap/helpers.lisp"
        ));
        program.extend_from_slice(include_bytes!("../../../../compiler/bootstrap/cold.lisp"));
        program.extend_from_slice(include_bytes!("../../../../compiler/bootstrap/cross.lisp"));
    } else {
        // The preview has no separate image. Never bake SBCL's
        // own version into target macro expansions.
        if let Some(key) = Window::build_fingerprint(0) {
            writeln!(
                program,
                r#"(setf egcl.xc::*target-runtime* '("{}" "{key}"))"#,
                env!("CARGO_PKG_VERSION")
            )
            .unwrap();
        }
        // Preserve the invoking CLI's argv during host macro expansion.
        program.extend_from_slice(b"(defparameter egcl.xc::*target-argv* '(");
        for arg in arguments() {
            let escaped = arg.replace('\\', "\\\\").replace('"', "\\\"");
            writeln!(program, "\"{escaped}\"").unwrap();
        }
        program.extend_from_slice(b"))\n");
        program.extend_from_slice(PREVIEW.as_bytes());
    }
    program
}

/// A program file removed once the cross-compiler has finished.
struct TempProgram(PathBuf);

impl Drop for TempProgram {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

type Spawned = (Child, ChildStdin, Option<TempProgram>, std::io::Result<()>);

/// SBCL reads its program from stdin one form at a time. Another host
/// named by EGCL_HOST_LISP, such as an older EGCL where SBCL has no
/// port, may buffer its script. It receives the program as a private
/// file and keeps stdin for the profile batch. Both see the same
/// program and arguments.
fn spawn_compiler(
    args: [&str; 4],
    providers: &[String],
    program: &[u8],
) -> Result<Spawned, String> {
    let Some(host) = env::var_os("EGCL_HOST_LISP") else {
        // Distribution SBCLs often default to a 1GB heap, which large T2
        // compiles exhaust. This reserves address space; it commits none.
        let mut child = Command::new("sbcl")
            .args(["--dynamic-space-size", "8GB", "--script", "/dev/stdin"])
            .args(args)
            .args(providers)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|e| format!("cannot launch SBCL cross-compiler: {e}"))?;
        let mut input = child.stdin.take().unwrap();
        let written = input.write_all(program);
        return Ok((child, input, None, written));
    };
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    let path = env::temp_dir().join(format!("egcl-xc-{}-{nanos}.lisp", process::id()));
    private_output(false)
        .open(&path)
        .map_err(|e| format!("cannot create cross-compiler program: {e}"))?;
    let file = TempProgram(path);
    // Mark a non-target EGCL as :EGCL-HOST before any compiler source.
    let prelude = include_bytes!("../../../../compiler/bootstrap/legacy-host.lisp");
    fs::write(&file.0, [prelude.as_slice(), b"\n", program].concat())
        .map_err(|e| format!("cannot write cross-compiler program: {e}"))?;
    let mut child = Command::new(&host)
        .arg(&file.0)
        .arg("--")
        .args(args)
        .args(providers)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|e| format!("cannot launch cross-compiler host {}: {e}", host.display()))?;
    let input = child.stdin.take().unwrap();
    Ok((child, input, Some(file), Ok(())))
}

fn compile_and_run(
    args: [&str; 4],
    providers: &[String],
    argv: &[String],
    trace: bool,
    profile: bool,
) -> Completion {
    cross_compile(args, providers, argv, trace, profile, None)
}

const COLD_MAGIC: &[u8] = b"EGCL-COLD\x04";

fn cross_compile(
    args: [&str; 4],
    providers: &[String],
    argv: &[String],
    trace: bool,
    profile: bool,
    save: Option<&str>,
) -> Completion {
    let program = compiler_program(args[3], profile, save.is_some());
    let (mut child, mut input, _program_file, written) = spawn_compiler(args, providers, &program)?;
    // In profile mode the compiler closes its output after the unit and
    // waits for a single batch on stdin. Closing input on every error path
    // also releases the child when verification or entry fails.
    let compile_exit = |bytes: &[u8]| match bytes {
        [b'E', b'X', b'I', b'T', status] => Some(*status),
        _ => None,
    };
    let run = if adaptive(args[3]) && written.is_ok() {
        let mut pipe = std::io::BufReader::new(child.stdout.take().unwrap());
        Some(auto::start(&mut input, &mut pipe, argv, trace))
    } else if profile && written.is_ok() && env::var_os("EGCL_DUMP_UNIT").is_none() {
        let mut bytes = Vec::new();
        Some(
            child
                .stdout
                .take()
                .unwrap()
                .read_to_end(&mut bytes)
                .map_err(|e| e.to_string())
                .and_then(|_| match compile_exit(&bytes) {
                    Some(status) => Ok(Some(status)),
                    None => execute(
                        &bytes,
                        args[3],
                        argv,
                        trace,
                        Some(Profile::Report(&mut input)),
                        false,
                        None,
                    ),
                }),
        )
    } else {
        None
    };
    drop(input);
    let output = child.wait_with_output().map_err(|e| e.to_string())?;
    if !output.status.success() {
        return Err(if output.status.code() == Some(1) {
            String::new()
        } else {
            format!("compiler exited with {}", output.status)
        });
    }
    written.map_err(|e| e.to_string())?;
    if let Some(status) = compile_exit(&output.stdout) {
        return Ok(Some(status));
    }
    if let Some(path) = save {
        return save_cold(path, &output.stdout).map(|_| None);
    }
    // The golden-object check compares the compiler's stream itself. It
    // may target another port, so never run it, even to profile it.
    if let Some(path) = env::var_os("EGCL_DUMP_UNIT") {
        return fs::write(path, &output.stdout).map(|_| None).map_err(|e| e.to_string());
    }
    run.unwrap_or_else(|| {
        execute(
            &output.stdout,
            args[3],
            argv,
            trace,
            None,
            args[0].starts_with("--list-"),
            None,
        )
    })
}

struct Reader<'a>(&'a [u8]);
impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], String> {
        self.0
            .split_off(..n)
            .ok_or_else(|| "truncated compiler output".into())
    }
    fn word(&mut self) -> Result<usize, String> {
        Ok(u32::from_le_bytes(self.take(4)?.try_into().unwrap()) as usize)
    }
    fn blob(&mut self) -> Result<&'a [u8], String> {
        let n = self.word()?;
        self.take(n)
    }
    fn string(&mut self) -> Result<&'a str, String> {
        std::str::from_utf8(self.blob()?).map_err(|e| e.to_string())
    }
    fn name(&mut self) -> Result<(String, &'a str), String> {
        let size = self.word()?;
        if size == u32::MAX as usize {
            let name = self.string()?;
            return Ok((format!("#:{name}"), name));
        }
        let package = std::str::from_utf8(self.take(size)?).map_err(|e| e.to_string())?;
        let name = self.string()?;
        Ok((
            match package {
                "KEYWORD" => format!(":{name}"),
                "COMMON-LISP" | "COMMON-LISP-USER" => name.to_string(),
                _ => format!("{package}::{name}"),
            },
            name,
        ))
    }
}

fn number(w: &mut Window, s: &str) -> Result<usize, String> {
    let invalid = || format!("invalid or out-of-range numeric argument {s}");
    if s.contains(['d', 'D']) {
        let value = s
            .replace(['d', 'D'], "e")
            .parse::<f64>()
            .map_err(|_| invalid())?;
        if !value.is_finite() {
            return Err(invalid());
        }
        return w
            .conses
            .double(value)
            .ok_or_else(|| "double allocation failed".into());
    }
    if s.contains(['.', 'e', 'E', 'f', 'F']) {
        let value = s
            .replace(['f', 'F'], "e")
            .parse::<f32>()
            .map_err(|_| invalid())?;
        if !value.is_finite() {
            return Err(invalid());
        }
        return Ok(((value.to_bits() as usize) << 32) | SINGLE_TAG as usize);
    }
    use egcl_runtime::bignum::{Int, Rat};
    let (a, b) = s.split_once('/').unwrap_or((s, "1"));
    Int::parse(a, 10)
        .zip(Int::parse(b, 10))
        .and_then(|(n, d)| Rat::new(n, d))
        .and_then(|r| w.conses.exact(&mut w.numbers, &r))
        .ok_or_else(invalid)
}

fn display(w: &Window, v: usize, depth: usize) -> Result<String, String> {
    if depth > 128 {
        return Err("result nesting exceeds preview printer limit".into());
    }
    if let Some(ch) = character_text(v, true) {
        return Ok(ch);
    }
    if v == w.conses.nil() {
        return Ok("NIL".into());
    }
    if let Some((a, mut d)) = w.conses.fields(v) {
        let mut out = format!("({}", display(w, a, depth + 1)?);
        let mut seen = std::collections::HashSet::from([v]);
        while d != w.conses.nil() {
            if !seen.insert(d) {
                return Err("circular list exceeds preview printer support".into());
            }
            if let Some((head, tail)) = w.conses.fields(d) {
                out.push(' ');
                out.push_str(&display(w, head, depth + 1)?);
                d = tail;
            } else {
                out.push_str(" . ");
                out.push_str(&display(w, d, depth + 1)?);
                break;
            }
        }
        out.push(')');
        return Ok(out);
    }
    if let Some(name) = w.pinned_symbol_text(v) {
        return Ok(name.to_owned());
    }
    if let Some(name) = w.dynamic_symbol_text(v) {
        return Ok(name);
    }
    if let Some(text) = w.string_value(v) {
        return Ok(format!(
            "\"{}\"",
            text.replace('\\', "\\\\").replace('"', "\\\"")
        ));
    }
    // Only trusted native results are passed here. The owning window
    // keeps the tagged numeric arena live until printing completes.
    if v as u32 == SINGLE_TAG {
        return Ok(format!("{:?}", f32::from_bits((v >> 32) as u32)));
    }
    if let Some(bits) = unsafe { egcl_runtime::data::double_bits(v) } {
        let value = format!("{:?}", f64::from_bits(bits));
        return Ok(if value.contains('e') {
            value.replace('e', "d")
        } else {
            format!("{value}d0")
        });
    }
    if let Some([real, imag]) = unsafe { egcl_runtime::data::complex_parts(v) } {
        return Ok(format!(
            "#C({} {})",
            display(w, real, depth + 1)?,
            display(w, imag, depth + 1)?
        ));
    }
    match unsafe { exact(v) } {
        Some(r) if r.is_integer() => Ok(r.num.to_radix(10)),
        Some(r) => Ok(format!("{}/{}", r.num.to_radix(10), r.den.to_radix(10))),
        None => Err("unsupported result type".into()),
    }
}

fn load_error(e: LoadError) -> String {
    format!("invalid native unit: {e:?}")
}

// The same listing as on x86-64, from the s390x decoder.
#[cfg(target_arch = "s390x")]
fn disassemble(
    w: &Window,
    id: usize,
    name: &str,
    tier: &str,
    mut output: impl Write,
) -> Result<(), String> {
    let bytes = w.text(id).ok_or("missing installed text")?;
    let meta = w.metadata(id).ok_or("missing installed metadata")?;
    let text = egcl_runtime::code::listing::s390x(bytes, meta, name, tier);
    output.write_all(text.as_bytes()).map_err(|e| e.to_string())
}

// The same listing as on x86-64, from the A64 decoder in
// lisp/disasm-arm64.lisp. This executable runs it as a T1 script with
// the code words as arguments and returns one decoded line per word.
#[cfg(target_arch = "aarch64")]
fn disassemble(
    w: &Window,
    id: usize,
    name: &str,
    tier: &str,
    mut output: impl Write,
) -> Result<(), String> {
    use std::collections::BTreeMap;
    let bytes = w.text(id).ok_or("missing installed text")?;
    let meta = w.metadata(id).ok_or("missing installed metadata")?;
    let mut notes = BTreeMap::<u32, Vec<String>>::new();
    for &pc in &meta.polls {
        notes.entry(pc).or_default().push("poll".into());
    }
    for &pc in &meta.returns {
        notes.entry(pc).or_default().push("return".into());
    }
    for point in meta.resume_points() {
        notes
            .entry(point.pc)
            .or_default()
            .push(format!("resume {:?} {}", point.phase, point.operation));
    }
    for point in &meta.osr_entries {
        notes
            .entry(point.pc)
            .or_default()
            .push(format!("OSR {}", point.operation));
    }
    let words: Vec<String> = bytes
        .chunks_exact(4)
        .map(|w| u32::from_le_bytes(w.try_into().unwrap()).to_string())
        .collect();
    let lines = decode_arm64(&words)?;
    if lines.len() != words.len() {
        return Err("the A64 decoder returned a short listing".into());
    }
    let mut write = || -> std::io::Result<()> {
        writeln!(output, "; {name} {tier} arm64 ({} bytes)", bytes.len())?;
        for (i, line) in lines.iter().enumerate() {
            let offset = 4 * i;
            let mut tags = notes.remove(&(offset as u32)).unwrap_or_default();
            let (text, target) = line.split_once('\t').unwrap_or((line, ""));
            if let Ok(target) = target.parse::<i64>()
                && (0..bytes.len() as i64).contains(&target)
            {
                tags.push(format!("-> +{target:04x}"));
            }
            write!(output, "  +{offset:04x}:  {text}")?;
            if !tags.is_empty() {
                write!(output, "    ; {}", tags.join(", "))?;
            }
            writeln!(output)?;
        }
        Ok(())
    };
    write().map_err(|e| e.to_string())
}

// ppc64le has no decoder yet. List the raw words with their maps.
#[cfg(target_arch = "powerpc64")]
fn disassemble(
    w: &Window,
    id: usize,
    name: &str,
    tier: &str,
    mut output: impl Write,
) -> Result<(), String> {
    use std::collections::BTreeMap;
    let bytes = w.text(id).ok_or("missing installed text")?;
    let meta = w.metadata(id).ok_or("missing installed metadata")?;
    let mut notes = BTreeMap::<u32, Vec<String>>::new();
    for &pc in &meta.polls {
        notes.entry(pc).or_default().push("poll".into());
    }
    for &pc in &meta.returns {
        notes.entry(pc).or_default().push("return".into());
    }
    for point in meta.resume_points() {
        notes
            .entry(point.pc)
            .or_default()
            .push(format!("resume {:?} {}", point.phase, point.operation));
    }
    let mut write = || -> std::io::Result<()> {
        writeln!(output, "; {name} {tier} ppc64le ({} bytes)", bytes.len())?;
        for (i, insn) in bytes.chunks_exact(4).enumerate() {
            let pc = 4 * i as u32;
            for note in notes.get(&pc).into_iter().flatten() {
                writeln!(output, "                    ; {note}")?;
            }
            let word = u32::from_le_bytes(insn.try_into().unwrap());
            writeln!(output, "{pc:08x}  {word:08x}  .inst 0x{word:08x}")?;
        }
        Ok(())
    };
    write().map_err(|e| e.to_string())
}

/// Decode A64 words with lisp/disasm-arm64.lisp in a child egcl.
#[cfg(target_arch = "aarch64")]
fn decode_arm64(words: &[String]) -> Result<Vec<String>, String> {
    const DECODER: &str = include_str!("../../../../lisp/disasm-arm64.lisp");
    let path = env::temp_dir().join(format!("egcl-disasm-arm64-{}.lisp", std::process::id()));
    fs::write(&path, DECODER).map_err(|e| format!("cannot write the A64 decoder: {e}"))?;
    let result = Command::new(env::current_exe().map_err(|e| e.to_string())?)
        .args(["--tier", "T1", "--script"])
        .arg(&path)
        .args(words)
        .stdin(Stdio::null())
        .output();
    let _ = fs::remove_file(&path);
    let output = result.map_err(|e| format!("cannot run the A64 decoder: {e}"))?;
    if !output.status.success() {
        return Err(format!(
            "the A64 decoder failed: {}",
            String::from_utf8_lossy(&output.stderr)
        ));
    }
    let text = String::from_utf8(output.stdout).map_err(|e| e.to_string())?;
    Ok(text.lines().map(str::to_string).collect())
}

// The listing CL:DISASSEMBLE also prints (egcl_runtime::code::listing).
#[cfg(all(target_arch = "x86_64", any(target_os = "linux", windows)))]
fn disassemble(
    w: &Window,
    id: usize,
    name: &str,
    tier: &str,
    mut output: impl Write,
) -> Result<(), String> {
    let bytes = w.text(id).ok_or("missing installed text")?;
    let meta = w.metadata(id).ok_or("missing installed metadata")?;
    let text = egcl_runtime::code::listing::x86_64(bytes, meta, name, tier);
    output.write_all(text.as_bytes()).map_err(|e| e.to_string())
}

// Android has no x86-64 disassembler (iced-x86 is a Linux and Windows
// dependency), and WebAssembly has none yet.
#[cfg(any(target_family = "wasm", all(target_arch = "x86_64", not(any(target_os = "linux", windows)))))]
fn disassemble(
    _w: &Window,
    _id: usize,
    _name: &str,
    _tier: &str,
    _output: impl std::io::Write,
) -> Result<(), String> {
    Err("--disassemble is not available on this target".into())
}

#[path = "application.rs"]
mod application;

enum Image<'a> {
    Interactive(Interactive<'a>),
    File,
    Application(application::Restore),
}

struct Interactive<'a> {
    window: &'a mut Window,
    initialized: bool,
    installed: &'a mut bool,
    transcript: Option<usize>,
    restore: Option<&'a mut std::fs::File>,
}

#[path = "auto.rs"]
mod auto;

fn adaptive(tier: &str) -> bool {
    matches!(tier, "auto" | "auto-generic")
}

enum Profile<'a> {
    Report(&'a mut dyn Write),
    Auto(auto::Owner<'a>),
}

fn execute(
    bytes: &[u8],
    tier: &str,
    args: &[String],
    trace: bool,
    mut profile: Option<Profile<'_>>,
    listing: bool,
    image: Option<Image<'_>>,
) -> Completion {
    // One compiler per CLI process. The nested file execution and REPL
    // windows inherit the image identity, never a hash of the user's file.
    static COMPILER_ID: std::sync::OnceLock<u64> = std::sync::OnceLock::new();
    let (image, mut application, can_save) = match image {
        Some(Image::Application(app)) => (None, Some(app), true),
        Some(Image::File) => (None, None, true),
        Some(Image::Interactive(i)) => (Some(i), None, false),
        None => (None, None, false),
    };
    if let Some(app) = &application {
        let _ = COMPILER_ID.set(app.compiler);
    }
    let implicit = tier == "auto-core";
    let repl = implicit || matches!(tier, "repl" | "dump-core");
    let dump = tier == "dump-core";
    let rebuild = tier == "rebuild-cold";
    let file = rebuild || tier == "cold-file";
    let cold = repl || file || tier == "cold";
    if cold {
        use std::hash::{DefaultHasher, Hasher};
        let mut hash = DefaultHasher::new();
        hash.write(bytes);
        let _ = COMPILER_ID.set(hash.finish());
    }
    let live_script = tier == "T1-live";
    let tier = if cold || live_script { "T1" } else { tier };
    let automatic = matches!(profile, Some(Profile::Auto(_)));
    let mut calls = args.split(|arg| automatic && arg == "--next");
    let args = calls.next().unwrap();
    let mut input = Reader(bytes);
    let count = input.word()?;
    let entry = input.word()?;
    let osr_body = if tier == "T2-osr" { input.word()? } else { entry };
    if entry >= count || osr_body >= count {
        return Err("invalid entry index".into());
    }
    let mut symbols = Vec::new();
    let mut bare_names = Vec::new();
    let mut links = Vec::new();
    for index in 0..input.word()? {
        let (printed, bare) = input.name()?;
        symbols.push(printed);
        bare_names.push(bare);
        for writer in [false, true] {
            if let Some(slot) = input.word()?.checked_sub(1) {
                links.push((index, slot as u32, writer));
            }
        }
    }
    let features = input.word()?;
    let handlers = input.word()?.checked_sub(1);
    let unhandled = input.word()?.checked_sub(1);
    let keywords = (0..input.word()?)
        .map(|_| input.word())
        .collect::<Result<Vec<_>, _>>()?;
    let strings = (0..input.word()?)
        .map(|_| input.string())
        .collect::<Result<Vec<_>, _>>()?;
    let root_count = input.word()?;
    let graph_words = input.word()?;
    let graph_bytes = input.take(graph_words * 8)?;
    let precompiled_t2 = match input.word()? {
        0 => false,
        0x8000_0000 if can_save => true,
        _ => return Err("obsolete native unit with external FORMAT plans".into()),
    };
    let mut baseline = Vec::new();
    let mut variants = Vec::new();
    let mut names = Vec::new();
    let mut allocation = 0;
    let mut loop_cores = std::collections::BTreeMap::new();
    // Read every record first, then check the bodies together: each is
    // verified on its own, so the work divides across threads.
    let mut blobs = Vec::with_capacity(count);
    let mut variant_slots = Vec::new();
    for slot in 0..count {
        let (name, _) = input.name()?;
        allocation |= input.word()?;
        blobs.push(input.blob()?);
        if live_script {
            let data = input.blob()?;
            if !data.is_empty() {
                loop_cores.insert(slot as u32 + 1, std::sync::Arc::from(data));
            }
        }
        names.push(name);
        if tier != "T1" && (tier != "T2-osr" || slot == osr_body) {
            variant_slots.push(slot);
            blobs.push(input.blob()?);
        }
    }
    let resident = can_save && names.iter().any(|name| name == "EGCL.XC::LOAD-SOURCE");
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    let packed = application.as_ref().and_then(|app| app.packed.as_ref())
        .map(|(offset, image)| {
            egcl_runtime::code::PackedCompiler::read(bytes, &blobs, *offset, input.0.len(), Some(image))
        })
        .transpose()?;
    #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
    let prepared = if let (Some(packed), Some(app)) = (&packed, &application) {
        if !resident || blobs.len() != count {
            return Err("invalid compiler unit".into());
        }
        // SAFETY: only a unit from our own executable can be packed.
        Some(unsafe {
            packed.link_bytes(&app.file, !app.embedded_app, symbols.len(), &strings, root_count, graph_bytes)?
        })
    } else {
        None
    };
    #[cfg(not(all(target_os = "linux", target_arch = "x86_64")))]
    let prepared: Option<Window> = None;
    let mut graph = Vec::new();
    if prepared.is_none() {
        graph = graph_bytes.chunks_exact(8)
            .map(|word| u64::from_le_bytes(word.try_into().unwrap()))
            .collect();
        let mut checked = verify_all(&blobs).into_iter();
        let mut pending = variant_slots.iter().copied().peekable();
        for slot in 0..count {
            let body = checked.next().unwrap().map_err(load_error)?;
            let counts = body.argument_counts();
            let argc = if cold {
                if repl || (file && !rebuild) {
                    3
                } else {
                    1 + usize::from(file)
                }
            } else {
                args.len()
            };
            if application.is_none() && !listing && slot == entry && !counts.contains(&(argc as u32)) {
                let expected = if counts.start() == counts.end() {
                    counts.start().to_string()
                } else {
                    format!("{} to {}", counts.start(), counts.end())
                };
                return Err(format!("{} expects {expected} arguments, got {}", names[slot], argc));
            }
            baseline.push(body);
            if pending.next_if_eq(&slot).is_some() {
                variants.push((slot, checked.next().unwrap().map_err(load_error)?));
            }
        }
        if !input.0.is_empty() {
            return Err("trailing compiler output".into());
        }
    }
    let mut local = None;
    let interactive = image.is_some();
    let first = image.as_ref().is_none_or(|current| !current.initialized);
    let mut restore = None;
    let mut feedback = None;
    // A saved application can host the same compiler as a cold window.
    // Select the nursery before linking, since restore inherits its budgets.
    let (w, mut bodies) = if let Some(current) = image {
        let w = current.window;
        restore = current.restore;
        feedback = Some((current.installed, current.transcript));
        if w.symbol(symbols.len().saturating_sub(1)).is_none() {
            return Err("interactive symbol limit reached".into());
        }
        let ids = w
            .extend_interactive(baseline, &strings, root_count, &graph)
            .map_err(load_error)?;
        (w, ids)
    } else {
        let link = if cold || resident {
            Window::link_compiler
        } else {
            Window::link_with_graph
        };
        let window = if let Some(w) = prepared {
            w
        } else {
            link(baseline, symbols.len(), &strings, root_count, &graph).map_err(load_error)?
        };
        (local.insert(window), (0..count).collect())
    };
    for (&id, name) in bodies.iter().zip(&names) {
        w.name_body(id, name, precompiled_t2);
    }
    for (symbol, slot, writer) in links {
        w.link_function(symbol, slot, writer).map_err(load_error)?;
    }
    let worker = application.as_ref().is_some_and(|app| app.worker.is_some());
    let mode = env::var("EGCL_AUTO_T2").ok();
    let background = application.as_ref().is_some_and(|app| app.repl)
        && matches!(mode.as_deref(), Some("background" | "adaptive"));
    // SAFETY: process environment mutation is disabled with explicit
    // background profiling. The ordinary REPL registers a worker shutdown
    // guard before spawning, and loading a foreign library refuses later
    // writes because its threads may read the environment.
    if !worker {
        w.enable_native_libraries();
        if !background {
            unsafe { w.enable_environment_writes() };
        }
        w.enable_directory_changes();
        w.enable_directory_removal();
        w.enable_directory_creation();
        w.enable_file_output();
        w.enable_file_management();
        w.enable_subprocesses();
        w.enable_network();
    }
    w.set_compiler_id(COMPILER_ID.get().copied().unwrap_or_default());
    w.install_symbol_names(&symbols, &bare_names);
    if first {
        if let Some(index) = handlers {
            w.initialize_symbol_list(index, &[]).map_err(load_error)?;
        }
        w.initialize_symbol_list(features, &keywords)
            .map_err(load_error)?;
    }
    let mut guarded = 0;
    // Guards refer to the original callable even when its entry changes.
    // Forward references therefore need no installation order.
    for (slot, obj) in variants {
        let mut dependencies = Vec::new();
        for def in obj.guard_definitions() {
            let dep = def.checked_sub(1).ok_or("invalid guard")?;
            if dep as usize >= count {
                return Err("unknown guard dependency".into());
            }
            dependencies.push((dep, dep as usize));
            guarded += 1;
        }
        guarded += obj.frame_exits();
        let job = w
            .begin_compilation(slot as u32, slot, &dependencies)
            .map_err(load_error)?;
        let id = w.install_compilation(&job, obj).map_err(load_error)?;
        if tier != "T2-osr" {
            w.promote(job, id).map_err(load_error)?;
        }
        bodies[slot] = id;
    }
    if resident {
        w.enable_compiler().map_err(load_error)?;
    }
    let mut resident_tiering = None;
    let mut automatic_helpers = None;
    let mut training_input = None;
    let mut full_profile = false;
    let entry = if let Some(app) = &mut application {
        let start = app.restore(w, count)?;
        full_profile = w.has_entry_profile(start);
        if let Some(worker) = app.worker.take() {
            return worker.run(w, &names);
        }
        if cfg!(any(all(any(target_os = "linux", windows), target_arch = "x86_64"),
                    all(target_os = "linux", any(target_arch = "s390x", target_arch = "aarch64"))))
            && app.repl
            && mode.is_none()
            && !full_profile
            && env::var_os("EGCL_FORCE_T2").is_none()
            && env::var_os("EGCL_PROFILE_WORKLOAD").is_none()
        {
            automatic_helpers = application::AutomaticHelpers::new(w, &names);
        }
        if app.repl
            && let Ok(value) = env::var("EGCL_PROFILE_WORKLOAD")
        {
            if !full_profile
                || background
                || mode.as_deref() == Some("1")
                || env::var_os("EGCL_FORCE_T2").is_some()
            {
                return Err("EGCL_PROFILE_WORKLOAD requires a T1-only profiled REPL".into());
            }
            training_input = Some(
                value
                    .parse::<std::num::NonZeroUsize>()
                    .map_err(|_| "EGCL_PROFILE_WORKLOAD needs a positive input number")?
                    .get(),
            );
        }
        if app.repl && (background || mode.as_deref() == Some("1")) {
            if env::var_os("EGCL_FORCE_T2").is_some() {
                return Err("choose either EGCL_AUTO_T2 or EGCL_FORCE_T2".into());
            }
            if !full_profile {
                return Err("EGCL_AUTO_T2 requires a --profile bundle".into());
            }
            resident_tiering = Some(application::ResidentTiering::new(
                &names,
                background,
                mode.as_deref() == Some("adaptive"),
            )?);
        }
        if let Ok(request) = env::var("EGCL_FORCE_T2") {
            application::force_t2(w, &names, &request)?;
        }
        start
    } else {
        entry
    };
    let selected = bodies[entry];
    if listing {
        return disassemble(w, selected, &names[entry], tier, std::io::stdout().lock())
            .map(|_| None);
    }
    if trace {
        eprintln!("old-cons-capacity={}", w.conses.old_capacity_bytes());
        let tier = if tier == "T2-stack" {
            "T2 mode=stack"
        } else if tier == "T2-assigned" {
            "T2 mode=assigned"
        } else if tier == "T2-osr" {
            "T1 mode=osr"
        } else {
            tier
        };
        eprintln!(
            "tier={tier} entry={} definitions={count} guards={guarded} entry-bytes={}",
            names[entry],
            w.text(selected).unwrap().len()
        );
    }
    if repl {
        w.enable_compiler().map_err(load_error)?;
        if dump {
            return repl::dump(w, entry, &args[0]).map(|_| None);
        }
        return repl::run(w, entry, unhandled, &args[0], implicit);
    }
    if let Some(file) = restore {
        use std::io::Seek;
        let extra = unsafe { w.restore_window(file) }?;
        if !extra.is_empty()
            || file.stream_position().map_err(|e| e.to_string())?
                != file.metadata().map_err(|e| e.to_string())?.len()
        {
            return Err("trailing core contents".into());
        }
        return Ok(None);
    }
    let mut script_worker = (!loop_cores.is_empty())
        .then(|| application::AutomaticHelpers::script(w, loop_cores, trace));
    let mut current = args;
    let stepped =
        resident_tiering.is_some() || training_input.is_some() || automatic_helpers.is_some();
    let mut repl_step = 1;
    let mut input_number = 0usize;
    let finish = |status, owned: Option<Window>| {
        // Only a standalone application owns the process through exit.
        // A REPL, language or compiler worker can return to a live caller.
        if !worker && application.as_ref().is_some_and(|app| !app.repl) {
            #[cfg(target_os = "linux")]
            if let Some(window) = owned {
                window.release_at_process_exit();
            }
            #[cfg(not(target_os = "linux"))]
            drop(owned);
        }
        Ok(status)
    };
    let values = loop {
        let args = current;
        let argv = if cold {
            w.enable_compiler().map_err(load_error)?;
            let source = args.first().ok_or("missing lambda expression")?;
            let mut input = vec![w.conses.string(source).ok_or("source allocation failed")?];
            if rebuild {
                input.push(1 << 1);
            } else if file {
                for name in &args[1..3] {
                    input.push(
                        w.conses
                            .string(name)
                            .ok_or("source pathname allocation failed")?,
                    );
                }
            }
            input
        } else if stepped {
            vec![repl_step << 1]
        } else {
            args.iter()
                .map(|s| number(w, s))
                .collect::<Result<Vec<_>, _>>()?
        };
        let started = trace.then(|| (std::time::Instant::now(), process_cpu_ns()));
        // The trusted entry owns all live argument roots during invocation.
        let result = unsafe {
            if let Some(owner) = resident_tiering
                .as_mut()
                .filter(|owner| owner.live() && (repl_step != 1 || !owner.prepare_session()))
            {
                w.invoke_live(
                    entry,
                    &argv,
                    owner,
                    env::var("EGCL_GC_STRESS").as_deref() == Ok("1"),
                )
            } else if let Some(owner) = automatic_helpers.as_mut().filter(|_| repl_step != 1) {
                w.invoke_live(
                    entry,
                    &argv,
                    owner,
                    env::var("EGCL_GC_STRESS").as_deref() == Ok("1"),
                )
            } else if let Some(owner) = script_worker.as_mut() {
                w.invoke_live(entry, &argv, owner, env::var("EGCL_GC_STRESS").as_deref() == Ok("1"))
            } else if cfg!(target_family = "wasm")
                && cold
                && env::var("EGCL_GC_STRESS").as_deref() == Ok("1")
            {
                // Other targets have a live owner here, which takes this mode.
                w.invoke_values(entry, &argv, Some(&mut []))
            } else if cold {
                w.invoke_compiler(entry, &argv)
            } else if interactive {
                w.invoke_with_strings(selected, &argv, &mut [])
            } else if tier == "T2-osr" {
                let site = w
                    .metadata(osr_body)
                    .unwrap()
                    .osr_sources
                    .first()
                    .ok_or("missing OSR header")?
                    .operation;
                let loop_site = egcl_runtime::code::recovery::LoopSite {
                    baseline: osr_body,
                    target: bodies[osr_body],
                    operation: site,
                    callers: 0,
                    first_visit: 3,
                };
                let stress = env::var("EGCL_GC_STRESS").as_deref() == Ok("1");
                let (out, stats) = w
                    .invoke_script_loop(entry, &argv, loop_site, stress)
                    .map_err(load_error)?;
                if trace {
                    eprintln!(
                        "osr-site={site} osr-visits={} osr-entries={} osr-refusal={:?} osr-body={}",
                        stats.visits, stats.entries, stats.refused, names[osr_body]
                    );
                }
                out
            } else {
                match allocation {
                    _ if env::var("EGCL_GC_STRESS").as_deref() == Ok("1") => {
                        w.invoke_values(entry, &argv, Some(&mut []))
                    }
                    0 => w.invoke_values(entry, &argv, None),
                    2 => w.invoke_with_strings(entry, &argv, &mut []),
                    _ => w.invoke_allocating(entry, &argv),
                }
            }
        };
        if let Some((started, cpu)) = started {
            let elapsed = started.elapsed().as_nanos();
            let used = process_cpu_ns() - cpu;
            eprintln!("invoke-ns={elapsed} invoke-cpu-ns={used}");
            if let Some((count, collections, moves)) = w.helper_stats() {
                eprintln!(
                    "helpers={count} helper-collections={collections} helper-root-moves={moves}"
                );
            }
            eprintln!(
                "deoptimizations={} format-parses={}",
                w.last_deopts,
                w.format_parses()
            );
            eprintln!(
                "string-moves={} string-bytes={}",
                w.conses.string_moves(),
                w.conses.string_bytes()
            );
        }
        if stepped && matches!(&result, Ok(v) if v.as_slice() == [1 << 1]) {
            // Setup yields before the first input. Training isolates a
            // selected complete input without starting a compiler worker.
            if repl_step == 1 {
                w.begin_workload();
            } else if let Some(owner) = &mut resident_tiering {
                owner.promote(w, &names);
            } else if let Some(owner) = &mut automatic_helpers {
                owner.promote(w, &names);
            } else if let Some(target) = training_input {
                input_number += 1;
                if input_number == target {
                    for (site, heat) in w.tiering_counts() {
                        if site.kind == egcl_runtime::abi::PROFILE_ENTRY {
                            let name = &names[site.definition as usize - 1];
                            eprintln!(
                                "T1-work\t{}\t{}\t{heat}\t{name:?}",
                                site.definition, site.revision
                            );
                        }
                    }
                } else if input_number == target - 1 {
                    w.begin_workload();
                }
            }
            repl_step = 2;
            continue;
        }
        if full_profile {
            use egcl_runtime::abi::{PROFILE_BACKEDGE, PROFILE_ENTRY};
            if let Ok(target) = env::var("EGCL_PROFILE_TAGS") {
                for (slot, name) in names
                    .iter()
                    .enumerate()
                    .filter(|(_, name)| **name == target)
                {
                    let meta = w.metadata(slot).ok_or("missing profile metadata")?;
                    let rows = w.arithmetic_profile_batch(meta.definition, meta.revision);
                    eprintln!("T1-tags\t{name:?}\t{rows}");
                }
            }
            for (site, counts) in w.drain_profiles() {
                let kind = match site.kind {
                    PROFILE_ENTRY => "entry",
                    PROFILE_BACKEDGE => "backedge",
                    _ => continue,
                };
                if counts.heat != 0 {
                    let name = &names[site.definition as usize - 1];
                    eprintln!(
                        "T1\t{}\t{}\t{}\t{kind}\t{}\t{name:?}",
                        site.definition, site.revision, site.operation, counts.heat
                    );
                }
            }
        }
        if let Some(Profile::Report(sink)) = &mut profile {
            let batch = w.drain_profile_batch();
            eprintln!("{batch}");
            writeln!(sink, "{batch}").map_err(|e| e.to_string())?;
        }
        let feedback_silent = matches!(feedback, Some((_, None)));
        if let Some((installed, transcript)) = feedback.take() {
            *installed = true;
            if let Some(transcript) = transcript
                && result.is_ok()
                && let Some(text) = w.global_string(transcript)
            {
                print!("{text}");
            }
        }
        let values = result.map_err(|code| {
            if code == 8
                && trace
                && let Some(control) = w.failed_format_control()
            {
                eprintln!("failed-format-control={control:?}");
            }
            match code {
                1 => "wrong argument count",
                2 => "type error",
                3 => "storage exhausted",
                4 => "numeric error",
                5 => "invalid control transfer",
                7 => "unbound special variable",
                8 => "unsupported FORMAT destination, directive or argument",
                9 => "undefined function",
                _ => "unhandled transfer",
            }
            .to_string()
        })?;
        if let Some(status) = exit_status(w, unhandled, &values) {
            return finish(Some(status), local);
        }
        // A fifth value names the file for a size report.
        if let (Some(index), [tag, path, executable, resume, report @ ..]) =
            (unhandled, values.as_slice())
            && report.len() <= 1
            && w.symbol(index) == Some(*tag)
        {
            if !can_save {
                return Err("save-lisp-and-die requires a native --cold-file unit".into());
            }
            let name = w.string_value(*path).ok_or("invalid image path")?;
            let start = w.image_entry(*resume).ok_or("invalid image entry")?;
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            let original = packed.as_ref().map(|p| p.original()).transpose()?;
            #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
            let (bytes, blobs) = match &original {
                Some(unit) => (unit.unit.as_slice(), unit.blobs()),
                None => (bytes, blobs),
            };
            application::save(
                w,
                &name,
                *executable != w.conses.nil(),
                bytes,
                #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
                (resident && application.is_some()).then_some(&blobs),
                *COMPILER_ID.get().unwrap(),
                start,
                report.first().and_then(|path| w.string_value(*path)),
            )?;
            return Ok(Some(0));
        }
        if let (Some(index), [tag, class, detail]) = (unhandled, values.as_slice())
            && w.symbol(index) == Some(*tag)
        {
            let class = display(w, *class, 0)?;
            let message = w
                .string_value(*detail)
                .map_or(String::new(), |s| format!(": {s}"));
            return Err(format!("unhandled {class}{message}"));
        }
        if let Some(next) = calls.next() {
            for v in values {
                println!("{}", display(w, v, 0)?);
            }
            let Some(Profile::Auto(owner)) = &mut profile else {
                unreachable!()
            };
            if !w
                .metadata(entry)
                .unwrap()
                .arity
                .contains(&(next.len() as u32))
            {
                return Err("wrong argument count".into());
            }
            owner.promote(w, &names, trace)?;
            current = next;
        } else {
            break (values, feedback_silent);
        }
    };
    let (values, feedback_silent) = values;
    // Linked lambdas need the same package and symbol bindings as files.
    // Standalone bodies and the bootstrap probes use the six-value ABI.
    if file || (cold && values.len() == 1) {
        let [fields] = values.as_slice() else {
            return Err("invalid cold unit".into());
        };
        let unit = cold_unit(w, *fields)?;
        if rebuild {
            return save_cold(&args[1], &unit).map(|_| None);
        }
        return execute(
            &unit,
            "T1",
            if file { &args[3..] } else { &args[1..] },
            trace,
            None,
            false,
            Some(Image::File),
        );
    }
    if cold {
        return run_cold(w, &values, &args[1..], trace).map(|_| None);
    }
    if interactive && feedback_silent {
        return Ok(None);
    }
    for v in values {
        println!("{}", display(w, v, 0)?);
    }
    finish(None, local)
}

fn save_cold(path: &str, bytes: &[u8]) -> Result<(), String> {
    let mut file = std::fs::File::create_new(path).map_err(|e| e.to_string())?;
    file.write_all(COLD_MAGIC)
        .and_then(|_| file.write_all(bytes))
        .map_err(|e| e.to_string())
}

// The compiler owns the unit schema. Keep strings and code in their
// original pools until the final transfer to the byte stream.
fn cold_unit(w: &Window, fields: usize) -> Result<Vec<u8>, String> {
    let elements = |v| (0..).map_while(move |i| w.conses.element(v, i));
    let mut out = Vec::new();
    let mut bodies = 0;
    for field in elements(fields) {
        if field & 1 == 0 {
            let word = u32::try_from(field >> 1).map_err(|_| "invalid cold word")?;
            out.extend(word.to_le_bytes());
        } else if let Some(text) = w.string_value(field) {
            let len = u32::try_from(text.len()).map_err(|_| "cold string too long")?;
            out.extend(len.to_le_bytes());
            out.extend(text.as_bytes());
        } else {
            let start = out.len();
            out.extend([0; 4]);
            for byte in elements(field) {
                if byte & 1 != 0 || byte > 510 {
                    return Err("invalid emitted octet".into());
                }
                out.push((byte >> 1) as u8);
            }
            let bytes = &out[start + 4..];
            let len = u32::try_from(bytes.len()).map_err(|_| "cold object too long")?;
            bodies += 1;
            verify(bytes).map_err(load_error)?;
            out[start..start + 4].copy_from_slice(&len.to_le_bytes());
        }
    }
    if bodies == 0 {
        return Err("empty cold unit".into());
    }
    Ok(out)
}

// Both stages execute trusted native code. The verifier checks the object
// contract, not the safety of arbitrary instructions supplied by a file.
fn run_cold(w: &Window, result: &[usize], operands: &[String], trace: bool) -> Result<(), String> {
    let &[code, symbols, strings, roots, edges, entry] = result else {
        return Err("invalid cold compiler result".into());
    };
    // No further managed calls in the compiler window. Copy its returned
    // vectors into the same linker input used by the cross-compiler.
    let elements = |v| (0..).map_while(move |i| w.conses.element(v, i));
    let word = |v: usize| {
        if v & 1 != 0 || v >> 1 > u32::MAX as usize {
            return Err("invalid cold compiler word");
        }
        Ok((v >> 1) as u32)
    };
    let entry = word(entry)? as usize;
    let bytes = elements(code)
        .map(|body| {
            elements(body)
                .map(|v| u8::try_from(word(v)?).map_err(|_| "invalid emitted octet"))
                .collect::<Result<Vec<_>, _>>()
        })
        .collect::<Result<Vec<_>, _>>()?;
    let names = elements(symbols)
        .map(|v| display(w, v, 0))
        .collect::<Result<Vec<_>, _>>()?;
    let strings = elements(strings)
        .map(|v| w.string_value(v).ok_or("invalid cold string"))
        .collect::<Result<Vec<_>, _>>()?;
    let mut graph = Vec::new();
    let mut halves = elements(edges);
    while let Some(low) = halves.next() {
        let high = halves.next().ok_or("truncated literal edge")?;
        graph.push(u64::from(word(low)?) | u64::from(word(high)?) << 32);
    }
    let objects = bytes
        .iter()
        .map(|body| verify(body).map_err(load_error))
        .collect::<Result<Vec<_>, _>>()?;
    let main = objects.get(entry).ok_or("invalid cold entry")?;
    if !main.argument_counts().contains(&(operands.len() as u32)) {
        return Err("wrong entry argument count".into());
    }
    let strings = strings.iter().map(String::as_str).collect::<Vec<_>>();
    let mut target = Window::link_with_graph(
        objects,
        names.len(),
        &strings,
        word(roots)? as usize,
        &graph,
    )
    .map_err(load_error)?;
    let bare = names
        .iter()
        .map(|s| s.rsplit(':').next().unwrap())
        .collect::<Vec<_>>();
    target.install_symbol_names(&names, &bare);
    let arguments = operands
        .iter()
        .map(|s| number(&mut target, s))
        .collect::<Result<Vec<_>, _>>()?;
    if trace {
        eprintln!(
            "cold T1 installed {} bytes in {} bodies",
            bytes.iter().map(Vec::len).sum::<usize>(),
            bytes.len()
        );
    }
    // SAFETY: The trusted T1 output uses the same verified ABI. The input
    // values are immediate integers or pinned ratios in this window.
    let values = unsafe { target.invoke_allocating(entry, &arguments) }
        .map_err(|code| format!("entry invocation failed ({code})"))?;
    for value in values {
        println!("{}", display(&target, value, 0)?);
    }
    Ok(())
}

#[path = "repl.rs"]
mod repl;

/// The command line as strings, from the embedder when there is one.
fn arguments() -> Vec<String> {
    egcl_runtime::arguments().into_iter().map(|a| a.to_string_lossy().into_owned()).collect()
}

#[cfg(windows)]
use egcl_runtime::code::process_cpu_ns;

/// Verify code objects, in order. Every object is checked exactly as one
/// call to `verify` would check it. A large unit is divided across
/// threads, since each check reads only its own bytes.
fn verify_all<'a>(
    blobs: &[&'a [u8]],
) -> Vec<Result<egcl_runtime::object::Verified<'a>, egcl_runtime::object::LoadError>> {
    #[cfg(not(target_family = "wasm"))]
    {
        let threads = ::std::thread::available_parallelism().map_or(1, |n| n.get()).min(8);
        if threads > 1 && blobs.len() >= 512 {
            let chunk = blobs.len().div_ceil(threads);
            return ::std::thread::scope(|scope| {
                let workers: Vec<_> = blobs
                    .chunks(chunk)
                    .map(|part| scope.spawn(move || part.iter().map(|bytes| verify(bytes)).collect::<Vec<_>>()))
                    .collect();
                workers
                    .into_iter()
                    .flat_map(|worker| worker.join().expect("verifier thread panicked"))
                    .collect()
            });
        }
    }
    blobs.iter().map(|bytes| verify(bytes)).collect()
}
#[cfg(target_family = "wasm")]
fn process_cpu_ns() -> u64 {
    std::time::Instant::now().since_origin().as_nanos() as u64
}
#[cfg(unix)]
fn process_cpu_ns() -> u64 {
    unsafe extern "C" {
        fn clock_gettime(clock: i32, out: *mut [i64; 2]) -> i32;
    }
    let mut ts = [0; 2];
    // Linux 64-bit timespec is two signed 64-bit fields.
    assert_eq!(unsafe { clock_gettime(2, &mut ts) }, 0);
    (ts[0] * 1_000_000_000 + ts[1]) as u64
}

/// Lisp reads startup options from the raw command line. Only a bundled
/// REPL can handle batch forms. Keep explicit compiler modes on their
/// existing path, including --tier T1 --eval and the bootstrap binary.
fn without_startup_options(bundled: bool) -> Result<Vec<String>, String> {
    let mut rest = Vec::new();
    let mut batch = false;
    let mut args = arguments().into_iter().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            // The resident batch reader already stops at --. Leave the
            // suffix on raw argv without routing it to the compiler CLI.
            "--" if batch && rest.is_empty() => break,
            "--" => {
                rest.push(arg);
                rest.extend(args.by_ref());
            }
            "--noinform" | "--no-init" | "--no-sysinit" | "--no-userinit" | "--no-color" => {}
            "--eval" | "-e" if bundled && rest.is_empty() => {
                args.next().ok_or(format!("missing form after {arg}"))?;
                batch = true;
            }
            "--load" if bundled && rest.is_empty() => {
                args.next().ok_or("missing file after --load")?;
                batch = true;
            }
            "--sysinit" | "--userinit" => {
                args.next().ok_or(format!("missing file after {arg}"))?;
            }
            _ => rest.push(arg),
        }
    }
    Ok(rest)
}

pub(super) fn run() -> Completion {
    #[cfg(unix)]
    egcl_runtime::code::start_diagnostics().map_err(|e| format!("diagnostics: {e}"))?;
    let mut runtime = egcl_runtime::executable_file().map_err(|e| e.to_string())?;
    let image = Window::image_footer(&mut runtime).map_err(|e| e.to_string())?;
    if let Some((offset, kind)) = image
        && kind != ImageKind::Repl
    {
        // A language owns argv like an application, but participates in
        // the same two-step compiler startup as the bundled REPL.
        if kind == ImageKind::Language {
            egcl_runtime::heap::prefer_small_nursery();
            // A language may keep its continuations on the native stack,
            // where a deep recursion needs room. Run it on a thread with
            // a large stack. The kernel commits only the pages it touches.
            #[cfg(all(target_os = "linux", target_pointer_width = "64"))]
            if std::env::var_os("EGCL_MAIN_STACK").is_none_or(|v| v != "process") {
                let run = move || application::start(runtime, offset, true);
                return match std::thread::Builder::new()
                    .name("egcl-main".into())
                    .stack_size(LANGUAGE_STACK)
                    .spawn(run)
                {
                    Ok(thread) => thread.join().unwrap_or_else(|_| Err("the program thread panicked".into())),
                    Err(e) => Err(format!("cannot start the program thread: {e}")),
                };
            }
        }
        return application::start(runtime, offset, kind == ImageKind::Language);
    }
    let repl_args = without_startup_options(image.is_some())?;
    if let Some((offset, ImageKind::Repl)) = image
        && (repl_args.is_empty() || repl_args == ["--repl"])
    {
        return application::start(runtime, offset, true);
    }
    let mut args = arguments().into_iter().skip(1);
    if arguments().get(1).map(String::as_str) == Some("--image") {
        let path = args.nth(1).ok_or("missing application image")?;
        return application::start(
            std::fs::File::open(path).map_err(|e| e.to_string())?,
            0,
            false,
        );
    }
    if repl_args.is_empty()
        || matches!(
            repl_args.first().map(String::as_str),
            Some("--repl" | "--dump-core")
        )
    {
        let mut args = repl_args.into_iter();
        let dump = args.next().as_deref() == Some("--dump-core");
        if dump && args.len() != 2 {
            return Err("usage: egcl --dump-core IMAGE CORE".into());
        }
        let image = args.next().unwrap_or_else(|| "build/compiler.cold".into());
        let mut cores: Vec<_> = args.collect();
        if cores.len() > 1 {
            return Err("usage: egcl --repl [IMAGE [CORE]]".into());
        }
        let bytes = std::fs::read(&image).map_err(|e| format!("{image}: {e}"))?;
        let unit = bytes.strip_prefix(COLD_MAGIC).ok_or("invalid cold image")?;
        let implicit = cores.is_empty();
        if implicit {
            cores.push(format!("{image}.core"));
        }
        return execute(
            unit,
            if dump {
                "dump-core"
            } else if implicit {
                "auto-core"
            } else {
                "repl"
            },
            &cores,
            false,
            None,
            false,
            None,
        );
    }
    let mut tier = "T1";
    let mut explicit_tier = false;
    let mut providers = Vec::new();
    let mut entry = None;
    let mut trace = false;
    let mut profile = false;
    let mut listing = false;
    while let Some(flag) = args.next() {
        match flag.as_str() {
            "--help" | "-h" => {
                println!("{HELP}");
                return Ok(None);
            }
            "--version" => {
                println!(
                    "Evergreen Common Lisp {}",
                    env!("CARGO_PKG_VERSION")
                );
                return Ok(None);
            }
            "--build-cold" | "--cold" | "--cold-file" | "--rebuild-cold" => {
                if profile || listing || tier != "T1" || entry.is_some() || !providers.is_empty() {
                    return Err("cold mode supports only --trace".into());
                }
                let file = args.next().ok_or("missing cold source or image")?;
                if flag == "--build-cold" {
                    let path = args.next().ok_or("missing output image")?;
                    if args.next().is_some() {
                        return Err("unexpected build argument".into());
                    }
                    return cross_compile(
                        ["--script", &file, "MAIN", "T1"],
                        &[],
                        &[],
                        trace,
                        false,
                        Some(&path),
                    );
                }
                let bytes = std::fs::read(file).map_err(|e| e.to_string())?;
                let unit = bytes.strip_prefix(COLD_MAGIC).ok_or("invalid cold image")?;
                let mut inputs = args.collect::<Vec<_>>();
                let mode = if flag == "--cold-file" || flag == "--rebuild-cold" {
                    let source = inputs.first_mut().ok_or("missing input file")?;
                    let filename = std::mem::take(source);
                    *source = std::fs::read_to_string(&filename).map_err(|e| e.to_string())?;
                    if flag == "--rebuild-cold" {
                        if inputs.len() != 2 {
                            return Err("expected source and output image".into());
                        }
                        "rebuild-cold"
                    } else {
                        if let Some(index) = inputs.iter().skip(1).position(|arg| arg == "--") {
                            inputs.truncate(index + 1);
                        }
                        let path = std::path::absolute(&filename).map_err(|e| e.to_string())?;
                        let resolved = fs::canonicalize(&path).map_err(|e| e.to_string())?;
                        inputs.insert(1, path.to_str().ok_or("non-UTF-8 pathname")?.to_owned());
                        inputs.insert(2, resolved.to_str().ok_or("non-UTF-8 truename")?.to_owned());
                        "cold-file"
                    }
                } else {
                    "cold"
                };
                return execute(unit, mode, &inputs, trace, None, false, None);
            }
            "--trace" => trace = true,
            "--disassemble" => listing = true,
            "--profile" => profile = true,
            "--tier" => {
                explicit_tier = true;
                let name = args.next().ok_or("missing tier")?;
                tier = match name.to_ascii_lowercase().as_str() {
                    "t1" | "template" => "T1",
                    "t2" | "optimized" | "allocated" => "T2-assigned",
                    "ssa" => "T2-stack",
                    "auto" => "auto",
                    "auto-generic" => "auto-generic",
                    "osr" => "T2-osr",
                    _ => return Err(format!("unknown tier {name}")),
                };
            }
            "--provider" => providers.push(args.next().ok_or("missing provider path")?),
            "--entry" => entry = Some(args.next().ok_or("missing entry name")?),
            "--eval" | "--script" => {
                let source = args.next().ok_or("missing source")?;
                if adaptive(tier) && (listing || flag != "--script") {
                    return Err("automatic tiering requires --script".into());
                }
                let argv = args
                    .take_while(|arg| flag != "--script" || arg != "--")
                    .collect::<Vec<_>>();
                if flag == "--eval" && (!argv.is_empty() || entry.is_some()) {
                    return Err("--eval takes one form and no entry name".into());
                }
                if profile && tier != "T1" {
                    return Err("--profile requires T1".into());
                }
                if listing && (profile || !argv.is_empty()) {
                    return Err("--disassemble takes no runtime arguments or profile".into());
                }
                if cfg!(all(target_os = "linux", any(target_arch = "x86_64", target_arch = "aarch64")))
                    && image.is_some()
                    && flag == "--script"
                    && !explicit_tier
                    && !profile
                    && !listing
                    && env::var_os("EGCL_AUTO_T2").is_none()
                {
                    tier = "T1-live";
                }
                let mode = match (listing, flag.as_str()) {
                    (true, "--script") => "--list-script",
                    (true, "--eval") => "--list-eval",
                    _ => &flag,
                };
                return compile_and_run(
                    [mode, &source, entry.as_deref().unwrap_or("MAIN"), tier],
                    &providers,
                    &argv,
                    trace,
                    profile,
                );
            }
            _ => return Err(format!("unknown option {flag}\n{HELP}")),
        }
    }
    Err(HELP.into())
}
