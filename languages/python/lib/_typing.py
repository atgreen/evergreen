# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""The objects CPython's typing.py takes from its C module _typing, and
types.GenericAlias, for egpy.

typing.py supplies the substitution rules. As in CPython, the methods
here call back into it (typing._typevar_subst and the like) when they
are used, so this module imports nothing at load time."""


def _idfunc(x):
    return x


class _NoDefaultType:
    __slots__ = ()

    def __new__(cls):
        return NoDefault

    def __repr__(self):
        return "typing.NoDefault"

    def __reduce__(self):
        return "NoDefault"


NoDefault = object.__new__(_NoDefaultType)
_NoDefaultType.__name__ = "NoDefaultType"
_NoDefaultType.__module__ = "typing"


def _typing():
    import typing
    return typing


class _Lazy:
    """A value given directly or computed when first asked for."""

    def __init__(self, value=None, thunk=None):
        self.value = value
        self.thunk = thunk

    def get(self):
        if self.thunk is not None:
            thunk, self.thunk = self.thunk, None
            self.value = thunk()
        return self.value


def _type_check(value, message):
    if value is None:
        return None
    return _typing()._type_check(value, message)


class _TypeParameter:
    """What TypeVar, ParamSpec and TypeVarTuple share."""

    @property
    def __default__(self):
        return self._default.get()

    def has_default(self):
        return self._default.thunk is not None or self._default.value is not NoDefault

    @property
    def evaluate_default(self):
        if not self.has_default():
            return None
        return lambda format=1: self.__default__

    def __or__(self, other):
        return Union[self, other]

    def __ror__(self, other):
        return Union[other, self]

    def __mro_entries__(self, bases):
        raise TypeError(f"Cannot subclass an instance of {type(self).__name__}")

    def __reduce__(self):
        return self.__name__

    def __copy__(self):
        return self

    def __deepcopy__(self, memo):
        return self

    def _variance_repr(self):
        if self.__infer_variance__:
            return self.__name__
        if self.__covariant__:
            return "+" + self.__name__
        if self.__contravariant__:
            return "-" + self.__name__
        return "~" + self.__name__


def _check_variance(covariant, contravariant, infer_variance):
    if covariant and contravariant:
        raise ValueError("Bivariant type variables are not supported.")
    if infer_variance and (covariant or contravariant):
        raise ValueError("Variance cannot be specified with infer_variance.")


class TypeVar(_TypeParameter):
    def __init__(self, name, *constraints, bound=None, covariant=False, contravariant=False,
                 infer_variance=False, default=NoDefault):
        _check_variance(covariant, contravariant, infer_variance)
        if constraints and bound is not None:
            raise TypeError("Constraints cannot be combined with bound=...")
        if len(constraints) == 1:
            raise TypeError("A single constraint is not allowed")
        self.__name__ = name
        self.__covariant__ = bool(covariant)
        self.__contravariant__ = bool(contravariant)
        self.__infer_variance__ = bool(infer_variance)
        self._bound = _Lazy(_type_check(bound, "Bound must be a type."))
        self._constraints = _Lazy(constraints)
        self._default = _Lazy(default)
        self.__module__ = None

    @property
    def __bound__(self):
        return self._bound.get()

    @property
    def __constraints__(self):
        return self._constraints.get()

    @property
    def evaluate_bound(self):
        if self.__bound__ is None:
            return None
        return lambda format=1: self.__bound__

    @property
    def evaluate_constraints(self):
        if not self.__constraints__:
            return None
        return lambda format=1: self.__constraints__

    def __typing_subst__(self, arg):
        return _typing()._typevar_subst(self, arg)

    def __typing_prepare_subst__(self, alias, args):
        params = alias.__parameters__
        i = params.index(self)
        if i < len(args):
            return args
        if i == len(args) and self.has_default():
            return (*args, self.__default__)
        raise TypeError(f"Too few arguments for {alias!r}; actual {len(args)}, expected at least {i + 1}")

    def __repr__(self):
        return self._variance_repr()


class ParamSpecArgs:
    def __init__(self, origin):
        self.__origin__ = origin

    def __repr__(self):
        return f"{self.__origin__.__name__}.args"

    def __eq__(self, other):
        return isinstance(other, ParamSpecArgs) and self.__origin__ == other.__origin__

    def __hash__(self):
        return hash((ParamSpecArgs, self.__origin__))

    def __mro_entries__(self, bases):
        raise TypeError("Cannot subclass an instance of ParamSpecArgs")


class ParamSpecKwargs:
    def __init__(self, origin):
        self.__origin__ = origin

    def __repr__(self):
        return f"{self.__origin__.__name__}.kwargs"

    def __eq__(self, other):
        return isinstance(other, ParamSpecKwargs) and self.__origin__ == other.__origin__

    def __hash__(self):
        return hash((ParamSpecKwargs, self.__origin__))

    def __mro_entries__(self, bases):
        raise TypeError("Cannot subclass an instance of ParamSpecKwargs")


class ParamSpec(_TypeParameter):
    def __init__(self, name, *, bound=None, covariant=False, contravariant=False,
                 infer_variance=False, default=NoDefault):
        _check_variance(covariant, contravariant, infer_variance)
        self.__name__ = name
        self.__covariant__ = bool(covariant)
        self.__contravariant__ = bool(contravariant)
        self.__infer_variance__ = bool(infer_variance)
        self.__bound__ = _type_check(bound, "Bound must be a type.")
        self._default = _Lazy(default)
        self.__module__ = None

    @property
    def args(self):
        return ParamSpecArgs(self)

    @property
    def kwargs(self):
        return ParamSpecKwargs(self)

    def __typing_subst__(self, arg):
        return _typing()._paramspec_subst(self, arg)

    def __typing_prepare_subst__(self, alias, args):
        return _typing()._paramspec_prepare_subst(self, alias, args)

    def __repr__(self):
        return self._variance_repr()


class TypeVarTuple(_TypeParameter):
    def __init__(self, name, *, default=NoDefault):
        self.__name__ = name
        self._default = _Lazy(default)
        self.__module__ = None

    def __iter__(self):
        yield _typing().Unpack[self]

    def __typing_subst__(self, arg):
        raise TypeError("Substitution of bare TypeVarTuple is not supported")

    def __typing_prepare_subst__(self, alias, args):
        return _typing()._typevartuple_prepare_subst(self, alias, args)

    def __repr__(self):
        return self.__name__


for _cls in (TypeVar, ParamSpec, ParamSpecArgs, ParamSpecKwargs, TypeVarTuple):
    _cls.__module__ = "typing"


def _unpacked_parameters(type_params):
    out = []
    for param in type_params:
        if isinstance(param, TypeVarTuple):
            out.extend(param)
        else:
            out.append(param)
    return tuple(out)


class TypeAliasType:
    def __init__(self, name, value, *, type_params=()):
        if not isinstance(name, str):
            raise TypeError("TypeAliasType name must be a string")
        if not isinstance(type_params, tuple):
            raise TypeError("type_params must be a tuple")
        self.__name__ = name
        self.__qualname__ = name
        self._value = _Lazy(value)
        self.__type_params__ = type_params
        self.__module__ = None

    @property
    def __value__(self):
        return self._value.get()

    @property
    def evaluate_value(self):
        return lambda format=1: self.__value__

    @property
    def __parameters__(self):
        return _unpacked_parameters(self.__type_params__)

    def __getitem__(self, parameters):
        if not self.__type_params__:
            raise TypeError("Only generic type aliases are subscriptable")
        if not isinstance(parameters, tuple):
            parameters = (parameters,)
        return GenericAlias(self, parameters)

    def __iter__(self):
        yield _typing().Unpack[self]

    def __or__(self, other):
        return Union[self, other]

    def __ror__(self, other):
        return Union[other, self]

    def __mro_entries__(self, bases):
        raise TypeError("Cannot subclass an instance of TypeAliasType")

    def __reduce__(self):
        return self.__name__

    def __repr__(self):
        return self.__name__


TypeAliasType.__module__ = "typing"


class Generic:
    """Abstract base class for generic types."""
    __slots__ = ()

    def __class_getitem__(cls, args):
        return _typing()._generic_class_getitem(cls, args)

    def __init_subclass__(cls, *args, **kwargs):
        return _typing()._generic_init_subclass(cls, *args, **kwargs)


Generic.__module__ = "typing"

# X | Y of classes makes one of these. egpy defines the type itself.
Union = type(int | str)


# ---- What the compiler calls for def f[T], class C[T] and type X = ... ----

def _type_parameter(name, kind, bound, default):
    """A type parameter from a [T: bound = default] list. BOUND and
    DEFAULT are functions of no arguments, or None."""
    if kind == 0:
        param = TypeVar(name, infer_variance=True)
        if bound is not None:
            def evaluate():
                value = bound()
                if isinstance(value, tuple):
                    param._constraints.value = value
                    return None
                return value
            param._bound = _Lazy(thunk=evaluate)
            param._constraints = _Lazy(thunk=lambda: (param._bound.get(), param._constraints.value)[1] or ())
    elif kind == 1:
        param = TypeVarTuple(name)
    else:
        param = ParamSpec(name, infer_variance=True)
    if default is not None:
        param._default = _Lazy(thunk=default)
    return param


def _type_alias(name, type_params, value):
    alias = TypeAliasType(name, None, type_params=type_params)
    alias._value = _Lazy(thunk=value)
    return alias


# ---- types.GenericAlias: list[int] -----------------------------------------

_NOT_FORWARDED = frozenset((
    "__class__", "__origin__", "__args__", "__unpacked__", "__parameters__",
    "__typing_unpacked_tuple_args__", "__mro_entries__", "__reduce_ex__", "__reduce__",
    "__copy__", "__deepcopy__", "__orig_class__", "__bases__",
))


def _parameters(args):
    """The type variables ARGS mention, each once, in order."""
    found = []
    for arg in args:
        if isinstance(arg, type):
            continue
        if hasattr(arg, "__typing_subst__"):
            if arg not in found:
                found.append(arg)
        elif isinstance(arg, (tuple, list)):
            for param in _parameters(arg):
                if param not in found:
                    found.append(param)
        else:
            for param in getattr(arg, "__parameters__", ()) or ():
                if param not in found:
                    found.append(param)
    return tuple(found)


def _unpack(item):
    """ITEM as a tuple of arguments, with *tuple[int, str] spread out."""
    items = item if isinstance(item, tuple) else (item,)
    out = []
    for arg in items:
        if not isinstance(arg, type):
            inner = getattr(arg, "__typing_unpacked_tuple_args__", None)
            if inner is not None and not (inner and inner[-1] is ...):
                out.extend(inner)
                continue
        out.append(arg)
    return tuple(out)


def _is_unpacked_typevartuple(arg):
    if isinstance(arg, type):
        return False
    return bool(getattr(arg, "__typing_is_unpacked_typevartuple__", False))


def _substitute(alias, args, parameters, item):
    """ARGS with ITEM put in place of PARAMETERS."""
    if not parameters:
        raise TypeError(f"{alias!r} is not a generic class")
    item = _unpack(item)
    for param in parameters:
        prepare = getattr(param, "__typing_prepare_subst__", None)
        if prepare is not None:
            item = prepare(alias, item)
    if len(item) != len(parameters):
        raise TypeError(f"Too {'many' if len(item) > len(parameters) else 'few'} arguments for {alias!r};"
                        f" actual {len(item)}, expected {len(parameters)}")
    new = []
    for arg in args:
        if isinstance(arg, type):
            new.append(arg)
            continue
        if isinstance(arg, (tuple, list)):
            new.append(type(arg)(_substitute(alias, arg, parameters, item)) if _parameters(arg) else arg)
            continue
        unpacked = _is_unpacked_typevartuple(arg)
        subst = getattr(arg, "__typing_subst__", None)
        if subst is not None:
            arg = subst(item[parameters.index(arg)])
        else:
            inner = getattr(arg, "__parameters__", None)
            if inner:
                values = []
                for param in inner:
                    value = item[parameters.index(param)]
                    if isinstance(param, TypeVarTuple):
                        values.extend(value)
                    else:
                        values.append(value)
                arg = arg[tuple(values)]
        if unpacked:
            new.extend(arg)
        else:
            new.append(arg)
    return tuple(new)


def _repr_item(item):
    if item is ...:
        return "..."
    if isinstance(item, (GenericAlias, type(int | str))):
        return repr(item)
    if isinstance(item, list):
        return "[" + ", ".join(_repr_item(i) for i in item) + "]"
    if isinstance(item, type):
        if item.__module__ == "builtins":
            return item.__qualname__
        return f"{item.__module__}.{item.__qualname__}"
    return repr(item)


class GenericAlias:
    """A subscripted class, such as list[int]."""

    def __init__(self, origin, args):
        if not isinstance(args, tuple):
            args = (args,)
        self.__origin__ = origin
        self.__args__ = args
        self.__unpacked__ = False

    @property
    def __parameters__(self):
        try:
            return self.__dict__["_parameters"]
        except KeyError:
            found = self.__dict__["_parameters"] = _parameters(self.__args__)
            return found

    @property
    def __typing_unpacked_tuple_args__(self):
        if self.__unpacked__ and self.__origin__ is tuple:
            return self.__args__
        return None

    def __call__(self, *args, **kwargs):
        value = self.__origin__(*args, **kwargs)
        try:
            value.__orig_class__ = self
        except (AttributeError, TypeError):
            pass
        return value

    def __getattr__(self, name):
        if name in _NOT_FORWARDED or name.startswith("_parameters"):
            raise AttributeError(name)
        return getattr(self.__origin__, name)

    def __getitem__(self, item):
        new = type(self)(self.__origin__, _substitute(self, self.__args__, self.__parameters__, item))
        new.__unpacked__ = self.__unpacked__
        return new

    def __iter__(self):
        starred = type(self)(self.__origin__, self.__args__)
        starred.__unpacked__ = True
        yield starred

    def __mro_entries__(self, bases):
        return (self.__origin__,)

    def __instancecheck__(self, instance):
        raise TypeError("isinstance() argument 2 cannot be a parameterized generic")

    def __subclasscheck__(self, cls):
        raise TypeError("issubclass() argument 2 cannot be a parameterized generic")

    def __or__(self, other):
        return Union[self, other]

    def __ror__(self, other):
        return Union[other, self]

    def __eq__(self, other):
        if not isinstance(other, GenericAlias):
            return NotImplemented
        return (self.__origin__ == other.__origin__ and self.__args__ == other.__args__
                and self.__unpacked__ == other.__unpacked__)

    def __hash__(self):
        return hash(self.__origin__) ^ hash(self.__args__)

    def __reduce__(self):
        return type(self), (self.__origin__, self.__args__)

    def __copy__(self):
        return self

    def __deepcopy__(self, memo):
        return self

    def __repr__(self):
        args = ", ".join(_repr_item(a) for a in self.__args__) if self.__args__ else "()"
        return f"{'*' if self.__unpacked__ else ''}{_repr_item(self.__origin__)}[{args}]"


GenericAlias.__module__ = "types"


def _union_getitem(union, item):
    """A union with ITEM in place of its type variables."""
    new = _substitute(union, union.__args__, union.__parameters__, item)
    result = new[0]
    for arg in new[1:]:
        result = result | arg
    return result
