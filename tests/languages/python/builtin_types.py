# Builtin types and functions the standard library is built on.
import sys, itertools, errno, posix

# complex
z = 3 + 4j
print(z, z.real, z.imag, abs(z), z.conjugate(), z * z, z / (1 - 2j), -z, z == 3 + 4j, z != 3, 1j * 1j, 2 ** 0.5 * 1j)
print(complex(1, 2), complex("1-2.5j"), complex("3j"), complex(2.5), bool(0j), hash(2 + 0j) == hash(2), type(z).__name__, 1j, -0j, 1e3j)
try:
    z < z
except TypeError:
    print("complex is not ordered")

# bytearray and memoryview
b = bytearray(b"ab")
b.append(99); b += b"d"; b.extend([101, 102])
print(b, len(b), bytes(b), b[1], b[1:3], b.upper(), b == b"abcdef", list(b[:2]), b.decode(), bytearray(3), bytearray("hé", "utf-8"))
b[0] = 65; del b[1]
print(b, b.pop(), b, bool(bytearray()), b"x" + b, b + b"y", b.find(b"d"), isinstance(b, bytearray), b.startswith(b"Ac"))
m = memoryview(b"hello")
print(len(m), m[1], m.tobytes(), bytes(m[1:3]), m.nbytes, list(m)[:2], m.readonly)

# exec, eval, compile
exec("exec_made = 6 * 7")
print(exec_made, eval("exec_made + 1"), eval("x * 2", {"x": 21}))
space = {}
exec("def double(n):\n    return n * 2\nvalue = double(4)", space)
print(space["value"], space["double"](5), sorted(k for k in space if not k.startswith("__")))
code = compile("total = sum(range(n))", "<test>", "exec")
env = {"n": 5}
exec(code, env)
print(env["total"], eval(compile("n + 1", "<test>", "eval"), env))
try:
    exec("raise KeyError('from exec')")
except KeyError as e:
    print("KeyError", e)

# The object protocol
class P:
    def __init__(self): self.a = 1
    def method(self): pass
    @staticmethod
    def s(): pass
    @classmethod
    def c(cls): pass
    @property
    def prop(self): "doc of prop"; return 1
p = P()
print(p.__getstate__(), P.__base__ is object, P.__class__ is type, object.__lt__(1, 2), P.__subclasshook__(int))
print(P.__dict__["s"].__func__.__name__, P.__dict__["c"].__func__.__name__, P.__dict__["prop"].fget.__name__, P.__dict__["prop"].fset, p.method.__func__ is P.method, p.method.__self__ is p)
def f(a, b=2, *args, c, d=4, **kw): pass
print(f.__code__.co_argcount, f.__code__.co_varnames[:2], f.__defaults__, f.__kwdefaults__, f.__name__, f.__qualname__, f.__module__, f.__get__(p).__self__ is p)
print(len.__name__, len.__module__, type(None).__bool__(None), issubclass(bool, int), isinstance(True, (str, int)))

# Class bodies keep the order of definition.
class Ordered:
    zeta = 1
    alpha = 2
    def mid(self): pass
    beta = 3
print([k for k in Ordered.__dict__ if not k.startswith("__")], [k for k in vars(Ordered) if not k.startswith("_")])
proxy = type(Ordered.__dict__)({"k": 1, "j": 2})
print(type(proxy).__name__, proxy["k"], list(proxy), "j" in proxy, len(proxy), proxy.get("zz", 0), dict(proxy))
try:
    proxy["new"] = 1
except TypeError:
    print("mappingproxy is read-only")
d = {}
d.update(Ordered.__dict__)
print(d["zeta"], d["beta"])

# Classes made by type() take the metaclass of their bases.
class Meta(type):
    def __new__(mcs, name, bases, ns, **kw):
        cls = super().__new__(mcs, name, bases, ns)
        cls.made_by = mcs.__name__
        cls.options = sorted(kw)
        return cls
class Base(metaclass=Meta): pass
Derived = type("Derived", (Base,), {"x": 1}, flag=True)
print(type(Derived).__name__, Derived.made_by, Derived.options, Derived.x)

# sys
print(sys.version_info.major, sys.version_info[0], sys.version_info >= (3, 12), len(sys.version_info), sys.byteorder, sys.maxsize > 2 ** 62, sys.getdefaultencoding(), "sys" in sys.modules, sys.modules["sys"] is sys, sys.flags.optimize, sys.float_info.max > 1e308)

# itertools
it = itertools
print(list(it.islice(it.count(5, 2), 4)), list(it.chain([1], (2, 3), "ab")), list(it.chain.from_iterable([[1], [2]])), list(it.repeat("x", 3)), list(it.accumulate([1, 2, 3, 4])), list(it.islice(it.cycle("ab"), 5)))
print(list(it.product("ab", repeat=2))[:3], list(it.permutations("abc", 2))[:3], list(it.combinations("abcd", 2)), list(it.zip_longest("ab", "x", fillvalue="-")), list(it.starmap(pow, [(2, 3), (3, 2)])))
print([(k, list(g)) for k, g in it.groupby("aabbbc")], list(it.takewhile(lambda x: x < 3, [1, 2, 3, 1])), list(it.dropwhile(lambda x: x < 3, [1, 2, 3, 1])), list(it.pairwise("abcd")), list(it.compress("abcd", [1, 0, 1, 0])), list(it.filterfalse(None, [0, 1, "", "a"])), list(it.batched("abcde", 2)))
a, c = it.tee([1, 2, 3])
print(list(a), list(c), list(it.islice("abcdef", 1, None, 2)), list(it.combinations_with_replacement("ab", 2)))

# posix and errno
print(posix.getcwd() == posix.getcwdb().decode(), posix.getpid() > 0, posix.stat(".").st_mode & 0o170000 == 0o040000, errno.ENOENT, errno.errorcode[2], posix.fspath("a/b"), posix.access(".", posix.R_OK), posix.strerror(2))
try:
    posix.stat("/no/such/file")
except FileNotFoundError as e:
    print(e.errno, e.strerror, e.filename)
r, w = None, None
fd = posix.open("/dev/null", posix.O_WRONLY)
print(posix.write(fd, b"gone"), posix.isatty(fd), posix.fstat(fd).st_size)
posix.close(fd)
try:
    posix.close(fd)
except OSError as e:
    print("EBADF", e.errno == errno.EBADF)
