// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// node run.mjs TEST.wasm...   Run every exported test in its own instance.
import { readFileSync } from 'node:fs';
import { basename } from 'node:path';
import { imports, runtimeImports } from '../../wasm/host.mjs';
import { nodeSystem } from '../../wasm/node.mjs';

let failed = 0;
for (const path of process.argv.slice(2)) {
  const module = new WebAssembly.Module(readFileSync(path));
  let lines = [];
  const start = () => {
    lines = [];
    const { exports } = new WebAssembly.Instance(module, imports({
      ...runtimeImports(() => exports, nodeSystem(path, [])),
      log: (p, n) => lines.push(Buffer.from(exports.memory.buffer, Number(p), Number(n)).toString()),
    }));
    return [exports, exports.egcl_test_count()];
  };
  const count = Number(start()[1]);
  if (!count) { console.log(`${path}: no tests`); failed++; }
  const tally = { ok: 0, FAILED: 0, ignored: 0 };
  for (let i = 0n; i < count; i++) {
    const [exports] = start();
    const kind = exports.egcl_test_kind(i);
    const name = lines.pop();
    let trap;
    if (kind !== 2) try { exports.egcl_test_run(i); } catch (e) { trap = e; }
    const result = kind === 2 ? 'ignored' : !trap === (kind === 0) ? 'ok' : 'FAILED';
    tally[result]++;
    if (result === 'FAILED') console.log(`${name} ... FAILED\n  ${lines.join('\n  ')}\n  ${trap?.stack.split('\n').slice(0, 9).join('\n  ') ?? 'did not panic'}`);
  }
  console.log(`${basename(path)}: ${tally.ok} passed, ${tally.FAILED} failed, ${tally.ignored} ignored`);
  failed += tally.FAILED;
}
process.exit(failed ? 1 : 0);
