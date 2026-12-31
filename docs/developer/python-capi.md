# The egpy C-API adapter

`egpy` can import extension modules compiled for CPython 3.14 on Linux
x86-64, unchanged. The adapter is a C library, `libegpycapi.so`, that
defines CPython's C API over `egpy`. It does not contain or load
CPython: an installed CPython 3.14 supplies only the header files the
adapter is compiled against and the extension modules themselves.

An unmodified NumPy wheel imports and computes with it. The
[status](#status) section says what is tested, and
[known not to work](#known-not-to-work) says what is not there.

## Build and try it

```sh
make egpy-capi          # target/release/egpy and target/release/libegpycapi.so
make test-egpy-capi     # needs python3.14 on PATH, or PYTHON314=/path/to/python3.14
```

`PYTHON314_CONFIG` names the `python3.14-config` whose headers the
adapter is compiled against. At run time `egpy` looks for
`libegpycapi.so` next to its own executable, or where the `EGPY_CAPI`
environment variable says. It loads the library on the first import of
an extension module, so a program that imports none pays nothing.

An extension module is found like any other module, in the program's
directory and then in each `PYTHONPATH` directory. In one directory a
package comes first, then an extension module
(`name.cpython-314-x86_64-linux-gnu.so`, `name.abi3.so`, `name.so`),
then `name.py`, as in CPython.

## How objects cross the boundary

C code only ever sees real C objects with CPython 3.14's layouts. The
adapter allocates them with `malloc` and frees them by reference count,
so they never move. `egpy` objects stay in `egpy`'s moving heap and C
never holds their addresses.

| Value | From `egpy` to C | From C to `egpy` |
| --- | --- | --- |
| `None`, `True`, `False`, `NotImplemented`, `...` | The C singleton | The `egpy` value |
| `int`, `float`, `complex`, `str`, `bytes` | A new C object with the same value | The `egpy` value |
| `tuple` | A new C tuple of converted items | An `egpy` tuple of converted items |
| `list`, `dict`, `slice` | A new C object holding converted items: a copy | An `egpy` copy |
| A builtin type or exception class | The C type of the same name | The `egpy` type of the same name |
| An object of a type defined in C | Its own pointer | A `py-foreign` instance of a mirror type |
| A type defined in C | Its own pointer | A mirror `py-type` |
| Any other `egpy` object | A proxy object holding a handle | The original object |

A **mirror type** is an `egpy` class made from a C type's name, bases
and slots. Its special methods (`__call__`, `__len__`, `__getitem__`,
`__add__`, `__eq__` and so on, for the slots the C type has) ask C. So
do the special methods the type defines as ordinary methods, such as
`__format__` and `__reduce__`. `__getattr__` forwards every other
attribute. So `len(x)`, `x + y`,
`x.method()` and `isinstance(x, T)` on a C object use the paths `egpy`
already has for instances of Python classes. An exception class made in
C (`PyErr_NewException`) becomes an ordinary `egpy` exception class
with the right bases, and `egpy` makes its instances.

A **proxy** is a C object of type `egpy.object`. Each of its slots
asks `egpy` to do the operation on the object its handle names. The
same `egpy` object always gets the same proxy while C holds a
reference, so C sees one identity, and a proxy that comes back to
`egpy` is the original object again.

### One message buffer

Both sides read and write one byte vector that `egpy` allocates
pinned. `egpy` enters C through one function, `egpy_call`, and C asks
`egpy` through one callback. A request is an operation code and up to
three objects in the encoding above. The receiver decodes the whole
message before it does anything that could send another, so nested
calls in either direction reuse the same buffer. When a message does
not fit, the sender asks for a larger buffer first.

Decoding in `egpy` never calls C. A mirror type that a message
mentions for the first time is created empty and filled in, with a
`TYPEINFO` request, once the message has been decoded.

### Arithmetic between the two sides

The C types the adapter defines for `int`, `float` and the other
builtin values hold a value but ask `egpy` to compute with it. They do
not ask when the other operand is an object of an extension type.
`1e-5 * array` reaches C as `PyNumber_Multiply(float, ndarray)`: if the
`float` slot asked `egpy`, `egpy` would ask the array's `__rmul__`,
which is that same C call, without end. The slot returns
`NotImplemented` instead, as `float` does in CPython, and the array's
own slot does the work. Proxies follow the same rule.

### Lifetimes

- A `py-foreign` owns one reference to its C object. The adapter keeps
  a weak reference to each one. When the collector has dropped a
  wrapper, its reference is released in a batch on the next call into C.
- The collector does not know how much C memory a wrapper holds. When
  the number of live wrappers has doubled since the last check (at
  least 4,096), the adapter runs a nursery collection, and a full one
  if that freed less than half.
- A proxy keeps its `egpy` object alive through a handle table. When
  the proxy's reference count reaches zero, C tells `egpy`, which drops
  the handle the next time it sends a message. Not sooner: the reply
  being decoded may still name it.
- Mirror types and extension modules are never released.

## What EGCL provides

| Need | What is used |
| --- | --- |
| Loading the library and calling it | `egcl-ffi:load-foreign-library`, and the runtime's call primitive (`egcl-prim:foreign-operation 9`) directly with a prebuilt descriptor |
| Calls from C | `egcl-ffi:make-callback` with no arguments and no result |
| Memory C can read that does not move | `egcl-ffi:make-shareable-byte-vector` for the message buffer. C objects are in `malloc` memory. |
| Knowing when a wrapper is dead | `egcl-prim:weak-reference` tokens, checked by the adapter |
| Roots for objects C refers to | An ordinary hash table of handles |
| Symbols for extension modules | The runtime loads libraries privately. The adapter reopens itself with `RTLD_GLOBAL` and loads each extension module itself. |
| Locking | None. See below. |
| The C library, for `posix` | `egcl-ffi:foreign-symbol-pointer` and `foreign-call`, with `foreign-last-error` for `errno` |

Nothing in EGCL's runtime, compiler or FFI was changed for the adapter.

`egpy` does depend on the T2 compiler more than a program that runs in
it: `egpy`'s own runtime is compiled with T2 when `egpy` is built, from
the Core that EGCL kept at load time. A fault in T2 on x86-64 can
therefore break every `egpy` program while EGCL's own checks pass, as
one did while this was written (eg2-3u5a).
`tests/languages/t2-indirect-calls.py`, part of `make test-egpy`,
compiles nine functions that way and compares them with T1.

## Which CPython layouts are reproduced

The adapter is compiled against CPython 3.14's headers and defines
these with the header's own struct definitions, so that code inlined
into an extension (`Py_INCREF`, `Py_TYPE`, `PyTuple_GET_ITEM`,
`PyUnicode_READ` and the like) works on them:

- The object header: reference count and type pointer, with immortal
  reference counts for static objects.
- `PyTypeObject` and `PyHeapTypeObject`, with slot inheritance, method
  resolution order, `PyType_FromSpec` and its relatives, and method,
  member and getset descriptors.
- `int` (`PyLongObject`: tag word and 30-bit digits, any size), `bool`,
  `float`, `complex`.
- `str` in CPython's compact forms (ASCII, Latin-1, UCS-2, UCS-4) with
  the cached UTF-8 form.
- `bytes`, `bytearray` and the buffer protocol for both.
- `tuple`, `list`, `dict` (`ma_used` at CPython's offset; the hash table
  behind it is the adapter's own), `slice`.
- Builtin functions and methods (`PyCFunctionObject`, `PyCMethodObject`)
  with every calling convention, capsules, modules with single-phase
  and multi-phase initialization.
- The builtin exception classes and `PyBaseExceptionObject`.
- The header CPython puts before an object of a type with
  `Py_TPFLAGS_HAVE_GC` or a managed dictionary.
- CPython's internal `PyModuleObject`. Its own extension modules are
  compiled with internal headers and read a module's state and
  definition through inlined accessors.
- The private helpers those modules import: Argument Clinic's
  `_PyArg_UnpackKeywords` and `_PyArg_Parser`, `_PyBytesWriter`,
  `_PyOnceFlag`, `_PyTime_*` conversions and `_Py_ctype_table`
  (`capi/internal.c`).
- `PyDateTime_CAPI`, the table behind the capsule
  `datetime.datetime_CAPI`. CPython's `_datetime` is compiled into its
  interpreter, so the adapter supplies the table. Its constructors call
  the `datetime` module that `egpy` runs. The five types in it have no
  instances: see [known not to work](#known-not-to-work).

Context variables (`PyContextVar_*`): one made in C is a C object with
`get`, `set` and `reset`, because NumPy reads its error state from one
on every ufunc call. One made in Python belongs to `egpy`'s
`contextvars`, and each C call on it is a method call there. NumPy's
print options are such a variable. Either side can use the other's.
There is one context.

The builtin types hold values but not behavior. Arithmetic on `int`,
string formatting, `repr`, hashing a tuple and the like are asked of
`egpy`, with the operands sent by value.

## Cost of crossing

Measured on one Linux x86-64 workstation (`make test-egpy-capi` prints
the `demo` rows):

| What | Time |
| --- | --- |
| The runtime's call primitive, into a C function and back | 0.28 µs |
| A callback from C into `egpy` and back, before any decoding | 0.8 µs |
| `demo.add(i, 1)` from Python: two `int` arguments, one `int` result | 2.2 to 2.7 µs |
| `demo.Counter(i)` then `c.bump()`: one object made, one method call | 14 µs |
| `a + b` on two NumPy arrays of 5 integers | 4.6 µs |
| `a[2]` on a NumPy array: one `numpy.int64` made | 3.2 µs |
| `a.sum()` on a NumPy array of 5 integers | 63 µs |
| `a.sum()` on a NumPy array of 1,000,000 floats | 0.45 ms |

CPython makes the `add` call in about 0.05 µs, the array addition in
0.5 µs, the small sum in 1.3 µs and the large one in
0.45 ms. A method call costs two crossings here, one for the
attribute and one for the call. `a.sum()` costs many more: NumPy
implements it by calling a Python function of its own, which calls
`add.reduce` with seven arguments. Work that stays inside NumPy, such
as the large sum, runs at NumPy's own speed. The
library's own `egcl-ffi:foreign-call` takes 1.4 µs, which is why the
adapter calls the primitive directly.

`import numpy` takes 14 s and a peak of 864 MB, against
0.2 s and 30 MB in CPython. `egpy` compiles the 170 Python modules
NumPy and CPython's library load, from source, on every run: it keeps
no compiled files.

## Status

`make test-egpy-capi` checks, against CPython 3.14 with the same
binaries, in T1, T2 and automatic mode:

- A test extension (`tests/languages/capi/demo.c`): functions with
  positional and keyword arguments, integers of any size, text, bytes
  and containers in both directions, builtin and module-defined
  exceptions, a type with a method, members and a computed attribute,
  and C calling back into Python functions, methods and attributes.
- CPython 3.14's own `_struct` module, from its `lib-dynload`
  directory: `pack`, `unpack`, `calcsize`, `unpack_from`, `iter_unpack`
  and the `Struct` type over 21 formats in every byte order, and its
  errors.
- CPython 3.14's own `_socket` and `select` modules: a TCP echo over
  the loopback interface in one process, with `select.select` and
  `select.poll`, timeouts, `socketpair`, address functions and five
  error cases.
- NumPy 2.5.5 from the installed CPython's `site-packages`, an
  unmodified `cp314` wheel (`tests/languages/capi/numpy_smoke.py`):
  `import numpy`, `(numpy.arange(5) + numpy.arange(5)).tolist()` and
  `numpy.arange(6).reshape(2, 3).sum(axis=0).tolist()`, then shapes,
  indexing and slices, float arithmetic and `@`, `zeros`, `ones`,
  `linspace` and `eye`, sorting, boolean indexing and `where`,
  `sqrt`, `add.reduce`, `prod`, `cumsum`, `astype`, NumPy scalars,
  `repr` and `str` of arrays, and the text of a broadcasting error and
  an index error.
- Six programs on CPython 3.14's own library
  (`tests/languages/stdlib/`): `enum`, `os` with `collections`,
  `functools`, `abc`, `warnings`, `copy` and `weakref`, `re`, `io`,
  `typing`, and `inspect`.

Every program collects garbage between its steps, and prints the same
text.

Memory: making and dropping 100,000 objects of the test extension's C
type leaves at most 4,064 alive at once and none after a collection.
Making and dropping 100,000 NumPy arrays of 100 integers leaves at
most 3,531 alive at once, and the process grows by 0 MB.

The NumPy program takes 15 s in T1, 18 s in automatic mode
and 349 s in T2, which compiles every function of every module with
the optimizing compiler before it runs.

## What `egpy` supplies in place of CPython's built-in C modules

CPython compiles about thirty C modules into its interpreter. They
have no shared object for the adapter to load, so `egpy` has its own:

| Module | Where | Notes |
| --- | --- | --- |
| `posix`, `errno` | `posix.lisp`, over the C library | Files, directories, `stat`, `scandir`, the environment |
| `_sre` | `sre.lisp` and `lib/_sre.py` | A matcher for the opcodes `re` compiles patterns to |
| `_codecs` | `codecs.lisp` | UTF-8, UTF-16, UTF-32, ASCII, Latin-1 and the registry |
| `_io` | `lib/_io.py` | The classes of CPython's own `_pyio` |
| `_typing`, `types.GenericAlias` | `lib/_typing.py` | `TypeVar`, `ParamSpec`, `TypeVarTuple`, `TypeAliasType`, `Generic` |
| `_weakref`, `_thread`, `_contextvars`, `_collections`, `itertools`, `atexit` | `stdlib.lisp`, `lib/*.py` | `_thread` has locks but cannot start a thread |
| `_imp`, `_warnings`, `marshal` | `lib/*.py` | Enough for `importlib` to describe modules |
| `_ast`, `_opcode`, `_tokenize` | `lib/*.py` | The classes and tables only: see below |

The files in `languages/python/lib` are Python and are saved in the
`egpy` image when it is built.

## Known not to work

- **Lists and dicts cross by value.** C sees a copy, and a change C
  makes to it is not seen in `egpy`, and the other way round. A list
  handed to C and returned is an equal list, not the same one.
- **Subclassing a C type in Python** is not supported. NumPy's own
  subclasses of `ndarray` that are written in Python are defined when
  NumPy is imported but cannot be used: `numpy.matrix(...)` and
  `array.view(Subclass)` raise `TypeError`. `recarray`, `memmap` and
  masked arrays are the same kind of class and were not tried.
- **`datetime` objects and NumPy.** `datetime.date` and its relatives
  are `egpy` objects without CPython's C layout. The C API's
  constructors return them, but `PyDate_Check` and its relatives are
  false for every object, so NumPy does not convert a `datetime` to
  `datetime64`.
- **Threads.** There is no lock around C code. An extension must be
  used from one thread at a time. `PyEval_SaveThread` does nothing, and
  `egpy` cannot start a Python thread.
- **Reference cycles** through both heaps are never collected.
- **No frames, tracebacks or code objects.** `PyEval_GetFrame` returns
  NULL and exceptions raised in C carry no traceback.
  `sys._getframe()` returns an object that says nothing about the
  caller.
- **Warnings** raised by C code are dropped.
- **No source tools.** `tokenize`, `ast.parse`, `inspect.getsource`
  and `dis` can be imported but not used.
- **Start-up time.** See the cost of `import numpy` above.
- An attribute `egpy` sets on an extension module is not seen by C, and
  the module's namespace is copied once, when it is imported.
- Other machines and other CPython versions. The layouts are CPython
  3.14's on x86-64 Linux.

## Finding a fault

| Setting | Effect |
| --- | --- |
| `EGPY_TRACE_IMPORT=1` | Print each module as it is first imported |
| `EGPY_TRACE_CAPI=1` | Print each request `egpy` sends to C and each one C sends back |
| `EGPY_LISP_BACKTRACE=1` | Print the Lisp frames of an error inside `egpy`'s runtime |
| `EGPY_DEBUG_BUILD=1 make egpy` | Build with the runtime in T1, whose frames have names |
