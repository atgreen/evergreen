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
