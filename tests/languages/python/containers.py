# Lists, tuples, dicts, sets, slicing and comprehensions.
xs = [5, 3, 8, 1]
xs.append(9); xs.insert(0, 7); xs.extend((2, 2))
print(xs, len(xs), xs.count(2), xs.index(8), xs.pop(), xs.pop(0), xs)
xs.remove(3); xs.sort(); print(xs)
xs.sort(reverse=True); print(xs); xs.reverse(); print(xs)
ys = xs.copy(); ys[0] = 100; print(xs[0], ys[0], xs == ys, [1, 2] < [1, 3], [1, 2] < [1, 2, 0])
print(xs[1:3], xs[::-1], xs[::2], xs[-2:], xs[:-2], xs[10:], xs[-100:2])
zs = list(range(10))
zs[2:5] = ["a", "b"]; print(zs)
zs[::3] = [0, 0, 0]; print(zs)
del zs[1]; del zs[-3:]; print(zs)
print([1, 2] * 3, [[0] * 2] * 2, 3 * "ab", [] + [1], (1,) * 2)
nested = [[1, 2], [3, [4, 5]]]
print(nested[1][1][0], sum(nested[0]), [x for row in nested for x in (row if isinstance(row, list) else [row])])
a, *b, c = range(6); print(a, b, c)
(p, q), r = (1, 2), 3; print(p, q, r)
first, second = "hi"; print(first, second)
x = y = [0]; x.append(1); print(y)
m = [1, 2, 3]; m[1], m[2] = m[2], m[1]; print(m)

t = (3, 1, 2)
print(t, t[0], t[-1], t[1:], len(t), t.index(2), t.count(1), sorted(t), tuple(sorted(t)), (1,), ())
print((1, 2) + (3,), (1, (2, 3)) == (1, (2, 3)), (1, 2) < (1, 2, 3), max((1, 'b'), (1, 'a')))
print(hash((1, 2)) == hash((1, 2)), {(1, 2): "pair"}[(1, 2)])

d = {"b": 2, "a": 1}
d["c"] = 3
print(d, len(d), d["a"], d.get("z"), d.get("z", 0), "a" in d, "z" not in d)
print(list(d), list(d.keys()), list(d.values()), list(d.items()))
print(d.keys(), d.values(), d.items())
print(d.pop("b"), d, d.setdefault("e", 5), d.setdefault("a", 9), d)
d.update({"f": 6}, g=7); print(d)
del d["a"]; print(d, d.popitem(), d)
counts = {}
for ch in "mississippi":
    counts[ch] = counts.get(ch, 0) + 1
print(counts, sorted(counts, key=counts.get), max(counts, key=lambda k: counts[k]))
print({k: v for k, v in sorted(counts.items()) if v > 1}, dict(a=1, b=2), dict([(1, 2), (3, 4)]))
print(dict.fromkeys("ab", 0), {**{"x": 1}, "y": 2, **{"x": 3}}, {1: 'a'} == {1: 'a'}, {1: 2} | {3: 4})
d2 = {1: "one", True: "true?", 1.0: "float"}; print(d2)
for key, value in {"k1": 1, "k2": 2}.items():
    print(key, value, end=" ")
print()
try:
    for k in counts:
        counts["new"] = 1
except RuntimeError as e:
    print("RuntimeError:", e)

s = {3, 1, 2, 3}
s.add(4); s.discard(10); s.remove(1)
print(sorted(s), len(s), 2 in s, sorted(s | {9}), sorted(s & {2, 3, 7}), sorted(s - {2}), sorted(s ^ {2, 7}))
print(set(), {1, 2} <= {1, 2, 3}, {1, 2} < {1, 2}, {1}.isdisjoint({2}), sorted(set("hello")))
print(sorted({x % 3 for x in range(10)}), frozenset([1, 2]) == {1, 2}, len({frozenset([1]), frozenset([1])}))
u = {1, 2}; u |= {3}; u -= {1}; print(sorted(u), sorted(u.union([7], (8,))), sorted(u.intersection({2, 3, 4})))

print([x * x for x in range(6) if x % 2 == 0], [(i, j) for i in range(3) for j in range(i)])
print({x: x ** 2 for x in range(4)}, list(x + 1 for x in range(3)), sum(x for x in range(101)))
matrix = [[1, 2, 3], [4, 5, 6]]
print([[row[i] for row in matrix] for i in range(3)], list(zip(*matrix)))
print(list(reversed([1, 2, 3])), list(reversed(range(4))), list(reversed("abc")))
print(sorted([("b", 2), ("a", 2), ("c", 1)], key=lambda p: (p[1], p[0])))
print(list(range(0, 10, 3)), range(5)[2], range(10)[::2], len(range(1, 100, 7)), 7 in range(0, 10, 7), range(3) == range(0, 3))
print(list(map(lambda a, b: a * b, [1, 2, 3], [4, 5, 6])), list(enumerate("ab")), dict(zip("ab", [1, 2])))
it = iter([10, 20])
print(next(it), next(it), next(it, "done"))
print(sorted([3, 1, 2]), sorted("bca"), sorted([[2], [1, 5], [1]]), min("hello"), max([1.5, 2, -1]))
print(list("abc"), tuple([1, 2]), list({"a": 1}), list(range(3)), [*range(2), *"xy"], (*[1], 2))
print(isinstance([], list), isinstance((), tuple), isinstance({}, dict), type([]) is list, type(set()).__name__)
big = list(range(100000))
print(sum(big), len(big), big[-1], sum(1 for _ in big if _ % 7 == 0))

# Sorting is stable, also in reverse, and compares by type.
pairs = [(k % 3, i) for i, k in enumerate([5, 3, 9, 1, 4, 8, 2, 7, 6, 0])]
print(sorted(pairs, key=lambda p: p[0]), sorted(pairs, key=lambda p: p[0], reverse=True))
print(sorted(["pear", "Apple", "fig", "apple", ""]), sorted([3, -1, 10 ** 30, 0, True]), sorted([2.5, 1, True]))
print(sorted(["b", "a", "C"], key=str.lower), sorted([[2, 1], [1, 9], [1]]), sorted("hello", reverse=True))
words = ["w%d" % (i * 7919 % 500) for i in range(2000)]
print(sorted(words) == sorted(words, key=lambda w: w), sorted(words)[:5], sorted(set(words))[-3:])
try:
    sorted([1, "a"])
except TypeError as e:
    print(e)

# A dict that grows, loses keys and grows again keeps order and lookups.
d = {}
for i in range(300):
    d[i] = i
    d[str(i)] = -i
for i in range(0, 300, 2):
    del d[i]
for i in range(0, 300, 4):
    d[i] = "back"
print(len(d), d[1], d["7"], d[4], 2 in d, list(d)[:4], list(d)[-3:], sum(1 for k in d if isinstance(k, int)))
print({1: "a", 1.0: "b", True: "c"}, {"a": 1} == {"a": 1.0}, len({(1, 2): 1, (1, 2.0): 2}))
counts = {}
for w in words:
    counts[w] = counts.get(w, 0) + 1
print(len(counts), counts["w0"], max(counts.values()), min(counts.values()))

# join takes any iterable of strings
print(",".join(["a", "b"]), repr("".join([])), "-".join("abc"), "x".join(("p",)), ", ".join(str(i) for i in range(4)))
try:
    ",".join(["a", 1])
except TypeError as e:
    print(e)
print(list(range(5)), list(range(3, 0)), list(range(10 ** 20, 10 ** 20 + 2)), list(range(0, 10, 3)))
