# Smaller additions made for CPython's library: codecs, views, unions and details.
# Text encodings and their error handlers.
s = "héllo €"
for enc in ("utf-8", "utf-16", "utf-16-le", "utf-32-be", "latin-1", "ascii"):
    try:
        b = s.encode(enc)
        print(enc, b, b.decode(enc) == s)
    except UnicodeEncodeError as e:
        print(enc, type(e).__name__, e.encoding, e.start, e.end, e.reason, str(e))
print(s.encode("ascii", "ignore"), s.encode("ascii", "replace"), s.encode("ascii", errors="backslashreplace"), s.encode("ascii", "xmlcharrefreplace"), "é".encode("latin-1"))
print(b"caf\xc3\xa9".decode(), b"\xff\xfeh\x00".decode("utf-16"), b"ab\xffcd".decode("utf-8", "replace"), b"ab\xffcd".decode("ascii", errors="ignore"), str(b"\xe9", "latin-1"), bytes("é", "utf-8"), bytes("é", encoding="latin-1"))
for bad in (b"\xff", b"\xc3", b"\xe2\x82", b"\xc0\x80", b"\xed\xa0\x80"):
    try:
        bad.decode("utf-8")
    except UnicodeDecodeError as e:
        print(type(e).__name__, e.start, e.end, e.reason, "|", e)
try:
    "x".encode("no-such-codec")
except LookupError as e:
    print("LookupError", e)

# memoryview is a window, and a bytearray can be edited through it.
data = bytearray(b"0123456789")
view = memoryview(data)
part = view[2:6]
part[0] = 65
part[1:3] = b"BC"
print(data, bytes(part), len(part), part[-1], part.tobytes(), view[8:].tolist(), part.readonly, memoryview(b"ab").readonly, view.nbytes, part == b"ABC5")
part.release(); view.release()
del data[:2]
data[1:3] = b"xyz"
data.resize(6)
print(data, data.hex(), bytes.fromhex("41 42"), b"a-b".partition(b"-"), b"ab".center(6, b"*"), b"Hello".swapcase(), b"a\nb".splitlines(), b"abc".translate(bytes.maketrans(b"ab", b"xy")), b"x".zfill(3), int(b"101", 2), int(bytearray(b"ff"), 16))
try:
    memoryview(b"abc")[0] = 1
except TypeError as e:
    print("read-only view")

# Unions and subscripted classes without the typing module.
U = int | str | None
print(U, U.__args__, isinstance("x", U), isinstance(1.5, U), isinstance(None, U), issubclass(bool, int | str), (int | str) == (str | int), (int | int) is int, type(U).__name__)
try:
    isinstance(1, list[int])
except TypeError as e:
    print("TypeError", e)

# Details the library depends on.
print(None in (None, ""), None in [1, None], None in {None: 1}.values(), 0 in (None, 0), 1.e-5, 1.e5, 2.e+2, 1.j, (3).real)
class Base: pass
class Left(Base): pass
class Right(Base): pass
print([c.__name__ for c in Base.__subclasses__()], Left.__subclasses__(), Base.__qualname__, Left.__base__.__name__, Left.__mro__[1] is Base)
def outer():
    class Inner:
        def method(self): pass
    return Inner
print(outer().__qualname__, outer().method.__qualname__, outer().__module__)
helper = staticmethod(len)
print(helper("abc"), callable(helper), helper.__func__ is len, helper.__wrapped__ is len)
class Abstract:
    pass
Abstract.__abstractmethods__ = frozenset({"run"})
try:
    Abstract()
except TypeError as e:
    print(e)
def annotated(a: int, b: "str" = "x", *args: float, flag: bool = False, **kw: object) -> list: pass
print(annotated.__annotations__, annotated.__defaults__, annotated.__kwdefaults__)
annotated.__defaults__ = ("changed",)
class Record:
    """A record."""
    name: str
    size: int = 0
    tags: "list[str]"
print(Record.__annotations__, Record.size, hasattr(Record, "name"), Record.__doc__)
class Child(Record):
    pass
print(Child.__annotations__, "size" in Child.__dict__, "size" in Record.__dict__, "size" in dir(Child))
