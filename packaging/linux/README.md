# Linux packages

Download the **egcl-linux-x86_64** artifact from a successful
[Linux packages run](https://github.com/atgreen/evergreen/actions/workflows/packages.yml).
Choose a trusted revision and unzip the artifact in a fresh directory.
The unsigned artifacts expire after 30 days. A checksum detects a damaged
download. It does not authenticate the publisher.

A push of a version tag matching the workspace version, such as `v0.5.2`,
builds release packages. The x86-64 artifact contains the three rows
below, one shared `egcl-0.5.2-1.src.rpm` and `SHA256SUMS`.

| Language | Fedora 44 | Ubuntu 24.04 | Linux archive |
| --- | --- | --- | --- |
| Common Lisp | `egcl-*.x86_64.rpm` | `egcl_*_amd64.deb` | `egcl-linux-x86_64-*.tar.gz` |
| Scheme | `egscm-*.x86_64.rpm` | `egscm_*_amd64.deb` | `egscm-linux-x86_64-*.tar.gz` |
| Clojure (preview) | `egclj-*.x86_64.rpm` | `egclj_*_amd64.deb` | `egclj-linux-x86_64-*.tar.gz` |

Each package works independently. After checking the hashes, install
Scheme with `sudo dnf install ./egscm-*.x86_64.rpm` or
`sudo apt install ./egscm_*_amd64.deb`. Alternatively, extract an
archive on a compatible x86-64 glibc system without installing anything.

```sh
tar -xzf egscm-linux-x86_64-*.tar.gz
cd egscm-linux-x86_64
usr/bin/egscm usr/share/doc/egscm/escape.scm
```

Expect `(42 100)`. See the [Scheme guide](../../docs/user/scheme.md)
for standalone applications and library imports. The Clojure package
installs the same way: `usr/bin/egclj usr/share/doc/egclj/vector.clj`
prints `[40 42 :ok]`. It is a preview of a native dialect, and
[The three Lisps](../../docs/user/lisps.md) says what it covers. The
shared source RPM builds all three.

The workflow rejects mismatched
tags. Branch and pull request builds include `~test`, a timestamp and
the commit in the package version. The workflow uploads artifacts to
the run.

Publishing is automatic. When the tag's Linux packages, Windows x64,
WebAssembly and Standalone Lisps runs have all passed, the Publish
release workflow creates a draft release from the tag's section of
`CHANGELOG.md` and publishes it. To write the notes yourself, create the
draft before those runs finish, and the workflow keeps it:

    gh release create v0.5.2 --draft --verify-tag --title "EGCL v0.5.2" --notes-file NOTES

The workflow can also be started by hand, for example after a rerun:

    gh workflow run release.yml -f tag=v0.5.2

It runs `packaging/draft-release.sh`, which reports whether the builds
have passed and makes the draft, and then `packaging/publish-release.sh`,
which checks the packages against the expected list, attaches them with a
combined `SHA256SUMS` and then publishes. Add `--check` to the second
script to run it without changing the release.

Run `sha256sum -c SHA256SUMS`, then install one package for your distribution.

- Ubuntu 24.04 amd64 — `sudo apt install ./egcl_*.deb`
- Fedora 44 x86-64 — `sudo dnf install ./egcl-*.x86_64.rpm`

The **egcl-linux-s390x** artifact holds the same packages for IBM Z:
`egcl_*_s390x.deb` for Debian or Ubuntu and `egcl-*.s390x.rpm` for Fedora.
It also holds `egcl-target-s390x-linux` for x86-64 hosts, as a `.deb` and
an `.x86_64.rpm`. It installs the s390x executable with the few glibc
and libgcc libraries it needs, and an `egcl-s390x-linux` command that
runs it under QEMU user-mode emulation (`qemu-user` or
`qemu-user-static`). Use it to try s390x code without IBM Z hardware.
All jobs run in parallel: the x86-64 .deb, the x86-64 RPM rebuilt from
its SRPM, and both s390x packages.

Each native Common Lisp package installs /usr/bin/egcl and /usr/bin/egclctl.
Run `man egclctl` for the command reference and examples.
The Rust client needs no Python installation. Set EGCL_DIAGNOSTICS=1 when
starting egcl and run egclctl PID threads as the same user. See the
[runtime tools guide](../../docs/user/runtime-tools.md#read-a-live-support-report).
The x86-64 QEMU launcher add-ons do not install a second copy of egclctl.

The package name is also used by legacy
Evergreen. Use a clean environment to keep both versions available.
Run `egcl --version` and `echo '(asdf:asdf-version)' | egcl`.
No SBCL installation is needed to run the packaged REPL.
The native Common Lisp packages install [egcl-embed-asdf](../../lib/egcl-embed/README.md)
in ASDF's default system source registry.

## Build from a clean checkout

Use the [source build prerequisites](../../README.md), plus dpkg-deb,
rpmbuild, binutils and Docker or Podman. On Ubuntu install `rpm` for
rpmbuild. Run the following from the repository root.

```sh
cargo fetch --locked
make packages
docker build -t egcl-rpmbuild - < packaging/linux/Containerfile
docker run --rm --network=none \
  -v "$(realpath target/packages/*.src.rpm):/input.src.rpm:ro" \
  -v "$PWD/target/packages:/output" egcl-rpmbuild
(cd target/packages && sha256sum -- *.deb *.rpm *.tar.gz >SHA256SUMS)
packaging/linux/check.sh
```

The x86-64 DEBs and archives use a verified T2 release image.
The shared source RPM rebuilds that image offline, then saves Scheme
as a separate executable. Cross-target packages keep
their existing build policies.

The SRPM contains the spec, exported sources and locked Cargo dependencies.
Creating it requires Python 3 to filter the vendor manifests. The RPM
preparation step restores the Cargo configuration and checksum filenames.
The RPM build runs the SBCL bootstrap and checks the installed executable
against the freshly built bundle. To reproduce the binary RPM on Fedora 44
using only the downloaded SRPM, install the build dependencies first.

```sh
sudo dnf install rpm-build cargo rust gcc sbcl diffutils make
rpmbuild --rebuild ./egcl-*.src.rpm
```

Set `CONTAINER_ENGINE=podman` to use Podman. The check installs each
format in a fresh container with networking disabled. It runs Scheme examples
and builds a standalone application before installing Common Lisp. It then
verifies the installed RPM files and evaluates Lisp with ASDF. Run `packaging/linux/check-archives.sh`
to compare each extracted DEB with its archive and the original executable.

Cargo strips native debug information from the release launcher before
bundling. Saved applications inherit that launcher. To keep native debug
information, set `CARGO_PROFILE_RELEASE_DEBUG=1` and
`CARGO_PROFILE_RELEASE_STRIP=none` when building EGCL.
Do not strip the binary after bundling. Its appended image is essential.

## Android

### Run a script on a device

Choose the archive for your language. Each contains a static ARM64
executable for Android API 28 or newer. Scheme and Clojure run directly
without installing Common Lisp or a JVM on the device.

| Language | Device archive | Linux host launcher under QEMU |
| --- | --- | --- |
| Common Lisp | `egcl-aarch64-android-0.5.2.tar.gz` | `egcl-aarch64-android` |
| Scheme | `egscm-aarch64-android-0.5.2.tar.gz` | `egscm-aarch64-android` |
| Clojure preview | `egclj-aarch64-android-0.5.2.tar.gz` | `egclj-aarch64-android` |

For example, connect a device with USB debugging enabled and use
`adb` from the Android platform tools. The ABI list must include
`arm64-v8a`. From the directory containing the two downloaded archives,
run these commands in Bash on the host.

```bash
adb shell getprop ro.product.cpu.abilist
tar -xzf egclj-aarch64-android-0.5.2.tar.gz
tar -xzf egscm-aarch64-android-0.5.2.tar.gz
adb shell mkdir -p /data/local/tmp/evergreen
adb push egclj-aarch64-android/{egclj,vector.clj} /data/local/tmp/evergreen/
adb push egscm-aarch64-android/{egscm,escape.scm} /data/local/tmp/evergreen/
adb shell 'cd /data/local/tmp/evergreen && chmod 755 egclj egscm'
adb shell 'cd /data/local/tmp/evergreen && ./egclj vector.clj'
adb shell 'cd /data/local/tmp/evergreen && ./egscm escape.scm'
```

The examples print `[40 42 :ok]` and `(42 100)`. To start a REPL, run
`adb shell -t /data/local/tmp/evergreen/egclj` or substitute `egscm`.
Use the default tier or `--tier t1`. Forced language T2 is unavailable
on ARM64. Keep the executable intact, including its appended image.

### Linux host tools and APKs

The x86-64 `egcl-target-aarch64-android` DEB and RPM provide the three
launchers above, the `egcl-android-new` project generator,
`egcl-apk-asdf` builder and EGL example. The launchers run the Android
executables under QEMU on Linux. The APK builder starts a Common Lisp
application. To build APKs, also install `egcl-target-android`,
the API 4 NativeActivity runtime built by `make packages-android`; see
[Running EGCL inside Android apps](../../docs/developer/android-runtime.md). Copy the tools to a writable directory for the ASDF example.

```sh
mkdir egcl-android-example && cd egcl-android-example
cp -Rf /usr/libexec/egcl/aarch64-android/{lib,examples,packaging} .
cat lib/egcl-apk/README.md
```

To build from a Git checkout on Linux x86-64, install the native build
prerequisites, QEMU user emulation, an Android NDK and RPM build tools.
Set `ANDROID_NDK_HOME` to the NDK directory. General source archives
omit APK tooling.

```sh
rustup target add aarch64-linux-android x86_64-linux-android
cargo fetch --locked
# Omit this export if binfmt already runs ARM64 executables.
export EGCL_CROSS_RUNNER="$(command -v qemu-aarch64)"
make release android packages-android
packaging/android/check-cli.sh
```

The check extracts each archive from `target/packages` and runs the
examples under QEMU with an empty tool search path. Local builds have
a `~test` suffix in their archive names.

## Cross-build the s390x packages

On x86-64 Linux, install SBCL, `qemu-user-static` with binfmt for s390x,
the Rust target (`rustup target add s390x-unknown-linux-gnu`) and an
s390x cross toolchain: `gcc-s390x-linux-gnu`, `libc6-dev-s390x-cross` and
`libgcc-s1-s390x-cross` on Ubuntu, or `gcc-s390x-linux-gnu` and
`sysroot-s390x-fc44-glibc` on Fedora. Then run the following from the
repository root.

```sh
make s390x packages-s390x
```

The runtime is cross-compiled. Its cold image, core and bundled ASDF
REPL are built by running it under QEMU, so the build takes several
times longer than a native one.

## Cross-build the ppc64le packages

The **egcl-linux-ppc64le** artifact holds `egcl_*_ppc64el.deb`,
`egcl-*.ppc64le.rpm` and `egcl-target-ppc64le-linux` for x86-64 hosts,
which provides the `egcl-ppc64le-linux` command. To build them, install
SBCL, `qemu-user-static` with binfmt for ppc64le, the Rust target
(`rustup target add powerpc64le-unknown-linux-gnu`) and a cross
toolchain: `gcc-powerpc64le-linux-gnu`, `libc6-dev-ppc64el-cross` and
`libgcc-s1-ppc64el-cross` on Ubuntu, or `gcc-powerpc64le-linux-gnu` and
`sysroot-ppc64le-fc44-glibc` on Fedora. Then run the following.

```sh
make ppc64le packages-ppc64le
```

Stable Rust has no PowerPC `global_asm!`, so `runtime/build.rs`
assembles the entry stubs with the same cross compiler.
