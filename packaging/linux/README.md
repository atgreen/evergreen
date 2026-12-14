# Linux test packages

Download the **egcl-linux-x86_64** artifact from a successful
[Linux test packages run](https://github.com/atgreen/evergreen/actions/workflows/packages.yml).
Choose a trusted revision and unzip the artifact in a fresh directory.
These unsigned previews expire after 30 days. The filename includes the
source commit. The checksum file verifies the download, not its origin.

Run `sha256sum -c SHA256SUMS`, then install one package for your distribution.

- Ubuntu 24.04 amd64 — `sudo apt install ./egcl_*.deb`
- Fedora 44 x86-64 — `sudo dnf install ./egcl-*.rpm`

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
packaging/linux/check.sh
```

Set `CONTAINER_ENGINE=podman` to use Podman. The check installs each
package in a fresh container with networking disabled, verifies the
installed binary against the original and evaluates Lisp with ASDF.
Do not strip the binary after bundling. Its appended image is essential.
