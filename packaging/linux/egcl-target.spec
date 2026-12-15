# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# An x86-64 package that runs a cross-built egcl under QEMU user mode.
# packaging/linux/build-cross.sh stages the foreign executable, its
# minimal sysroot and the launcher. Nothing may strip the executable,
# and the foreign libraries must not satisfy or require host ones.
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _build_id_links none
%global __strip /bin/true
%global __requires_exclude_from ^%{_libexecdir}/egcl/.*$
%global __provides_exclude_from ^%{_libexecdir}/egcl/.*$

Name: egcl-target-@TARGET@
Version: @VERSION@
Release: 1
Summary: Evergreen Common Lisp for @TARGET@, run under QEMU
License: GPL-3.0-or-later WITH Classpath-exception-2.0 AND LGPL-2.1-or-later AND GPL-3.0-or-later WITH GCC-exception-3.1
URL: https://github.com/atgreen/evergreen
Source0: stage.tar
Requires: (/usr/bin/qemu-@ARCH@ or /usr/bin/qemu-@ARCH@-static)

%description
The @TARGET@ build of the Evergreen Common Lisp development preview,
with ASDF and UIOP bundled. The egcl-@TARGET@ command runs it on this
host under QEMU user-mode emulation, with the glibc and libgcc
libraries it needs. This test build is intended for use with trusted
code.

%install
mkdir -p %{buildroot}
tar -xf %{SOURCE0} -C %{buildroot}

%files
%{_bindir}/egcl-@TARGET@
%{_libexecdir}/egcl/@TARGET@
%license %{_datadir}/licenses/egcl-target-@TARGET@
