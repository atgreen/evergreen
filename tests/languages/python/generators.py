# Generators: yield, send, throw, close and yield from.
def countdown(n):
    while n > 0:
        yield n
        n -= 1
    return "liftoff"

print(list(countdown(5)), sum(countdown(100)), type(countdown(1)).__name__)
g = countdown(2)
print(next(g), next(g))
try:
    next(g)
except StopIteration as e:
    print("StopIteration", e.value)
print(next(g, "exhausted"))

def fib():
    a, b = 0, 1
    while True:
        yield a
        a, b = b, a + b
f = fib()
print([next(f) for _ in range(12)])

def accumulate():
    total = 0
    while True:
        value = yield total
        if value is None:
            break
        total += value
    return total
acc = accumulate()
print(next(acc), acc.send(5), acc.send(10))
try:
    acc.send(None)
except StopIteration as e:
    print("returned", e.value)

def guarded():
    try:
        yield 1
        yield 2
    finally:
        print("cleanup ran")
g = guarded()
print(next(g))
g.close()
print("closed")
for x in guarded():
    print("got", x)

def catcher():
    while True:
        try:
            yield "waiting"
        except ValueError as e:
            yield f"caught {e}"
c = catcher()
print(next(c), c.throw(ValueError("boom")), next(c))

def inner():
    received = yield "inner-1"
    yield f"inner got {received}"
    return "inner-result"
def outer():
    result = yield from inner()
    yield f"outer saw {result}"
    yield from range(2)
o = outer()
print(next(o), o.send("hello"), next(o), list(o))

def tree(depth):
    if depth == 0:
        yield "leaf"
        return
    for _ in range(2):
        yield from tree(depth - 1)
print(len(list(tree(4))))

def with_state():
    seen = []
    for word in "a b c".split():
        seen.append(word)
        yield "-".join(seen)
print(list(with_state()))

def early():
    yield 1
    raise KeyError("in generator")
try:
    for v in early():
        print("value", v)
except KeyError as e:
    print("KeyError propagated", e)

def stopper():
    yield 1
    raise StopIteration
try:
    list(stopper())
except RuntimeError as e:
    print("RuntimeError:", e)

squares = (x * x for x in range(5))
print(sum(squares), list(zip(countdown(3), "abc")), dict(enumerate(countdown(2))))
print(sorted(countdown(4)), max(countdown(7)), any(x > 3 for x in countdown(5)), "x".join(str(i) for i in countdown(3)))

class Range:
    def __init__(self, n): self.n = n
    def __iter__(self):
        i = 0
        while i < self.n:
            yield i
            i += 1
print(list(Range(4)), [a * b for a in Range(3) for b in Range(2)])

# Suspending inside nested loops keeps every loop's iterator.
def grid(rows, cols):
    for r in range(rows):
        for c in "xyz"[:cols]:
            if c == "y":
                continue
            yield (r, c)
        else:
            yield (r, "end")
        if r == 2:
            break
print(list(grid(5, 3)))

def windows(items, size):
    window = []
    for item in items:
        window.append(item)
        if len(window) > size:
            window.pop(0)
        if len(window) == size:
            yield tuple(window)
print(list(windows(range(6), 3)))

# Closures see the generator's locals change between resumptions.
def watcher():
    n = 0
    peek = lambda: n
    while n < 3:
        yield peek()
        n += 1
    yield [peek() for _ in range(2)]
print(list(watcher()))

# throw and close at a suspension point
def simple():
    x = yield 1
    yield x * 2
    yield 3
s = simple()
print(next(s), s.send(21))
try:
    s.throw(KeyError("thrown in"))
except KeyError as e:
    print("throw propagated", e)
print(next(s, "finished after throw"))
s = simple()
next(s)
s.close()
print(next(s, "finished after close"), list(s))

# A try without a yield inside still runs to completion per resumption.
def parse(words):
    for w in words:
        try:
            value = int(w)
        except ValueError:
            value = None
        yield value
print(list(parse(["1", "x", "3"])))

# yield from between native and thread generators, with send and return.
def threaded():
    try:
        got = yield "t1"
        yield f"t2 {got}"
    finally:
        pass
    return "threaded done"
def native():
    result = yield from threaded()
    sent = yield result
    total = yield from range(sent)
    yield total
n = native()
print(next(n), n.send("hello"), next(n), n.send(3), next(n), next(n), next(n), next(n, "end"))

def averager():
    total = 0
    count = 0
    while True:
        value = yield
        if value is None:
            return total / count
        total += value
        count += 1
def report():
    result = yield from averager()
    yield f"average {result}"
r = report()
next(r)
for v in [10, 20, 30]:
    r.send(v)
print(r.send(None))

# Recursive native generators and locals that outlive many resumptions.
def permutations(items):
    if len(items) <= 1:
        yield items
        return
    for i in range(len(items)):
        for rest in permutations(items[:i] + items[i + 1:]):
            yield items[i:i + 1] + rest
print(list(permutations("abc")), sum(1 for _ in permutations(list(range(6)))))

# Generator expressions are lazy: an infinite source is fine.
def naturals():
    n = 0
    while True:
        yield n
        n += 1
print(next(x for x in naturals() if x * x > 50), list(zip("abc", (n * 10 for n in naturals()))))
evens = (n for n in naturals() if n % 2 == 0)
print(next(evens), next(evens), next(evens))
pairs = ((a, b) for a in range(3) for b in "xy" if a != 1)
print(list(pairs), list(pairs))
side = []
lazy = (side.append(i) or i for i in range(3))
print(side, next(lazy), side, type(lazy).__name__)
try:
    (1 / x for x in [1, 0])
    g = (1 / x for x in [1, 0])
    print(next(g))
    next(g)
except ZeroDivisionError as e:
    print("raised lazily:", e)
try:
    (x for x in 5)
except TypeError as e:
    print("outer iterable checked eagerly:", e)

# PEP 479 for native generators: StopIteration leaving the body.
def leaky(it):
    while True:
        yield next(it)
try:
    print(list(leaky(iter([1, 2]))))
except RuntimeError as e:
    print("PEP 479:", e, type(e.__cause__).__name__)
try:
    for x in leaky(iter([5])):
        print("leaked", x)
except StopIteration:
    print("wrongly saw StopIteration")
except RuntimeError as e:
    print("for loop saw", type(e).__name__)
def inner_catch():
    try:
        next(iter([]))
    except StopIteration:
        pass
    yield "caught inside"
print(list(inner_catch()))

# Counted loops inside generators keep their counter across suspension.
def counted(a, b):
    for i in range(a, b):
        if i == 3:
            continue
        if i == 6:
            break
        yield i
    else:
        yield "else"
    yield "end"
print(list(counted(0, 5)), list(counted(0, 9)), list(counted(5, 5)))
big = 10 ** 30
def huge():
    for i in range(big, big + 3):
        yield i - big
print(list(huge()))
def floats():
    try:
        for i in range(2.5):
            yield i
    except TypeError as e:
        yield str(e)
print(list(floats()))
def nested(n):
    for i in range(n):
        for j in range(i):
            yield (i, j)
print(list(nested(4)))
def rebinding():
    total = 0
    for i in range(3):
        i += 10
        total += yield i
    yield total
g = rebinding()
print(next(g), g.send(1), g.send(2), g.send(3))
def shadowed():
    range = lambda n: "ab"
    for c in range(2):
        yield c
print(list(shadowed()))
def stop_changes():
    n = 3
    for i in range(n):
        n = 100
        yield i
print(list(stop_changes()))
def returns_value():
    for i in range(2):
        yield i
    return "result"
def delegator():
    got = yield from returns_value()
    yield got
print(list(delegator()))
g = returns_value()
next(g); next(g)
try:
    next(g)
except StopIteration as e:
    print("value", e.value)
print(next(g, "exhausted"), list(g))
def reenter():
    yield next(me)
me = reenter()
try:
    next(me)
except ValueError as e:
    print(e)
def raises():
    yield 1
    raise KeyError("x")
g = raises()
next(g)
try:
    next(g)
except KeyError:
    print("raised", next(g, "then finished"))
