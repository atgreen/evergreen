// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Run ICL in a worker and give browser.js its WebSocket.

// browser.js talks to Lisp through a WebSocket. Here Lisp is a WebAssembly
// module in a worker of this page, so this class takes the place of that
// socket. Lisp blocks its worker while it waits, so what the page sends goes
// through shared memory, one line of JSON for each message.
(() => {
  const overlay = document.createElement('div');
  overlay.id = 'icl-loading';
  overlay.setAttribute('role', 'status');
  overlay.style.cssText = 'position:fixed;inset:0;z-index:10000;display:flex;align-items:center;'
    + 'justify-content:center;padding:2rem;text-align:center;background:#1e1e1e;color:#ddd;'
    + 'font:16px/1.6 system-ui,sans-serif;white-space:pre-wrap';
  const say = (text) => {
    overlay.textContent = text;
    if (!overlay.isConnected) document.body.append(overlay);
  };
  say('Loading…');

  // Shared memory needs two headers. If the server does not send them, a
  // service worker adds them, from the next load on.
  const isolated = async () => {
    if (globalThis.crossOriginIsolated) { sessionStorage.removeItem('icl-isolating'); return; }
    if (!navigator.serviceWorker) {
      throw new Error('This page needs HTTPS or localhost. Browsers share no memory with a page from another address.');
    }
    if (sessionStorage.getItem('icl-isolating')) throw new Error('This browser does not give the page shared memory.');
    // The browser may keep this copy of the page, and show it again later.
    addEventListener('pageshow', (event) => { if (event.persisted) location.reload(); });
    await navigator.serviceWorker.register('isolate.js');
    await navigator.serviceWorker.ready;
    sessionStorage.setItem('icl-isolating', '1');
    location.reload();
    await new Promise(() => {});
  };

  // Files under the home directory stay in the browser, by path.
  const openFiles = () => new Promise((resolve) => {
    const request = indexedDB.open('icl', 1);
    request.onupgradeneeded = () => request.result.createObjectStore('files');
    request.onsuccess = () => resolve(request.result);
    // A private window may refuse. Files then last as long as the page.
    request.onerror = () => resolve(null);
  });
  const savedFiles = (database) => new Promise((resolve) => {
    const saved = [];
    if (!database) return resolve(saved);
    const request = database.transaction('files').objectStore('files').openCursor();
    request.onerror = () => resolve(saved);
    request.onsuccess = () => {
      const cursor = request.result;
      if (!cursor) return resolve(saved);
      saved.push([cursor.key, cursor.value]);
      cursor.continue();
    };
  });

  // Characters that the terminal has yet to draw. While there are many, Lisp
  // gets no credit for its output, and so waits.
  let undrawn = 0;
  let drawn = () => {};
  const countTerminal = () => {
    const { write } = Terminal.prototype;
    Terminal.prototype.write = function (data, done) {
      undrawn += data.length;
      write.call(this, data, () => { undrawn -= data.length; drawn(); done?.(); });
    };
  };

  class LispSocket extends EventTarget {
    static CONNECTING = 0;
    static OPEN = 1;
    static CLOSING = 2;
    static CLOSED = 3;
    readyState = 0;

    constructor() {
      super();
      for (const type of ['open', 'message', 'close', 'error']) {
        this.addEventListener(type, (event) => this[`on${type}`]?.(event));
      }
      this.#start().catch((error) => say(`${error.message ?? error}`));
    }

    #control; #ring; #shared;
    #typed = [];
    #feeding = false;
    #owed = 0;

    async #start() {
      await isolated();
      countTerminal();
      this.#shared = await import(new URL('egcl/shared.mjs', document.baseURI));
      const { WORDS, RING, SHOWN, cost } = this.#shared;
      this.#control = new Int32Array(new SharedArrayBuffer(4 * WORDS));
      this.#ring = new Uint8Array(new SharedArrayBuffer(RING));
      const database = await openFiles();
      const saved = await savedFiles(database);
      const decoder = new TextDecoder(), errors = new TextDecoder();
      let line = '';
      drawn = () => {
        if (!this.#owed || undrawn > 200_000) return;
        Atomics.add(this.#control, SHOWN, this.#owed);
        this.#owed = 0;
        Atomics.notify(this.#control, SHOWN);
      };
      const worker = new Worker(new URL('worker.mjs', document.baseURI), { type: 'module' });
      worker.onerror = (event) => say(`Lisp stopped: ${event.message}`);
      worker.onmessage = ({ data }) => {
        if (data.fd === 1) {
          line += decoder.decode(data.bytes, { stream: true });
          const lines = line.split('\n');
          line = lines.pop();
          for (const text of lines) this.#deliver(text);
          this.#owed += cost(data.bytes);
          drawn();
        } else if (data.fd === 2) {
          console.log(errors.decode(data.bytes, { stream: true }));
          this.#owed += cost(data.bytes);
          drawn();
        } else if (data.path !== undefined) {
          if (!database) return;
          this.#keep(data.path);
          const files = database.transaction('files', 'readwrite').objectStore('files');
          if (data.bytes) files.put(data.bytes, data.path); else files.delete(data.path);
        } else if (data.progress) {
          const size = (n) => (n / 1e6).toFixed(1);
          say(data.total ? `Loading ${size(data.progress)} of ${size(data.total)} MB` : `Loading ${size(data.progress)} MB`);
        } else if (data.started) {
          say('Starting…');
        } else if (data.waiting && this.readyState === 0) {
          this.readyState = 1;
          overlay.remove();
          this.dispatchEvent(new Event('open'));
        } else if (data.exit !== undefined) {
          this.readyState = 3;
          say(`Lisp ended with status ${data.exit}. Reload the page to start it again.`);
        } else if (data.failure) {
          this.readyState = 3;
          say(`Lisp stopped. Reload the page to start it again.\n${data.failure}`);
        }
      };
      worker.postMessage({ control: this.#control, input: this.#ring, saved, args: [],
        url: new URL('icl.gz', document.baseURI).href });
    }

    // Ask the browser not to clear the user's files when space is short. Some
    // browsers ask the user, so wait until there is a file worth keeping.
    #keeping = false;
    #keep(path) {
      if (this.#keeping || (path.includes('/.') && !path.includes('/icl/notebooks/'))) return;
      this.#keeping = true;
      navigator.storage?.persist?.().catch(() => {});
    }

    #deliver(text) {
      // Code can also write to the process's own standard output.
      if (!text.startsWith('{')) text = JSON.stringify({ type: 'output', data: `${text}\n` });
      this.dispatchEvent(new MessageEvent('message', { data: text }));
    }

    send(text) {
      const { WAITING } = this.#shared;
      // Ctrl-C while Lisp works must not wait its turn.
      if (text.includes('\\u0003') && !Atomics.load(this.#control, WAITING)) {
        const message = JSON.parse(text);
        if (message.type === 'input') {
          this.interrupt();
          return;
        }
      }
      this.#typed.push(new TextEncoder().encode(`${text}\n`));
      this.#feed();
    }

    interrupt() {
      const { INTERRUPT } = this.#shared;
      Atomics.store(this.#control, INTERRUPT, 1);
      Atomics.notify(this.#control, INTERRUPT);
    }

    // Move what was sent to the ring, as Lisp makes room.
    #feed() {
      if (this.#feeding) return;
      const { HEAD, TAIL } = this.#shared;
      const control = this.#control, ring = this.#ring;
      while (this.#typed.length) {
        const bytes = this.#typed[0];
        const tail = Atomics.load(control, TAIL);
        const room = ring.length - ((tail - Atomics.load(control, HEAD)) | 0);
        const count = Math.min(room, bytes.length);
        for (let i = 0; i < count; i++) ring[(tail + i) & (ring.length - 1)] = bytes[i];
        Atomics.store(control, TAIL, (tail + count) | 0);
        Atomics.notify(control, TAIL);
        if (count < bytes.length) {
          this.#typed[0] = bytes.subarray(count);
          this.#feeding = true;
          setTimeout(() => { this.#feeding = false; this.#feed(); }, 20);
          return;
        }
        this.#typed.shift();
      }
    }

    close() {}
  }
  globalThis.WebSocket = LispSocket;
})();
