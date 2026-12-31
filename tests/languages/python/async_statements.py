# async with and async for, driven by hand.
log = []
class Manager:
    def __init__(self, name, swallow=False):
        self.name, self.swallow = name, swallow
    async def __aenter__(self):
        log.append("enter " + self.name)
        return self.name.upper()
    async def __aexit__(self, kind, value, tb):
        log.append(("exit " + self.name, kind.__name__ if kind else None, str(value) if value else None))
        return self.swallow
class Ticker:
    def __init__(self, n): self.i, self.n = 0, n
    def __aiter__(self): return self
    async def __anext__(self):
        if self.i >= self.n:
            raise StopAsyncIteration
        self.i += 1
        return self.i
def run(coro):
    try:
        while True:
            coro.send(None)
    except StopIteration as stop:
        return stop.value
async def plain():
    async with Manager("a") as a, Manager("b") as b:
        log.append(a + b)
    return "done"
async def leaves_early():
    async with Manager("early"):
        return "returned"
async def fails(swallow):
    async with Manager("f", swallow):
        raise ValueError("boom")
    return "after"
async def loops():
    total = 0
    async for t in Ticker(4):
        if t == 2:
            continue
        total += t
    else:
        log.append("exhausted")
    async for t in Ticker(9):
        if t == 3:
            break
    else:
        log.append("not reached")
    return total, t
print(run(plain()), log); log.clear()
print(run(leaves_early()), log); log.clear()
print(run(fails(True)), log); log.clear()
try:
    run(fails(False))
except ValueError as e:
    print("ValueError", e, log)
log.clear()
print(run(loops()), log)
