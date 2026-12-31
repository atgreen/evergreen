// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// A line editor for Lisp in a terminal: several lines, indentation,
// matching brackets, history and a few colours. It knows nothing about
// the page. It reads what the terminal sends for keys and writes
// escape sequences back.
//
// LANGUAGE is the program's name: egcl, egscm or egclj.

const SPACE = /[\s,]/;
const body = new RegExp('^(?:def|with-|do|let|when|unless|if-|case|cond-|syntax-|handler-|restart-|call-with|' +
  'define|lambda|fn|loop|named-lambda|unwind-protect|progn|block|flet|labels|macrolet|symbol-macrolet|' +
  'multiple-value-bind|destructuring-bind|eval-when|tagbody|prog|locally|the|catch|try|finally|ns|binding|' +
  'begin|parameterize|guard|for|while|receive|comment|future|delay|locking|go)');
const bodyNames = { egclj: /^(?:if|cond|condp|reify|proxy|extend-type|extend-protocol)$/, egscm: /^$/, egcl: /^$/ };

// What TEXT holds: its tokens for colouring, its bracket pairs, the
// brackets still open at its end, and whether a form could continue.
export function scan(text, language = 'egcl') {
  const square = language !== 'egcl';
  const bars = language !== 'egclj';
  const spans = [];             // [start, end, kind]
  const pairs = new Map();
  const open = [];
  let unfinished = false;
  let i = 0;
  const n = text.length;
  while (i < n) {
    const c = text[i];
    const start = i;
    if (c === ';') {
      while (i < n && text[i] !== '\n') i++;
      spans.push([start, i, 'comment']);
    } else if (c === '#' && text[i + 1] === '|' && bars) {
      let depth = 1;
      i += 2;
      while (i < n && depth) {
        if (text[i] === '|' && text[i + 1] === '#') { depth--; i += 2; }
        else if (text[i] === '#' && text[i + 1] === '|') { depth++; i += 2; }
        else i++;
      }
      if (depth) unfinished = true;
      spans.push([start, i, 'comment']);
    } else if (c === '"' || (c === '|' && bars)) {
      i++;
      while (i < n && text[i] !== c) i += text[i] === '\\' ? 2 : 1;
      if (i >= n) { unfinished = true; i = n; } else i++;
      spans.push([start, i, c === '"' ? 'string' : 'symbol']);
    } else if ((c === '#' && text[i + 1] === '\\' && bars) || (c === '\\' && !bars)) {
      i += bars ? 3 : 2;
      while (i < n && /[A-Za-z0-9_-]/.test(text[i])) i++;
      i = Math.min(i, n);
      spans.push([start, i, 'constant']);
    } else if (c === '(' || (square && (c === '[' || c === '{'))) {
      open.push(i++);
    } else if (c === ')' || (square && (c === ']' || c === '}'))) {
      if (open.length) {
        const from = open.pop();
        pairs.set(from, i);
        pairs.set(i, from);
      }
      i++;
    } else if (SPACE.test(c) || /['`@~^#]/.test(c)) {
      i++;
    } else {
      // A square bracket in Common Lisp is one character of a name.
      i++;
      while (i < n && !SPACE.test(text[i]) && !/[()[\]{}";]/.test(text[i])) i++;
      const word = text.slice(start, i);
      if (word[0] === ':' || word[0] === '&') spans.push([start, i, 'keyword']);
      else if (/^[-+]?(?:\d+\.?\d*|\.\d+)(?:[eEdDfF][-+]?\d+)?[MN]?$|^[-+]?\d+\/\d+$/.test(word)) spans.push([start, i, 'number']);
    }
  }
  return { spans, pairs, open, unfinished: unfinished || open.length > 0 };
}

// The column at which a new line after TEXT should start.
export function indentation(text, language = 'egcl') {
  const { open } = scan(text, language);
  if (!open.length) return 0;
  const at = open.at(-1);
  const column = at - (text.lastIndexOf('\n', at) + 1);
  if (text[at] !== '(') return column + 1;
  const rest = text.slice(at + 1);
  const head = /^[^\s()[\]{}";,]+/.exec(rest)?.[0];
  if (!head) return column + 1;
  if (body.test(head.toLowerCase()) || bodyNames[language]?.test(head)) return column + 2;
  // A call lines its arguments up under the first one.
  const after = rest.slice(head.length);
  const gap = /^[ \t]+(?=[^\s;])/.exec(after)?.[0];
  return gap ? column + 1 + head.length + gap.length : column + 2;
}

const COLOURS = { comment: '\x1b[90m', string: '\x1b[32m', symbol: '\x1b[32m', keyword: '\x1b[36m',
                  constant: '\x1b[35m', number: '\x1b[33m' };
const MATCH = '\x1b[1;7m';
const RESET = '\x1b[0m';

// TEXT as lines with colours. MARKED holds positions to show as a pair.
export function coloured(text, language, marked = []) {
  const { spans } = scan(text, language);
  const lines = [''];
  let span = 0;
  for (let i = 0; i < text.length; i++) {
    while (span < spans.length && spans[span][1] <= i) span++;
    const inside = span < spans.length && spans[span][0] <= i ? spans[span] : null;
    const c = text[i];
    if (c === '\n') {
      if (inside) lines[lines.length - 1] += RESET;
      lines.push(inside ? COLOURS[inside[2]] : '');
      continue;
    }
    if (inside && (inside[0] === i)) lines[lines.length - 1] += COLOURS[inside[2]];
    lines[lines.length - 1] += marked.includes(i) ? `${MATCH}${c}${RESET}${inside ? COLOURS[inside[2]] : ''}` : c;
    if (inside && inside[1] === i + 1) lines[lines.length - 1] += RESET;
  }
  return lines;
}

export class Editor {
  // write(text) draws. columns() is the terminal's width. submit(text)
  // takes a finished entry. HISTORY is an array that the editor adds
  // to, and saved() is called after each addition.
  constructor({ write, columns, submit, language = 'egcl', history = [], saved = () => {} }) {
    Object.assign(this, { write, columns, submit, language, history, saved });
    this.active = false;
    this.killed = '';
  }

  begin(prompt) {
    this.prompt = prompt;
    this.text = '';
    this.cursor = 0;
    this.row = 0;
    this.place = this.history.length;
    this.draft = '';
    this.search = null;
    this.active = true;
    this.draw();
  }

  // Take the editing lines off the screen, for output to go there.
  hide() {
    this.write(`${this.row ? `\x1b[${this.row}A` : ''}\r\x1b[J`);
    this.row = 0;
  }

  // Draw again after hide(), below whatever was written meanwhile.
  show(prompt) {
    this.prompt = prompt;
    this.draw();
  }

  // The terminal changed width, so the rows drawn before are unknown.
  resized() {
    if (!this.active) return;
    this.write('\r\n');
    this.row = 0;
    this.draw();
  }

  draw(final = false) {
    const columns = Math.max(8, this.columns());
    const prefix = this.search
      ? `(reverse-i-search)\`${this.search.query}': `
      : this.prompt;
    const pad = ' '.repeat(prefix.length);
    const marked = [];
    if (!final && !this.search) {
      const { pairs } = scan(this.text, this.language);
      // The bracket just typed, or the one under the cursor.
      for (const at of [this.cursor - 1, this.cursor]) {
        if (pairs.has(at)) { marked.push(pairs.get(at)); break; }
      }
    }
    const lines = coloured(this.text, this.language, marked);
    const plain = this.text.split('\n');
    let out = `\x1b[?25l${this.row ? `\x1b[${this.row}A` : ''}\r\x1b[J`;
    let rows = 0, target = 0, column = 0;
    const before = this.text.slice(0, this.cursor).split('\n');
    plain.forEach((line, index) => {
      const width = prefix.length + line.length;
      if (index) out += '\r\n';
      out += (index ? pad : `\x1b[1m${prefix}\x1b[0m`) + lines[index];
      // A full row leaves the cursor on it. A space moves it on.
      if (width % columns === 0) out += ' \b\x1b[K';
      if (index === before.length - 1) {
        const offset = prefix.length + before.at(-1).length;
        target = rows + Math.floor(offset / columns);
        column = offset % columns;
      }
      rows += Math.floor(width / columns) + 1;
    });
    if (final) {
      out += '\r\n\x1b[?25h';
      this.row = 0;
    } else {
      const up = rows - 1 - target;
      out += `${up ? `\x1b[${up}A` : ''}\x1b[${column + 1}G\x1b[?25h`;
      this.row = target;
    }
    this.write(out);
  }

  insert(text) {
    this.text = this.text.slice(0, this.cursor) + text + this.text.slice(this.cursor);
    this.cursor += text.length;
  }

  remove(from, to) {
    if (from >= to) return '';
    const gone = this.text.slice(from, to);
    this.text = this.text.slice(0, from) + this.text.slice(to);
    this.cursor = from;
    return gone;
  }

  lineStart(at = this.cursor) { return this.text.lastIndexOf('\n', at - 1) + 1; }
  lineEnd(at = this.cursor) {
    const end = this.text.indexOf('\n', at);
    return end < 0 ? this.text.length : end;
  }
  wordBack() {
    let at = this.cursor;
    while (at > 0 && !/[\w*+!?<>=/.:-]/.test(this.text[at - 1])) at--;
    while (at > 0 && /[\w*+!?<>=/.:-]/.test(this.text[at - 1])) at--;
    return at;
  }
  wordForward() {
    let at = this.cursor;
    const n = this.text.length;
    while (at < n && !/[\w*+!?<>=/.:-]/.test(this.text[at])) at++;
    while (at < n && /[\w*+!?<>=/.:-]/.test(this.text[at])) at++;
    return at;
  }

  newline() {
    const column = indentation(this.text.slice(0, this.cursor), this.language);
    // Do not leave the old line's trailing blanks behind.
    let from = this.cursor;
    while (from > this.lineStart() && this.text[from - 1] === ' ') from--;
    this.remove(from, this.cursor);
    this.insert(`\n${' '.repeat(column)}`);
  }

  reindent() {
    const start = this.lineStart();
    let end = start;
    while (this.text[end] === ' ') end++;
    const column = indentation(this.text.slice(0, start), this.language);
    const offset = Math.max(0, this.cursor - end);
    this.text = this.text.slice(0, start) + ' '.repeat(column) + this.text.slice(end);
    this.cursor = start + column + offset;
  }

  recall(place) {
    if (place < 0 || place > this.history.length) return;
    if (this.place === this.history.length) this.draft = this.text;
    this.place = place;
    this.text = place === this.history.length ? this.draft : this.history[place];
    this.cursor = this.text.length;
  }

  vertical(step) {
    const start = this.lineStart();
    const column = this.cursor - start;
    if (step < 0) {
      if (start === 0) return this.recall(this.place - 1);
      const previous = this.lineStart(start - 1);
      this.cursor = Math.min(previous + column, start - 1);
    } else {
      const end = this.lineEnd();
      if (end === this.text.length) return this.recall(this.place + 1);
      this.cursor = Math.min(end + 1 + column, this.lineEnd(end + 1));
    }
  }

  // Send the entry as it is, complete or not.
  enter() {
    // A pasted entry often ends with a line break of its own.
    const text = this.text.replace(/\n+$/, '');
    this.text = text;
    this.cursor = text.length;
    this.search = null;
    this.draw(true);
    this.active = false;
    if (text.trim() && text !== this.history.at(-1)) {
      this.history.push(text);
      this.history.splice(0, this.history.length - 500);
      this.saved();
    }
    this.submit(text);
  }

  cancel() {
    this.cursor = this.text.length;
    this.search = null;
    this.draw(true);
    this.begin(this.prompt);
  }

  find(from) {
    const { query } = this.search;
    for (let at = Math.min(from, this.history.length - 1); at >= 0; at--) {
      if (this.history[at].includes(query)) {
        this.search.at = at;
        this.text = this.history[at];
        this.cursor = this.text.length;
        return;
      }
    }
  }

  // One key in a history search. True if the key was used up.
  searching(key) {
    if (key === '\x12') {
      this.find(this.search.at - 1);
    } else if (key === '\x7f') {
      this.search.query = this.search.query.slice(0, -1);
      this.find(this.history.length - 1);
    } else if (key === '\x07' || key === '\x1b') {
      this.text = this.search.before;
      this.cursor = this.text.length;
      this.search = null;
    } else if (key.length === 1 && key >= ' ') {
      this.search.query += key;
      this.find(this.search.at);
    } else {
      // Any other key keeps what was found and then acts as usual.
      this.search = null;
      this.place = this.history.length;
      return key === '\r' ? true : false;
    }
    return true;
  }

  // What the terminal sent: keys, or pasted text.
  data(data) {
    if (!this.active) return;
    const keys = [];
    for (let i = 0; i < data.length;) {
      const sequence = /^\x1b(?:\[[0-9;]*[A-Za-z~]|O[A-Za-z]|[\s\S])/.exec(data.slice(i))?.[0];
      if (sequence) { keys.push(sequence); i += sequence.length; continue; }
      // A run of plain text is one insertion.
      let end = i;
      while (end < data.length && (data[end] >= ' ' && data[end] !== '\x7f')) end++;
      if (end > i) { keys.push(data.slice(i, end)); i = end; } else keys.push(data[i++]);
    }
    const pasted = keys.length > 1;
    for (const key of keys) {
      if (!this.active) return;
      if (this.search && this.searching(key)) continue;
      this.key(key, pasted);
    }
    if (this.active) this.draw();
  }

  key(key, pasted) {
    const { text, cursor } = this;
    switch (key) {
      case '\r':
        if (pasted || scan(text, this.language).unfinished) {
          if (pasted) this.insert('\n'); else this.newline();
        } else {
          this.enter();
        }
        break;
      case '\n': case '\x1b\r': this.newline(); break;
      case '\t': if (pasted) this.insert('  '); else this.reindent(); break;
      case '\x7f': case '\b': this.remove(cursor - 1, cursor); break;
      case '\x1b[3~': case '\x04': this.remove(cursor, cursor + 1); break;
      case '\x1b[D': case '\x02': this.cursor = Math.max(0, cursor - 1); break;
      case '\x1b[C': case '\x06': this.cursor = Math.min(text.length, cursor + 1); break;
      case '\x1b[A': this.vertical(-1); break;
      case '\x1b[B': this.vertical(1); break;
      case '\x10': this.recall(this.place - 1); break;
      case '\x0e': this.recall(this.place + 1); break;
      case '\x1b[H': case '\x1bOH': case '\x1b[1~': case '\x01': this.cursor = this.lineStart(); break;
      case '\x1b[F': case '\x1bOF': case '\x1b[4~': case '\x05': this.cursor = this.lineEnd(); break;
      case '\x1b[1;5D': case '\x1b[1;3D': case '\x1bb': this.cursor = this.wordBack(); break;
      case '\x1b[1;5C': case '\x1b[1;3C': case '\x1bf': this.cursor = this.wordForward(); break;
      case '\x0b': this.killed = this.remove(cursor, this.lineEnd() === cursor ? cursor + 1 : this.lineEnd()) || this.killed; break;
      case '\x15': this.killed = this.remove(this.lineStart(), cursor) || this.killed; break;
      case '\x17': case '\x1b\x7f': this.killed = this.remove(this.wordBack(), cursor) || this.killed; break;
      case '\x1bd': this.killed = this.remove(cursor, this.wordForward()) || this.killed; break;
      case '\x19': this.insert(this.killed); break;
      case '\x12':
        this.search = { query: '', at: this.history.length, before: text };
        break;
      case '\x03': this.cancel(); break;
      case '\x0c': this.write('\x1b[2J\x1b[H'); this.row = 0; break;
      default:
        if (key[0] >= ' ' && key[0] !== '\x7f' && key[0] !== '\x1b') this.insert(key);
    }
  }
}
