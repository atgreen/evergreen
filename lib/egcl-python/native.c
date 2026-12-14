// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

#define _GNU_SOURCE
#include <Python.h>
#include <dlfcn.h>
#include "script.h"

static PyObject *dispatch;

static char *invoke(size_t count, const char **fields) {
    if (!dispatch) {
        PyObject *scope = PyDict_New();
        if (!scope)
            return NULL;
        PyObject *result = PyRun_String(script, Py_file_input, scope, scope);
        if (result)
            dispatch = Py_XNewRef(PyDict_GetItemString(scope, "request"));
        Py_XDECREF(result);
        Py_DECREF(scope);
        if (!dispatch)
            return NULL;
    }
    PyObject *args = PyTuple_New(count);
    if (!args)
        return NULL;
    for (size_t i = 0; i < count; i++) {
        PyObject *value = PyUnicode_FromString(fields[i]);
        if (!value) {
            Py_DECREF(args);
            return NULL;
        }
        PyTuple_SET_ITEM(args, i, value);
    }
    PyObject *answer = PyObject_CallObject(dispatch, args);
    Py_DECREF(args);
    if (!answer)
        return NULL;
    Py_ssize_t length;
    const char *text = PyUnicode_AsUTF8AndSize(answer, &length);
    char *out = text && !memchr(text, 0, length) ? strdup(text) : NULL;
    Py_DECREF(answer);
    return out;
}

char *egcl_bridge_v1(size_t count, const char **fields) {
    if (!Py_IsInitialized()) {
        // Native extension modules such as math resolve Python symbols
        // globally.
        Dl_info info;
        if (!dladdr(Py_InitializeEx, &info) ||
            !dlopen(info.dli_fname, RTLD_NOW | RTLD_GLOBAL))
            return strdup("EUnable to expose libpython to extension modules");
        Py_InitializeEx(0);
        PyEval_SaveThread();
    }
    PyGILState_STATE state = PyGILState_Ensure();
    char *out = invoke(count, fields);
    if (!out) {
        PyErr_Clear();
        out = strdup("EPython bridge conversion failed");
    }
    PyGILState_Release(state);
    return out;
}
