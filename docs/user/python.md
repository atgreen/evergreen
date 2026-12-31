# Evergreen Python

`egpy` runs Python 3 source with the same native compilers, garbage
collector and runtime as `egcl`, `egscm` and `egclj`. It is not
CPython. It is a standalone executable with its own parser and object
model, written in Common Lisp and compiled to Evergreen Core. It can
run CPython 3.14's standard library from an installed CPython and,
through an adapter library, load extension modules built for CPython
3.14, NumPy among them.

On Linux x86-64, install the [source build prerequisites](../../README.md#getting-egcl).
From an `eg-lisp` checkout, run

```sh
cargo fetch --locked
make egpy
```

This also builds `target/release/egcl`. Copy `target/release/egpy` to
a compatible system and run it without a source tree, SBCL or CPython.
Keep any `.py` modules your program imports next to the program.

## Try it

```console
$ target/release/egpy
Evergreen Python ...
>>> def add2(x):
...     return x + 2
...
>>> add2(40)
42
```

Type `exit()` or press Ctrl-D to leave. Prompts go to standard error.
`egpy -i < file` reads standard input as a REPL session even when it is
not a terminal, echoing each expression's value.

| Command | Effect |
| --- | --- |
| `egpy program.py arg ...` | Run a file. `sys.argv` holds the script name and arguments. |
| `egpy -c 'print(6 * 7)'` | Run a string. |
| `egpy < program.py` | Run standard input as a program. |
| `egpy -i` | Start the REPL even when standard input is not a terminal. |
| `egpy -m package arg ...` | Run a module or a package's `__main__.py` found on the search path. |
| `egpy --tier t1 ...` | Use only the baseline compiler. `t2` forces the optimizing compiler. The default `auto` starts with T1 and promotes hot functions. |

Run `target/release/egpy examples/python/primes.py` for a generator, a
class with special methods and a caught `TypeError`. Run
`target/release/egpy examples/words/count.py < examples/words/input.txt`
for the [shared word count](../../tests/languages/README.md#one-input-four-word-counters).

## Investigate an error

A syntax error is reported before any statement runs. An uncaught
exception exits with status 1 after printing the innermost failing
statement and the exception, for example

```text
deep.py:3:5: TypeError: unsupported operand type(s) for +: 'int' and 'str'
```

Chained exceptions print each link with CPython's "direct cause" and
"during handling" separators. `sys.exit(n)` sets the exit status. At
the REPL an error leaves earlier definitions in place, so define the
missing name and retry. Full multi-frame tracebacks are not printed yet.

The `evergreen` module exposes the runtime:
`evergreen.function_tier(f)` returns 0 before the first call, 1 for
T1 and 2 for T2, `evergreen.collect_garbage()` forces a full
collection and `evergreen.allocated_bytes()` reports allocation.

## How Python reaches the native compilers

Each Python function becomes one native Core function. A name is
classified for the whole function, as Python requires: a local lives in
a native home, a local captured by an inner function lives in a shared
cell, and globals are cells looked up once at compile time. Small and
large integer `+` and `-` are inline Core operations behind an integer
guard. Integer comparisons and `for i in range(a, b)` counters are
inline behind a small integer guard. Everything else calls runtime
helpers that implement Python's protocols on the live class, so a
method assigned after compilation is seen on the next call.

T2 speculates on the operand types T1 observed. When a guess fails,
for example a large integer reaching a function warmed on small ones,
execution falls back to T1 without repeating side effects. After eight
misses the function stays in T1. `make test-language-recovery` checks
this in all four languages.

The runtime helpers themselves are Common Lisp. A saved executable runs
the code it loaded in T1 and never promotes it, so on x86-64 the build
compiles every runtime function with T2 before it saves `egpy`. On
other machines the runtime stays in T1.

A generator is a state machine: one native function that jumps to the
code after its last `yield`. `next()` and `for` call that function
directly, with no thread and no extra frame. An exception raised inside
a `try` leaves the function, and the generator is reentered at the
handler.

## What works

Every row is checked by a program that must print exactly what CPython
prints, in T1, T2 and automatic mode (`make test-egpy`).

| Area | Test program | Behavior |
| --- | --- | --- |
| Control flow | [control.py](../../tests/languages/python/control.py) | `if`, `while` and `for` with `else`, `break`, `continue`, chained comparisons, truth of builtin values, assignment expressions, arbitrary precision integers |
| Classes | [classes.py](../../tests/languages/python/classes.py) | Inheritance with C3 order, zero argument `super()`, properties, class and static methods, operator and container protocols, `__init_subclass__`, class decorators |
| Exceptions | [exceptions.py](../../tests/languages/python/exceptions.py) | `try`, `except`, `else`, `finally`, `raise ... from`, implicit context, bare `raise`, `with` |
| Calls and scope | [calls.py](../../tests/languages/python/calls.py) | Positional-only, keyword-only, defaults, `*args`, `**kwargs`, closures, `global`, `nonlocal`, `UnboundLocalError`, decorators |
| Containers | [containers.py](../../tests/languages/python/containers.py) | `list`, `tuple`, ordered `dict` with views, `set`, `frozenset`, `range`, slicing, unpacking, comprehensions |
| Text and numbers | [strings.py](../../tests/languages/python/strings.py) | `str` methods, f-strings, `str.format`, `%` formatting, float `repr` and rounding, `bytes` |
| Generators | [generators.py](../../tests/languages/python/generators.py), [modes](../../tests/languages/python-generators.py) | `yield`, `send`, `throw`, `close`, `yield from`, `return` values, PEP 479, lazy generator expressions |
| Generator lifetime | [generator_states.py](../../tests/languages/python/generator_states.py) | A generator that raises is finished wherever the exception is caught: `except`, `finally`, `with`, `hasattr`, `getattr`, `__getitem__` iteration; reentry through other generators |
| Exception sources | [generator_sources.py](../../tests/languages/python/generator_sources.py) | A generator's `try` catches errors from arithmetic, builtins, imports, nested generators and called functions, after any nearer handler |
| Suspended handlers | [generator_handlers.py](../../tests/languages/python/generator_handlers.py) | `yield` inside `try`, `except`, `else`, `finally` and `with`; `break`, `continue` and `return` through cleanups; `close()` running `finally` and `__exit__`; `sys.exc_info()` |
| Builtin subclasses | [subclasses.py](../../tests/languages/python/subclasses.py) | Classes derived from `list`, `dict`, `float`, `int`, `str`, `tuple` and `set`: inherited methods and operators, `super()`, `__new__`, hashing and comparison with plain values |
| Metaclasses | [metaclasses.py](../../tests/languages/python/metaclasses.py) | Classes derived from `type`: `__prepare__` with a namespace object, `__new__`, `__init__`, `__call__`, special methods and properties on the metaclass, `type(name, bases, dict)`, subclasses of `property` and `classmethod` |
| Pattern matching | [match_statement.py](../../tests/languages/python/match_statement.py) | `match` with literal, capture, sequence, mapping, class, OR and AS patterns, guards and starred names |
| Builtin types | [builtin_types.py](../../tests/languages/python/builtin_types.py) | `complex`, `bytearray`, `memoryview`, `exec`, `eval`, `compile`, class body order, the object protocol, `sys`, `itertools`, `posix` |
| Library support | [library_support.py](../../tests/languages/python/library_support.py) | Text encodings and error handlers, `memoryview` as a window, `X \| Y`, annotations, `__subclasses__` |
| Async statements | [async_statements.py](../../tests/languages/python/async_statements.py) | `async with` and `async for`, driven by hand |
| Modern strings | [fstring_nesting.py](../../tests/languages/python/fstring_nesting.py) | f-strings that reuse their quotes (PEP 701), template strings `t"..."` (PEP 750) |
| Namespaces | [namespaces.py](../../tests/languages/python/namespaces.py) | Live `globals()`, class-body `locals()`, `vars()` and `__dict__`; `import builtins` |
| Standalone use | [python.py](../../tests/languages/python.py) | Empty directory, no PATH, closures across GC, REPL recovery, exit codes |

A `.py` file next to the program, or in a package directory with
`__init__.py`, can be imported, with relative imports. Directories in
the `PYTHONPATH` environment variable are searched after the program's
own.

### The standard library

`egpy` has no library of its own beyond a few modules: `math`, `sys`,
`time`, `evergreen`, `itertools`, `errno`, `posix` and `atexit`. It
runs CPython 3.14's library from an installed CPython instead. Put its
directory on `PYTHONPATH`:

```sh
lib=$(python3.14 -c 'import sysconfig; print(sysconfig.get_path("stdlib"))')
PYTHONPATH=$lib:$lib/lib-dynload egpy -c 'import re, enum, collections; print(re.findall(r"\d+", "a1b22"))'
```

`make test-egpy-capi` compares these with CPython 3.14, program by
program: `enum`, `os`, `os.path`, `stat`, `collections`, `functools`,
`operator`, `contextlib`, `warnings`, `abc`, `copy`, `weakref`,
`keyword`, `reprlib`, `types`, `re`, `io`, `typing` and `inspect`.
Beyond those, these modules import but are not tested: `json`,
`textwrap`, `datetime`, `pathlib`, `argparse`, `heapq`, `bisect`,
`struct`, `shutil`, `glob`, `fnmatch`, `pickle`, `calendar`, `pprint`,
`uuid`, `difflib`, `html`, `urllib.parse`, `socket`, `threading`,
`queue`, `configparser` and `xml.etree.ElementTree`. These do not
import yet: `random`, `string`, `fractions`, `decimal`, `logging`,
`unittest`, `traceback`, `subprocess`, `asyncio`, `base64`, `hashlib`,
`csv`, `gzip`, `zipfile`, `sqlite3` and `ctypes`. A module that needs
a C module CPython compiles into its interpreter works only where
`egpy` has its own version of it: the
[C-API adapter page](../developer/python-capi.md) lists them.

With the adapter built (`make egpy-capi`) and the installed CPython's
`site-packages` on `PYTHONPATH` as well, `import numpy` works:

```sh
site=$(python3.14 -c 'import numpy, os; print(os.path.dirname(os.path.dirname(numpy.__file__)))')
PYTHONPATH=$lib:$lib/lib-dynload:$site egpy -c 'import numpy; print(numpy.arange(6).reshape(2, 3).sum(axis=0))'
```

That takes about 14 seconds, nearly all of it compiling NumPy's and the
library's Python modules from source: `egpy` keeps no compiled files.

## Known gaps

- A generator compiles to a native state machine when each `yield` is
  a whole statement or the value of an assignment, including inside
  `try` and `with`. Generator expressions always do. A `yield` nested
  in a larger expression, such as `print((yield))`, or in a `lambda`
  runs the generator on its own thread, at about 10 µs per `yield`. It
  keeps that thread until exit if it is abandoned while suspended.
  `evergreen.generator_kind(g)` reports `native` or `thread`.
- An abandoned suspended generator is not closed when it is collected,
  so its `finally` blocks and `__exit__` methods run only through an
  explicit `close()`.
- A class can derive from `int`, `float`, `str`, `bytes`, `tuple`,
  `frozenset`, `list`, `dict` or `set`. Builtin functions that insist on
  an exact builtin value, rather than using its methods, may still
  reject such an instance.
- There is no `except*`. Annotations of a function are evaluated when
  `__annotations__` is first read, and those of a class when its body
  runs. One that names something not defined yet becomes that name as
  a string. `async def`, `await`, `async for` and `async with` work,
  but there is no event loop: `asyncio` is untested.
- `egpy` always runs in UTF-8 mode, like `python -X utf8`. It cannot
  hold a lone surrogate in a string, so the `surrogateescape` handler
  keeps an undecodable byte as the character of the same number.
- An instance's `__dict__` and a module's globals do not keep
  insertion order. A class body does.
- There are no frame, traceback or code objects. `sys._getframe()`
  returns an object that says nothing about the caller, an error shows
  one location and not a call chain, and `tokenize`, `ast.parse`,
  `inspect.getsource` and `dis` can be imported but not used.
- Extension modules compiled for CPython 3.14 are imported through the
  [C-API adapter](../developer/python-capi.md) (`make egpy-capi`). Its
  page lists what does not work, starting with Python subclasses of a
  C type.
- Start-up takes 0.4 s, and a program that imports much of CPython's
  library waits while it is compiled: `import typing` takes about
  2.6 s.
- Python threads are not supported.

## Measurements

On one Linux x86-64 workstation with CPython 3.15.3 (`time.perf_counter`,
best of three runs for the first two rows and of five for the rest):

| Workload | CPython | egpy |
| --- | --- | --- |
| `fib(30)`, recursive calls | 0.107 s | 0.123 s |
| 10 million iterations with `%` and `+=` | 0.558 s | 0.239 s |
| `sum` over a 1,000,000 item generator | 0.046 s | 0.090 s |
| `sum(x * x for x in range(1_000_000))` | 0.083 s | 0.102 s |
| Create and drain 20,000 one-item generators | 0.002 s | 0.012 s |
| `sum` over 1,000,000 yields inside `try`/`finally` | 0.046 s | 0.156 s |
| `list(range(1_000_000))` | 0.050 s | 0.010 s |
| `for` over a 300,000 item list with `%` and `+=` | 0.013 s | 0.012 s |
| `sorted` of 200,000 strings | 0.017 s | 0.115 s |
| Count 200,000 words with `d[w] = d.get(w, 0) + 1` | 0.015 s | 0.074 s |
| `",".join` of 200,000 strings | 0.002 s | 0.009 s |

A method call on a builtin object, such as `d.get(w)`, costs about
200 ns against CPython's 45 ns. Sorting and joining freshly made
strings are about three times slower for the first second of a run,
until the collector has tenured them.

Importing is where `egpy` is far behind, because it compiles each
module from source on every run (CPython 3.14, one run each):

| Import | CPython | egpy |
| --- | --- | --- |
| Nothing: `-c pass` | 0.03 s | 0.45 s, 195 MB |
| `enum` | 0.03 s | 1.4 s |
| `typing` | 0.04 s | 2.6 s |
| `re` | 0.04 s | 3.1 s |
| `inspect` | 0.07 s | 6.3 s |
| `numpy` | 0.13 s, 28 MB | 14 s, 864 MB |
