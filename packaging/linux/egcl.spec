# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# EGCL's compiler, REPL and ASDF image follow the ELF sections.
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _build_id_links none

Name: egcl
Version: @VERSION@
Release: 1
Summary: Evergreen Common Lisp
License: GPL-3.0-or-later WITH Classpath-exception-2.0
URL: https://github.com/atgreen/evergreen
ExclusiveArch: x86_64
Source0: %{name}-%{version}.tar.gz
BuildRequires: cargo >= 1.85
BuildRequires: rust >= 1.85
BuildRequires: gcc
BuildRequires: make
BuildRequires: binutils
BuildRequires: sbcl
BuildRequires: gzip
BuildRequires: diffutils
BuildRequires: /usr/bin/bash

%description
Native Common Lisp compiler and REPL with ASDF, UIOP and the egclctl diagnostic client.
This build is intended for use with trusted code.

%package -n egscm
Summary: Evergreen Scheme
License: (GPL-3.0-or-later WITH Classpath-exception-2.0) AND MIT
%description -n egscm
Standalone native Scheme compiler and REPL targeting R7RS-small.

%package -n egclj
Summary: Evergreen Clojure
%description -n egclj
Standalone compiler and REPL for Evergreen's native Clojure dialect.

%package -n egpy
Summary: Evergreen Python preview
%description -n egpy
Standalone native compiler for a subset of Python.

%prep
%setup -q
mkdir -p .cargo
mv -f cargo-config.toml .cargo/config.toml
for crate in vendor/*; do
    mv -f "$crate/cargo-checksum.json" "$crate/.cargo-checksum.json"
done

%build
export CARGO_HOME="$PWD/.cargo-home"
export CARGO_NET_OFFLINE=true
export CARGO_BUILD_JOBS=%{_smp_build_ncpus}
# Fedora's RUSTFLAGS override Cargo's release profile with -Cstrip=none.
# Strip at link time, before the Lisp image is appended to the launcher.
export RUSTFLAGS="${RUSTFLAGS:-} -Cdebuginfo=0 -Cstrip=debuginfo"
compiler/bootstrap/build-cold.sh --bundle --release
make egscm egclj egpy

%install
install -Dm755 target/release/egclctl %{buildroot}%{_bindir}/egclctl
install -Dm755 target/release/egcl %{buildroot}%{_bindir}/egcl
install -Dm644 packaging/linux/egclctl.1 %{buildroot}%{_mandir}/man1/egclctl.1
gzip -9n %{buildroot}%{_mandir}/man1/egclctl.1
install -Dm644 -t %{buildroot}%{_datadir}/common-lisp/source/egcl-embed lib/egcl-embed/egcl-embed-asdf.asd lib/egcl-embed/asdf-integration.lisp
for name in egcl egscm egclj egpy; do
    install -Dm644 -t %{buildroot}%{_datadir}/licenses/$name LICENSE LICENSE.classpath-exception lisp/UNICODE-LICENSE.txt
done
for name in egscm egclj egpy; do
    install -Dm755 target/release/$name %{buildroot}%{_bindir}/$name
done
install -Dm644 -t %{buildroot}%{_docdir}/egscm docs/user/scheme.md examples/scheme/escape.scm examples/scheme/srfi.scm
install -Dm644 -t %{buildroot}%{_datadir}/licenses/egscm languages/scheme/srfi/SRFI-NOTICES.txt
install -Dm644 examples/clojure/vector.clj %{buildroot}%{_docdir}/egclj/vector.clj
install -Dm644 examples/python/adder.py %{buildroot}%{_docdir}/egpy/adder.py

%check
for name in egscm egclj egpy; do
    cmp target/release/$name %{buildroot}%{_bindir}/$name
done
sh packaging/linux/check-languages.sh %{buildroot}/usr
cmp target/release/egclctl %{buildroot}%{_bindir}/egclctl
env PATH=/nonexistent %{buildroot}%{_bindir}/egclctl --version
cmp target/release/egcl %{buildroot}%{_bindir}/egcl
readelf -SW %{buildroot}%{_bindir}/egcl > sections
if grep -E '[.](z?debug_info|z?debug_line)[[:space:]]' sections; then
    echo "Unexpected DWARF in the bundled launcher" >&2
    exit 1
fi
echo '(list (+ 40 2) (stringp (asdf:asdf-version)))' | env PATH=/nonexistent %{buildroot}%{_bindir}/egcl > result
grep -Fx '(42 T)' result

%files
%{_bindir}/egclctl
%{_mandir}/man1/egclctl.1.gz
%{_bindir}/egcl
%{_datadir}/common-lisp/source/egcl-embed
%license %{_datadir}/licenses/egcl

%files -n egscm
%{_bindir}/egscm
%doc %{_docdir}/egscm
%license %{_datadir}/licenses/egscm

%files -n egclj
%{_bindir}/egclj
%doc %{_docdir}/egclj
%license %{_datadir}/licenses/egclj

%files -n egpy
%{_bindir}/egpy
%doc %{_docdir}/egpy
%license %{_datadir}/licenses/egpy
