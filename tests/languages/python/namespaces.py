# globals(), locals() in a class body, vars() and __dict__ are live mappings.
x = 1
g = globals()
g["y"] = 2
print(y, "x" in g, g["x"], g.get("missing", "default"), isinstance(g, dict))
print(sorted(k for k in g if not k.startswith("_")), len([k for k in vars() if k == "x"]))
del g["y"]
try:
    print(y)
except NameError as e:
    print(e)
import math
vars(math)["extra"] = 5
math.__dict__.update(more=6)
print(math.extra, math.more, "pi" in math.__dict__, math.__dict__["pi"] == math.pi)
class C:
    a = 1
    names = sorted(k for k in locals() if not k.startswith("_"))
    def method(self): pass
c = C()
c.b = 2
c.__dict__["z"] = 9
c.__dict__.update(w=1)
print(C.names, c.z, c.w, c.__dict__ == {"b": 2, "z": 9, "w": 1}, sorted(vars(c)), len(c.__dict__))
print("a" in C.__dict__, "method" in vars(C), C.__dict__["a"], c.__dict__.pop("z"), sorted(c.__dict__.items()))
try:
    C.__dict__["a"] = 2
except TypeError as e:
    print(e)
import builtins
print(builtins.len("abc"), builtins.__name__, hasattr(builtins, "print"))
async def coro(): pass
import sys
print(type(sys).__name__, type(coro).__name__)
def f(a, b=None, *rest, key=3, **more):
    first = locals()
    x = a + 1
    def inner(): return x
    later = None
    del later
    options = {k: v for k, v in list(locals().items()) if v is not None and k != "first"}
    return sorted(first), sorted(options), vars()["x"], inner()
print(f(1), f(2, "b", 9, key=None, z=1)[1])
