// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// node nesting.mjs FILE...   Run the bodies that tests/targets/wasm-nesting.lisp
// wrote, and compare each result with what it predicts.
import { readFileSync } from 'node:fs';

const leb = (n) => (n < 128 ? [n] : [(n & 127) | 128, ...leb(n >> 7)]);
const section = (id, bytes) => [id, ...leb(bytes.length), ...bytes];
const I64 = 0x7e;
let bodies = 0, runs = 0, failed = 0;
for (const path of process.argv.slice(2)) {
  for (const line of readFileSync(path, 'utf8').trim().split('\n')) {
    const [hex, ...words] = line.split(' ');
    const body = [...Buffer.from(hex, 'hex')];
    const module = new WebAssembly.Module(new Uint8Array([
      0, 0x61, 0x73, 0x6d, 1, 0, 0, 0,
      ...section(1, [1, 0x60, 9, ...Array(9).fill(I64), 1, I64]),
      ...section(3, [1, 0]),
      ...section(7, [1, 1, 0x66, 0, 0]),
      ...section(10, [1, ...leb(body.length), ...body]),
    ]));
    const { f } = new WebAssembly.Instance(module).exports;
    bodies++;
    for (let i = 0; i < words.length; i += 3) {
      const [hash, site, expected] = words.slice(i, i + 3).map(BigInt);
      const result = f(0n, 0n, 0n, hash, site, 0n, 0n, 0n, 0n);
      runs++;
      if (result !== expected && ++failed <= 5) {
        console.log(`body ${bodies}: (${hash}, ${site}) gave ${result}, not ${expected}`);
      }
    }
  }
}
console.log(`${bodies} bodies, ${runs} runs, ${failed} failed`);
process.exit(failed || !bodies ? 1 : 0);
