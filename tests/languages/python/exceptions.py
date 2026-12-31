# raise, try, except, else, finally and with.
def divide(a, b):
    try:
        result = a / b
    except ZeroDivisionError as e:
        print("caught:", e, type(e).__name__)
        return None
    else:
        print("no error")
        return result
    finally:
        print("finally", a, b)

print(divide(6, 3))
print(divide(1, 0))

# else runs only when the body raised nothing, even if a handler finished normally.
for n in (2, 0):
    try:
        1 / n
    except ZeroDivisionError:
        print("handled", n)
    else:
        print("else", n)

class AppError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code

def risky(n):
    if n == 1:
        raise ValueError("bad value")
    if n == 2:
        raise AppError(42, "app failed")
    if n == 3:
        return {}["missing"]
    if n == 4:
        return [1, 2][5]
    if n == 5:
        return undefined_name
    if n == 6:
        return "a" + 1
    if n == 7:
        return int("x7")
    if n == 8:
        return None.attr
    if n == 9:
        assert n < 5, "n too big"
    return n

for n in range(10):
    try:
        print(n, "->", risky(n))
    except AppError as e:
        print(n, "AppError", e.code, e, e.args)
    except (ValueError, KeyError) as e:
        print(n, type(e).__name__, repr(e), str(e))
    except LookupError as e:
        print(n, "LookupError family:", type(e).__name__, e)
    except Exception as e:
        print(n, type(e).__name__, e)

# finally runs on break, continue and return, and its return wins.
def loop_with_finally():
    out = []
    for i in range(5):
        try:
            if i == 1:
                continue
            if i == 3:
                break
            out.append(i)
        finally:
            out.append(f"f{i}")
    return out
print(loop_with_finally())

def finally_overrides():
    try:
        return "try"
    finally:
        return "finally"
print(finally_overrides())

def swallow():
    for i in range(3):
        try:
            raise RuntimeError(i)
        finally:
            if i < 2:
                continue
            break
    return "swallowed"
print(swallow())

# Re-raise, chaining and context
def chained():
    try:
        try:
            {}["k"]
        except KeyError as e:
            raise ValueError("converted") from e
    except ValueError as e:
        return (type(e.__cause__).__name__, str(e), e.__cause__.args)
print(chained())

def context():
    try:
        try:
            1 / 0
        except ZeroDivisionError:
            raise KeyError("during")
    except KeyError as e:
        return type(e.__context__).__name__
print(context())

def reraise():
    try:
        try:
            raise TypeError("inner")
        except TypeError:
            print("logging")
            raise
    except TypeError as e:
        return f"outer got {e}"
print(reraise())

# Exception variables are cleared after the handler
try:
    raise IndexError("x")
except IndexError as err:
    pass
try:
    err
except NameError as e:
    print("err cleared:", e)

# with statements
class Resource:
    def __init__(self, name, suppress=False):
        self.name = name
        self.suppress = suppress
    def __enter__(self):
        print("enter", self.name)
        return self.name.upper()
    def __exit__(self, kind, value, tb):
        print("exit", self.name, kind.__name__ if kind else None, value)
        return self.suppress

with Resource("a") as r:
    print("inside", r)
with Resource("b", suppress=True):
    raise ValueError("suppressed")
print("after suppress")
try:
    with Resource("c") as r1, Resource("d") as r2:
        print(r1, r2)
        raise KeyError("boom")
except KeyError as e:
    print("propagated", e)

def early():
    with Resource("e"):
        return "returned"
print(early())

# Exceptions as values
e = ValueError("a", 1)
print(e.args, str(e), repr(e), isinstance(e, Exception), issubclass(ValueError, Exception))
print(repr(KeyError("k")), str(KeyError("k")), str(Exception()), repr(Exception()))

# Raising a class instantiates it
try:
    raise StopIteration
except StopIteration as e:
    print("class raised", type(e).__name__, e.args)

# Errors from builtins carry CPython's messages
for thunk in [lambda: 1 // 0, lambda: 1 % 0, lambda: [].pop(), lambda: int("12a"),
              lambda: float("x"), lambda: (1, 2) + [3], lambda: len(5), lambda: 5(),
              lambda: [][0], lambda: "abc"[10], lambda: {}.pop("z"), lambda: 2 ** -1 / 0,
              lambda: "x" * "y", lambda: hash([]), lambda: iter(3), lambda: next(iter([])),
              lambda: object().missing, lambda: abs("s"), lambda: chr(-1), lambda: min([])]:
    try:
        thunk()
    except Exception as e:
        print(type(e).__name__ + ":", e)

# Nested functions and exceptions through several frames
def level3(): raise RuntimeError("deep")
def level2(): level3()
def level1():
    try:
        level2()
    except RuntimeError as e:
        return "caught " + str(e)
print(level1())

# try/except inside a loop that keeps running
total = 0
for item in [1, "2", 3, None, 5]:
    try:
        total += item
    except TypeError:
        total += 100
print(total)

# The operating system and warning classes of the builtin hierarchy.
for cls in (BlockingIOError, ChildProcessError, InterruptedError, ProcessLookupError, TimeoutError,
            ConnectionError, BrokenPipeError, ConnectionAbortedError, ConnectionRefusedError,
            ConnectionResetError, UnicodeTranslateError, BytesWarning, EncodingWarning, FutureWarning,
            ImportWarning, PendingDeprecationWarning, ResourceWarning, SyntaxWarning, UnicodeWarning):
    print(cls.__name__, [c.__name__ for c in cls.__mro__[1:-2]])
try:
    raise ConnectionResetError(104, "reset")
except ConnectionError as e:
    print(type(e).__name__, isinstance(e, OSError), e.args)

# OSError names its arguments and formats itself from them.
for e in (OSError(2, "No such file"), OSError(13, "Denied", "/x"), OSError("plain"), OSError(), TimeoutError("timed out"),
          ConnectionRefusedError(111, "Connection refused")):
    print(repr(e), "|", str(e), "|", e.errno, e.strerror, e.filename, e.args)
