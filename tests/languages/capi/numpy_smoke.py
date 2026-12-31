# NumPy from an unmodified CPython 3.14 wheel, through the C-API adapter.
try:
    import evergreen
    collect = evergreen.collect_garbage
except ImportError:
    import gc
    collect = gc.collect
import numpy
import numpy as np
collect()
print(numpy.__version__ >= "2", type(np.arange(3)).__name__, np.ndarray.__module__)
print((numpy.arange(5) + numpy.arange(5)).tolist() == [0, 2, 4, 6, 8], (numpy.arange(5) + numpy.arange(5)).tolist())
collect()
print(numpy.arange(6).reshape(2, 3).sum(axis=0).tolist() == [3, 5, 7], numpy.arange(6).reshape(2, 3).sum(axis=0).tolist())
collect()
a = np.arange(12).reshape(3, 4)
collect()
print(a.shape, a.ndim, a.size, str(a.dtype), a.T.shape, a[1, 2], a[2].tolist(), a[:, 1].tolist(), a[1:, ::2].tolist())
b = np.array([[1.5, 2.5], [3.5, 4.5]])
collect()
print(b.tolist(), (b * 2).tolist(), (b @ b).tolist(), b.sum(), b.mean(), float(b.max()), b.min(axis=1).tolist(), str(b.dtype))
print(np.zeros(3).tolist(), np.ones((2, 2), dtype=np.int32).tolist(), np.linspace(0, 1, 5).tolist(), np.eye(2).tolist(), np.full(2, 7).tolist())
c = np.array([3, 1, 2])
print(np.sort(c).tolist(), c.argsort().tolist(), (c > 1).tolist(), c[c > 1].tolist(), np.where(c > 1, c, 0).tolist(), int(c.dot(c)), np.concatenate([c, c]).tolist())
collect()
print(np.sqrt(np.array([1.0, 4.0, 9.0])).tolist(), np.add.reduce(np.arange(10)), int(np.prod(np.arange(1, 6))), np.cumsum(np.arange(5)).tolist(), np.arange(5).astype(float).tolist(), np.int64(3) + 4, float(np.float64(1.5) * 2))
print(repr(np.arange(3)), str(np.arange(6).reshape(2, 3)).replace("\n", " "), repr(np.array([1.5, 2.0])), np.array(["a", "bc"]).tolist(), np.arange(3).tobytes()[:8], len(np.arange(4)), list(np.arange(3)), 2 in np.arange(3))
try:
    np.arange(3) + np.arange(4)
except ValueError as e:
    print("ValueError", str(e)[:40])
try:
    np.zeros(3)[5]
except IndexError as e:
    print("IndexError", str(e)[:30])
collect()
print(np.arange(4).reshape(2, 2).tolist(), a.sum(), np.array_equal(a, a.copy()), np.allclose(b, b + 1e-12))
collect()
# NumPy scalars that are also float, complex, str or bytes.
x = np.float64(2.5)
print(x.is_integer(), np.float64(4.0).is_integer(), x.hex(), x + 1, round(x), int(x), isinstance(x, float), repr(x), f"{x:.3f}", x.as_integer_ratio())
print({x: 1}[2.5], {2.5: "v"}[x], hash(x) == hash(2.5), sorted([np.float64(2), 1.5]), x == 2.5, 2.5 == x, x < 3, 1e-5 * np.arange(3), np.complex128(1 + 2j).real, complex(np.complex128(1j)))
print(np.str_("ab").upper(), np.str_("ab") + "c", len(np.str_("abc")), "a" in np.str_("ab"), np.str_("héé"), repr(np.str_("x")), np.bytes_(b"ab").decode(), isinstance(np.str_("a"), str))
import datetime
print(np.datetime64("2020-01-02").astype(object), type(np.datetime64("2020-01-02").astype(object)) is datetime.date, np.array([datetime.date(2020, 1, 2)]).dtype)
