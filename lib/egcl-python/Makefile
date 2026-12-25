# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Optional: egcl-python works without this library, a few microseconds slower
# per request. Building it needs only a C compiler, not Python's headers.
CC ?= cc
build/libegcl_python.so: shim.c
	mkdir -p build
	$(CC) -shared -fPIC -O2 -Wall -Wextra -Werror shim.c -o $@
