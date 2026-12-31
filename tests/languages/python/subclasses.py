# Classes derived from builtin types.
class Stack(list):
    def push(self, x):
        self.append(x)
        return self
    def top(self): return self[-1]
s = Stack([1, 2])
s.push(3).push(4)
print(s, len(s), s.top(), s[0], list(s), 3 in s, isinstance(s, list), type(s).__name__, s == [1, 2, 3, 4])
print([x * 2 for x in s], sum(s), sorted(s, reverse=True), s + [5], bool(Stack()), repr(Stack()))
s[0] = 10; del s[1]; print(s, s.pop(), s.index(3))

class Counter(dict):
    def __init__(self, words=()):
        super().__init__()
        for w in words:
            self[w] = self.get(w, 0) + 1
    def __missing_total__(self): return sum(self.values())
    def __setitem__(self, key, value):
        super().__setitem__(key.lower(), value)
c = Counter(["a", "B", "a"])
print(c, len(c), c["a"], sorted(c.items()), "b" in c, c.__missing_total__(), isinstance(c, dict), dict(c) == {"a": 2, "b": 1})
c.update(z=5); print(sorted(c), c.get("z"), {**c} == dict(c))

class Celsius(float):
    def fahrenheit(self): return self * 9 / 5 + 32
t = Celsius(100)
print(t, t + 1, t.fahrenheit(), t > 50, isinstance(t, float), f"{t:.1f}", round(t / 3, 2), float(t) == 100.0)

class Status(int):
    def __new__(cls, value, phrase):
        self = int.__new__(cls, value)
        self.phrase = phrase
        return self
    def __repr__(self): return f"<Status {int(self)} {self.phrase}>"
ok = Status(200, "OK")
print(ok, repr(ok), ok + 1, ok == 200, 200 == ok, ok < 300, hash(ok) == hash(200), {200: "x"}[ok], [10, 20, 30][Status(1, "i")])
print(int(ok), str(ok), "%d %s" % (ok, ok.phrase), ok * 2, -ok, abs(Status(-3, "n")), range(Status(3, "r"))[-1], isinstance(ok, int))

class Name(str):
    def shout(self): return self.upper() + "!"
n = Name("ada")
print(n, n.shout(), n + " l", "hi " + n, len(n), n == "ada", "ada" == n, n[0], n in {"ada": 1}, isinstance(n, str))
print(n.startswith("a"), ",".join([n, "x"]), f"{n:>5}", "%s" % n, sorted([Name("b"), "a"]), n * 2)

class Point(tuple):
    def __new__(cls, x, y): return tuple.__new__(cls, (x, y))
    @property
    def x(self): return self[0]
p = Point(1, 2)
a, b = p
print(p, p.x, a, b, len(p), p == (1, 2), p + (3,), hash(p) == hash((1, 2)), isinstance(p, tuple))

class Tags(set):
    pass
g = Tags(["a", "b"]); g.add("c")
print(sorted(g), len(g), "a" in g, g == {"a", "b", "c"}, sorted(g | {"z"}))
try:
    object.__new__(Stack)
except TypeError as e:
    print(e)
class Mixed(Stack):
    pass
m = Mixed("ab"); print(m, m.push("c").top(), Mixed.__mro__[1].__name__)
