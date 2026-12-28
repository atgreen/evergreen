#!/usr/bin/env node
// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// node egcl.mjs EGCL.WASM [ARGUMENT...]   Run EGCL in Node 24 or later.
import fs from 'node:fs';
import { Worker, isMainThread, workerData } from 'node:worker_threads';
import { Exit, imports, moduleBytes, runtimeImports } from './host.mjs';
import { nodeSystem } from './node.mjs';

// Only a worker can have a larger stack than the engine's usual one.
const stack = Number(process.env.EGCL_WASM_STACK_MB ?? 16);

if (isMainThread) {
  // The first Ctrl-C interrupts Lisp. If it has not noticed by the second,
  // that one ends the process.
  const interrupt = new Int32Array(new SharedArrayBuffer(4));
  process.on('SIGINT', () => {
    if (Atomics.exchange(interrupt, 0, 1)) process.exit(130);
    Atomics.notify(interrupt, 0);
  });
  const worker = new Worker(new URL(import.meta.url), {
    workerData: [interrupt, ...process.argv.slice(2)],
    resourceLimits: { stackSizeMb: stack },
  });
  worker.on('error', (error) => { console.error(error); process.exitCode = 1; });
  worker.on('exit', (status) => { process.exitCode ||= status; });
} else {
  const [interrupt, executable, ...args] = workerData;
  const module = new WebAssembly.Module(moduleBytes(fs.readFileSync(executable)));
  // The same proportion as in a page.
  const lispStack = stack * (64 << 10);
  const { exports } = new WebAssembly.Instance(module, imports(
    runtimeImports(() => exports, { ...nodeSystem(executable, args), interrupt }, lispStack)));
  let status;
  try {
    status = exports.main(0, 0n);
  } catch (error) {
    if (!(error instanceof Exit)) throw error;
    status = error.status;
  }
  process.exit(status);
}
