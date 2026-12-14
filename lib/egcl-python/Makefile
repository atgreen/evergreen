# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

PYTHON ?= python3
CONFIG ?= $(PYTHON)-config
build/libegcl_python.so: native.c bridge.py
	mkdir -p build
	$(PYTHON) -c 'import json; print("static const char script[] =",json.dumps(open("bridge.py").read()),";")' >build/script.h
	$(CC) -shared -fPIC -O2 -Wall -Wextra -Werror -Ibuild $$($(CONFIG) --includes) native.c $$($(CONFIG) --embed --ldflags) -o $@
