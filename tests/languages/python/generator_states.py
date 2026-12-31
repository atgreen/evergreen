# A generator that an exception has left is finished, wherever it is caught.
def failing(n):
    yield n
    raise KeyError(n)
def state(g):
    return next(g, "finished")

# caught by try/except, through a generator expression and a delegating generator
inner = failing(1)
outer = (x for x in inner)
def delegating(g):
    yield from g
top = delegating(outer)
print(next(top))
try:
    next(top)
except KeyError as e:
    print("caught", e, state(inner), state(outer), state(top))

# caught only by finally, which then looks at the generator
g = failing(2)
next(g)
def through_finally():
    try:
        next(g)
    finally:
        print("in finally", state(g))
try:
    through_finally()
except KeyError:
    print("after finally", state(g))

# swallowed by hasattr and getattr, and by the old iteration protocol
class Lazy:
    def __init__(self, g): self.g = g
    @property
    def value(self):
        next(self.g)
        return next(self.g)
def attribute_error():
    yield 1
    raise AttributeError("no")
g = attribute_error()
print(hasattr(Lazy(g), "value"), state(g))
g = attribute_error()
print(getattr(Lazy(g), "value", "default"), state(g))
def index_error():
    yield 1
    raise IndexError("end")
class Old:
    def __init__(self): self.g = index_error()
    def __getitem__(self, i): return next(self.g)
o = Old()
print(list(o), state(o.g))

# an exception caught inside the generator and kept does not finish it later
def keeper():
    try:
        raise ValueError("kept")
    except ValueError as e:
        saved = e
    yield saved
    yield "still running"
k = keeper()
saved = next(k)
try:
    raise saved
except ValueError as e:
    print("reraised", e, next(k), state(k))
def stopper():
    try:
        next(iter(()))
    except StopIteration as e:
        yield e
    yield "alive"
s = stopper()
e = next(s)
print(type(e).__name__, repr(e.__cause__), next(s))

# a generator consumed inside another one's handler
def consumer(src):
    while True:
        try:
            yield next(src)
        except KeyError as e:
            yield "handled " + str(e)
            yield state(src)
            return
c = consumer(failing(3))
print(list(c))

# with suppresses the exception; the generator is still finished
class Quiet:
    def __enter__(self): return self
    def __exit__(self, *a): return True
g = failing(4)
next(g)
with Quiet():
    next(g)
print("after with", state(g))

# a Lisp level error (not raised by Python code) finishes it too
def dividing():
    yield 1
    yield 1 // 0
    yield "unreachable"
g = dividing()
next(g)
try:
    next(g)
except ZeroDivisionError:
    print("zero", state(g))
def typed():
    yield 1
    yield len(5)
g = typed()
next(g)
try:
    next(g)
except TypeError:
    print("type", state(g))

# running generators are detected through other generators
def a():
    yield next(b_gen)
def b():
    yield next(a_gen)
a_gen = a(); b_gen = b()
try:
    next(a_gen)
except ValueError as e:
    print(e, state(a_gen), state(b_gen))
