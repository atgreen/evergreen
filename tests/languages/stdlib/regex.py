# re from CPython 3.14's library, matched by egpy's _sre.
import re

def show(*values):
    print(*values)

m = re.match(r"(\w+)@(\w+)\.com", "user@example.com tail")
show(m.group(), m.group(1), m.groups(), m.span(), m.start(2), m.end(), m.lastindex, bool(m), m[2], m.regs)
show(re.search(r"\d+", "abc 123 def 45").group(), re.findall(r"\d+", "a1b22c333"), re.fullmatch(r"a+", "aaa") is not None, re.fullmatch(r"a+", "aab"), re.match(r"b", "ab"))
show(re.sub(r"(\w+) (\w+)", r"\2 \1", "hello world"), re.sub(r"a", "b", "banana", count=2), re.subn(r"\s+", " ", "a  b   c"), re.sub(r"\d", lambda m: str(int(m.group()) * 2), "a1b2"), re.sub(r"(?P<x>a)", r"[\g<x>]", "cat"))
show(re.split(r",\s*", "a, b,c"), re.split(r"(-)", "a-b-c"), re.split(r"x*", "axbc"), re.split(r"\s", "a b c", maxsplit=1))
show(re.findall(r"(a)(b)?", "ab a"), re.findall(r"", "ab"), [m.span() for m in re.finditer(r"a*", "baac")], re.findall(r"\b\w", "hi there you"))
show(re.match(r"(?P<first>\w+) (?P<last>\w+)", "Ada Lovelace").groupdict(), re.match(r"(a)|(b)", "b").groups(), re.match(r"(a)|(b)", "b").lastindex, re.match(r"(?P<n>x)", "x").lastgroup)
show(re.findall(r"a.c", "abc a\nc", re.S), re.findall(r"^\w+", "one\ntwo", re.M), re.findall(r"\w+$", "one\ntwo", re.M), re.findall(r"HELLO", "hello Hello", re.I), re.findall(r"[a-c]+", "ABCabc", re.I))
show(re.match(r"a{2,3}", "aaaa").group(), re.match(r"a{2,3}?", "aaaa").group(), re.match(r"(ab)+", "ababab").span(), re.match(r"(?:ab)*c", "ababc").group(), re.match(r"<.*>", "<a><b>").group(), re.match(r"<.*?>", "<a><b>").group())
show(re.findall(r"(?<=\$)\d+", "$10 20 $30"), re.findall(r"\d+(?!px)\b", "10px 20em"), re.findall(r"(?<!\w)cat", "cat concat"), re.match(r"(a)\1", "aa") is not None, re.match(r"(a)(?(1)b|c)", "ab").group(), re.search(r"(?i)straße", "STRASSE"))
show(re.findall(r"[^\W\d_]+", "abc_123 déf"), re.findall(r"\s+", "a \t\nb"), re.findall(r"[\d.]+", "v1.2.3"), re.findall(r"\.", "a.b"), re.escape("a.b*c"), re.findall(r"[]x]", "]x"), re.findall(r"[à-ÿ]+", "café"))
show(re.match(rb"(\d+)-(\w+)", b"12-ab").groups(), re.findall(rb"[a-z]", b"a1b"), re.sub(rb"\d", b"#", b"a1b2"), re.split(rb",", b"a,b"))
p = re.compile(r"(\d+)\s*(?P<unit>px|em)", re.VERBOSE | re.I)
show(p.pattern, p.groups, dict(p.groupindex), p.flags & re.I != 0, p.search("width: 12 PX").group("unit"), p.match("x 12px", 2).span(), p.sub(r"\g<unit>\1", "3em"), p.findall("1px 2em"))
show(re.match(r"a++b", "aaab").group(), re.match(r"(?>a+)b", "aaab").group(), re.match(r"a*+a", "aaa"), re.findall(r"x??y", "xy y"), re.match(r"(a|ab)(c|bcd)(d*)", "abcd").groups())
show(re.sub(r"\\", "/", r"a\b"), re.sub("x", r"\\n", "axb"), re.sub(r"(a)(b)?", r"\2|", "a"), re.match(r"\A\w+\Z", "word").group(), re.findall(r"\Bx\B", "axa x"), re.match(".{3}", "ab\n"), repr(re.compile("ab")), re.match("a", "a").expand(r"<\g<0>>"))
try:
    re.compile("(unclosed")
except re.error as e:
    show("error:", e.msg, e.pos)
show(re.findall(r"(\w)(\w)?(?:,|$)", "ab,c"), [m.group() for m in re.compile(r"\w+").scanner("ab cd").search.__self__.pattern.finditer("ab cd")], re.search(r"[A-Z]{2,}\d*", "x AB12").group(), re.match(r"(\w+)(?=,)", "hi,there").group(1), len(re.findall(r"a|b|c|d", "abcd" * 50)))
text = "key1=val1;key2=val2;" * 20
show(len(re.findall(r"(\w+)=(\w+);", text)), re.sub(r"(\w+)=(\w+)", r"\2=\1", text)[:20], re.match(r"(?:(\w)\w)*", "abcdef").group(1), re.match(r"(a*)*b", "aaac"), re.match(r"(a|b)*?c", "abac").span())
