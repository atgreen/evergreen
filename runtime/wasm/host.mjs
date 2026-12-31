// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// The "egcl" imports that the runtime needs from JavaScript, in Node or in
// a browser worker. EXPORTS returns the instance's exports, which do not
// exist yet when the imports are made. SYSTEM has the files, streams and
// arguments (node.mjs). runtime/src/code/wasm.rs, time.rs and host.rs
// declare the functions.
import { javascript } from './javascript.mjs';

const errors = {
  ENOENT: -1, EEXIST: -2, ENOTDIR: -3, EISDIR: -4, EACCES: -5, EPERM: -5,
  ENOTEMPTY: -6, EINVAL: -7, ENOSYS: -8,
};
export const changes = ['unlink', 'rmdir', 'mkdir', 'rename', 'chdir'];
export const queries = [
  'realpath', 'entries', 'cwd', 'arguments', 'environment', 'executable', 'temporary',
];

export class Exit extends Error {
  constructor(status) {
    super(`exit ${status}`);
    this.status = status;
  }
}

// Pages of 64 KiB. runtime/build.rs sets the same initial size.
const INITIAL = 256n;
// Firefox moves a memory without a maximum when it grows, which touches all
// of the address space that the runtime only reserves. V8 and Firefox allow
// 16 GiB, and WebKit 4 GiB.
let maximum = 262144n;
function linearMemory() {
  try {
    return new WebAssembly.Memory({ address: 'i64', initial: INITIAL, maximum });
  } catch {
    maximum = 65536n;
    return new WebAssembly.Memory({ address: 'i64', initial: INITIAL, maximum });
  }
}

// All that an instance of the runtime imports. FUNCTIONS is what
// runtimeImports returns.
export const imports = (functions) => ({ env: { memory: linearMemory() }, egcl: functions });

// Typed arrays by the scalar codes of runtime/src/code/ffi.rs.
const elements = {
  1: Uint8Array, 17: Int8Array, 2: Uint16Array, 18: Int16Array, 4: Uint32Array, 20: Int32Array,
  8: BigUint64Array, 24: BigInt64Array, 36: Float32Array, 40: Float64Array,
};

// Octets of Lisp stack for each segment of recursion. V8's unoptimized
// frames take up to ten times the space of small Lisp frames, and its usual
// stack is 1 MiB.
const usualLispStack = 64 << 10;

export function runtimeImports(exports, system, lispStack = usualLispStack) {
  // SYSTEM.interrupt is a shared word that is not zero while the user wants
  // to interrupt Lisp.
  const shared = typeof SharedArrayBuffer === 'function';
  const wait = system?.interrupt
    ?? new Int32Array(new (shared ? SharedArrayBuffer : ArrayBuffer)(4));
  // Memory may have grown and detached its last buffer.
  const octets = (p, n) => new Uint8Array(exports().memory.buffer, Number(p), Number(n));
  const text = (p, n) => new TextDecoder().decode(octets(p, n).slice());
  const attempt = (f) => (...args) => {
    try {
      return BigInt(f(...args) ?? 0);
    } catch (error) {
      if (!(error.code in errors)) console.error(`egcl: ${error.stack}`);
      return BigInt(errors[error.code] ?? -99);
    }
  };
  const status = (out, words) => {
    const view = new BigInt64Array(exports().memory.buffer, Number(out), 3);
    words.forEach((word, i) => { view[i] = BigInt(Math.floor(word)); });
  };
  const files = system && {
    path_open: attempt((p, n, flags) => system.open(text(p, n), flags)),
    path_stat: attempt((p, n, follow, out) => status(out, system.stat(text(p, n), follow !== 0))),
    path_change: attempt((kind, p, n, to, m) => system[changes[kind]](text(p, n), text(to, m))),
    path_query: attempt((kind, p, n, out, capacity) => {
      // A list has a NUL after each item.
      const answer = system[queries[kind]](text(p, n));
      const bytes = new TextEncoder().encode(
        Array.isArray(answer) ? answer.map((s) => `${s}\0`).join('') : answer);
      if (bytes.length <= Number(capacity)) octets(out, bytes.length).set(bytes);
      return bytes.length;
    }),
    fd_stat: attempt((fd, out) => status(out, system.fstat(Number(fd)))),
    // A stream has position -1.
    fd_read: attempt((fd, p, n, at) => system.read(Number(fd), octets(p, n), Number(at))),
    fd_write: attempt((fd, p, n, at) => system.write(Number(fd), octets(p, n), Number(at))),
    fd_truncate: attempt((fd, length) => system.truncate(Number(fd), Number(length))),
    fd_close: attempt((fd) => system.close(Number(fd))),
    exit: (code) => { throw new Exit(code); },
  };
  // The answer waits here until the runtime has room for it.
  const run = javascript((id) => exports().egcl_enter_javascript(BigInt(id)) !== 0);
  let answer;
  return {
    ...files,
    javascript: (p, n) => {
      answer = new TextEncoder().encode(run(text(p, n)));
      return BigInt(answer.length);
    },
    javascript_elements: (p, count, code) => {
      const Elements = elements[code];
      const view = new Elements(exports().memory.buffer, Number(p), Number(count));
      return BigInt(run.keep(view.slice()));
    },
    javascript_replace: (p, count, code, id) => {
      const Elements = elements[code];
      const array = run.object(Number(id));
      if (!(array instanceof Elements) || array.length > Number(count)) return -1n;
      new Elements(exports().memory.buffer, Number(p), array.length).set(array);
      return BigInt(array.length);
    },
    javascript_answer: (out) => { octets(out, answer.length).set(answer); },
    now: () => performance.now(),
    unix_time: () => Date.now(),
    local_offset_minutes: (unix) => {
      const date = new Date(unix * 1000);
      if (Number.isNaN(date.getTime())) return NaN;
      const offset = (month) => -new Date(date.getFullYear(), month, 1).getTimezoneOffset();
      const minutes = -date.getTimezoneOffset();
      // A quarter marks daylight saving time.
      return minutes + (minutes > Math.min(offset(0), offset(6)) ? 0.25 : 0);
    },
    lisp_stack: () => BigInt(lispStack),
    memory_limit: () => maximum << 16n,
    interrupted: (take) => (take ? Atomics.exchange(wait, 0, 0) : Atomics.load(wait, 0)),
    sleep: (ms) => {
      // Atomics.wait needs shared memory, which pages may not have.
      if (shared) {
        Atomics.wait(wait, 0, 0, ms);
      } else {
        for (const end = performance.now() + ms; performance.now() < end;) ;
      }
    },
    random: (p, n) => {
      const out = new Uint8Array(exports().memory.buffer, Number(p), Number(n));
      for (let i = 0; i < out.length; i += 65536) crypto.getRandomValues(out.subarray(i, i + 65536));
      return 1;
    },
    install: (p, n, count, base) => {
      const { memory, __indirect_function_table: table } = exports();
      const bytes = new Uint8Array(memory.buffer, Number(p), Number(n)).slice();
      try {
        const first = table.grow(count);
        const global = (value) => new WebAssembly.Global({ value: 'i64' }, value);
        new WebAssembly.Instance(new WebAssembly.Module(bytes), {
          egcl: { memory, table, window: global(base), first: global(first) },
        });
        return first;
      } catch (error) {
        console.error(`egcl: cannot install ${count} functions: ${error.message}`);
        return 0n;
      }
    },
  };
}

// The runtime's module in an executable file. A saved image follows it,
// and ends with the image's offset and a mark (application_footer).
export function moduleBytes(file) {
  const end = file.length - 16;
  if (end < 0) return file;
  const mark = new TextDecoder('latin1').decode(file.subarray(end + 8));
  if (mark !== 'EGCLAPP1' && mark !== 'EGCLREP1' && mark !== 'EGCLLNG1') return file;
  const view = new DataView(file.buffer, file.byteOffset + end, 8);
  return file.subarray(0, Number(view.getBigUint64(0, true)));
}
