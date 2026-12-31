// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// node browser.mjs WEB_DIRECTORY chrome|firefox BROWSER [scheme|clojure]
//
// Serve the page that runtime/wasm/build.sh makes, without the headers that
// shared memory needs, and use it as a person would. Needs puppeteer-core.
import { createReadStream, statSync } from 'node:fs';
import { createServer } from 'node:http';
import { extname, join, normalize } from 'node:path';
import puppeteer from 'puppeteer-core';

const [directory, browserName, executablePath] = process.argv.slice(2);
const types = { '.html': 'text/html', '.mjs': 'text/javascript', '.js': 'text/javascript', '.css': 'text/css' };
const requests = [];
const server = createServer((request, response) => {
  requests.push(request.url);
  const path = join(directory, normalize(new URL(request.url, 'http://h').pathname).replace(/\/$/, '/index.html'));
  try {
    response.writeHead(200, {
      'content-type': types[extname(path)] ?? 'application/octet-stream',
      'content-length': statSync(path).size,
    });
    createReadStream(path).pipe(response);
  } catch {
    response.writeHead(404).end();
  }
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));

const chrome = browserName === 'chrome';
const browser = await puppeteer.launch({
  browser: browserName, executablePath, headless: true,
  args: chrome ? ['--no-sandbox', '--disable-gpu'] : [],
});
console.log(await browser.version());
let page;
const watch = (next) => {
  page = next;
  page.on('pageerror', (error) => console.log(`page error: ${error.message}`));
  page.on('console', (message) => console.log(`console: ${message.text()}`));
};
watch(await browser.newPage());

// Everything the terminal has shown, as plain text.
const text = () => page.evaluate(() => globalThis.repl?.text() ?? '');
const status = () => page.evaluate(() => document.getElementById('state')?.textContent ?? '');
// What a page that never gets ready is waiting for.
const diagnose = () => page.evaluate(async () => {
  const soon = (promise) => Promise.race([promise, new Promise((done) => setTimeout(done, 3000, 'no answer'))]);
  const [registration] = await soon(navigator.serviceWorker.getRegistrations());
  return JSON.stringify({
    isolated: crossOriginIsolated,
    document: document.readyState,
    controller: navigator.serviceWorker.controller?.state,
    active: registration?.active?.state,
    waiting: registration?.waiting?.state,
    database: await soon(new Promise((done) => {
      const request = indexedDB.open(document.documentElement.dataset.program, 1);
      request.onsuccess = () => { request.result.close(); done('open'); };
      request.onerror = () => done('error');
      request.onblocked = () => done('blocked');
    })),
    fetch: await soon(fetch('shared.mjs').then((response) => response.status)),
    resources: performance.getEntriesByType('resource').map((e) => `${e.name.split('/').at(-1)} ${Math.round(e.duration)}`),
  });
});
const until = async (what, test, seconds = 60) => {
  const end = Date.now() + 1000 * seconds;
  for (;;) {
    // A reload ends the page's context.
    if (await test().catch(() => false)) return;
    // The headers that isolate.js adds make Firefox replace the page.
    const next = (await browser.pages()).at(-1);
    if (next && next !== page) watch(next);
    if (Date.now() > end) {
      console.log(`last requests: ${requests.slice(-12).join(' ')}`);
      console.log(`workers: ${page.workers().length}, page: ${await diagnose().catch((error) => error.message)}`);
    }
    if (Date.now() > end) throw new Error(`no ${what}; status: ${await status()}\n${(await text()).slice(-1500)}`);
    await new Promise((done) => setTimeout(done, 100));
  }
};
const ready = () => until('prompt', async () => (await status()) === 'Ready', 120);
// Paste FORM at the prompt and press Enter in the terminal.
const type = async (form) => {
  await until('editor', () => page.evaluate(() => globalThis.repl.editor.active));
  await page.focus('#screen textarea');
  if (form) await page.evaluate((value) => globalThis.repl.paste(value), form);
  await page.keyboard.press('Enter');
};
let failed = 0;
const check = async (name, form, expected, act) => {
  // Positions in the text change, because the page drops its oldest output.
  const began = performance.now();
  const before = await page.evaluate(() => globalThis.repl.total());
  await type(form);
  try {
    await act?.();
    await until(expected, async () => (await page.evaluate((from) => globalThis.repl.since(from), before))
      .replace(form, '').includes(expected));
    await ready();
    console.log(`ok   ${name} (${Math.round(performance.now() - began)} ms)`);
  } catch (error) {
    failed++;
    console.log(`FAIL ${name}: ${error.message}`);
  }
};
// An error or interrupt stops in the debugger. An empty line leaves it.
const menus = async () => (await text()).split('for top level:').length;
const leave = (before) => async () => {
  await until('debugger', async () => (await menus()) > (await before) && (await status()) === 'Ready');
  await type('');
};
const pause = (ms) => new Promise((done) => setTimeout(done, ms));

const url = `http://127.0.0.1:${server.address().port}/`;
let began = performance.now();
await page.goto(url);
await ready();
console.log(`first prompt after ${Math.round(performance.now() - began)} ms`);

if (process.argv[5] === 'scheme') {
  await check('Scheme arithmetic', '(+ 40 2)', '42');
  await check('continuation', '(call/cc (lambda (k) (+ 1 (k 123))))', '123');
  await check('browser environment', '(cdr (assoc "USER" (get-environment-variables)))', '"web"');
  await check('Scheme library', '(import (srfi 1)) (filter odd? (iota 8))', '(1 3 5 7)');
  await check('test runner', '(import (srfi 64)) (test-begin "browser") (test-equal 6 (fold + 0 (iota 4))) (test-end)', '# of expected passes      1');
  await finish();
}

if (process.argv[5] === 'clojure') {
  await check('Clojure arithmetic', '(+ 40 2)', '42');
  await check('definition', '(defn add2 [x] (+ x 2))', "#'user/add2");
  await check('call', '(add2 40)', '42');
  await check('vector', '(conj [40 42] :ok)', '[40 42 :ok]');
  await check('loop', '(loop [i 0 s 0] (if (= i 10) s (recur (+ i 1) (+ s i))))', '45');
  await finish();
}

await check('arithmetic', '(+ 40 2)', '42');
await check('definition', '(defun fact (n) (if (= n 0) 1 (* n (fact (- n 1)))))', 'FACT');
await check('call', '(fact 20)', '2432902008176640000');
await check('redefinition', '(progn (defun fact (n) (list :new n)) (fact 3))', '(:NEW 3)');
await check('compile', '(funcall (compile nil (quote (lambda (x) (* x 3)))) 5)', '15');
await check('error', '(car 5)', 'TYPE-ERROR', leave(menus()));
await check('handler', '(handler-case (error "no") (error (c) (format nil "<~a>" c)))', '<no>');
await check('restart menu', '(restart-case (error "pick") (use-it () :used))', ':USED', async () => {
  await until('menu', async () => (await text()).includes('USE-IT'));
  await ready();
  await type('0');
});
await check('read-line', '(list :got (read-line))', '(:GOT "typed text")', async () => {
  await pause(500);
  await type('typed text');
});
// Each thread runs on what the others leave of a stack that no page can enlarge.
await check('threads', `(progn
  (defun depth (n) (if (zerop n) (progn (egcl-thread:thread-yield) 0) (1+ (depth (1- n)))))
  (defun join-at (n) (if (zerop n)
                         (egcl-thread:join-thread (egcl-thread:make-thread (lambda () (depth 3000))))
                         (1+ (join-at (1- n)))))
  (list :threads (loop for n from 0 below 1500 by 25 always (= (values (join-at n)) (+ n 3000)))))`,
'(:THREADS T)');
await check('sleep', '(progn (sleep 1) :woke)', ':WOKE', async () => {
  // The page stays alive meanwhile.
  await pause(200);
  if (await page.evaluate(() => 6 * 7) !== 42) throw new Error('the page is frozen');
});
await check('interrupt a loop', '(loop)', 'Interrupted', async () => {
  await pause(1000);
  const before = menus();
  await page.click('#interrupt');
  await leave(before)();
});
await check('interrupt a sleep', '(sleep 1000)', 'Interrupted', async () => {
  await pause(500);
  const before = menus();
  await page.click('#interrupt');
  await leave(before)();
});
await check('interrupt output', '(loop (print 1))', 'Interrupted', async () => {
  await pause(1500);
  const before = menus();
  await page.click('#interrupt');
  await leave(before)();
});
await check('deep recursion', '(labels ((f (n) (if (= n 0) 0 (+ 1 (f (- n 1)))))) (f 1000000))', '1000000');
await check('exhaustion', '(labels ((f (n) (+ 1 (f n)))) (handler-case (f 0) (storage-condition () :full)))', ':FULL');
await check('compile-file', `(progn (with-open-file (o "t.lisp" :direction :output :if-exists :supersede)
  (print '(defun from-file () :compiled) o)) (load (compile-file "t.lisp")) (from-file))`, ':COMPILED');
await check('fibonacci', '(labels ((fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))) (time (fib 30)))', '832040');
await check('unicode', '(string-upcase "straße λ")', 'Λ');
await check('JavaScript', '(egcl-js:js-call (egcl-js:js-eval "(f) => f(self.constructor.name)") (function string-upcase))', 'DEDICATEDWORKERGLOBALSCOPE');

began = performance.now();
await pause(500);
await page.reload();
await until('restart', async () => (await status()) !== 'Ready');
await ready();
console.log(`second prompt after ${Math.round(performance.now() - began)} ms`);
await check('saved file', '(progn (load "t.lisp") (list :again (from-file)))', '(:AGAIN :COMPILED)');

await finish();

async function finish() {
  if (failed) console.log((await text()).slice(-3000));
  await browser.close();
  server.close();
  console.log(failed ? `${failed} failed` : 'all passed');
  process.exit(failed ? 1 : 0);
}
