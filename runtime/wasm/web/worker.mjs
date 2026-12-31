// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Runs EGCL. The page sends one message with everything it needs.
import { Exit, imports, moduleBytes, runtimeImports } from './host.mjs';
import { memorySystem } from './files.mjs';
import { HEAD, INTERRUPT, SHOWN, TAIL, WAITING, cost } from './shared.mjs';

const HOME = '/home/web';
// The cost of output that the page has not shown yet. More makes Lisp wait.
const BACKLOG = 1 << 20;

async function load(url) {
  // Ask the server each time whether the image changed. A copy the browser
  // kept would otherwise outlive a new release by the host's cache time,
  // and run under page scripts that are newer than it.
  const response = await fetch(url, { cache: 'no-cache' });
  if (!response.ok) throw new Error(`${url}: ${response.status} ${response.statusText}`);
  const total = Number(response.headers.get('content-length'));
  let received = 0;
  const count = new TransformStream({
    transform(chunk, out) {
      received += chunk.length;
      postMessage({ progress: received, total });
      out.enqueue(chunk);
    },
  });
  // A server may have undone the compression already.
  const bytes = new Uint8Array(await new Response(response.body.pipeThrough(count)).arrayBuffer());
  if (bytes[0] !== 0x1f || bytes[1] !== 0x8b) return bytes;
  const plain = new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'));
  return new Uint8Array(await new Response(plain).arrayBuffer());
}

onmessage = async ({ data: { control, input, url, saved, args, program = "egcl" } }) => {
  try {
    const file = await load(url);
    const module = await WebAssembly.compile(moduleBytes(file));
    let sent = 0;
    const streams = {
      read(out) {
        for (;;) {
          const head = Atomics.load(control, HEAD);
          const n = Math.min(out.length, (Atomics.load(control, TAIL) - head) | 0);
          if (n > 0) {
            for (let i = 0; i < n; i++) out[i] = input[(head + i) & (input.length - 1)];
            Atomics.store(control, HEAD, (head + n) | 0);
            return n;
          }
          Atomics.store(control, WAITING, 1);
          postMessage({ waiting: true });
          Atomics.wait(control, TAIL, head);
          Atomics.store(control, WAITING, 0);
        }
      },
      write(fd, bytes) {
        const { length } = bytes;
        sent = (sent + cost(bytes)) | 0;
        postMessage({ fd, bytes }, [bytes.buffer]);
        for (;;) {
          const shown = Atomics.load(control, SHOWN);
          if (((sent - shown) | 0) <= BACKLOG) return length;
          Atomics.wait(control, SHOWN, shown);
        }
      },
    };
    const system = memorySystem({
      executable: { path: '/usr/bin/' + program, data: file },
      args,
      environment: { HOME, TERM: 'dumb', LANG: 'C.UTF-8', PATH: '/usr/bin', USER: 'web' },
      home: HOME,
      streams,
      saved,
      // Temporary files last as long as this worker.
      changed(path, bytes) {
        if (!path.startsWith('/tmp/')) postMessage({ path, bytes });
      },
    });
    system.interrupt = control.subarray(INTERRUPT, INTERRUPT + 1);
    const { exports } = await WebAssembly.instantiate(
      module, imports(runtimeImports(() => exports, system)));
    postMessage({ started: true });
    let status;
    try {
      status = exports.main(0, 0n);
    } catch (error) {
      if (!(error instanceof Exit)) throw error;
      status = error.status;
    }
    postMessage({ exit: status });
  } catch (error) {
    postMessage({ failure: `${error}\n${error.stack ?? ''}` });
  }
};
