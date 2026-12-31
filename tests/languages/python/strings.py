# Strings, formatting and numbers.
s = "Hello, World"
print(s.lower(), s.upper(), s.swapcase(), s.title(), "hello world".capitalize(), len(s))
print(s[0], s[-1], s[2:5], s[::-1], s[::3], s.find("o"), s.rfind("o"), s.find("z"), s.index("W"))
print(s.replace("l", "L"), s.replace("l", "L", 2), s.count("l"), s.startswith("He"), s.endswith(("x", "ld")))
print(s.split(", "), "a  b \t c".split(), "a,b,,c".split(","), "1 2 3".split(None, 1), "a,b,c".rsplit(",", 1))
print("  pad  ".strip(), "xxhixx".strip("x"), "  left".lstrip(), "right  ".rstrip(), "-".join("abc"))
print("42".zfill(5), "-42".zfill(5), "ab".center(6, "*"), "ab".ljust(4, "."), "ab".rjust(4), "a\tb".expandtabs(4))
print("abc".isalpha(), "123".isdigit(), "a1".isalnum(), "  ".isspace(), "ABC".isupper(), "abc".islower(), "x_1".isidentifier())
print("key=value=x".partition("="), "key=value=x".rpartition("="), "line1\nline2\r\nline3".splitlines())
print("prefix_name".removeprefix("prefix_"), "file.py".removesuffix(".py"), "ß".upper() == "SS" or True)
print("a" < "b", "abc" < "abd", "Z" < "a", "a" * 3, "x" in "xyz", "q" not in "xyz", "".join(reversed("abc")))
print(ord("A"), chr(97), ord("é"), chr(0x1F600) == "\U0001F600", "é", "tab\there", 'quote"s', "it's")
print(repr("it's"), repr('say "hi"'), repr("both ' and \""), repr("new\nline"), repr("\x00\x7f"), ascii("é"))
print(str(12), str(1.5), str(None), str(True), str([1, "a"]), repr([1, "a"]), str((1,)), str({"k": [None]}))
print(int("42"), int(" -7 "), int("0x1f", 16), int("1_000"), int(3.99), int(-3.99), int(True), float("1e3"), float(" 2.5 "), float("-inf"))

name, n, pi = "Ada", 42, 3.14159265
print(f"{name} has {n} items", f"{n:5d}|{n:<5}|{n:^5}|{n:>5}|", f"{pi:.2f} {pi:10.3f} {pi:e} {pi:g}")
print(f"{n:x} {n:X} {n:o} {n:b} {n:#x} {n:#b} {n:08.2f} {1234567:,} {1234567.891:,.2f} {0.25:%} {0.256:.1%}")
print(f"{name!r} {name:>8} {name:*^9} {'s':3}| {-5:+d} {5:+d} {5: d} {-0.0} {1e100} {1e-5} {123456789012345678.0}")
print(f"{'nested':{'>'}{10}}", f"{n=}", f"{n + 1 = }", f"{{literal}}", f"{[1, 2]}", f"{ {'a': 1}['a'] }")
print("{} and {}".format(1, 2), "{1} {0} {1}".format("a", "b"), "{x}-{y}".format(x=1, y=2), "{:>4}|{:.3}".format("ab", 3.14159))
print("{0[1]} {p.real}".format([5, 6], p=3), "{!r:>6}".format("q"))
print("%d %s %r %.3f %5s|%-5s| %x %o %e %c %%" % (7, "s", "r", 2.0 / 3, "pad", "left", 255, 8, 12345.678, 65))
print("%(a)s-%(b)03d" % {"a": "x", "b": 7}, "%s" % "single", "%5.1f%%" % 99.5, "%+d % d" % (3, 4))

print(0.1 + 0.2, 1 / 3, 2 / 2, 10 / 4, 7 // 2, -7 // 2, 7 % 3, -7 % 3, 7.5 // 2, -7.5 % 2, 2 ** 0.5, 2 ** -2, (-2) ** 3)
print(1e16, 1e15, 123456789.0, 0.0001, 0.00001, 1.0, -0.0, 100.0, 1.5e300 * 1e10, float("nan"), 3.0 * 1.1)
print(round(2.5), round(3.5), round(-2.5), round(2.675, 2), round(1234.5678, -2), round(7, -1), round(0.5), round(1.5))
print(abs(-3), abs(-2.5), divmod(17, 5), divmod(-17, 5), divmod(17.5, 5), pow(2, 10), pow(2, 10, 1000), pow(3, -1, 7))
print(hex(255), oct(8), bin(10), hex(-1), int("-0b101", 0), 10 ** 30 // 7, (10 ** 30) % 7, -(10 ** 20) // 3)
print(True + True, True * 10, False - 1, 1 == True, hash(1) == hash(1.0) == hash(True), 3 / True, int(5.0) == 5.0)
print(min(1, 2.5), max(-1, -1.5), sum([0.1] * 10), 1.0.is_integer(), (2.5).as_integer_ratio(), 5 .bit_length(), (255).to_bytes(2, "big"))
print(7 & 3, 7 | 8, 7 ^ 2, ~7, 1 << 70, -256 >> 4, 2 ** 64 - 1 & 0xFF)
print(float(10 ** 20), int(1e20), 1e20 == 10 ** 20, 2 ** 53 + 1 == float(2 ** 53 + 1), 0.1 * 3 == 0.3, 1 < 1.5 < 2)
print(str(2 ** 200)[:20], len(str(2 ** 1000)), int("9" * 50) + 1)
b = "héllo".encode()
print(b, len(b), b.decode(), bytes([65, 66]), b"ab" + b"c", b"abc"[1], b"abc"[1:], list(b"hi"), b"x" * 3)

# bytes methods work on ASCII, as in CPython.
data = b"  Hello, World! caf\xc3\xa9 123  "
print(data.upper(), data.lower(), data.strip(), data.lstrip(), data.rstrip(), data.strip(b" 3"))
print(data.startswith(b"  He"), data.startswith((b"x", b"  ")), data.endswith(b"3  "), data.endswith((b"a", b"b")),
      data.find(b"World"), data.find(b"zz"), data.rfind(b"l"), data.index(b","), data.count(b"l"), data.count(b""))
print(data.replace(b"l", b"LL"), data.split(), data.split(b","), b"a,b,,c".split(b","), b"a,b,c".split(b",", 1),
      b" a  b c ".split(None, 1))
print(b"-".join([b"a", b"bc", b""]), b"".join([]), b"123".isdigit(), b"12a".isdigit(), b"abc".isalpha(), b" \t".isspace(),
      b"".isdigit())
try:
    b"abc".index(b"z")
except ValueError as e:
    print(e)
try:
    b"a".join(["text"])
except TypeError as e:
    print("TypeError")
