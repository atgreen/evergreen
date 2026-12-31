# Run by tests/languages/python-capi.py under CPython 3.14 and egpy with
# the same compiled demo module.
import demo
try:
    import evergreen
    collect = evergreen.collect_garbage
except ImportError:
    import gc
    collect = gc.collect

print(demo.add(2, 40), demo.add(-5, 3), demo.ANSWER, demo.NAME, demo.BIG, demo.BIG + 1)
print(demo.greet("ada"), demo.greet("bob", times=2), demo.greet(name="cy", times=0))
print(demo.divide(1.0, 4), demo.divide(7, 2))
for value in (True, 7, 2 ** 70, -3, 1.5, "text é中", b"by\x00tes", (1, "a", None), [1, [2, 3]], {"k": (1, 2)}, None):
    print(demo.describe(value))
print(demo.double_it(21), demo.double_it("ab"), demo.double_it([1, 2]), demo.double_it(2 ** 80))

collect()
# Errors: builtin exceptions, a class the module defines, and bad arguments.
for call in (lambda: demo.divide(1, 0), lambda: demo.divide(1, -2.5), lambda: demo.add(1),
             lambda: demo.add("x", 2), lambda: demo.add(2 ** 80, 1), lambda: demo.greet(), lambda: demo.missing):
    try:
        print(call())
    except Exception as e:
        print(type(e).__name__, "|", e, "|", isinstance(e, ValueError), isinstance(e, demo.Error))
try:
    raise demo.Error("raised from Python")
except ValueError as e:
    print("caught", type(e).__name__, e.args, issubclass(demo.Error, ValueError), demo.Error.__name__)

# A type defined in C.
c = demo.Counter(10, label="ten")
print(c, c.count, c.label, c.doubled, c.bump(), c.bump(5), len(c), type(c).__name__, isinstance(c, demo.Counter))
collect()
c.count = 3
c.label = ["changed"]
d = demo.Counter(3)
print(c.count, c.label, c == d, c != d, c < demo.Counter(4), c is c, [x.count for x in (c, d)], repr(d))
try:
    c.doubled = 1
except AttributeError as e:
    print("AttributeError")
try:
    demo.Counter("x")
except TypeError as e:
    print("TypeError")

collect()
# C calls back into Python: functions, methods and attributes.
print(demo.apply(lambda x: x * x, [1, 2, 3]), demo.apply(len, ("ab", "cde")), demo.apply(str.upper, ()))
def explode(x):
    raise KeyError("from callback %d" % x)
try:
    demo.apply(explode, [5])
except KeyError as e:
    print("KeyError through C", e)
class Thing:
    name = "thing"
    def describe(self, n):
        return self.name * n
t = Thing()
got = demo.inspect(t)
print(got[0], got[1], got[2] is t)
collect()
same = demo.describe(t)
print(same[0], same[1], same[2] is t)

# Objects made before a collection are the same objects after it.
kept = [demo.Counter(i, label=str(i)) for i in range(50)]
held = demo.describe(kept)
collect()
# The list itself crosses by value in egpy, so only its items are compared by identity.
print(sum(k.bump(2) for k in kept), kept[7], held[1], held[2] == kept, held[2][3] is kept[3], c.bump(), got[2] is t)
