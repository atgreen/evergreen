// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// The runtime's files in memory, for a browser. It has the same interface
// as nodeSystem in ../node.mjs. Every path is absolute and has no links.
const FILE = 0, DIRECTORY = 1, TERMINAL = 3;
const READ = 1, WRITE = 2, APPEND = 4, CREATE = 8, CREATE_NEW = 16, TRUNCATE = 32;

const fail = (code) => { throw Object.assign(new Error(code), { code }); };

// STREAMS has read(out) for standard input and write(fd, data) for the
// other two. SAVED maps the paths of earlier files to their octets.
// CHANGED(path, octets or null) hears of each file written or removed.
export function memorySystem({ executable, args = [], environment = {}, home, streams, saved, changed = () => {} }) {
  const directory = () => ({ kind: DIRECTORY, entries: new Map(), time: Date.now() });
  const root = directory();
  const open = new Map();
  let next = 3;
  let current = home;

  const parts = (path) => {
    if (path === '') fail('ENOENT');
    const out = [];
    for (const part of (path.startsWith('/') ? path : `${current}/${path}`).split('/')) {
      if (part === '..') out.pop();
      else if (part !== '' && part !== '.') out.push(part);
    }
    return out;
  };
  const absolute = (path) => `/${parts(path).join('/')}`;
  const find = (path) => {
    let node = root;
    for (const part of parts(path)) {
      if (node.kind !== DIRECTORY) fail('ENOTDIR');
      node = node.entries.get(part) ?? fail('ENOENT');
    }
    // Only a directory's name may end with a slash.
    if (path.endsWith('/') && node.kind !== DIRECTORY) fail('ENOTDIR');
    return node;
  };
  const place = (path) => {
    const all = parts(path);
    const name = all.pop() ?? fail('EEXIST');
    const parent = find(`/${all.join('/')}`);
    if (parent.kind !== DIRECTORY) fail('ENOTDIR');
    return [parent, name];
  };
  const add = (path, data) => {
    let node = root;
    const all = parts(path);
    const name = all.pop();
    for (const part of all) {
      if (!node.entries.has(part)) node.entries.set(part, directory());
      node = node.entries.get(part);
    }
    if (data) node.entries.set(name, { kind: FILE, data, size: data.length, time: Date.now() });
    else if (!node.entries.has(name)) node.entries.set(name, directory());
  };
  add(home);
  add('/tmp');
  add(executable.path, executable.data);
  for (const [path, data] of saved ?? []) add(path, data);

  const words = (node) => [node.kind, node.size ?? 0, node.time];
  const handle = (fd) => open.get(fd) ?? fail('EINVAL');
  // Report every file at or below PATH, which is NODE or was.
  const report = (path, node, gone) => {
    if (node.kind === DIRECTORY) {
      for (const [name, child] of node.entries) report(`${path}/${name}`, child, gone);
    } else {
      changed(path, gone ? null : node.data.slice(0, node.size));
    }
  };
  const resize = (node, size) => {
    if (size > node.data.length) {
      const data = new Uint8Array(Math.max(size, 2 * node.data.length));
      data.set(node.data.subarray(0, node.size));
      node.data = data;
    } else if (size < node.size) {
      node.data.fill(0, size, node.size);
    }
    node.size = size;
  };

  return {
    open(path, flags) {
      const [parent, name] = place(path);
      let node = parent.entries.get(name);
      if (node && flags & CREATE_NEW) fail('EEXIST');
      if (!node) {
        if (!(flags & (CREATE | CREATE_NEW))) fail('ENOENT');
        node = { kind: FILE, data: new Uint8Array(0), size: 0, time: Date.now() };
        parent.entries.set(name, node);
        parent.time = node.time;
      }
      if (node.kind === DIRECTORY && flags & (WRITE | APPEND)) fail('EISDIR');
      const dirty = (flags & TRUNCATE) !== 0;
      if (dirty) resize(node, 0);
      open.set(next, { node, path: absolute(path), flags, at: 0, dirty });
      return next++;
    },
    stat: (path) => words(find(path)),
    fstat: (fd) => (fd < 3 ? [TERMINAL, 0, 0] : words(handle(fd).node)),
    read(fd, out, position) {
      if (fd < 3) return streams.read(out);
      const file = handle(fd);
      if (file.node.kind === DIRECTORY) fail('EISDIR');
      if (!(file.flags & READ)) fail('EACCES');
      const at = position < 0 ? file.at : position;
      const part = file.node.data.subarray(Math.min(at, file.node.size), Math.min(at + out.length, file.node.size));
      out.set(part);
      if (position < 0) file.at += part.length;
      return part.length;
    },
    write(fd, data, position) {
      if (fd < 3) return streams.write(fd, data.slice());
      const file = handle(fd);
      if (!(file.flags & (WRITE | APPEND))) fail('EACCES');
      const { node } = file;
      const at = position >= 0 ? position : file.flags & APPEND ? node.size : file.at;
      if (at + data.length > node.size) resize(node, at + data.length);
      node.data.set(data, at);
      if (position < 0) file.at = at + data.length;
      node.time = Date.now();
      file.dirty = true;
      return data.length;
    },
    truncate(fd, length) {
      const file = handle(fd);
      resize(file.node, length);
      file.dirty = true;
    },
    close(fd) {
      if (fd < 3) return;
      const file = handle(fd);
      open.delete(fd);
      // A file may have moved or gone since it was opened.
      if (file.dirty) {
        try {
          if (find(file.path) === file.node) report(file.path, file.node);
        } catch { /* it has gone */ }
      }
    },
    unlink(path) {
      const [parent, name] = place(path);
      const node = parent.entries.get(name) ?? fail('ENOENT');
      if (node.kind === DIRECTORY) fail('EISDIR');
      parent.entries.delete(name);
      report(absolute(path), node, true);
    },
    rmdir(path) {
      const [parent, name] = place(path);
      const node = parent.entries.get(name) ?? fail('ENOENT');
      if (node.kind !== DIRECTORY) fail('ENOTDIR');
      if (node.entries.size) fail('ENOTEMPTY');
      parent.entries.delete(name);
    },
    mkdir(path) {
      const [parent, name] = place(path);
      if (parent.entries.has(name)) fail('EEXIST');
      parent.entries.set(name, directory());
    },
    rename(path, to) {
      const [parent, name] = place(path);
      const node = parent.entries.get(name) ?? fail('ENOENT');
      const [target, called] = place(to);
      if (`${absolute(to)}/`.startsWith(`${absolute(path)}/`)) {
        if (absolute(to) === absolute(path)) return;
        fail('EINVAL');
      }
      const old = target.entries.get(called);
      if (old) {
        if (old.kind === DIRECTORY && node.kind !== DIRECTORY) fail('EISDIR');
        if (old.kind !== DIRECTORY && node.kind === DIRECTORY) fail('ENOTDIR');
        if (old.kind === DIRECTORY && old.entries.size) fail('ENOTEMPTY');
      }
      parent.entries.delete(name);
      target.entries.set(called, node);
      report(absolute(path), node, true);
      report(absolute(to), node);
    },
    chdir(path) {
      if (find(path).kind !== DIRECTORY) fail('ENOTDIR');
      current = absolute(path);
    },
    realpath: (path) => { find(path); return absolute(path); },
    entries(path) {
      const node = find(path);
      if (node.kind !== DIRECTORY) fail('ENOTDIR');
      return [...node.entries.keys()];
    },
    cwd: () => current,
    arguments: () => [executable.path.split('/').at(-1), ...args],
    environment: () => Object.entries(environment).map(([k, v]) => `${k}=${v}`),
    executable: () => executable.path,
    temporary: () => '/tmp',
  };
}
