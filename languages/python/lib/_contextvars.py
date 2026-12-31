# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Context variables for egpy. One context per thread is not modelled:
there is a single current context."""

_MISSING = object()


class Context:
    def __init__(self):
        self._data = {}

    def run(self, callable, *args, **kwargs):
        global _current
        previous = _current
        _current = self
        try:
            return callable(*args, **kwargs)
        finally:
            _current = previous

    def copy(self):
        new = Context()
        new._data = dict(self._data)
        return new

    def __getitem__(self, var):
        return self._data[var]

    def __contains__(self, var):
        return var in self._data

    def __len__(self):
        return len(self._data)

    def __iter__(self):
        return iter(self._data)

    def get(self, var, default=None):
        return self._data.get(var, default)

    def keys(self):
        return self._data.keys()

    def values(self):
        return self._data.values()

    def items(self):
        return self._data.items()


_current = Context()


class Token:
    MISSING = _MISSING

    def __init__(self, var, old_value):
        self.var = var
        self.old_value = old_value
        self._used = False

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.var.reset(self)


class ContextVar:
    def __init__(self, name, *, default=_MISSING):
        self._name = name
        self._default = default

    @property
    def name(self):
        return self._name

    def get(self, default=_MISSING):
        value = _current._data.get(self, _MISSING)
        if value is not _MISSING:
            return value
        if default is not _MISSING:
            return default
        if self._default is not _MISSING:
            return self._default
        raise LookupError(self)

    def set(self, value):
        token = Token(self, _current._data.get(self, _MISSING))
        _current._data[self] = value
        return token

    def reset(self, token):
        if token._used:
            raise RuntimeError("Token has already been used once")
        token._used = True
        if token.old_value is _MISSING:
            _current._data.pop(self, None)
        else:
            _current._data[self] = token.old_value

    def __class_getitem__(cls, item):
        return cls

    def __repr__(self):
        return f"<ContextVar name={self._name!r}>"


def copy_context():
    return _current.copy()
