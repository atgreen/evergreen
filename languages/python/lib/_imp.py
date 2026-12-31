# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""_imp for egpy: what importlib's own bootstrap code asks the
interpreter. egpy imports modules itself and has no bytecode files or
frozen modules. importlib built on this can describe modules (specs,
loaders, machinery), which inspect and pkgutil need."""
import sys

check_hash_based_pycs = "never"
# CPython 3.14's bytecode magic number. egpy never writes or reads .pyc files.
pyc_magic_number_token = 3627 | (ord("\r") << 16) | (ord("\n") << 24)


def acquire_lock():
    pass


def release_lock():
    pass


def lock_held():
    return False


def is_builtin(name):
    return 1 if name in sys.builtin_module_names else 0


def create_builtin(spec):
    return __import__(spec.name)


def exec_builtin(module):
    return 0


def is_frozen(name):
    return False


def is_frozen_package(name):
    return False


def find_frozen(name, *, withdata=False):
    return None


def get_frozen_object(name, data=None):
    raise ImportError(f"No such frozen object named {name!r}", name=name)


def init_frozen(name):
    return None


def _frozen_module_names():
    return ()


def _override_frozen_modules_for_tests(override):
    return None


def _override_multi_interp_extensions_check(override):
    return 0


def extension_suffixes():
    return [".cpython-314-x86_64-linux-gnu.so", ".abi3.so", ".so"]


def create_dynamic(spec, file=None):
    return __import__(spec.name)


def exec_dynamic(module):
    return 0


def source_hash(key, source):
    # Not CPython's SipHash: no .pyc file is shared with it.
    value = key & 0xFFFFFFFFFFFFFFFF
    for byte in source:
        value = ((value ^ byte) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value.to_bytes(8, "little")


def _fix_co_filename(code, path):
    pass
