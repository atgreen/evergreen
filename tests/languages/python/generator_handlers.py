# Generators that suspend inside try, except, else, finally and with.

log = []

class Manager:
    def __init__(self, name, suppress=False):
        self.name = name
        self.suppress = suppress
    def __enter__(self):
        log.append("enter " + self.name)
        return self.name.upper()
    def __exit__(self, kind, value, tb):
        log.append(f"exit {self.name} {kind.__name__ if kind else None} {value}")
        return self.suppress

def show(label, g):
    print(label, list(g), log)
    log.clear()

# yield in each part of a try statement
def every_part(fail):
    try:
        yield "body"
        if fail:
            raise ValueError("bad")
        yield "body end"
    except ValueError as e:
        yield "except " + str(e)
    else:
        yield "else"
    finally:
        yield "finally"
    yield "after"
show("normal", every_part(False))
show("failing", every_part(True))

# A handler that does not match leaves through finally.
def unmatched():
    try:
        try:
            yield 1
            raise KeyError("k")
        except ValueError:
            yield "wrong"
        finally:
            log.append("inner finally")
    except KeyError as e:
        yield "outer " + repr(e)
show("unmatched", unmatched())

# break, continue and return through finally and with
def leaving():
    for i in range(4):
        try:
            if i == 1:
                continue
            if i == 3:
                break
            yield i
        finally:
            log.append(f"finally {i}")
    with Manager("m"):
        yield "in with"
        return "done"
    yield "unreachable"
g = leaving()
print(list(g), log)
log.clear()
try:
    g = leaving()
    while True:
        next(g)
except StopIteration as e:
    print("return value", e.value)
log.clear()

# finally overrides return and exceptions
def overriding():
    try:
        yield 1
        return "body"
    finally:
        yield 2
        return "finally"
def finish(g):
    try:
        while True:
            print("yielded", next(g))
    except StopIteration as e:
        print("returned", e.value)
finish(overriding())
def swallowing():
    for i in range(2):
        try:
            yield i
            raise RuntimeError("lost")
        finally:
            continue
    yield "end"
show("swallow", swallowing())

# with, suppression and exceptions raised into the body
def managed(suppress):
    with Manager("a", suppress) as name, Manager("b"):
        yield name
        raise IndexError("in with")
    yield "after with"
show("suppress", managed(True))
try:
    show("propagate", managed(False))
except IndexError as e:
    print("propagated", e, log)
    log.clear()

# throw lands in the handler around the suspension point
def catcher():
    while True:
        try:
            x = yield "ready"
            log.append(f"got {x}")
        except ValueError as e:
            log.append("caught " + str(e))
            yield "handled"
c = catcher()
print(next(c), c.send(1), c.throw(ValueError("v")), next(c), log)
log.clear()
try:
    c.throw(KeyError("k"))
except KeyError as e:
    print("escaped", e, next(c, "finished"))

# close runs finally and with exits, and handlers see GeneratorExit
def closing():
    with Manager("c"):
        try:
            yield 1
            yield 2
        finally:
            log.append("closing finally")
g = closing()
next(g)
g.close()
print("closed", log, next(g, "finished"))
log.clear()
def stubborn():
    try:
        yield 1
    except GeneratorExit:
        yield "ignored"
g = stubborn()
next(g)
try:
    g.close()
except RuntimeError as e:
    print("close:", e)
def catching_exit():
    try:
        yield 1
    except GeneratorExit:
        log.append("saw GeneratorExit")
        raise
g = catching_exit()
next(g)
print(g.close(), log)
log.clear()
g = catching_exit()
print("close before start", g.close(), log)

# bare raise and exception context inside a suspended handler
def reraising():
    try:
        raise ValueError("first")
    except ValueError:
        yield "in handler"
        raise
g = reraising()
print(next(g))
try:
    next(g)
except ValueError as e:
    print("reraised", e)
def chaining():
    try:
        raise ValueError("cause")
    except ValueError:
        yield "between"
        raise KeyError("effect")
g = chaining()
next(g)
try:
    next(g)
except KeyError as e:
    print("context", repr(e.__context__))
def outside_handler():
    yield 1
    raise
g = outside_handler()
try:
    raise ZeroDivisionError("caller")
except ZeroDivisionError:
    next(g)
    try:
        next(g)
    except ZeroDivisionError as e:
        print("sees caller's exception", e)

# The exception being handled does not leak to the caller.
import sys
def exc_info_probe():
    try:
        raise ValueError("inner")
    except ValueError:
        yield sys.exc_info()[1]
        yield sys.exc_info()[1]
g = exc_info_probe()
print("inside", repr(next(g)), "caller", sys.exc_info())
print("inside again", repr(next(g)))

# StopIteration inside the body is caught by its own handler (PEP 479 only
# applies when it escapes).
def stop_inside():
    try:
        next(iter([]))
    except StopIteration:
        yield "caught StopIteration"
    yield from stop_inside_helper()
def stop_inside_helper():
    try:
        yield 1
    finally:
        log.append("helper finally")
show("stop", stop_inside())
def escaping():
    try:
        yield 1
        raise StopIteration
    finally:
        log.append("escaping finally")
try:
    list(escaping())
except RuntimeError as e:
    print("PEP 479", e, repr(e.__cause__), log)
    log.clear()

# Lisp level errors are Python exceptions in handlers too.
def arithmetic():
    for d in [1, 0]:
        try:
            yield 10 // d
        except ZeroDivisionError as e:
            yield "zero: " + str(e)
show("arith", arithmetic())

# A loop inside a try keeps its iterator across suspension.
def loops():
    try:
        for i in range(3):
            for j in "ab":
                yield f"{i}{j}"
                if i == 1 and j == "b":
                    raise LookupError("stop")
    except LookupError:
        yield "stopped"
show("loops", loops())

# More exits: yield from delegates, nested handlers, failing __enter__
def inner():
    try:
        yield 1
        yield 2
    finally:
        log.append("inner finally")
def outer():
    yield from inner()
g = outer(); next(g); g.close(); print("delegate closed", log); log.clear()

def loopy(n):
    total = 0
    i = 0
    while True:
        i += 1
        try:
            if i % 3 == 0:
                continue
            if i > n:
                break
            yield i
        except ZeroDivisionError:
            pass
        finally:
            total += 1
    yield total
print(sum(loopy(30000)))

def region_inside():
    for i in range(5):
        try:
            try:
                if i == 3:
                    break
                1 / (i - 1)
            except ZeroDivisionError:
                yield "zero"
                continue
            yield i
        finally:
            log.append(i)
print(list(region_inside()), log); log.clear()

def closures():
    fs = []
    try:
        for i in range(3):
            fs.append(lambda: i * 10)
            yield i
    finally:
        yield [f() for f in fs]
print(list(closures()))

def nested_except():
    try:
        raise ValueError("a")
    except ValueError as a:
        try:
            yield "x"
            raise KeyError("b")
        except KeyError as b:
            yield repr(b.__context__)
        yield repr(a)
    try:
        print(a)
    except NameError as e:
        yield "unbound " + str(e)
print(list(nested_except()))

class Bad:
    def __enter__(self): raise OSError("no enter")
    def __exit__(self, *a): print("should not exit")
def entering():
    try:
        with Bad():
            yield 1
    except OSError as e:
        yield str(e)
print(list(entering()))

def ret_in_with():
    class M:
        def __enter__(self): return self
        def __exit__(self, *a): log.append("exit"); return True
    for i in range(3):
        with M():
            if i == 1:
                return "r"
            yield i
            raise ValueError
g = ret_in_with()
try:
    while True: print(next(g))
except StopIteration as e: print("value", e.value, log)
log.clear()

def throw_into_finally():
    try:
        yield 1
    finally:
        yield "cleanup"
g = throw_into_finally(); next(g)
print(g.throw(ValueError("x")))
try: next(g)
except ValueError as e: print("after finally", e)

def send_in_try():
    acc = []
    try:
        while True:
            acc.append((yield len(acc)))
    except GeneratorExit:
        log.append(tuple(acc))
s = send_in_try(); next(s); s.send("a"); s.send("b"); s.close(); print(log)
