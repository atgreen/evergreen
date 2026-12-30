// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// The runtime's files, streams, arguments and environment, from Node.
import fs from 'node:fs';
import os from 'node:os';
import { resolve } from 'node:path';
import tty from 'node:tty';

const kind = (s) => (s.isDirectory() ? 1 : s.isSymbolicLink() ? 2 : s.isFile() ? 0 : 4);
const words = (s) => [kind(s), s.size, s.mtimeMs];
const { constants: c } = fs;

// EXECUTABLE is the file that holds the runtime, with any saved image.
// The current directory is kept here, because a worker cannot change the
// process's.
export function nodeSystem(executable, args) {
  let directory = process.cwd();
  const at = (path) => {
    if (path === '') throw Object.assign(new Error('empty path'), { code: 'ENOENT' });
    // Keep a final slash, which only a directory's name may have.
    return resolve(directory, path) + (path.endsWith('/') && resolve(directory, path) !== '/' ? '/' : '');
  };
  return {
    open(path, flags) {
      const has = (bit) => (flags & bit) !== 0;
      let mode = has(2) || has(4) ? (has(1) ? c.O_RDWR : c.O_WRONLY) : c.O_RDONLY;
      if (has(8)) mode |= c.O_CREAT;
      if (has(16)) mode |= c.O_CREAT | c.O_EXCL;
      if (has(32)) mode |= c.O_TRUNC;
      return fs.openSync(at(path), mode, 0o666);
    },
    stat: (path, follow) => words(follow ? fs.statSync(at(path)) : fs.lstatSync(at(path))),
    fstat: (fd) => (fd < 3 && tty.isatty(fd) ? [3, 0, 0] : words(fs.fstatSync(fd))),
    read(fd, out, position) {
      for (;;) {
        try {
          return fs.readSync(fd, out, 0, out.length, position < 0 ? null : position);
        } catch (error) {
          if (error.code === 'EOF') return 0;
          if (error.code !== 'EAGAIN') throw error;
          Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5);
        }
      }
    },
    write: (fd, data, position) => fs.writeSync(fd, data, 0, data.length, position < 0 ? null : position),
    truncate: (fd, length) => fs.ftruncateSync(fd, length),
    close: (fd) => fs.closeSync(fd),
    unlink: (path) => fs.unlinkSync(at(path)),
    rmdir: (path) => fs.rmdirSync(at(path)),
    mkdir: (path) => fs.mkdirSync(at(path)),
    rename: (path, to) => fs.renameSync(at(path), at(to)),
    chdir(path) {
      const next = fs.realpathSync(at(path));
      fs.readdirSync(next);
      directory = next;
    },
    realpath: (path) => fs.realpathSync(at(path)),
    entries: (path) => fs.readdirSync(at(path)),
    cwd: () => directory,
    arguments: () => [executable, ...args],
    environment: () => Object.entries(process.env).map(([k, v]) => `${k}=${v}`),
    executable: () => executable,
    temporary: () => os.tmpdir(),
  };
}
