# CPython 3.14's own _struct extension module, loaded unchanged.
import _struct
try:
    import evergreen
    collect = evergreen.collect_garbage
except ImportError:
    import gc
    collect = gc.collect

for fmt, values in (("b", (-5,)), ("B", (250,)), ("h", (-1234,)), ("H", (65000,)), ("i", (-123456,)),
                    ("I", (4000000000,)), ("q", (-2 ** 62,)), ("Q", (2 ** 64 - 1,)), ("d", (1.5,)),
                    ("f", (0.25,)), ("e", (2.5,)), ("5s", (b"hello",)), ("3p", (b"ab",)), ("?", (True,)),
                    ("<hid", (1, 2, 3.5)), (">hq5sx?", (-2, 2 ** 40, b"bytes", False)), ("!2I", (1, 2)),
                    ("=bhiq", (1, 2, 3, 4)), ("@n", (-7,)), ("<3s3s", (b"abc", b"de")), ("c", (b"z",))):
    packed = _struct.pack(fmt, *values)
    print(fmt, _struct.calcsize(fmt), packed.hex(), _struct.unpack(fmt, packed))
collect()

s = _struct.Struct("<ihd")
print(type(s).__name__, s.format, s.size, isinstance(s, _struct.Struct))
data = s.pack(7, -3, 2.25)
print(data.hex(), s.unpack(data), s.unpack_from(b"\x00\x00" + data, 2))
collect()
print(s.unpack(data), [t for t in s.iter_unpack(data + s.pack(1, 2, 3.0))], repr(s).startswith("Struct("))
print(_struct.unpack_from("<h", b"\x01\x02\x03\x04", 2), list(_struct.iter_unpack("<H", b"\x01\x00\x02\x00\x03\x00")))

# Errors are struct.error, which the module defines, and builtin ones.
for attempt in (lambda: _struct.pack("h", 70000), lambda: _struct.pack("i", "text"), lambda: _struct.unpack("i", b"\x00"),
                lambda: _struct.pack("ii", 1), lambda: _struct.calcsize("!!"), lambda: _struct.Struct(3),
                lambda: _struct.pack("B", -1), lambda: _struct.pack("d", "x"), lambda: _struct.pack("q", 2 ** 70)):
    try:
        print(attempt())
    except _struct.error as e:
        print("struct.error", e)
    except TypeError as e:
        print("TypeError", e)
print(_struct.error.__name__, issubclass(_struct.error, Exception), _struct.pack(">q", -1) == b"\xff" * 8)
