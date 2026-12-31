# os, os.path, stat, collections, functools, warnings and friends from CPython 3.14's library.
import os, os.path, stat, errno
import collections, functools, operator, itertools, contextlib, warnings, types, keyword, reprlib, copy, abc, weakref

print(os.sep, os.name, os.path.join("a", "b", "c.txt"), os.path.splitext("x/y.tar.gz"), os.path.basename("/a/b"), os.path.dirname("/a/b"), os.path.normpath("a//b/../c"), os.path.isabs("/x"))
print(os.path.isdir("."), os.path.exists("/no/such"), os.path.isfile(__file__), os.getcwd() == os.path.abspath("."), "PATH" in os.environ, os.environ.get("NO_SUCH_VAR", "default"), os.fspath("p"))
os.environ["EGPY_TEST_VAR"] = "set"
print(os.environ["EGPY_TEST_VAR"], os.getenv("EGPY_TEST_VAR"), stat.S_ISDIR(os.stat(".").st_mode), stat.S_ISREG(os.stat(__file__).st_mode))
os.mkdir("made")
with open("made/file.txt", "w") as f:
    f.write("hello")
print(sorted(os.listdir("made")), os.path.getsize("made/file.txt"), [(r == "made", d, f) for r, d, f in os.walk("made")])
os.rename("made/file.txt", "made/other.txt")
os.remove("made/other.txt")
os.rmdir("made")
try:
    os.rmdir("made")
except FileNotFoundError as e:
    print("gone", e.errno == errno.ENOENT)

Point = collections.namedtuple("Point", "x y")
pt = Point(1, y=2)
print(pt, pt.x + pt.y, pt._replace(x=5), pt._asdict(), tuple(pt), Point._fields)
c = collections.Counter("abracadabra")
print(c.most_common(2), c["a"], sorted(c.elements())[:3])
od = collections.OrderedDict([("b", 1), ("a", 2)])
od.move_to_end("b")
print(list(od), collections.deque([1, 2, 3], maxlen=2), collections.defaultdict(list, a=[1])["zz"], collections.ChainMap({"a": 1}, {"a": 2, "b": 3})["b"])

@functools.lru_cache(maxsize=None)
def fib(n): return n if n < 2 else fib(n - 1) + fib(n - 2)
@functools.wraps(fib)
def wrapper(*a): return fib(*a)
print(fib(30), wrapper.__name__, functools.reduce(operator.add, [1, 2, 3]), functools.partial(pow, 2)(5), operator.itemgetter(1)("abc"), operator.attrgetter("real")(3))

@functools.total_ordering
class V:
    def __init__(self, n): self.n = n
    def __eq__(self, o): return self.n == o.n
    def __lt__(self, o): return self.n < o.n
print(V(1) <= V(2), V(3) > V(2), sorted([V(2), V(1)])[0].n)

@contextlib.contextmanager
def managed(log):
    log.append("in")
    try:
        yield "value"
    finally:
        log.append("out")
log = []
with managed(log) as v:
    log.append(v)
print(log)
with contextlib.suppress(KeyError):
    {}["missing"]
with warnings.catch_warnings(record=True) as caught:
    warnings.simplefilter("always")
    warnings.warn("careful", DeprecationWarning)
print(len(caught), caught[0].category.__name__, str(caught[0].message))

class Shape(abc.ABC):
    @abc.abstractmethod
    def area(self): ...
class Square(Shape):
    def area(self): return 4
try:
    Shape()
except TypeError as e:
    print("abstract", Square().area(), isinstance(Square(), Shape))
print(isinstance([], collections.abc.Sequence), isinstance({}, collections.abc.Mapping), issubclass(dict, collections.abc.MutableMapping), isinstance(iter([]), collections.abc.Iterator), isinstance(3, collections.abc.Hashable), callable(len))
print(keyword.iskeyword("for"), reprlib.repr(list(range(100)))[:20], copy.deepcopy({"a": [1, {"b": 2}]}), copy.copy([1, 2]), types.SimpleNamespace(a=1).a, isinstance(len, types.BuiltinFunctionType), isinstance(fib.__wrapped__, types.FunctionType))
class Node: pass
n = Node()
r = weakref.ref(n)
print(r() is n, type(weakref.WeakValueDictionary()).__name__, len(weakref.WeakSet([n])))
