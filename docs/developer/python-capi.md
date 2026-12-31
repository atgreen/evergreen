# The egpy C-API adapter

`egpy` can import extension modules compiled for CPython 3.14 on Linux
x86-64, unchanged. The adapter is a C library, `libegpycapi.so`, that
defines CPython's C API over `egpy`. It does not contain or load
CPython: an installed CPython 3.14 supplies only the header files the
adapter is compiled against and the extension modules themselves.

This is work in progress toward importing NumPy. The
[status](#status) section says what works today.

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
| `int`, `float`, `str`, `bytes` | A new C object with the same value | The `egpy` value |
| `tuple` | A new C tuple of converted items | An `egpy` tuple of converted items |
| `list`, `dict`, `slice` | A new C object holding converted items: a copy | An `egpy` copy |
| A builtin type or exception class | The C type of the same name | The `egpy` type of the same name |
| An object of a type defined in C | Its own pointer | A `py-foreign` instance of a mirror type |
| A type defined in C | Its own pointer | A mirror `py-type` |
| Any other `egpy` object | A proxy object holding a handle | The original object |

A **mirror type** is an `egpy` class made from a C type's name, bases
and slots. Its special methods (`__call__`, `__len__`, `__getitem__`,
`__add__`, `__eq__` and so on, for the slots the C type has) ask C, and
`__getattr__` forwards every other attribute. So `len(x)`, `x + y`,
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

Nothing in EGCL's runtime, compiler or FFI was changed.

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

The builtin types hold values but not behavior. Arithmetic on `int`,
string formatting, `repr`, hashing a tuple and the like are asked of
`egpy`, with the operands sent by value.

## Cost of crossing

Measured on one Linux x86-64 workstation (`make test-egpy-capi` prints
the last two):

| What | Time |
| --- | --- |
| The runtime's call primitive, into a C function and back | 0.28 µs |
| A callback from C into `egpy` and back, before any decoding | 0.8 µs |
| `demo.add(i, 1)` from Python: two `int` arguments, one `int` result | 2.3 to 2.6 µs |
| `demo.Counter(i)` then `c.bump()`: one object made, one method call | 13 µs |

CPython makes the `add` call in about 0.05 µs. A method call costs two
crossings here, one for the attribute and one for the call. The
library's own `egcl-ffi:foreign-call` takes 1.4 µs, which is why the
adapter calls the primitive directly.

## Status

`make test-egpy-capi` checks, against CPython 3.14 with the same
binaries, in T1, T2 and automatic mode:

- A test extension (`tests/languages/capi/demo.c`): functions with
  positional and keyword arguments, integers of any size, text, bytes
  and containers in both directions, builtin and module-defined
  exceptions, a type with a method, members and a computed attribute,
  and C calling back into Python functions, methods and attributes.
  The program collects garbage between steps.
- CPython 3.14's own `_struct` module, from its `lib-dynload`
  directory: `pack`, `unpack`, `calcsize`, `unpack_from`, `iter_unpack`
  and the `Struct` type over 21 formats in every byte order, and its
  errors.
- CPython 3.14's own `_socket` and `select` modules: a TCP echo over
  the loopback interface in one process, with `select.select` and
  `select.poll`, timeouts, `socketpair`, address functions and five
  error cases.
- Memory: making and dropping 100,000 objects of the C type leaves at
  most 4,064 alive at once and none after a collection.

## Known not to work

- **Lists and dicts cross by value.** C sees a copy, and a change C
  makes to it is not seen in `egpy`, and the other way round. A list
  handed to C and returned is an equal list, not the same one.
- **Threads.** There is no lock around C code. An extension must be
  used from one thread at a time. `PyEval_SaveThread` does nothing.
- **Reference cycles** through both heaps are never collected.
- **Subclassing a C type in Python** is not supported.
- **No frames, tracebacks or code objects.** `PyEval_GetFrame` returns
  NULL and exceptions raised in C carry no traceback.
- **Warnings** raised by C code are dropped.
- **Sets** do not cross yet.
- An attribute `egpy` sets on an extension module is not seen by C, and
  the module's namespace is copied once, when it is imported.
- Other machines and other CPython versions. The layouts are CPython
  3.14's on x86-64 Linux.
