# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Embedded CPython side of EGCL's PY interface.

Lisp calls request() with a writable memoryview over one of its nonmoving
buffers. Values use the host's byte order. The buffer starts with its
capacity as a u32, then the request: u8 operation, u32 field count, fields.
A field is a u8 tag and its payload:
  N None or false, T true                       no payload
  I integer, H object handle                    i64
  D float                                       f64
  S string, B integer as decimal text, O bytes  u32 length and bytes
  K keyword argument                            name field, value field
request() writes the reply length as an i64 at offset 0 and the reply after
it: one field, or E with a u32 length and UTF-8 "kind\\ntext\\ntraceback".
A reply that does not fit is kept, its length is written negated, and a TAKE
request copies it into a larger buffer.
"""
import __main__
import importlib
import itertools
import struct
import sys
import traceback

EXEC, IMPORT, RESOLVE, CALL, METHOD, GET, SET, STR, TYPEP, RELEASE, TAKE, PATH = range(1, 13)
U32, I64, F64 = struct.Struct("=I"), struct.Struct("=q"), struct.Struct("=d")
objects = {}
ids = itertools.count(1)
pending = None


class Keyword:
    __slots__ = ("name", "value")

    def __init__(self, name, value):
        self.name, self.value = name, value


# Dotted name -> (module name, attribute names). Finding the split means
# failed imports, each a search of sys.path, so remember it. Attributes are
# still read on every call, so redefinitions take effect.
splits = {}


def split(name):
    path = name.split(".")
    for end in range(len(path), 0, -1):
        module = ".".join(path[:end])
        try:
            importlib.import_module(module)
        except ModuleNotFoundError as exc:
            if exc.name != module and not module.startswith(exc.name + "."):
                raise
            if end == 1:
                raise
            continue
        return module, path[end:]


def resolve(name):
    if not isinstance(name, str):
        return name
    if name not in splits:
        splits[name] = split(name)
    module, attrs = splits[name]
    value = sys.modules.get(module) or importlib.import_module(module)
    for attr in attrs:
        value = getattr(value, attr)
    return value


def read(view, at):
    tag = view[at]
    at += 1
    if tag == ord("N"):
        return None, at
    if tag == ord("T"):
        return True, at
    if tag in b"IH":
        (n,) = I64.unpack_from(view, at)
        return (n if tag == ord("I") else objects[n]), at + 8
    if tag == ord("D"):
        return F64.unpack_from(view, at)[0], at + 8
    if tag == ord("K"):
        name, at = read(view, at)
        value, at = read(view, at)
        return Keyword(name, value), at
    (n,) = U32.unpack_from(view, at)
    data = bytes(view[at + 4:at + 4 + n])
    at += 4 + n
    if tag == ord("S"):
        return data.decode("utf-8"), at
    if tag == ord("B"):
        return int(data), at
    if tag == ord("O"):
        return data, at
    raise ValueError("Invalid Python argument tag %r" % chr(tag))


def handle(value):
    key = next(ids)
    objects[key] = value
    return b"H" + I64.pack(key)


def encode(value):
    if value is None or value is False:
        return b"N"
    if value is True:
        return b"T"
    if type(value) is int:
        if -(2**63) <= value < 2**63:
            return b"I" + I64.pack(value)
        text = str(value).encode()
        return b"B" + U32.pack(len(text)) + text
    if type(value) is float and float("-inf") < value < float("inf"):
        return b"D" + F64.pack(value)
    if type(value) is str:
        try:
            data = value.encode("utf-8")
        except UnicodeEncodeError:
            return handle(value)
        return b"S" + U32.pack(len(data)) + data
    if type(value) is bytes:
        return b"O" + U32.pack(len(value)) + value
    return handle(value)


def failure(exc):
    text = (type(exc).__name__ + "\n" + str(exc) + "\n" + traceback.format_exc())
    data = text.encode("utf-8", "replace")
    return b"E" + U32.pack(len(data)) + data


def call(function, args):
    positional = [a for a in args if not isinstance(a, Keyword)]
    keywords = {a.name: a.value for a in args if isinstance(a, Keyword)}
    return function(*positional, **keywords)


def perform(op, args):
    if op == RELEASE:
        del objects[args[0]]
        return None
    if op == EXEC:
        exec(args[0], vars(__main__))
        return None
    if op == CALL:
        return call(resolve(args[0]), args[1:])
    if op == METHOD:
        return call(getattr(args[0], args[1]), args[2:])
    if op == TYPEP:
        return isinstance(args[0], resolve(args[1]))
    if op == PATH:
        sys.path[:] = args
        return None
    if op == IMPORT:
        return importlib.import_module(args[0])
    if op == RESOLVE:
        return resolve(args[0])
    if op == GET:
        return getattr(args[0], args[1])
    if op == SET:
        setattr(*args)
        return None
    if op == STR:
        return str(args[0])
    raise ValueError("Invalid Python bridge operation %d" % op)


def request(view):
    global pending
    capacity = U32.unpack_from(view, 0)[0]
    op = view[4]
    if op == TAKE:
        reply, pending = pending or b"", None
    else:
        try:
            (count,) = U32.unpack_from(view, 5)
            at, args = 9, []
            for _ in range(count):
                # Release names the handle itself, which may already be gone.
                if op == RELEASE:
                    args.append(I64.unpack_from(view, at + 1)[0])
                    at += 9
                    continue
                value, at = read(view, at)
                args.append(value)
            reply = encode(perform(op, args))
        except BaseException as exc:
            reply = failure(exc)
    if 8 + len(reply) > capacity:
        pending = reply
        I64.pack_into(view, 0, -(8 + len(reply)))
        return None
    I64.pack_into(view, 0, len(reply))
    view[8:8 + len(reply)] = reply
    return None
