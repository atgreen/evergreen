# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""The _io module for egpy: the classes of CPython's own _pyio.

_pyio is the Python implementation of io that ships with CPython. It
imports io for a few names and registers its classes with io's abstract
classes, while io imports this module. So _pyio is loaded here with a
stand-in for io in sys.modules, and the real io is put back afterwards."""
import abc
import sys


class UnsupportedOperation(OSError, ValueError):
    pass


class _Stand_in:
    """What _pyio reads from io while it loads."""
    __all__ = []
    SEEK_SET = 0
    SEEK_CUR = 1
    SEEK_END = 2
    Reader = None
    Writer = None
    UnsupportedOperation = UnsupportedOperation

    class IOBase(metaclass=abc.ABCMeta):
        pass

    class RawIOBase(IOBase):
        pass

    class BufferedIOBase(IOBase):
        pass

    class TextIOBase(IOBase):
        pass

    @staticmethod
    def open_code(path):
        return _pyio.open(path, "rb")


def _load():
    missing = object()
    real = sys.modules.get("io", missing)
    sys.modules["io"] = _Stand_in
    try:
        import _pyio
    finally:
        if real is missing:
            del sys.modules["io"]
        else:
            sys.modules["io"] = real
    return _pyio


_pyio = _load()
del _load

DEFAULT_BUFFER_SIZE = _pyio.DEFAULT_BUFFER_SIZE
BlockingIOError = BlockingIOError
open = _pyio.open
open_code = _pyio.open_code
text_encoding = _pyio.text_encoding
_IOBase = _pyio.IOBase
_RawIOBase = _pyio.RawIOBase
_BufferedIOBase = _pyio.BufferedIOBase
_TextIOBase = _pyio.TextIOBase
FileIO = _pyio.FileIO
BytesIO = _pyio.BytesIO
StringIO = _pyio.StringIO
BufferedReader = _pyio.BufferedReader
BufferedWriter = _pyio.BufferedWriter
BufferedRWPair = _pyio.BufferedRWPair
BufferedRandom = _pyio.BufferedRandom
IncrementalNewlineDecoder = _pyio.IncrementalNewlineDecoder
TextIOWrapper = _pyio.TextIOWrapper

# _pyio registered its classes with the stand-in. The real io registers
# FileIO and the rest itself, and its own IOBase classes derive from the
# ones above.
