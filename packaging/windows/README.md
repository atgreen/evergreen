# Windows x64 preview

The per-user NSIS installer places EGCL in
`%LOCALAPPDATA%\Programs\EGCL` and adds **Evergreen Common Lisp** to
the Start menu. It leaves PATH alone. In PowerShell, run

```powershell
$egcl = "$env:LOCALAPPDATA\Programs\EGCL\egcl.exe"
& $egcl --version
& $egcl --no-init --eval '(+ 40 2)'
```

Use **Settings → Apps → Installed apps** to remove EGCL. The installer
and uninstaller both accept `/S` for unattended operation. The
uninstaller leaves user files in place.

This preview is unsigned. The [Windows workflow](../../.github/workflows/windows.yml)
builds a native PE executable, runs runtime tests on Windows, installs
the preview, then tests T1 and T2, DLLs and callbacks, threads, fibers,
GC, ASDF, Unicode file names, FASLs and standalone application delivery.
It uploads the installer and SHA256SUMS as a CI artifact only after
the tests and uninstall succeed. A release also requires the native
validation in [the target requirements](../../docs/developer/targets.md).

## Building

On x86-64 Linux install SBCL, Rust with rustup, a native C toolchain
and MinGW-w64 for x86-64. From the repository root run

```sh
rustup target add x86_64-pc-windows-gnu
cargo fetch --locked
packaging/windows/build.sh
```

Transfer `build/windows/{egcl-bootstrap.exe,compiler.cold,repl.lisp}`
to the same directory in a matching Windows checkout. With NSIS on
PATH, run `bash packaging/windows/package.sh` from Git Bash. The
Windows runtime builds the bundled Lisp image. The installer and its
checksum are in `build/windows/`. For a Linux smoke build, the same
script can run with Wine and NSIS installed. Use a private Wine prefix.

## Compatibility

- Lisp code sees `:windows` and `:win32`. Recompile Linux FASLs on Windows.
  Drive paths accept either separator and print with forward slashes.
  User initialization uses `%USERPROFILE%\.egclrc`. A system init file
  must be selected explicitly with `--sysinit`.
- Foreign calls use the Windows x64 ABI. C long is 32 bits and pointers
  are 64 bits. Load DLLs by name or path. Embedded ELF libraries and
  Unix descriptor operations, including the current socket, raw terminal
  and process-pipe backends, are unavailable.
- Windows uses ordinary arithmetic for the optimizations that depend on
  Linux floating-point signal recovery. Stack overflow recovery and native
  debugger integration still require validation.
