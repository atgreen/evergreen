# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Check which Python generators compile to native state machines.

A generator whose yields are statements or assignment values, including
inside try and with, resumes by jumping on a saved state. Other generators
run on their own thread. Both must survive a full collection between steps.
"""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[2]
source = r'''
import evergreen, time
def counting(n):
    for i in range(n):
        yield i
def sending():
    total = 0
    while True:
        x = yield total
        total += x
def delegating():
    got = yield from counting(3)
    yield got
def guarded():
    try:
        yield 1
    finally:
        pass
def nested_value():
    yield (yield 1) + 1
def handled():
    for w in ["1", "x"]:
        try:
            v = int(w)
        except ValueError:
            v = -1
        yield v
for g in [counting(1), sending(), delegating(), handled(), guarded(), nested_value()]:
    print(g.__name__, evergreen.generator_kind(g))

# A full collection between resumptions keeps locals and iterators.
def keeper():
    data = [str(i) * 3 for i in range(5)]
    for item in data:
        marker = item + "!"
        yield marker
k = keeper()
out = []
for _ in range(5):
    evergreen.collect_garbage()
    out.append(next(k))
print(out)
s = sending()
next(s)
evergreen.collect_garbage()
print(s.send(40), s.send(2))

# So does the state of a try and a with suspended between steps.
class Box:
    def __enter__(self): return [1, 2]
    def __exit__(self, *args): print("exit", args[0].__name__ if args[0] else None)
def protected():
    with Box() as items:
        try:
            for x in items:
                yield x
            raise KeyError("k")
        except KeyError as e:
            yield repr(e)
        finally:
            yield "finally"
p = protected()
for _ in range(4):
    evergreen.collect_garbage()
    print(next(p))
evergreen.collect_garbage()
print(next(p, "done"))

start = time.perf_counter()
total = sum(counting(200000))
elapsed = time.perf_counter() - start
print(total, "fast" if elapsed < 1.0 else f"slow {elapsed:.2f}s")
'''
want = """counting native
sending native
delegating native
handled native
guarded native
nested_value thread
['000!', '111!', '222!', '333!', '444!']
40 42
1
2
KeyError('k')
finally
exit None
done
19999900000 fast
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([root / "target/release/egpy", "--tier", tier, "-c", source],
                       capture_output=True, text=True, timeout=120)
    assert (p.returncode, p.stdout, p.stderr) == (0, want, ""), p
    print(f"{tier}: native and threaded generators chosen and resumed across GC")
