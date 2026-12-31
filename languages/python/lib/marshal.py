# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""marshal for egpy. The format exists to store CPython bytecode, which
egpy does not have, so nothing can be written or read."""

version = 5


def dumps(value, version=version, /, *, allow_code=True):
    raise ValueError("unmarshallable object: egpy has no marshal format")


def loads(data, /, *, allow_code=True):
    raise ValueError("bad marshal data: egpy has no marshal format")


def dump(value, file, version=version, /, *, allow_code=True):
    file.write(dumps(value, version))


def load(file, /, *, allow_code=True):
    return loads(file.read())
