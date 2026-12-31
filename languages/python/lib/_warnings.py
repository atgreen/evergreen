# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""The _warnings module for egpy: CPython's own _py_warnings under the
names its C version has. warnings.py and importlib ask for those names."""
import _py_warnings

filters = _py_warnings.filters
_defaultaction = _py_warnings.defaultaction
_onceregistry = _py_warnings.onceregistry
_warnings_context = _py_warnings._warnings_context
_filters_mutated_lock_held = _py_warnings._filters_mutated_lock_held
warn = _py_warnings.warn
warn_explicit = _py_warnings.warn_explicit


def _acquire_lock():
    _py_warnings._lock.acquire()


def _release_lock():
    _py_warnings._lock.release()
