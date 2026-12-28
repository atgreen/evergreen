// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Type at the ICL image under Node, as the page would, and check the answers.
//
//   node packaging/icl/check.mjs EGCL_MJS IMAGE
//
// This file is also what EGCL's process imports first. There it stands in for
// worker.mjs: the page's messages are the lines of a file that grows.
import { appendFileSync, mkdtempSync, openSync, readSync, rmSync, writeFileSync } from 'node:fs';
import { spawn } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { isMainThread } from 'node:worker_threads';

if (!process.env.ICL_MESSAGES) {
  const [egcl, image] = process.argv.slice(2);
  const directory = mkdtempSync(join(tmpdir(), 'icl-check-'));
  const messages = join(directory, 'messages');
  writeFileSync(messages, '');
  const child = spawn(process.execPath, ['--import', import.meta.url, egcl, image], {
    stdio: ['ignore', 'pipe', 'inherit'], env: { ...process.env, HOME: directory, ICL_MESSAGES: messages },
  });
  const finish = (status, text) => {
    console.log(text);
    child.kill('SIGKILL');
    rmSync(directory, { recursive: true, force: true });
    process.exit(status);
  };
  child.on('exit', (status) => finish(1, `ICL ended with status ${status}.`));
  let output = '', part = '';
  child.stdout.setEncoding('utf8').on('data', (data) => {
    const lines = (part + data).split('\n');
    part = lines.pop();
    for (const line of lines) {
      const message = JSON.parse(line);
      // Without the colors. What is not terminal output stays JSON.
      output += message.type === 'output' ? message.data.replace(/\x1b\[[\d;]*[A-Za-z]/g, '') : `${line}\n`;
    }
  });
  const send = (message) => appendFileSync(messages, `${JSON.stringify(message)}\n`);
  const expect = async (text) => {
    for (let waited = 0; !output.includes(text); waited += 20) {
      if (waited > 60_000) finish(1, `ICL did not print ${text}. It printed:\n${output.slice(-2000)}`);
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
    output = '';
  };
  send({ type: 'terminal-ready' });
  await expect('COMMON-LISP-USER> ');
  for (const [line, answer] of [
    ['(defun twice (n) (* 2 n))', '=> TWICE'],
    ['(twice 21)', '=> 42'],
    ['(car 1)', 'Error: The value 1 is not of type LIST'],
    ['(defstruct point x)', '=> POINT'],
    [',slots (make-point :x 7)', 'x: 7'],
    [',arglist twice', '(twice n)'],
    ['(asdf:load-system "lisp-stat")', '=> T'],
    ['(< 18.30703 (distributions:quantile (distributions:r-gamma 5 1/2) 0.95) 18.30705)', '=> T'],
  ]) {
    for (const data of `${line}\r`) send({ type: 'input', data });
    await expect(answer);
  }
  send({ type: 'get-symbol-info', package: 'COMMON-LISP-USER', name: 'TWICE' });
  await expect('"arglist":"(N)"');
  send({ type: 'inspect', form: '(list 5 6)', panelId: 'p' });
  await expect('"title":"(5 6)"');
  send({ type: 'run-cell', cellId: 'c', kind: 'code', source: '(twice 4) (twice 5)' });
  await expect('"payload":"10"');
  // A CSV file opens as a notebook that reads it into a data frame.
  const upload = Buffer.from('name,size,count\nsmall,1.5,3\n"large, red",20,\n').toString('base64');
  send({ type: 'notebook-upload', name: 'things.csv', data: upload });
  await expect('"type":"open-notebook"');
  send({ type: 'run-cell', cellId: 'd', kind: 'code', source: `(progn (defparameter *df*
    (icl-sql:read-source (icl-sql:find-adaptor "auto") (merge-pathnames "things.csv" (icl::notebook-directory)))) *df*)` });
  await expect('"kind":"arrow"');
  send({ type: 'run-cell', cellId: 'e', kind: 'code', source: '(list (type-of *df*) (aops:dims *df*))' });
  await expect('(DATA-FRAME:DATA-FRAME (2 3))');
  send({ type: 'run-cell', cellId: 'f', kind: 'code', source: '(icl-sql:quick-chart *df*)' });
  // The missing count leaves its column numeric, so the chart plots it.
  await expect('\\"field\\":\\"count\\",\\"type\\":\\"quantitative\\"');
  finish(0, 'ICL answers.');
} else if (!isMainThread) {
  const file = openSync(process.env.ICL_MESSAGES);
  const pause = new Int32Array(new SharedArrayBuffer(4)), bytes = new Uint8Array(1 << 16);
  const decoder = new TextDecoder(), lines = [];
  let rest = '';
  globalThis.iclReceive = (wait) => {
    for (;;) {
      const parts = (rest + decoder.decode(bytes.subarray(0, readSync(file, bytes)), { stream: true })).split('\n');
      rest = parts.pop();
      lines.push(...parts);
      if (lines.length) return lines.shift();
      if (!wait) return '';
      Atomics.wait(pause, 0, 0, 2);
    }
  };
}
