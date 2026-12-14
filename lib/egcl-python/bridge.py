# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Embedded CPython side of EGCL's synchronous PY interface."""
import __main__
import importlib
import itertools
import traceback

objects = {}
ids = itertools.count(1)


def resolve(name):
    if not isinstance(name, str):
        return name
    path = name.split(".")
    for end in range(len(path), 0, -1):
        module = ".".join(path[:end])
        try:
            value = importlib.import_module(module)
        except ModuleNotFoundError as exc:
            if exc.name != module and not module.startswith(exc.name + "."):
                raise
            if end == 1:
                raise
            continue
        for attr in path[end:]:
            value = getattr(value, attr)
        return value


def decode(field):
    tag, data = field[0], field[1:]
    if tag == "H":
        return objects[int(data)]
    if tag == "S":
        return data
    if tag == "I":
        return int(data)
    if tag == "D":
        return float(data.lower().replace("d", "e"))
    return {"N": None, "T": True}[tag]


def encode(value):
    if value is None or value is False:
        return "N"
    if value is True:
        return "T"
    if type(value) is int and -(2**62) <= value < 2**62:
        return "I" + str(value)
    if type(value) is float and float("-inf") < value < float("inf"):
        return "D" + format(value, ".17e").replace("e", "d")
    if type(value) is str and "\0" not in value:
        return "S" + value
    key = next(ids)
    objects[key] = value
    return "H" + str(key)


def request(op, *fields):
    try:
        if op == "release":
            del objects[int(fields[0][1:])]
            return "N"
        args = [decode(field) for field in fields]
        if op == "exec":
            exec(args[0], vars(__main__))
            return "N"
        if op == "call":
            return encode(resolve(args[0])(*args[1:]))
        if op == "method":
            return encode(getattr(*args[:2])(*args[2:]))
        if op == "typep":
            return encode(isinstance(args[0], resolve(args[1])))
        return encode({"resolve": resolve, "import": importlib.import_module,
                       "get": getattr, "set": setattr, "str": str}[op](*args))
    except BaseException as exc:
        return "E" + type(exc).__name__ + "\n" + str(exc) + "\n" + traceback.format_exc()
