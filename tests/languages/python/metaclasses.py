# Metaclasses: classes whose class is not type.
log = []
class Meta(type):
    @classmethod
    def __prepare__(mcs, name, bases, **kw):
        log.append(("prepare", name, kw))
        return {"injected": 1}
    def __new__(mcs, name, bases, ns, **kw):
        log.append(("new", name, sorted(k for k in ns if not k.startswith("__"))))
        cls = super().__new__(mcs, name, bases, ns)
        cls.tag = kw.get("tag", "none")
        return cls
    def __init__(cls, name, bases, ns, **kw):
        log.append(("init", name))
        super().__init__(name, bases, ns)
    def __call__(cls, *args):
        log.append(("call", cls.__name__, args))
        return super().__call__(*args)
    def __len__(cls): return 42
    def __iter__(cls): return iter(["a", "b"])
    def __getitem__(cls, key): return (cls.__name__, key)
    def __contains__(cls, x): return x == "yes"
    def __repr__(cls): return f"<Meta class {cls.__name__}>"
    @property
    def members(cls): return sorted(k for k in vars(cls) if not k.startswith("_"))
    def describe(cls): return "meta method on " + cls.__name__

class A(metaclass=Meta, tag="first"):
    x = 10
    def __init__(self, v=0): self.v = v
    def describe(self): return "instance method"
class B(A):
    y = 20
a = A(5)
print(log); log.clear()
print(type(A).__name__, type(B) is Meta, isinstance(A, Meta), isinstance(A, type), issubclass(Meta, type), A.tag, B.tag)
print(a.v, type(a) is A, len(A), list(B), A["k"], "yes" in A, "no" in B, repr(A), str(B), A.members, B.members)
print(A.injected, A.describe(a), Meta.describe(A), a.describe(), B(7).v, log)

# A namespace object that sees every name the body binds.
class Recorder(dict):
    def __init__(self):
        super().__init__()
        self.order = []
    def __setitem__(self, key, value):
        if not key.startswith("__"):
            self.order.append(key)
        super().__setitem__(key, value)
class Ordered(type):
    @classmethod
    def __prepare__(mcs, name, bases):
        return Recorder()
    def __new__(mcs, name, bases, ns):
        cls = super().__new__(mcs, name, bases, dict(ns))
        cls.order = tuple(ns.order)
        return cls
class Fields(metaclass=Ordered):
    zeta = 1
    alpha = zeta + 1
    def method(self): return self.alpha
    beta = alpha * 2
print(Fields.order, Fields.beta, Fields().method())

# Metaclass attribute access, assignment hooks and type() with three arguments.
class Guard(type):
    def __setattr__(cls, name, value):
        if name == "frozen":
            raise AttributeError("cannot set frozen")
        super().__setattr__(name, value)
class G(metaclass=Guard):
    pass
G.ok = 1
try:
    G.frozen = 2
except AttributeError as e:
    print(G.ok, e)
D = type("D", (A,), {"z": 3})
E = Meta("E", (), {"w": 4})
print(D.__name__, type(D).__name__, D.z, D().v, E.w, type(E).__name__, type(3).__name__, type(type).__name__)
class Other(type): pass
class O(metaclass=Other): pass
try:
    class Bad(A, O): pass
except TypeError as e:
    print("conflict")

# Subclasses of the descriptor types.
class shout(property):
    def __get__(self, obj, owner=None):
        value = super().__get__(obj, owner)
        return value.upper() if isinstance(value, str) else value
class once(classmethod):
    pass
class S:
    def __init__(self): self._n = "name"
    @shout
    def name(self): return self._n
    @once
    def make(cls): return cls.__name__
    @property
    def plain(self): return 1
print(S().name, S.make(), S().make(), S().plain, isinstance(S.__dict__["name"], property), type(S.__dict__["make"]).__name__)
