# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# A binary RPM for a cross-built egcl. packaging/linux/build-cross.sh
# supplies the executable, which compiler/bootstrap/build-cross.sh built.
# EGCL's compiler, REPL and ASDF image follow the ELF sections, so no
# strip or debuginfo pass may touch it.
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _build_id_links none
%global __strip /bin/true

Name: egcl
Version: @VERSION@
Release: 1
Summary: Evergreen Common Lisp
License: GPL-3.0-or-later WITH Classpath-exception-2.0
URL: https://github.com/atgreen/evergreen
Source0: egcl
Source1: LICENSE
Source2: LICENSE.classpath-exception
Source3: egcl-embed-asdf.asd
Source4: asdf-integration.lisp
Source5: egclctl
Source6: egclctl.1.gz

%description
Native Common Lisp compiler and REPL with ASDF, UIOP and the egclctl diagnostic client.
This build is intended for use with trusted code.

%install
install -Dm755 %{SOURCE5} %{buildroot}%{_bindir}/egclctl
install -Dm755 %{SOURCE0} %{buildroot}%{_bindir}/egcl
install -Dm644 %{SOURCE6} %{buildroot}%{_mandir}/man1/egclctl.1.gz
install -Dm644 -t %{buildroot}%{_datadir}/common-lisp/source/egcl-embed %{SOURCE3} %{SOURCE4}
install -Dm644 %{SOURCE1} %{buildroot}%{_datadir}/licenses/egcl/LICENSE
install -Dm644 %{SOURCE2} %{buildroot}%{_datadir}/licenses/egcl/LICENSE.classpath-exception

%files
%{_bindir}/egclctl
%{_mandir}/man1/egclctl.1.gz
%{_bindir}/egcl
%{_datadir}/common-lisp/source/egcl-embed
%license %{_datadir}/licenses/egcl
