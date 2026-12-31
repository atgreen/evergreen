// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// The page: a terminal for EGCL, which runs in a worker.
import { Editor } from './editor.mjs';
import { HEAD, INTERRUPT, RING, SHOWN, TAIL, WAITING, WORDS, cost } from './shared.mjs';

const program = document.documentElement.dataset.program || 'egcl';
const $ = (id) => document.getElementById(id);
const screen = $('screen'), state = $('state');

// The terminal. Lisp's output goes to it, and the editor draws in it.
const dark = matchMedia('(prefers-color-scheme: dark)');
const theme = () => (dark.matches
  ? { background: '#0f151200', foreground: '#e3e9e5', cursor: '#7fd3a0', selectionBackground: '#2c5a43' }
  : { background: '#edeee800', foreground: '#0e3b2b', cursor: '#1f6f4f', selectionBackground: '#c3d6c8',
      black: '#1b211d', red: '#a4262c', green: '#17603a', yellow: '#8a5a00', blue: '#1f5fa8', magenta: '#8a2f7f',
      cyan: '#0b6b74', white: '#5b665f', brightBlack: '#6b766f' });
const term = new Terminal({
  convertEol: true, cursorBlink: true, allowTransparency: true, scrollback: 5000, theme: theme(),
  fontFamily: 'ui-monospace, Menlo, Consolas, monospace', fontSize: 14,
});
const fit = new FitAddon.FitAddon();
term.loadAddon(fit);
term.open(screen);
fit.fit();
dark.addEventListener('change', () => { term.options.theme = theme(); });

// What the terminal has shown, as plain text, for whoever asks.
const KEPT = 500_000;
let log = '', total = 0;
// The unfinished last line of the output: the prompt, when Lisp waits.
let tail = '';
const record = (text) => {
  log += text;
  total += text.length;
  if (log.length > 2 * KEPT) log = log.slice(-KEPT);
};
const plain = (text) => text.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '');

const history = JSON.parse(localStorage.getItem(program + '-history') ?? '[]');
const editor = new Editor({
  language: program,
  history,
  write: (text) => term.write(text),
  columns: () => term.cols,
  saved: () => localStorage.setItem(program + '-history', JSON.stringify(history)),
  submit: (text) => send(text),
});
new ResizeObserver(() => { fit.fit(); }).observe(screen);
term.onResize(() => editor.resized());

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
  if (!batch.length) return;
  let shown = 0, text = '';
  for (const { fd, bytes } of batch) {
    const part = decoders[fd].decode(bytes, { stream: true });
    text += fd === 2 && part ? `\x1b[31m${part}\x1b[39m` : part;
    const seen = plain(part);
    record(seen);
    const cut = seen.lastIndexOf('\n');
    tail = cut < 0 ? tail + seen : seen.slice(cut + 1);
    shown += cost(bytes);
  }
  // Output from another thread can arrive in the middle of an entry.
  const editing = editor.active;
  if (editing) editor.hide();
  term.write(text, () => {
    // Lisp may go on once the terminal has taken this in.
    Atomics.add(control, SHOWN, shown);
    Atomics.notify(control, SHOWN);
  });
  if (editing) {
    if (tail) term.write('\r\n');
    tail = '';
    editor.show(editor.prompt);
  }
}

// Lisp waits for input. Whatever it wrote last on the line is its prompt.
function prompt() {
  paint();
  set('Ready');
  if (editor.active) return;
  term.write('\r');
  editor.begin(tail);
  tail = '';
}

export function send(text) {
  record(`${text}\n`);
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
  editor.active = false;
  term.reset();
  log = tail = '';
  total = 0;
  set('Loading…');
  control = new Int32Array(new SharedArrayBuffer(4 * WORDS));
  ring = new Uint8Array(new SharedArrayBuffer(RING));
  decoders = { 1: new TextDecoder(), 2: new TextDecoder() };
  worker = new Worker(new URL('worker.mjs', import.meta.url), { type: 'module' });
  const problem = (text) => { record(text); term.write(`\x1b[31m${text}\x1b[39m`); };
  worker.onerror = (event) => { set('Stopped'); problem(`${event.message}\n`); };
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
      prompt();
    } else if (data.progress) {
      const size = (n) => (n / 1e6).toFixed(1);
      set(data.total ? `Loading ${size(data.progress)} of ${size(data.total)} MB` : `Loading ${size(data.progress)} MB`);
    } else if (data.started) {
      set('Starting…');
    } else if (data.exit !== undefined) {
      set(`Lisp ended with status ${data.exit}`);
    } else if (data.failure) {
      set('Stopped');
      problem(`${data.failure}\n`);
    }
  };
  worker.postMessage({ control, input: ring, program, url: new URL(program + '.gz', location.href).href, saved: await savedFiles(), args: [] });
  term.focus();
}

term.onData((data) => {
  if (editor.active) editor.data(data);
  else if (data === '\x03') interrupt();
});
term.attachCustomKeyEventHandler((event) => {
  if (event.type !== 'keydown') return true;
  const control = event.ctrlKey || event.metaKey;
  if (control && event.key === 'c' && term.hasSelection()) {
    navigator.clipboard?.writeText(term.getSelection());
    term.clearSelection();
    return false;
  }
  // The browser pastes. The terminal would send a control character.
  if (control && event.key === 'v') return false;
  if (event.key === 'Enter' && event.ctrlKey && editor.active) {
    editor.enter();
    event.preventDefault();
    return false;
  }
  if (event.key === 'Enter' && event.shiftKey && editor.active) {
    editor.data('\x1b\r');
    event.preventDefault();
    return false;
  }
  return true;
});
$('interrupt').addEventListener('click', () => { interrupt(); term.focus(); });
$('restart').addEventListener('click', start);

// For tests and for other scripts on the page.
globalThis.repl = { text: () => log, total: () => total, since: (from) => log.slice(Math.max(0, log.length - (total - from))), paste: (text) => term.paste(text), editor, term };

const NOT_SHARED = 'This browser does not let the page use shared memory, which EGCL needs.';
// When the page last reloaded itself to come under isolate.js.
const RELOADED = 'egcl-reloaded';
if (crossOriginIsolated) {
  sessionStorage.removeItem(RELOADED);
  if (typeof SharedArrayBuffer === 'undefined') set(NOT_SHARED);
  else await start();
} else if ('serviceWorker' in navigator && isSecureContext) {
  // Shared memory needs headers that isolate.js adds from the next load on.
  // The browser may keep this copy of the page, and show it again later.
  addEventListener('pageshow', (event) => { if (event.persisted) location.reload(); });
  await navigator.serviceWorker.register('isolate.js');
  await navigator.serviceWorker.ready;
  // A load can miss isolate.js at any time, not only the first: a forced
  // reload goes around it, and the browser may have dropped it. So one
  // reload is tried for each such load. Only a reload that has just
  // failed means that reloading does not help.
  const last = Number(sessionStorage.getItem(RELOADED));
  if (last && Date.now() - last < 10000) {
    set(`${NOT_SHARED} Reload the page to try again.`);
  } else {
    sessionStorage.setItem(RELOADED, String(Date.now()));
    location.reload();
  }
} else {
  set('EGCL needs shared memory. Open this page over HTTPS or from localhost.');
}
