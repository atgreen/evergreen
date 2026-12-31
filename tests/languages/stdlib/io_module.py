# io from CPython 3.14's library, on CPython's own _pyio.
import io
s = io.StringIO()
s.write("hello\n"); s.write("world")
print(repr(s.getvalue()), s.tell(), s.seek(0), s.readline(), s.read(3), list(io.StringIO("a\nb\n")), isinstance(s, io.TextIOBase), isinstance(s, io.IOBase))
b = io.BytesIO(b"abcdef")
print(b.read(2), b.tell(), b.seek(-2, io.SEEK_END), b.read(), b.getvalue(), isinstance(b, io.BufferedIOBase), b.readable(), b.writable(), b.seekable())
b = io.BytesIO(); b.write(b"xy"); b.write(bytearray(b"z")); print(b.getvalue(), len(b.getbuffer()))
print("x", "y", sep="-", end="!\n", file=s); print(repr(s.getvalue()[-5:]))
with io.open("io_test.txt", "w", encoding="utf-8") as f:
    f.write("line one\nline two\né\n")
with io.open("io_test.txt", "rb") as f:
    data = f.read()
print(data, type(f).__name__, f.closed)
with io.open("io_test.txt", encoding="utf-8") as f:
    print(f.readline(), [line.strip() for line in f], type(f).__name__, f.encoding, f.name)
w = io.TextIOWrapper(io.BytesIO(), encoding="latin-1", newline="\r\n")
w.write("a\nb"); w.flush()
print(w.buffer.getvalue(), io.DEFAULT_BUFFER_SIZE > 0, io.text_encoding("ascii"))
try:
    io.StringIO().fileno()
except io.UnsupportedOperation as e:
    print("unsupported", isinstance(e, OSError), isinstance(e, ValueError))
import os
os.remove("io_test.txt")
