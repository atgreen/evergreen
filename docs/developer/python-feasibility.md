# Python on Evergreen Core

> **Status.** The experiment below led to `egpy`, a standalone Python
> executable on `eg-lisp`. See the [user guide](../user/python.md) for
> what it supports and [the checks](../../tests/languages/README.md#native-python).

**Recommendation.** Try a standalone native Python subset as a separate
project. The current three-language goal can proceed unchanged. Reuse the
native compiler, memory manager and executable packaging. Give Python its
own parser, name resolution, object model and standard library. Decide
separately whether existing CPython extension modules are a requirement.

## One measured result

```sh
make
python3 tests/languages/python-feasibility.py
```

The [Python reference program](../../tests/languages/python-feasibility.py)
returns a closure whose body is `x or fallback`. That expression preserves
the identity of the selected operand, and deciding whether `x` is true can
run a method on its type. See [Boolean operations](https://docs.python.org/3.14/reference/expressions.html#boolean-operations)
and [special method lookup](https://docs.python.org/3.14/reference/datamodel.html#special-method-lookup).

The [Core fixture](../../tests/languages/python-feasibility.lisp) builds the
same choice by hand with the [shared builder](../../languages/core.lisp).
The outer function returns. Before each call the test changes the truth
method on the same simulated type and forces a full collection. The
compiled closure invokes a helper, compares its result and returns the
chosen object. Its code stays installed across all four calls.

| Method result | CPython 3.14.11 | Native T1 | Assigned T2 | Cumulative method calls |
| --- | --- | --- | --- | ---: |
| False | fallback | fallback | fallback | 1 |
| True | input | input | input | 2 |
| Invalid value | error | error | error | 3 |
| False | fallback | fallback | fallback | 4 |

The fixture models a single method slot with a Lisp structure. It checks
the error outcome using a host condition. CPython raises TypeError. This
experiment does not parse Python, implement TypeError, test automatic
promotion or measure Python performance. It demonstrates that the existing
Core operations can preserve object identity, observe a changed method and
retain a captured value through GC without a backend change.

## Where the work goes

| Area | Existing support | Python work |
| --- | --- | --- |
| Source | Source positions and standalone CLI patterns | Tokenize [indentation](https://docs.python.org/3.14/reference/lexical_analysis.html#indentation), parse statements and expressions, preserve spans |
| Names | Lexical homes, captured cells, literal roots | [Classify names for an entire block](https://docs.python.org/3.14/reference/executionmodel.html#resolution-of-names), including global and nonlocal, and distinguish an uninitialized local from None |
| Calls | Native calls, closure environments and GC polls | Bind positional and keyword arguments, defaults and variadic parameters. Implement bound methods, descriptors, inheritance and reflected arithmetic |
| Objects | Tagged values, allocation and a moving collector | Define Python identities, mutable collections, [truth testing](https://docs.python.org/3.14/reference/datamodel.html#object.__bool__), equality, hashing and exceptions |
| Control | Dynamic exits and heap-retained state in Scheme | Track Python frames, tracebacks and finally blocks. Give each [generator](https://docs.python.org/3.14/reference/expressions.html#yield-expressions) one current suspension point, with send, throw and close |
| Optimization | Native T1 and T2, profiling, fallback | Guard cached lookups against class changes. Resume at a safe point so user effects run once |
| Distribution | Standalone executable images | Implement imports, module state and the library surface used by target programs |

Treat binary extension support as its own decision. The
[CPython Stable ABI](https://docs.python.org/3.14/c-api/stable.html) still
requires a compatible C API. Native code can keep strong references and
use borrowed references under [CPython ownership rules](https://docs.python.org/3.14/c-api/refcounting.html).
Evergreen moves managed objects. A compatibility layer would need a
stable representation and an ownership protocol. A project that depends on
unmodified native wheels should first test its actual extensions against
a proposed bridge.

## Smallest useful next experiment

Read the following from a real source file using a frontend written in
Common Lisp. Compile directly to Core, then run the standalone image
with CPython absent. Use CPython on the test host as an independent oracle.

```python
def make_adder(n):
    def add(x):
        return n + (x or 2)
    return add

add40 = make_adder(40)
print(add40(0), add40(3))
```

Require `42 43` and the same output after collection. Then change a class's
truth method after optimization and repeat the four-case probe using
Python source. Check one method call per decision and a source-located
TypeError. Before growing the language, measure startup, allocation and
hot calls and decide whether the target is standalone scripts, pure Python
packages or an application requiring native extensions.
