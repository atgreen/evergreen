# Running EGCL inside Android apps

Status: tracked by eg2-kqgu. The API 4 host runs Evergreen Compose and
the android-egl example on the android-34 x86_64 emulator.
`make packages-android` builds `egcl-target-android` for arm64-v8a and
x86_64, but the AArch64 library has not run on a device yet.

Android apps built with [egcl-apk-asdf](../../lib/egcl-apk/README.md) and
[Evergreen Compose](https://github.com/atgreen/evergreen-compose) run on
the legacy runtime, `libegcl_android.so` from `egcl-target-android`
0.0.11. That package requires `egcl = 0.0.11`, so it cannot be
installed beside EGCL 0.1.x, and the Lisp in the app runs on the
legacy engine. This document plans a `libegcl_android.so` built from
the new runtime.

## Keep the API 4 contract

Apps reach the runtime through a small C surface, and packagers check
`runtime.json`. Keeping both means egcl-apk, the `egcl-android-new`
templates and Evergreen Compose need no new protocol.

- `ANativeActivity_onCreate`, named by the manifest's
  `android.app.lib_name=egcl_android`.
- The 13 `egcl_android_*` functions: `api_version` (4), `wait_window`,
  `finish_window`, `running`, `paused`, `key`, `touch`, `log`,
  `activity`, `call_on_main` and the three saved-state calls.
- Startup: unpack the assets named by `assets/egcl-assets.txt` into
  `internalDataPath/egcl-assets/`, change to that directory, apply
  `egcl.env`, send fds 1 and 2 to logcat, then evaluate
  `(load "android.lisp") (load "app.lisp") (egcl-android::run STATE)`
  on a worker thread with a 16 MiB stack.
- `runtime.json` keeps `api`, `version`, `min_sdk`, `ndk` and the
  per-host `abi` and `sha256`.

The legacy host is about 900 lines of Rust in `crates/egcl-android` on
the `legacy` branch: lifecycle, input queues, the main-thread gate and
asset unpacking. It does not depend on the legacy Lisp engine except
for one `egcl::run` call, so it ports with that call replaced.

## What Evergreen Compose needs

Compose never calls into Lisp from Java. Java queues events, and Lisp
polls them every 10 ms from the worker. Lisp calls Java through raw
JNIEnv function pointers, after attaching its thread with
`JNI_GetCreatedJavaVMs` from `libnativehelper.so`. It uses `running-p`,
`paused-p`, `activity`, `log` and saved state, but not the main-thread
gate, touch or keys. So the new runtime needs no FFI callbacks and no
foreign-thread entry for Compose.

Compose's Lisp calls three legacy-engine internals, because that
engine's public FFI cost 150 to 270 us per call on a phone:
`egcl::%ffi-call`, `egcl::%foreign-memory` and the `egcl::%socket-*`
functions used by its Slynk server. On EGCL, `egcl-ffi:foreign-call`
costs about 1 to 2 us on x86-64, so Compose moves to the public API
and the EGCL socket interface.

## The new runtime as a library

The runtime library already compiles for `x86_64-linux-android`. It
installs no signal handlers on Android, never calls `exit`, and keeps
code pages W^X with anonymous RW then RX mappings. Startup lives in
the `egcl` binary's modules, which find the image through the footer
of `/proc/self/exe` and read `std::env::args`. Inside an app both name
`app_process64`.

1. Add embedder overrides to the runtime library: the file that holds
   the image, and the command-line arguments Lisp sees.
2. Add a `cdylib` crate, `android/`, that includes the binary's startup
   modules and exports the API 4 surface. Its worker sets the overrides
   and runs the bundled REPL image with `--no-init --eval FORM`.
3. Ship the image as an asset. An x86-64 image is the same machine code
   on Linux and Android, so the Linux release image can serve the
   x86_64 emulator; whether that holds is the spike's question.

The whole app is one long Lisp call on the worker, so the rule that
Lisp threads end when the host call returns does not bite.

## Spike result

`cargo rustc --lib --crate-type cdylib --features android-app` for
`x86_64-linux-android` builds a 7 MB library that exports only
`ANativeActivity_onCreate` and needs `liblog`, `libdl` and `libc`. A
NativeActivity APK carried it and the unchanged Linux x86-64 release
executable, renamed `lib/x86_64/libegclimage.so` so Android extracts it.
On the emulator the worker loaded the image, compiled a function at T1,
computed a bignum and printed through logcat in 738 ms. So an x86-64
image runs on Android as is. It reports `:LINUX` and "Linux", because
the image fixes `*features*` and `software-type`; the library must add
`:ANDROID` before app code runs.

## API 4 host

`runtime/src/android/` is the legacy host with its one interpreter call
replaced. `lifecycle.rs` and `main_thread.rs` are unchanged. The library
compiles its host's bundled `egcl` executable in and writes it to
`internalDataPath/egcl-image/` on the first launch of each build, because
the runtime reads its image from a file. It pushes `:ANDROID` onto
`*features*` before loading `android.lisp`. `EGCL_RUNTIME::EMBED` may be
called again, so a new Activity in the same process starts a new session.

Build a runtime directory, then an app with the unchanged egcl-apk:

```sh
make release android android-runtime   # needs ANDROID_NDK_HOME and QEMU
export EGCL_APK_RUNTIME=$PWD/build/android-runtime
```

`make packages-android` also packages that directory as
`egcl-target-android`, an architecture-independent .deb and .rpm that
install `/usr/libexec/egcl/android/` with no dependency on an `egcl`
version, so they sit beside any EGCL release and `egcl-target-aarch64-android`.

Then follow [egcl-apk-asdf](../../lib/egcl-apk/README.md) with
`:apk-hosts ("x86_64-linux-android")` and `:apk-runtime-version "0.5.1"`.
On the emulator the `android-egl` example draws its raymarched scene,
receives touches, survives Home and return, and starts a second session
in the same process after Back and relaunch. A window receives input
only after it has drawn a frame, so the minimal template, which never
draws, sees no touches on Android 14.

## Gaps

| Gap | Affects | Plan |
|---|---|---|
| `target_os = "linux"` gates exclude Android: stack guard, float traps, callbacks, sampler | x86_64 Android | Widen where the code is OS-neutral |
| AArch64 is T1 only and lacks a cross-core code publication barrier (`membarrier`) | Phones | Add the barrier before multi-threaded apps; T1 suffices for Compose |
| Stack overflow kills the process on AArch64 | Phones | Port the stack guard with ART's sigchain in mind |
| Heap limit probe is Linux-only, so Android has none | All | Derive a limit from `ActivityManager` or a fixed default |
| `memfd` plus `/proc/self/fd` loading of embedded libraries | Apps that embed `.so` files | Use `android_dlopen_ext` |
| FFI callbacks only on Linux x86-64 (eg2-ovne) | Apps that need Java-to-Lisp calls | Not needed for API 4 or Compose |

## Milestones

1. Spike (eg2-kqgu.2): a minimal APK on the android-34 x86_64 emulator
   starts EGCL from the new `libegcl_android.so` and logs a result.
2. API 4 host: port the legacy lifecycle, input, gate, saved state and
   asset code. Run the `android-egl` and minimal templates.
3. AArch64: build the library and an AArch64 image, add the barrier,
   and test on a phone. The emulator cannot run AArch64 code with KVM.
4. Compose: replace the legacy internals, update packaging to the new
   runtime, and run the demos on the emulator.
5. Packaging: a new `egcl-target-android` that installs
   `/usr/libexec/egcl/android/` with `runtime.json`, templates and both
   ABIs, built by `make packages-android`.
