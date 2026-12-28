// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// What the page and the worker share: CONTROL, an array of 32-bit words,
// and INPUT, a ring of octets for standard input. The worker blocks on
// CONTROL while it runs Lisp, so no message can reach it.
export const INTERRUPT = 0;     // not zero while the user wants to interrupt
export const HEAD = 1;          // octets of input the worker has taken
export const TAIL = 2;          // octets of input the page has added
export const WAITING = 3;       // 1 while Lisp waits for input
export const SHOWN = 4;         // cost of the output the page has shown
export const WORDS = 5;
export const RING = 1 << 16;
// Small messages take memory too. A loop that prints sends many.
export const cost = (bytes) => bytes.length + 256;
