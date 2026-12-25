// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

/* Optional one-call fast path for egcl-python. Lisp loads libpython through
 * EGCL-FFI first, so these stable C API symbols resolve at load time and no
 * Python headers or python3-config are needed to build this file. Without
 * it, Lisp makes the same calls itself: one foreign call instead of five.
 *
 * egcl_py_request takes a request buffer that starts with its capacity as a
 * u32, as bridge.py describes, and returns the reply length bridge.py wrote
 * at offset 0, or INT64_MIN when the bridge itself raised. */
#include <stdint.h>
#include <string.h>

typedef struct _object PyObject;
typedef intptr_t Py_ssize_t;
extern int PyGILState_Ensure(void);
extern void PyGILState_Release(int);
extern PyObject *PyMemoryView_FromMemory(char *, Py_ssize_t, int);
extern PyObject *PyObject_CallFunctionObjArgs(PyObject *, ...);
extern void Py_DecRef(PyObject *);
extern void PyErr_Print(void);

#define PyBUF_WRITE 0x200
#define VIEWS 64
static PyObject *dispatch;
/* Pooled buffers never move, so each keeps its memoryview. The GIL guards
 * this table. */
static struct { uint8_t *buffer; uint32_t capacity; PyObject *view; } views[VIEWS];

void egcl_py_setup(PyObject *request) { dispatch = request; }

static PyObject *view_of(uint8_t *buffer, uint32_t capacity, int *kept) {
    int free_slot = -1;
    for (int i = 0; i < VIEWS; ++i) {
        if (views[i].buffer == buffer && views[i].capacity == capacity) { *kept = 1; return views[i].view; }
        if (!views[i].buffer && free_slot < 0) free_slot = i;
    }
    PyObject *view = PyMemoryView_FromMemory((char *)buffer, capacity, PyBUF_WRITE);
    *kept = view && capacity <= 4096 && free_slot >= 0;
    if (*kept) { views[free_slot].buffer = buffer; views[free_slot].capacity = capacity; views[free_slot].view = view; }
    return view;
}

int64_t egcl_py_request(uint8_t *buffer) {
    uint32_t capacity;
    memcpy(&capacity, buffer, 4);
    int state = PyGILState_Ensure(), kept = 0;
    PyObject *view = view_of(buffer, capacity, &kept);
    PyObject *result = view ? PyObject_CallFunctionObjArgs(dispatch, view, (PyObject *)0) : 0;
    int64_t length = INT64_MIN;
    if (result) {
        Py_DecRef(result);
        memcpy(&length, buffer, 8);
    } else {
        PyErr_Print();
    }
    if (view && !kept) Py_DecRef(view);
    PyGILState_Release(state);
    return length;
}
