# Exceptions inside a generator's try reach its handlers from every source.
import math
log = []
def sources():
    for make in (lambda: 1 // 0, lambda: math.sqrt(-1), lambda: int("x"), lambda: [][3],
                 lambda: {}["k"], lambda: len(5), lambda: None.missing, lambda: next(iter(())),
                 lambda: 1.0 / 0, lambda: "a" + 1, lambda: undefined_name):
        try:
            yield make()
        except Exception as e:
            yield type(e).__name__
print(list(sources()))

# handlers nearer than the generator's see the exception first
class Probe:
    @property
    def missing(self): raise AttributeError("no")
    def __getitem__(self, i):
        if i > 1: raise IndexError
        return i
def nearer():
    try:
        yield hasattr(Probe(), "missing")
        yield getattr(Probe(), "missing", "default")
        yield list(Probe())
        yield next(iter(()), "end")
        try:
            raise KeyError("inner")
        except KeyError as e:
            yield "inner " + str(e)
        with open("/nonexistent/file") as f:
            yield "unreachable"
    except OSError as e:
        yield "outer " + type(e).__name__
print(list(nearer()))

# nested generators: the inner one's exception reaches the outer one's handler
def inner():
    try:
        yield 1
        raise ValueError("from inner")
    finally:
        log.append("inner finally")
def middle():
    yield from inner()
def outer():
    try:
        for x in middle():
            yield x
    except ValueError as e:
        yield "outer caught " + str(e)
    try:
        yield sum(v for v in inner())
    except ValueError as e:
        yield "again " + str(e)
print(list(outer()), log)

# a failing import inside a generator, and a function that raises through one
def importing():
    try:
        import no_such_module_here
        yield "imported"
    except ImportError as e:
        yield type(e).__name__
print(list(importing()))
def thrower(): raise RuntimeError("deep")
def calls():
    try:
        yield 1
        thrower()
    except RuntimeError as e:
        yield str(e)
    yield [x for x in protected_items()]
def protected_items():
    try:
        yield 1
        yield 2
    finally:
        log.append("items done")
print(list(calls()), log[-1])

# an exception no handler in the generator takes leaves it, through finally
def leaking():
    try:
        yield 1
        raise KeyError("leak")
    except ValueError:
        yield "wrong"
    finally:
        log.append("leak finally")
g = leaking()
next(g)
try:
    next(g)
except KeyError as e:
    print("leaked", e, log[-1], next(g, "finished"))

# a generator with handlers consumed inside another function's try
def raising_gen():
    try:
        yield 1
    finally:
        pass
    raise IndexError("after")
def consume():
    try:
        return list(raising_gen())
    except IndexError as e:
        return "consumer caught " + str(e)
print(consume())
