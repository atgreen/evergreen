# Linux packages

Download the **egcl-linux-x86_64** artifact from a successful
[Linux packages run](https://github.com/atgreen/evergreen/actions/workflows/packages.yml).
Choose a trusted revision and unzip the artifact in a fresh directory.
The unsigned artifacts expire after 30 days. A checksum detects a damaged
download. It does not authenticate the publisher.

A push of a version tag matching the workspace version, such as `v0.4.0`,
builds release packages. The x86-64 artifact contains the three rows
below, one shared `egcl-0.4.0-1.src.rpm` and `SHA256SUMS`.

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

Pushes to `eg-lisp` run the native x86-64 jobs. The workflow rejects mismatched
tags. Branch and pull request builds include `~test`, a timestamp and
the commit in the package version. The workflow uploads artifacts to
the run. Publishing is a separate step.

To publish, create a draft release with notes for the tag. When the tag's
Standalone Lisps, Linux packages, Windows x64 and WebAssembly runs pass, start the Publish release workflow with the tag:

    gh release create v0.4.0 --draft --verify-tag --title "EGCL v0.4.0" --notes-file NOTES
    gh workflow run release.yml -f tag=v0.4.0

It runs `packaging/publish-release.sh`, which checks the packages against
the expected list, attaches them with a combined `SHA256SUMS` and then
publishes. Add `--check` to run the script without changing the release.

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

The x86-64 `egcl-target-aarch64-android` DEB and RPM provide the
`egcl-aarch64-android` CLI launcher, `egcl-android-new` project generator,
`egcl-apk-asdf` builder and EGL example. The device tarball contains the
CLI and licenses. To build APKs, also install `egcl-target-android`,
the API 4 NativeActivity runtime built by `make packages-android`; see
[Running EGCL inside Android apps](../../docs/developer/android-runtime.md). Copy the tools to a writable directory for the ASDF example.

```sh
mkdir egcl-android-example && cd egcl-android-example
cp -Rf /usr/libexec/egcl/aarch64-android/{lib,examples,packaging} .
cat lib/egcl-apk/README.md
```

Build the Android host packages from a Git checkout with
`make android packages-android`. General source archives omit APK tooling.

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
