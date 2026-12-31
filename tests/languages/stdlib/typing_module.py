# typing from CPython 3.14's library: generics, unions, aliases and PEP 695 syntax.
import typing, types
from typing import TypeVar, Generic, Optional, Union, Callable, Any, Protocol, NamedTuple, Literal, ParamSpec, TypeVarTuple, runtime_checkable, get_origin, get_args, overload, cast, TYPE_CHECKING, ClassVar, Final, Iterable, Sequence, Mapping

T = TypeVar("T")
K = TypeVar("K", bound=str)
N = TypeVar("N", int, float)
P = ParamSpec("P")
Ts = TypeVarTuple("Ts")
print(repr(T), T.__name__, K.__bound__, N.__constraints__, repr(P), repr(P.args), repr(Ts), T.has_default())
print(list[int], dict[str, list[int]], tuple[int, ...], type(list[int]) is types.GenericAlias, list[int].__origin__, list[int].__args__, list[T][str], dict[K, T].__parameters__, list[int]() == [], list[int] == list[int])
print(int | str, Optional[int], Union[int, str, int], Union[int] is int, (int | None).__args__, isinstance(3, int | str), isinstance(3.5, int | str), type(int | str) is types.UnionType, Union[int, str] == (str | int), typing.Union is types.UnionType)
print(typing.List[int], typing.Dict[str, T][int], Callable[[int], str], get_origin(list[int]), get_args(dict[str, int]), get_origin(Optional[int]) is Union, get_args(Literal["a", "b"]), typing.Tuple[int, ...])

class Box(Generic[T]):
    def __init__(self, item: T): self.item = item
    def get(self) -> T: return self.item
class Pair(Box[T], Generic[T, K]): pass
print(Box[int], Box[int](3).get(), Box.__parameters__, Pair[int, str].__args__, Box[int].__origin__ is Box, isinstance(Box(1), Box), Pair.__mro__[1].__name__)

@runtime_checkable
class Closable(Protocol):
    def close(self) -> None: ...
class File:
    def close(self): pass
print(isinstance(File(), Closable), isinstance(3, Closable), issubclass(File, Closable))

class Employee(NamedTuple):
    name: str
    id: int = 3
e = Employee("Ada")
print(e, e.id, e._fields, Employee._field_defaults, Employee.__annotations__ == {"name": str, "id": int})

def f(x: int, y: "str" = "a") -> bool: return True
print(typing.get_type_hints(f), f.__annotations__, cast(int, "3"), TYPE_CHECKING, typing.Any, ClassVar[int], Final[str])

# PEP 695
type Vec[S] = list[S]
type Number = int | float
type Later = Missing | int
Missing = str
print(Vec, Vec.__name__, Vec[int], Vec.__type_params__, Vec.__value__, Number.__value__, Later.__value__, type(Vec).__name__)
class Stack[U]:
    def __init__(self): self.items: list[U] = []
    def push(self, item: U) -> None: self.items.append(item)
class Table[A, B: int = int](Stack[A]): pass
def first[V](items: list[V]) -> V: return items[0]
s = Stack[int]()
s.push(4)
print(s.items, Stack.__type_params__, Stack.__parameters__, Table.__mro__[1].__name__, Table.__type_params__[1].__bound__, first([7, 8]), first.__type_params__, Stack[str], issubclass(Stack, Generic))
