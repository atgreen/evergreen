# Arguments, defaults, *args, **kwargs, lambdas and scoping.
def f(a, b=2, *rest, c, d=4, **extra):
    return (a, b, rest, c, d, sorted(extra.items()))

print(f(1, c=3))
print(f(1, 5, 6, 7, c=8, z=9, y=10))
print(f(*[1, 2, 3], **{"c": 4, "e": 5}))
print(f(a=1, c=2, b=3))

def g(x, y, /, z):
    return x, y, z
print(g(1, 2, 3), g(1, 2, z=3))

def h(*, key):
    return key
print(h(key="k"))

def defaults(x=[]):
    x.append(1)
    return x
print(defaults(), defaults(), defaults([0]))

errors = []
for call in [lambda: f(), lambda: f(1), lambda: f(1, c=2, a=3), lambda: g(1, 2), lambda: h(1),
             lambda: f(1, c=2, **{"c": 3}), lambda: defaults(1, 2), lambda: (lambda: 0)(1)]:
    try:
        call()
    except TypeError as e:
        errors.append(str(e))
for message in errors:
    print(message)

square = lambda x: x * x
compose = lambda f, g: lambda x: f(g(x))
print(square(7), compose(square, lambda x: x + 1)(2), (lambda *a, **k: (a, k))(1, b=2))

# Closures capture variables, not values.
def make_counters():
    fns = []
    for i in range(3):
        fns.append(lambda: i)
    return [fn() for fn in fns]
print(make_counters())

def make_counters_bound():
    return [(lambda i=i: i)() for i in range(3)]
print(make_counters_bound())

# global and nonlocal
counter = 0
def bump():
    global counter
    counter += 1
    return counter
bump(); bump()
print(counter)

def outer():
    x = "outer"
    def middle():
        def inner():
            nonlocal x
            x = "changed by inner"
        inner()
        return x
    return middle(), x
print(outer())

# UnboundLocalError: the assignment makes x local everywhere in the function.
x = "global"
def shadow():
    try:
        print(x)
    except UnboundLocalError as e:
        print("UnboundLocalError:", e)
    x = "local"
    return x
print(shadow())

def deleted():
    y = 1
    del y
    try:
        return y
    except UnboundLocalError as e:
        return str(e)
print(deleted())

# Recursion and mutual recursion
def fib(n):
    return n if n < 2 else fib(n - 1) + fib(n - 2)
print([fib(n) for n in range(15)])

def is_even(n): return True if n == 0 else is_odd(n - 1)
def is_odd(n): return False if n == 0 else is_even(n - 1)
print(is_even(100), is_odd(7))

# Decorators with arguments and functools-free wraps
def repeat(times):
    def decorate(fn):
        def wrapper(*args, **kwargs):
            return [fn(*args, **kwargs) for _ in range(times)]
        wrapper.__name__ = fn.__name__
        return wrapper
    return decorate

@repeat(3)
def greet(name, punct="!"):
    return "hi " + name + punct
print(greet("bob"), greet("al", punct="?"), greet.__name__)

def trace(fn):
    def wrapper(*args):
        result = fn(*args)
        print(f"{fn.__name__}{args} = {result}")
        return result
    return wrapper

@trace
def add(a, b):
    return a + b
add(2, 3)

# Function attributes and introspection
def documented(a, b=1):
    "Adds things."
    return a + b
documented.tag = "t"
print(documented.__name__, documented.__doc__, documented.__defaults__, documented.tag)
print(callable(documented), callable(3), callable(int))

# Higher-order builtins
words = ["pear", "fig", "banana", "kiwi"]
print(sorted(words, key=len), sorted(words, key=lambda w: w[-1], reverse=True))
print(list(map(len, words)), list(filter(lambda w: "i" in w, words)))
print(max(words, key=len), min(3, 1, 2), max([4, 9, 2]), sum([1, 2, 3], 10))
print(list(zip(words, range(10))), list(enumerate(words, 1)))
print(any(w.startswith("b") for w in words), all(len(w) > 2 for w in words))

# Keyword arguments to builtins and methods
print("a-b-c".split("-", maxsplit=1), "x".join(["1", "2"]), int("ff", 16), int("101", base=2))
print(sorted({3: "c", 1: "a"}.items()), print("sep", "test", sep="|", end="!\n"))

# Deep recursion within the default CPython limit
def depth(n):
    return 0 if n == 0 else 1 + depth(n - 1)
print(depth(900))

# Class scope does not leak into methods or comprehensions in methods
class Scope:
    y = 10
    values = [1, 2]
    def method(self):
        return y_global
y_global = "global y"
print(Scope().method(), Scope.values)
