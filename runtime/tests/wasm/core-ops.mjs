// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// node core-ops.mjs CORE_OPS.wasm CASES   Run the bodies in CASES and print
// their results as runtime/examples/core_ops.rs does on other targets.
import { readFileSync } from 'node:fs';
import { imports, runtimeImports } from '../../wasm/host.mjs';
import { nodeSystem } from '../../wasm/node.mjs';

const [, , program, cases] = process.argv;
const { exports } = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(program)), imports({
  ...runtimeImports(() => exports, nodeSystem(program, [])),
  log: (p, n) => process.stdout.write(new Uint8Array(exports.memory.buffer, Number(p), Number(n)).slice()),
}));
const input = readFileSync(cases);
const p = exports.egcl_buffer(BigInt(input.length));
new Uint8Array(exports.memory.buffer, Number(p), input.length).set(input);
exports.egcl_core_ops(p, BigInt(input.length));
