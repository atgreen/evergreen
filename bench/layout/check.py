# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Assemble both candidates, check hot-path sizes and verify representative inputs."""
from pathlib import Path
import ctypes as c
import subprocess
import tempfile

with tempfile.TemporaryDirectory() as tmp:
    so = Path(tmp) / 'candidates.so'
    subprocess.run(['cc', '-shared', str(Path(__file__).with_name('candidates.S')), '-o', so], check=True)
    lib = c.CDLL(str(so))
    sizes = {name: int(size,16) for addr,size,kind,name in
             (line.split() for line in subprocess.check_output(['nm','-DS','--defined-only',so],text=True).splitlines())}
    def body(a,b):
        storage = (c.c_uint64 * 4)()
        addr = (c.addressof(storage)+15) & ~15
        words = (c.c_uint64 * 2).from_address(addr)
        words[0], words[1] = a,b
        return storage,addr,words
    cons, base, _ = body(84,0)
    nil, addr, words = body(0,0)
    words[0] = words[1] = addr+1
    callback = c.CFUNCTYPE(c.c_uint64)(lambda: 64)
    func, f, _ = body(42,c.cast(callback,c.c_void_p).value)
    for op in ('car','checked','endp','invoke','slot'):
        for bits in (8,16):
            name = op+str(bits)
            fun = getattr(lib,name)
            fun.argtypes = [c.c_uint64,c.c_uint64]
            fun.restype = c.c_uint8 if op == 'endp' else c.c_uint64
            empty = addr + (3 if bits == 8 else 1)
            if op in ('car','checked'):
                assert fun(base+1,empty)==84 and fun(empty,empty)==empty
            elif op=='endp':
                assert fun(base+1,empty)==0 and fun(empty,empty)==1
            elif op=='invoke':
                assert fun(f+3,empty)==64
            else:
                item, ptr, _ = body(123<<16 if bits==8 else 123, 86)
                assert fun(ptr+(3 if bits==8 else 5),empty)==86
        print(op, sizes[op+'8'], sizes[op+'16'])
