# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Locks for a program with one thread. egpy does not start Python
threads; start_new_thread raises RuntimeError."""

TIMEOUT_MAX = 9223372036.0
error = RuntimeError


class lock:
    def __init__(self):
        self._locked = False

    def acquire(self, blocking=True, timeout=-1):
        if self._locked:
            if not blocking or timeout >= 0:
                return False
            raise RuntimeError("deadlock: lock is held and there is only one thread")
        self._locked = True
        return True

    acquire_lock = acquire

    def release(self):
        if not self._locked:
            raise RuntimeError("release unlocked lock")
        self._locked = False

    release_lock = release

    def locked(self):
        return self._locked

    locked_lock = locked

    def _at_fork_reinit(self):
        self._locked = False

    def __enter__(self):
        self.acquire()
        return self

    def __exit__(self, *args):
        self.release()


LockType = lock


class RLock:
    def __init__(self):
        self._count = 0

    def acquire(self, blocking=True, timeout=-1):
        self._count += 1
        return True

    def release(self):
        if not self._count:
            raise RuntimeError("cannot release un-acquired lock")
        self._count -= 1

    def locked(self):
        return self._count > 0

    def _is_owned(self):
        return self._count > 0

    def _recursion_count(self):
        return self._count

    def _release_save(self):
        count = self._count
        self._count = 0
        return count, 1

    def _acquire_restore(self, state):
        self._count = state[0]

    def _at_fork_reinit(self):
        self._count = 0

    def __enter__(self):
        self.acquire()
        return self

    def __exit__(self, *args):
        self.release()


def allocate_lock():
    return lock()


allocate = allocate_lock


def get_ident():
    return 1


def get_native_id():
    return 1


def _get_main_thread_ident():
    return 1


def _is_main_interpreter():
    return True


def _count():
    return 0


def stack_size(size=0):
    return 0


def start_new_thread(function, args, kwargs={}):
    raise RuntimeError("can't start new thread: egpy does not run Python threads")


start_new = start_new_thread


def start_joinable_thread(function, handle=None, daemon=True):
    raise RuntimeError("can't start new thread: egpy does not run Python threads")


def daemon_threads_allowed():
    return False


def interrupt_main(signum=2):
    raise KeyboardInterrupt


def exit():
    raise SystemExit


exit_thread = exit


def _set_sentinel():
    return lock()


def _shutdown():
    pass


def _make_thread_handle(ident):
    return _ThreadHandle()


def set_name(name):
    pass


def _get_name():
    return "MainThread"


class _ThreadHandle:
    ident = 1

    def join(self, timeout=None):
        pass

    def is_done(self):
        return False

    def _set_done(self):
        pass


class _local:
    pass


class _ExceptHookArgs:
    def __init__(self, args):
        self.exc_type, self.exc_value, self.exc_traceback, self.thread = args


def _excepthook(args):
    pass
