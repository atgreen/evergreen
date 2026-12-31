import inspect
def f(a, b=2, *args, c, d=4, **kw) -> int: pass
def g(x: int, y: str = "s"): pass
class K:
    def m(self, v): pass
    @classmethod
    def c(cls, w=1): pass
    @staticmethod
    def s(z): pass
print(inspect.signature(f), inspect.signature(g), inspect.signature(K.m), inspect.signature(K().m), inspect.signature(K.c), inspect.signature(K.s), inspect.signature(lambda q, r=3: 0))
sig = inspect.signature(f)
print([(p.name, p.kind.name, p.default is p.empty) for p in sig.parameters.values()], sig.return_annotation, inspect.signature(g).parameters["x"].annotation)
print(inspect.isfunction(f), inspect.isclass(K), inspect.ismethod(K().m), inspect.isbuiltin(len), inspect.isroutine(len), inspect.ismodule(inspect), inspect.isgeneratorfunction(f), inspect.iscoroutinefunction(f), inspect.getmodule(f).__name__, inspect.getfullargspec(g).args)
print(sig.bind(1, c=3).arguments, [n for n, _ in inspect.getmembers(K, inspect.isfunction)], inspect.unwrap(f) is f, callable(inspect.getattr_static(K, "m")))
