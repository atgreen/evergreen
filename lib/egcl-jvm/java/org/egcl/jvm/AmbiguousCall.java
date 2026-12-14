// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

package org.egcl.jvm;

/** Distinguishes resolution failures from exceptions thrown by application code. */
public final class AmbiguousCall extends ReflectiveOperationException {
    private static final long serialVersionUID = 1L;
    AmbiguousCall(String message) { super(message); }
}
