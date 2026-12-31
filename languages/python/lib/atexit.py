# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Functions to run when the program ends."""

_callbacks = []


def register(func, *args, **kwargs):
    _callbacks.append((func, args, kwargs))
    return func


def unregister(func):
    _callbacks[:] = [c for c in _callbacks if c[0] != func]


def _run_exitfuncs():
    while _callbacks:
        func, args, kwargs = _callbacks.pop()
        func(*args, **kwargs)


def _clear():
    _callbacks.clear()


def _ncallbacks():
    return len(_callbacks)
