# Linux test packages

Download the **egcl-linux-x86_64** artifact from a successful
[Linux test packages run](https://github.com/atgreen/evergreen/actions/workflows/packages.yml).
Choose a trusted revision and unzip the artifact in a fresh directory.
These unsigned previews expire after 30 days. The filename includes the
source commit. The checksum file verifies the download, not its origin.

Run `sha256sum -c SHA256SUMS`, then install one package for your distribution.

- Ubuntu 24.04 amd64 — `sudo apt install ./egcl_*.deb`
- Fedora 44 x86-64 — `sudo dnf install ./egcl-*.x86_64.rpm`

Both provide `/usr/bin/egcl`. The package name is also used by legacy
Evergreen. Use a clean environment to keep both versions available.
Run `egcl --version` and `echo '(asdf:asdf-version)' | egcl`.
No SBCL installation is needed to run the packaged REPL.

## Build from a clean checkout

Use the [source build prerequisites](../../README.md), plus dpkg-deb,
rpmbuild, binutils and Docker or Podman. On Ubuntu install `rpm` for
rpmbuild. Run the following from the repository root.

```sh
cargo fetch --locked
compiler/bootstrap/build-cold.sh --bundle
packaging/linux/build.sh
docker build -t egcl-rpmbuild - < packaging/linux/Containerfile
docker run --rm --network=none \
  -v "$(realpath target/packages/*.src.rpm):/input.src.rpm:ro" \
  -v "$PWD/target/packages:/output" egcl-rpmbuild
(cd target/packages && sha256sum -- *.deb *.rpm >SHA256SUMS)
packaging/linux/check.sh
```

The SRPM contains the spec, tracked sources and locked Cargo dependencies.
The RPM build runs the SBCL bootstrap and checks the installed executable
against the freshly built bundle. To reproduce the binary RPM on Fedora 44
using only the downloaded SRPM, install the build dependencies first.

```sh
sudo dnf install rpm-build cargo rust gcc sbcl diffutils
rpmbuild --rebuild ./egcl-*.src.rpm
```

Set `CONTAINER_ENGINE=podman` to use Podman. The check installs each
package in a fresh container with networking disabled, verifies the
DEB executable against the original, verifies the installed RPM files and
evaluates Lisp with ASDF.
Do not strip the binary after bundling. Its appended image is essential.
