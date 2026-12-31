// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// The page: a terminal for EGCL, which runs in a worker.
import { HEAD, INTERRUPT, RING, SHOWN, TAIL, WAITING, WORDS, cost } from './shared.mjs';

const program = document.documentElement.dataset.program || 'egcl';
const $ = (id) => document.getElementById(id);
const screen = $('screen'), output = $('output'), input = $('input'), state = $('state');
// Output to keep. Laying out more lines makes the page slow.
const LINES = 5000, CHARACTERS = 500_000;

// The spans in OUTPUT, oldest first, as [span, lines, characters].
let chunks = [];
let lines = 0, characters = 0;
const clear = () => { output.replaceChildren(); chunks = []; lines = characters = 0; };

const show = (text, kind = '') => {
  // Only the end of a long burst can stay.
  if (text.length > CHARACTERS) text = text.slice(-CHARACTERS);
  const parts = text.split('\n');
  if (parts.length > LINES) text = parts.slice(-LINES).join('\n');
  const span = document.createElement('span');
  span.className = kind;
  span.textContent = text;
  output.append(span);
  const count = Math.min(parts.length, LINES) - 1;
  chunks.push([span, count, text.length]);
  lines += count;
  characters += text.length;
  let old = 0;
  while (old < chunks.length - 1 && (lines > LINES || characters > CHARACTERS)) {
    const [first, n, size] = chunks[old++];
    first.remove();
    lines -= n;
    characters -= size;
  }
  chunks.splice(0, old);
};
const follow = () => { screen.scrollTop = screen.scrollHeight; };

// Files outside /tmp stay in the browser, by path.
const files = await new Promise((resolve) => {
  const request = indexedDB.open(program, 1);
  request.onupgradeneeded = () => request.result.createObjectStore('files');
  request.onsuccess = () => resolve(request.result);
  // A private window may refuse. Files then last as long as the page.
  request.onerror = () => resolve(null);
});
const store = (mode) => files.transaction('files', mode).objectStore('files');
const savedFiles = () => new Promise((resolve) => {
  const saved = [];
  if (!files) return resolve(saved);
  const request = store('readonly').openCursor();
  request.onerror = () => resolve(saved);
  request.onsuccess = () => {
    const cursor = request.result;
    if (!cursor) return resolve(saved);
    saved.push([cursor.key, cursor.value]);
    cursor.continue();
  };
});

let worker, control, ring, decoders;
let typed = [];                 // octets that did not fit in the ring yet
let pending = [];               // output that arrived since the last frame

const set = (text) => { state.textContent = text; };

function feed() {
  const tail = Atomics.load(control, TAIL);
  const free = RING - ((tail - Atomics.load(control, HEAD)) | 0);
  const n = Math.min(free, typed.length);
  for (let i = 0; i < n; i++) ring[(tail + i) & (RING - 1)] = typed[i];
  typed = typed.slice(n);
  Atomics.store(control, TAIL, (tail + n) | 0);
  Atomics.notify(control, TAIL);
  if (typed.length) setTimeout(feed, 20);
}

function paint() {
  const batch = pending;
  pending = [];
  let shown = 0, text = '', stream = 1;
  const flush = () => { if (text) show(text, stream === 2 ? 'error' : ''); text = ''; };
  for (const { fd, bytes } of batch) {
    if (fd !== stream) flush();
    stream = fd;
    text += decoders[fd].decode(bytes, { stream: true });
    shown += cost(bytes);
  }
  flush();
  follow();
  Atomics.add(control, SHOWN, shown);
  Atomics.notify(control, SHOWN);
}

export function send(text) {
  show(`${text}\n`, 'typed');
  follow();
  set('Running');
  typed.push(...new TextEncoder().encode(`${text}\n`));
  feed();
}

export function interrupt() {
  // At a prompt there is nothing to stop.
  if (Atomics.load(control, WAITING)) return;
  Atomics.store(control, INTERRUPT, 1);
  Atomics.notify(control, INTERRUPT);
}

async function start() {
  worker?.terminate();
  typed = [];
  pending = [];
  clear();
  set('Loading…');
  control = new Int32Array(new SharedArrayBuffer(4 * WORDS));
  ring = new Uint8Array(new SharedArrayBuffer(RING));
  decoders = { 1: new TextDecoder(), 2: new TextDecoder() };
  worker = new Worker(new URL('worker.mjs', import.meta.url), { type: 'module' });
  worker.onerror = (event) => { set('Stopped'); show(`${event.message}\n`, 'error'); };
  worker.onmessage = ({ data }) => {
    if (data.bytes !== undefined && data.fd !== undefined) {
      if (!pending.length) {
        // Hidden pages get no frames.
        if (document.hidden) setTimeout(paint); else requestAnimationFrame(paint);
      }
      pending.push(data);
      set('Running');
    } else if (data.path !== undefined) {
      if (!files) return;
      if (data.bytes) store('readwrite').put(data.bytes, data.path);
      else store('readwrite').delete(data.path);
    } else if (data.waiting) {
      set('Ready');
    } else if (data.progress) {
      const size = (n) => (n / 1e6).toFixed(1);
      set(data.total ? `Loading ${size(data.progress)} of ${size(data.total)} MB` : `Loading ${size(data.progress)} MB`);
    } else if (data.started) {
      set('Starting…');
    } else if (data.exit !== undefined) {
      set(`Lisp ended with status ${data.exit}`);
    } else if (data.failure) {
      set('Stopped');
      show(`${data.failure}\n`, 'error');
    }
  };
  worker.postMessage({ control, input: ring, program, url: new URL(program + '.gz', location.href).href, saved: await savedFiles(), args: [] });
  input.focus();
}

// The lines typed before, for the arrow keys.
const history = JSON.parse(localStorage.getItem(program + "-history") ?? '[]');
let place = history.length;
const grow = () => { input.rows = Math.min(20, input.value.split('\n').length); };
const recall = (n) => {
  place = Math.max(0, Math.min(history.length, n));
  input.value = history[place] ?? '';
  grow();
};
input.addEventListener('input', grow);
input.addEventListener('keydown', (event) => {
  if (event.isComposing) return;
  const { key } = event;
  const before = input.value.slice(0, input.selectionStart);
  if (key === 'Enter' && !event.shiftKey) {
    const { value } = input;
    if (value.trim() && value !== history.at(-1)) history.push(value);
    history.splice(0, history.length - 500);
    localStorage.setItem(program + "-history", JSON.stringify(history));
    recall(history.length);
    send(value);
  } else if (key === 'ArrowUp' && !before.includes('\n')) {
    recall(place - 1);
  } else if (key === 'ArrowDown' && !input.value.slice(input.selectionEnd).includes('\n')) {
    recall(place + 1);
  } else if (key === 'c' && event.ctrlKey && input.selectionStart === input.selectionEnd && getSelection().isCollapsed) {
    interrupt();
  } else {
    return;
  }
  event.preventDefault();
});
$('interrupt').addEventListener('click', () => { interrupt(); input.focus(); });
$('restart').addEventListener('click', start);
screen.addEventListener('mouseup', () => { if (getSelection().isCollapsed) input.focus(); });

const NOT_SHARED = 'This browser does not let the page use shared memory, which EGCL needs.';
if (crossOriginIsolated) {
  if (typeof SharedArrayBuffer === 'undefined') set(NOT_SHARED);
  else await start();
} else if ('serviceWorker' in navigator && isSecureContext) {
  // Shared memory needs headers that isolate.js adds from the next load on.
  // The browser may keep this copy of the page, and show it again later.
  addEventListener('pageshow', (event) => { if (event.persisted) location.reload(); });
  await navigator.serviceWorker.register('isolate.js');
  await navigator.serviceWorker.ready;
  const again = 'egcl-reloaded';
  if (sessionStorage.getItem(again)) {
    set(NOT_SHARED);
  } else {
    sessionStorage.setItem(again, '1');
    location.reload();
  }
} else {
  set('EGCL needs shared memory. Open this page over HTTPS or from localhost.');
}
