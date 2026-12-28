// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// The worker that runs ICL: EGCL's own, and a way to read messages.

// Lisp calls iclReceive for the page's next message. Unlike a read of
// standard input, it can also look without waiting.
import { HEAD, TAIL, WAITING } from './egcl/shared.mjs';

let control, input;
const lines = [];
let rest = '';
const decoder = new TextDecoder();
addEventListener('message', ({ data }) => { ({ control, input } = data); });

globalThis.iclReceive = (wait) => {
  for (;;) {
    const head = Atomics.load(control, HEAD);
    const count = (Atomics.load(control, TAIL) - head) | 0;
    if (count > 0) {
      const bytes = new Uint8Array(count);
      for (let i = 0; i < count; i++) bytes[i] = input[(head + i) & (input.length - 1)];
      Atomics.store(control, HEAD, (head + count) | 0);
      const parts = (rest + decoder.decode(bytes, { stream: true })).split('\n');
      rest = parts.pop();
      lines.push(...parts);
    }
    if (lines.length) return lines.shift();
    if (count > 0) continue;
    if (!wait) return '';
    Atomics.store(control, WAITING, 1);
    postMessage({ waiting: true });
    Atomics.wait(control, TAIL, (head + count) | 0);
    Atomics.store(control, WAITING, 0);
  }
};

// Lisp cannot wait for a promise, so this is the kind of request that blocks.
globalThis.iclFetch = (url) => {
  const request = new XMLHttpRequest();
  request.open('GET', url, false);
  request.responseType = 'arraybuffer';
  request.send();
  return { status: request.status, body: request.response };
};

// This sets the handler that starts Lisp.
import './egcl/worker.mjs';
