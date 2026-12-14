# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# EGCL's compiler, REPL and ASDF image follow the ELF sections.
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _build_id_links none

Name: egcl
Version: %{preview_version}
Release: 1
Summary: Evergreen Common Lisp development preview
License: GPL-3.0-or-later WITH Classpath-exception-2.0
URL: https://github.com/atgreen/evergreen
ExclusiveArch: x86_64
Source0: egcl
Source1: LICENSE
Source2: LICENSE.classpath-exception

%description
Native Common Lisp compiler and REPL with ASDF and UIOP bundled.
This test build is intended for use with trusted code.

%install
install -Dm755 %{SOURCE0} %{buildroot}%{_bindir}/egcl
install -Dm644 %{SOURCE1} %{buildroot}%{_datadir}/licenses/egcl/LICENSE
install -Dm644 %{SOURCE2} %{buildroot}%{_datadir}/licenses/egcl/LICENSE.classpath-exception

%files
%{_bindir}/egcl
%license %{_datadir}/licenses/egcl
