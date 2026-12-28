// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// The host's half of EGCL-JS. lisp/javascript.lisp describes the format of
// the strings.
const float = new DataView(new ArrayBuffer(8));
const latin1 = (bytes) => {
  let text = '';
  for (let i = 0; i < bytes.length; i += 4096) {
    text += String.fromCharCode(...bytes.subarray(i, i + 4096));
  }
  return text;
};

// ENTER runs the Lisp function with a number, and says whether it returned.
export function javascript(enter) {
  const objects = new Map();    // number -> value
  const lisp = new Map();       // number of a wrapper -> number of its function
  const calls = [];             // calls of Lisp functions that are running
  let next = 0, fatal;

  // Lisp counts characters, which take two units beyond U+FFFF.
  const item = (kind, text = '') => {
    const pairs = text.match(/[\ud800-\udbff][\udc00-\udfff]/g)?.length ?? 0;
    return `${kind}${text.length - pairs}:${text}`;
  };
  const encode = (value) => {
    switch (typeof value) {
      case 'undefined': return item('u');
      case 'boolean': return item(value ? 't' : 'f');
      case 'string': return item('s', value.toWellFormed());
      case 'bigint': return item('i', `${value}`);
      case 'number':
        if (Number.isSafeInteger(value) && !Object.is(value, -0)) return item('i', `${value}`);
        float.setFloat64(0, value);
        return item('d', `${float.getBigUint64(0)}`);
      default:
        if (value === null) return item('z');
        objects.set(++next, value);
        return item('o', `${next}`);
    }
  };
  const decode = (text) => {
    const values = [];
    for (let at = 0; at < text.length;) {
      const colon = text.indexOf(':', at);
      const end = colon + 1 + Number(text.slice(at + 1, colon));
      const body = text.slice(colon + 1, end);
      values.push({
        s: () => body,
        i: () => (Number.isSafeInteger(Number(body)) ? Number(body) : BigInt(body)),
        d: () => { float.setBigUint64(0, BigInt(body)); return float.getFloat64(0); },
        o: () => objects.get(Number(body)),
        x: () => Uint8Array.from(body, (c) => c.charCodeAt(0)),
        t: () => true,
        f: () => false,
        z: () => null,
        u: () => undefined,
      }[text[at]]());
      at = end;
    }
    return values;
  };

  const operations = {
    eval: (code) => (0, eval)(code),
    call: (f, ...args) => f(...args),
    invoke: (object, name, ...args) => object[name](...args),
    new: (constructor, ...args) => new constructor(...args),
    get: (object, key) => object[key],
    set: (object, key, value) => { object[key] = value; },
    type: (value) => typeof value,
    string: (value) => String(value),
    function(id) {
      const wrapper = (...args) => {
        const call = { args };
        calls.push(call);
        try {
          if (!enter(id) && !('value' in call)) call.error ??= 'the Lisp function did not return';
        } catch (error) {
          // The program ended or the engine failed. JavaScript in between
          // must not hide that from the runtime.
          fatal = error;
          throw error;
        } finally {
          calls.pop();
        }
        if (call.error !== undefined) throw new Error(call.error);
        return call.value;
      };
      lisp.set(next + 1, id);
      return wrapper;
    },
    release(id) {
      const wrapped = lisp.get(id);
      objects.delete(id);
      lisp.delete(id);
      return wrapped;
    },
    return: (value) => { calls.at(-1).value = value; },
    fail: (text) => { calls.at(-1).error = text; },
  };

  const run = (request) => {
    try {
      const [name, ...args] = decode(request);
      if (name === 'arguments') return calls.at(-1).args.map(encode).join('');
      if (name === 'octets') {
        const [data] = args;
        const view = ArrayBuffer.isView(data)
          ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : new Uint8Array(data);
        return item('x', latin1(view));
      }
      const value = operations[name](...args);
      if (fatal) throw fatal;
      return encode(value);
    } catch (error) {
      if (fatal) throw fatal;
      let text;
      try { text = String(error); } catch { text = 'an exception that is not printable'; }
      return item('e', text.toWellFormed()) + encode(error);
    }
  };
  // The number of a new reference to an object.
  run.keep = (object) => {
    objects.set(++next, object);
    return next;
  };
  run.object = (number) => objects.get(number);
  return run;
}
