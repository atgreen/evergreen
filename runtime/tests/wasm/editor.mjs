// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// node runtime/tests/wasm/editor.mjs
// The browser REPL's line editor, without a browser.
import assert from 'node:assert/strict';
import { Editor, coloured, indentation, scan } from '../../wasm/web/editor.mjs';

// Complete and incomplete entries.
for (const [language, text, unfinished] of [
  ['egcl', '(+ 1 2)', false], ['egcl', '(defun f (x)', true], ['egcl', '"a (', true], ['egcl', '"a\\" (" 1', false],
  ['egcl', '; (\n1', false], ['egcl', '#| ( |# 1', false], ['egcl', '#| (', true], ['egcl', '#\\( 1', false],
  ['egcl', '(list #\\) 1)', false], ['egcl', '|a (| 1', false], ['egcl', '[1', false], ['egcl', '1)', false],
  ['egscm', '(vector #\\( 1)', false], ['egscm', '[let ((x 1)) x', true],
  ['egclj', '[1 {:a 2', true], ['egclj', '[1 {:a 2}]', false], ['egclj', '(str \\( "x")', false],
  ['egclj', '(str \\newline)', false], ['egclj', '#"a(" 1', false], ['egclj', '(a | b)', false],
]) assert.equal(scan(text, language).unfinished, unfinished, `${language}: ${text}`);

// Where the next line starts.
for (const [language, text, column] of [
  ['egcl', '(defun f (x)', 2], ['egcl', '(list 1', 6], ['egcl', '(list', 2], ['egcl', '(let ((a 1)', 6],
  ['egcl', '(let ((a 1))', 2], ['egcl', '(foo (bar 1\n          2)', 5], ['egcl', '(if (p)', 4], ['egcl', '((f)', 1],
  ['egcl', '(+ 1 2)', 0], ['egscm', '(define (f x)', 2], ['egscm', '(cond ((= x 1) 2)', 6],
  ['egclj', '(defn f [x]', 2], ['egclj', '[1 2', 1], ['egclj', '{:a 1', 1], ['egclj', '(if x', 2], ['egclj', '(let [a 1', 6],
]) assert.equal(indentation(text, language), column, `${language}: ${JSON.stringify(text)}`);

assert.deepEqual(coloured('(f "a\nb" :k)', 'egcl'), ['(f \x1b[32m"a\x1b[0m', '\x1b[32mb"\x1b[0m \x1b[36m:k\x1b[0m)']);

// A session: what is drawn does not matter here, only what is sent.
const sent = [];
const history = [];
let drawn = '';
const editor = new Editor({ write: (text) => { drawn += text; }, columns: () => 40, submit: (text) => sent.push(text),
                            language: 'egcl', history });
const keys = (...all) => { for (const key of all) editor.data(key); };

editor.begin('CL-USER> ');
keys('(', 'd', 'e', 'f', 'u', 'n', ' ', 'f', ' ', '(', 'x', ')', '\r');
assert.equal(editor.text, '(defun f (x)\n  ');
assert.equal(editor.active, true);
keys('(', '*', ' ', 'x', ' ', '2', ')', ')');
// The cursor is after the last bracket, so the first one is marked.
assert.match(drawn.slice(drawn.lastIndexOf('\x1b[J')), /\x1b\[1;7m\(\x1b\[0mdefun/);
keys('\r');
assert.deepEqual(sent, ['(defun f (x)\n  (* x 2))']);
assert.equal(editor.active, false);

// Pasted lines are one entry, and Enter sends it.
editor.begin('CL-USER> ');
keys('(list 1\r      2)\r');
assert.equal(editor.active, true);
keys('\r');
assert.equal(sent.at(-1), '(list 1\n      2)');

// History, with an entry in progress kept.
editor.begin('CL-USER> ');
keys('(f 3', '\x1b[A');
assert.equal(editor.text, '(list 1\n      2)');
keys('\x1b[A');
assert.equal(editor.text, '(list 1\n      2)', 'up inside an entry moves by line');
keys('\x1b[A');
assert.equal(editor.text, '(defun f (x)\n  (* x 2))');
keys('\x10', '\x0e', '\x0e', '\x0e');
assert.equal(editor.text, '(f 3');
keys(')', '\r');
assert.equal(sent.at(-1), '(f 3)');
assert.deepEqual(history, ['(defun f (x)\n  (* x 2))', '(list 1\n      2)', '(f 3)']);

// Search back, then edit what was found.
editor.begin('CL-USER> ');
keys('\x12', 'l', 'i', 's');
assert.equal(editor.text, '(list 1\n      2)');
keys('\r');
assert.equal(editor.active, true);
keys('\x01', '\x0b', '\x19');
assert.equal(editor.text, '(list 1\n      2)', 'kill and yank');
keys('\x15', '4', ')');
assert.equal(editor.text, '(list 1\n4)');
keys('\x1b[B', '\r');
assert.equal(sent.at(-1), '(list 1\n4)');

// Editing keys.
editor.begin('> ');
keys('(foo bar)', '\x1b[D', '\x17', 'x', '\x01', '\x1b[C', '\x1bd', 'g');
assert.equal(editor.text, '(g x)');
keys('\x03');
assert.equal(editor.text, '');
assert.equal(editor.active, true);
// Text that is not Lisp can be sent as it is.
keys('typed (text');
editor.enter();
assert.equal(sent.at(-1), 'typed (text');
// An empty line is an answer too.
editor.begin('> ');
keys('\r');
assert.equal(sent.at(-1), '');

// Rows: a 40-column terminal, an entry that wraps, and the cursor's row.
editor.begin('> ');
drawn = '';
keys('x'.repeat(50));
assert.equal(editor.row, 1);
keys('\x01');
assert.equal(editor.row, 0);
console.log('editor: scanning, indentation, colours, history, search and keys passed');
