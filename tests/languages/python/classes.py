# Classes, instances, inheritance and special methods.
class Point:
    """A point."""
    count = 0

    def __init__(self, x, y=0):
        self.x = x
        self.y = y
        Point.count += 1

    def __repr__(self):
        return f"Point({self.x}, {self.y})"

    def __eq__(self, other):
        return isinstance(other, Point) and (self.x, self.y) == (other.x, other.y)

    def __hash__(self):
        return hash((self.x, self.y))

    def __add__(self, other):
        return Point(self.x + other.x, self.y + other.y)

    def __lt__(self, other):
        return (self.x, self.y) < (other.x, other.y)

    def norm2(self):
        return self.x * self.x + self.y * self.y

p = Point(3, 4)
q = Point(1)
print(p, q, p + q, p.norm2(), Point.count, Point.__doc__)
print(p == Point(3, 4), p != q, p == 3, len({p, Point(3, 4), q}))
print(sorted([Point(2, 1), Point(1, 5), Point(1, 2)]))
print(type(p).__name__, isinstance(p, Point), isinstance(3, Point), type(p) is Point)

class Animal:
    sound = "..."
    def __init__(self, name):
        self.name = name
    def speak(self):
        return f"{self.name} says {self.sound}"
    def kind(self):
        return "animal"

class Dog(Animal):
    sound = "woof"
    def kind(self):
        return "dog, a kind of " + super().kind()

class Puppy(Dog):
    def __init__(self, name, age):
        super().__init__(name)
        self.age = age
    def speak(self):
        return super().speak() + "!"

pup = Puppy("Rex", 1)
print(pup.speak(), pup.kind(), pup.age, Puppy.__mro__)
print(issubclass(Puppy, Animal), issubclass(Animal, Dog), isinstance(pup, Animal))

# Diamond inheritance and the C3 method resolution order
class A:
    def who(self): return "A"
class B(A):
    def who(self): return "B" + super().who()
class C(A):
    def who(self): return "C" + super().who()
class D(B, C):
    def who(self): return "D" + super().who()
print(D().who(), [k.__name__ for k in D.__mro__])

# Properties, class methods and static methods
class Temperature:
    def __init__(self, celsius):
        self._c = celsius
    @property
    def fahrenheit(self):
        return self._c * 9 / 5 + 32
    @fahrenheit.setter
    def fahrenheit(self, f):
        self._c = (f - 32) * 5 / 9
    @classmethod
    def boiling(cls):
        return cls(100)
    @staticmethod
    def describe(x):
        return f"{x} degrees"

t = Temperature(25)
print(t.fahrenheit, Temperature.boiling().fahrenheit, Temperature.describe(3))
t.fahrenheit = 212
print(t._c)

# Container protocol
class Bag:
    def __init__(self, *items):
        self.items = list(items)
    def __len__(self):
        return len(self.items)
    def __getitem__(self, i):
        return self.items[i]
    def __contains__(self, x):
        return x in self.items
    def __iter__(self):
        return iter(self.items)
    def __call__(self, extra):
        return len(self) + extra
    def __bool__(self):
        return len(self.items) > 1

bag = Bag(1, 2, 3)
print(len(bag), bag[1], 2 in bag, 9 in bag, list(bag), bag(10), bool(bag), bool(Bag(1)))
for item in bag:
    print(item, end=";")
print()

# The feasibility probe: change a class's truth method after calls.
calls = 0
class Flag:
    pass
def choose(fallback):
    return lambda x: x or fallback
pick = choose("fallback")
flag = Flag()
results = []
for answer in [False, True, "bad", False]:
    def truth(self, answer=answer):
        global calls
        calls += 1
        return answer
    Flag.__bool__ = truth
    try:
        r = pick(flag)
        results.append("input" if r is flag else r)
    except TypeError as e:
        results.append("TypeError")
print(results, calls)

# Class attributes, instance attributes and getattr/setattr
class Config:
    debug = False
c = Config()
print(c.debug, hasattr(c, "debug"), hasattr(c, "nope"), getattr(c, "nope", 42))
setattr(c, "debug", True)
print(c.debug, Config.debug, sorted(vars(c)))
del c.debug
print(c.debug)

# __str__ versus __repr__
class Money:
    def __init__(self, cents): self.cents = cents
    def __str__(self): return f"${self.cents / 100:.2f}"
    def __repr__(self): return f"Money({self.cents})"
m = Money(1234)
print(m, repr(m), [m], str(m), f"{m}", f"{m!r}")

# Reflected and in-place operators
class Vec:
    def __init__(self, *v): self.v = list(v)
    def __mul__(self, k): return Vec(*[x * k for x in self.v])
    def __rmul__(self, k): return self * k
    def __iadd__(self, other):
        self.v = [a + b for a, b in zip(self.v, other.v)]
        return self
    def __neg__(self): return Vec(*[-x for x in self.v])
    def __repr__(self): return f"Vec{tuple(self.v)}"
v = Vec(1, 2)
w = v
v += Vec(10, 20)
print(v * 2, 3 * v, -v, w is v)

# Class decorators and functions as attributes
def register(cls):
    cls.registered = True
    return cls
@register
class Plugin:
    pass
print(Plugin.registered, Plugin.__name__, Plugin.__qualname__)

class Counter:
    def __init__(self):
        self.n = 0
    def inc(self):
        self.n += 1
        return self
print(Counter().inc().inc().n)
method = Counter().inc
print(method().n, type(method).__name__)

class Base:
    def __init_subclass__(cls, tag="none", **kw):
        super().__init_subclass__(**kw)
        cls.tag = tag
class Child(Base, tag="child"):
    pass
print(Child.tag)

# A call site sees methods replaced, added and removed after it first ran.
class Base:
    def m(self): return "Base.m"
    def n(self): return "Base.n"
class Derived(Base): pass
def call(o): return o.m()
d = Derived()
print(call(d), call(Base()))
Base.m = lambda self: "patched"
print(call(d))
Derived.m = lambda self: "Derived.m"
print(call(d), call(Base()))
d.m = lambda: "instance"
print(call(d))
del d.m
del Derived.m
print(call(d))
class Other:
    def m(self): return "Other.m"
print(call(Other()), call(d), Base.n(d), super(Derived, d).m())
try:
    call(3)
except AttributeError as e:
    print(e)
