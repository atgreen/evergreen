/* SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0 */

/* More of the C API, first needed by NumPy: sets, memory views, bound
   methods, context variables, sequence iterators and text helpers. */

#include "egpy.h"
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wctype.h>

/* ---- set and frozenset -------------------------------------------- */

/* PySetObject's header is CPython's, so PySet_GET_SIZE reads USED. The
   members are the keys of a dict kept in TABLE. */
#define SET_DICT(o) ((PyObject *)((PySetObject *)(o))->table)

static PyObject *set_alloc(PyTypeObject *type)
{
    PySetObject *s = (PySetObject *)PyType_GenericAlloc(type, 0);
    if (!s) return NULL;
    s->table = (setentry *)PyDict_New();
    s->hash = -1;
    return (PyObject *)s;
}

static void set_dealloc(PyObject *o)
{
    Py_XDECREF(SET_DICT(o));
    Py_TYPE(o)->tp_free(o);
}

static int set_add(PyObject *o, PyObject *key)
{
    if (PyDict_SetItem(SET_DICT(o), key, Py_None) < 0) return -1;
    ((PySetObject *)o)->used = PyDict_Size(SET_DICT(o));
    ((PySetObject *)o)->fill = ((PySetObject *)o)->used;
    return 0;
}

static PyObject *set_from(PyTypeObject *type, PyObject *iterable)
{
    PyObject *s = set_alloc(type);
    if (!s || !iterable) return s;
    PyObject *iter = PyObject_GetIter(iterable), *item;
    if (!iter) { Py_DECREF(s); return NULL; }
    while ((item = PyIter_Next(iter))) {
        int r = set_add(s, item);
        Py_DECREF(item);
        if (r < 0) break;
    }
    Py_DECREF(iter);
    if (PyErr_Occurred()) { Py_DECREF(s); return NULL; }
    return s;
}

PyObject *PySet_New(PyObject *iterable) { return set_from(&PySet_Type, iterable); }
PyObject *PyFrozenSet_New(PyObject *iterable) { return set_from(&PyFrozenSet_Type, iterable); }
Py_ssize_t PySet_Size(PyObject *o) { return PyDict_Size(SET_DICT(o)); }
int PySet_Contains(PyObject *o, PyObject *key) { return PyDict_Contains(SET_DICT(o), key); }
int PySet_Add(PyObject *o, PyObject *key) { return set_add(o, key); }
int PySet_Discard(PyObject *o, PyObject *key)
{
    int found = PyDict_Contains(SET_DICT(o), key);
    if (found <= 0) return found;
    if (PyDict_DelItem(SET_DICT(o), key) < 0) return -1;
    ((PySetObject *)o)->used = PyDict_Size(SET_DICT(o));
    return 1;
}
int PySet_Clear(PyObject *o) { PyDict_Clear(SET_DICT(o)); ((PySetObject *)o)->used = 0; return 0; }
PyObject *PySet_Pop(PyObject *o)
{
    Py_ssize_t pos = 0;
    PyObject *key;
    if (!PyDict_Next(SET_DICT(o), &pos, &key, NULL)) { PyErr_SetString(PyExc_KeyError, "pop from an empty set"); return NULL; }
    Py_INCREF(key);
    PySet_Discard(o, key);
    return key;
}
int _PySet_NextEntry(PyObject *o, Py_ssize_t *pos, PyObject **key, Py_hash_t *hash)
{
    if (!PyDict_Next(SET_DICT(o), pos, key, NULL)) return 0;
    if (hash) *hash = PyObject_Hash(*key);
    return 1;
}
/* The members, for the bridge: a new list. */
PyObject *egpy_set_items(PyObject *o) { return PyDict_Keys(SET_DICT(o)); }

static Py_ssize_t set_length(PyObject *o) { return PyDict_Size(SET_DICT(o)); }
static PyObject *set_iter(PyObject *o)
{
    PyObject *keys = PyDict_Keys(SET_DICT(o));
    PyObject *iter = keys ? PySeqIter_New(keys) : NULL;
    Py_XDECREF(keys);
    return iter;
}
static PyObject *set_new(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    (void)kwds;
    return set_from(type, PyTuple_GET_SIZE(args) ? PyTuple_GET_ITEM(args, 0) : NULL);
}
static PyObject *set_repr(PyObject *o) { return egpy_up(OP_UNARY, U_REPR, o, NULL, NULL); }
static PyObject *set_richcompare(PyObject *a, PyObject *b, int op) { return egpy_up(OP_COMPARE, op, a, b, NULL); }
static PySequenceMethods set_as_sequence = { .sq_length = set_length, .sq_contains = PySet_Contains };

PyTypeObject PySet_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "set", .tp_basicsize = sizeof(PySetObject), .tp_dealloc = set_dealloc, .tp_repr = set_repr,
    .tp_as_sequence = &set_as_sequence, .tp_hash = PyObject_HashNotImplemented,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE,
    .tp_richcompare = set_richcompare, .tp_iter = set_iter, .tp_new = set_new,
};
PyTypeObject PyFrozenSet_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "frozenset", .tp_basicsize = sizeof(PySetObject), .tp_dealloc = set_dealloc, .tp_repr = set_repr,
    .tp_as_sequence = &set_as_sequence, .tp_getattro = PyObject_GenericGetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE,
    .tp_richcompare = set_richcompare, .tp_iter = set_iter, .tp_new = set_new,
};

/* ---- Sequence iterators ------------------------------------------- */

typedef struct {
    PyObject_HEAD
    Py_ssize_t index;
    PyObject *sequence;
} seq_iterator;

static void seqiter_dealloc(PyObject *o)
{
    Py_XDECREF(((seq_iterator *)o)->sequence);
    Py_TYPE(o)->tp_free(o);
}
static PyObject *seqiter_next(PyObject *o)
{
    seq_iterator *it = (seq_iterator *)o;
    if (!it->sequence) return NULL;
    PyObject *item = PySequence_GetItem(it->sequence, it->index);
    if (item) { it->index++; return item; }
    if (PyErr_ExceptionMatches(PyExc_IndexError) || PyErr_ExceptionMatches(PyExc_StopIteration)) PyErr_Clear();
    Py_CLEAR(it->sequence);
    return NULL;
}
PyTypeObject PySeqIter_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "iterator", .tp_basicsize = sizeof(seq_iterator), .tp_dealloc = seqiter_dealloc,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_iter = PyObject_SelfIter, .tp_iternext = seqiter_next,
};
PyObject *PySeqIter_New(PyObject *sequence)
{
    seq_iterator *it = (seq_iterator *)PyType_GenericAlloc(&PySeqIter_Type, 0);
    if (it) it->sequence = Py_NewRef(sequence);
    return (PyObject *)it;
}

PyObject *PySequence_Repeat(PyObject *o, Py_ssize_t count)
{
    PySequenceMethods *sq = Py_TYPE(o)->tp_as_sequence;
    if (sq && sq->sq_repeat) return sq->sq_repeat(o, count);
    PyObject *n = PyLong_FromSsize_t(count);
    PyObject *r = n ? PyNumber_Multiply(o, n) : NULL;
    Py_XDECREF(n);
    return r;
}
PyObject *PySequence_InPlaceConcat(PyObject *a, PyObject *b)
{
    PySequenceMethods *sq = Py_TYPE(a)->tp_as_sequence;
    if (sq && sq->sq_inplace_concat) return sq->sq_inplace_concat(a, b);
    return PyNumber_InPlaceAdd(a, b);
}
PyObject *PySequence_InPlaceRepeat(PyObject *o, Py_ssize_t count)
{
    PySequenceMethods *sq = Py_TYPE(o)->tp_as_sequence;
    if (sq && sq->sq_inplace_repeat) return sq->sq_inplace_repeat(o, count);
    return PySequence_Repeat(o, count);
}

/* ---- Bound methods ------------------------------------------------ */

static void method_dealloc(PyObject *o)
{
    Py_XDECREF(((PyMethodObject *)o)->im_func);
    Py_XDECREF(((PyMethodObject *)o)->im_self);
    Py_TYPE(o)->tp_free(o);
}
static PyObject *method_call(PyObject *o, PyObject *args, PyObject *kwds)
{
    PyMethodObject *m = (PyMethodObject *)o;
    Py_ssize_t n = PyTuple_GET_SIZE(args);
    PyObject *full = PyTuple_New(n + 1);
    if (!full) return NULL;
    PyTuple_SET_ITEM(full, 0, Py_NewRef(m->im_self));
    for (Py_ssize_t i = 0; i < n; i++) PyTuple_SET_ITEM(full, i + 1, Py_NewRef(PyTuple_GET_ITEM(args, i)));
    PyObject *r = PyObject_Call(m->im_func, full, kwds);
    Py_DECREF(full);
    return r;
}
static PyObject *method_getattro(PyObject *o, PyObject *name)
{
    PyObject *r = PyObject_GenericGetAttr(o, name);
    if (r || !PyErr_ExceptionMatches(PyExc_AttributeError)) return r;
    PyErr_Clear();
    return PyObject_GetAttr(((PyMethodObject *)o)->im_func, name);
}
PyTypeObject PyMethod_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "method", .tp_basicsize = sizeof(PyMethodObject), .tp_dealloc = method_dealloc,
    .tp_call = method_call, .tp_getattro = method_getattro, .tp_flags = Py_TPFLAGS_DEFAULT,
};
PyObject *PyMethod_New(PyObject *func, PyObject *self)
{
    if (!self) { PyErr_BadInternalCall(); return NULL; }
    PyMethodObject *m = (PyMethodObject *)PyType_GenericAlloc(&PyMethod_Type, 0);
    if (!m) return NULL;
    m->im_func = Py_NewRef(func);
    m->im_self = Py_NewRef(self);
    return (PyObject *)m;
}
PyObject *PyMethod_Function(PyObject *o) { return ((PyMethodObject *)o)->im_func; }
PyObject *PyMethod_Self(PyObject *o) { return ((PyMethodObject *)o)->im_self; }

/* ---- Memory views ------------------------------------------------- */

static void memoryview_dealloc(PyObject *o)
{
    PyMemoryViewObject *mv = (PyMemoryViewObject *)o;
    if (mv->view.obj) PyBuffer_Release(&mv->view);
    Py_TYPE(o)->tp_free(o);
}
static int memoryview_getbuffer(PyObject *o, Py_buffer *view, int flags)
{
    PyMemoryViewObject *mv = (PyMemoryViewObject *)o;
    if ((flags & PyBUF_WRITABLE) && mv->view.readonly) {
        PyErr_SetString(PyExc_BufferError, "memoryview: underlying buffer is not writable");
        return -1;
    }
    *view = mv->view;
    view->obj = Py_NewRef(o);
    if (!(flags & PyBUF_FORMAT)) view->format = NULL;
    mv->exports++;
    return 0;
}
static void memoryview_releasebuffer(PyObject *o, Py_buffer *view)
{
    (void)view;
    ((PyMemoryViewObject *)o)->exports--;
}
static Py_ssize_t memoryview_length(PyObject *o)
{
    PyMemoryViewObject *mv = (PyMemoryViewObject *)o;
    return mv->view.ndim == 0 ? 1 : mv->view.shape ? mv->view.shape[0] : mv->view.len;
}
static PyBufferProcs memoryview_as_buffer = { memoryview_getbuffer, memoryview_releasebuffer };
static PySequenceMethods memoryview_as_sequence = { .sq_length = memoryview_length };
PyTypeObject PyMemoryView_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "memoryview", .tp_basicsize = sizeof(PyMemoryViewObject), .tp_itemsize = sizeof(Py_ssize_t),
    .tp_dealloc = memoryview_dealloc, .tp_as_sequence = &memoryview_as_sequence,
    .tp_getattro = PyObject_GenericGetAttr, .tp_as_buffer = &memoryview_as_buffer,
    .tp_flags = Py_TPFLAGS_DEFAULT,
};
PyObject *PyMemoryView_FromObject(PyObject *o)
{
    PyMemoryViewObject *mv = (PyMemoryViewObject *)PyType_GenericAlloc(&PyMemoryView_Type, 0);
    if (!mv) return NULL;
    if (PyObject_GetBuffer(o, &mv->view, PyBUF_FULL_RO) < 0) {
        mv->view.obj = NULL;
        Py_DECREF(mv);
        return NULL;
    }
    mv->hash = -1;
    return (PyObject *)mv;
}
PyObject *PyMemoryView_FromBuffer(const Py_buffer *info)
{
    PyMemoryViewObject *mv = (PyMemoryViewObject *)PyType_GenericAlloc(&PyMemoryView_Type, 0);
    if (!mv) return NULL;
    mv->view = *info;
    mv->view.obj = NULL;
    mv->hash = -1;
    return (PyObject *)mv;
}
PyObject *PyMemoryView_FromMemory(char *mem, Py_ssize_t size, int flags)
{
    Py_buffer info;
    if (PyBuffer_FillInfo(&info, NULL, mem, size, !(flags & PyBUF_WRITE), PyBUF_FULL_RO) < 0) return NULL;
    return PyMemoryView_FromBuffer(&info);
}

/* ---- Context variables -------------------------------------------- */

/* One context: a variable holds its value directly. */
typedef struct {
    PyObject_HEAD
    PyObject *name, *fallback, *value;
} context_var;

static void contextvar_dealloc(PyObject *o)
{
    context_var *v = (context_var *)o;
    Py_XDECREF(v->name); Py_XDECREF(v->fallback); Py_XDECREF(v->value);
    Py_TYPE(o)->tp_free(o);
}
PyTypeObject PyContextVar_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "ContextVar", .tp_basicsize = sizeof(context_var), .tp_dealloc = contextvar_dealloc,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT,
};
PyObject *PyContextVar_New(const char *name, PyObject *fallback)
{
    context_var *v = (context_var *)PyType_GenericAlloc(&PyContextVar_Type, 0);
    if (!v) return NULL;
    v->name = PyUnicode_FromString(name);
    v->fallback = Py_XNewRef(fallback);
    return (PyObject *)v;
}
int PyContextVar_Get(PyObject *var, PyObject *fallback, PyObject **value)
{
    context_var *v = (context_var *)var;
    PyObject *found = v->value ? v->value : fallback ? fallback : v->fallback;
    *value = Py_XNewRef(found);
    return 0;
}
PyObject *PyContextVar_Set(PyObject *var, PyObject *value)
{
    context_var *v = (context_var *)var;
    Py_XSETREF(v->value, Py_NewRef(value));
    Py_RETURN_NONE;       /* stands in for the token */
}
int PyContextVar_Reset(PyObject *var, PyObject *token)
{
    (void)token;
    Py_CLEAR(((context_var *)var)->value);
    return 0;
}

/* ---- Small things ------------------------------------------------- */

PyTypeObject PyDictProxy_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "mappingproxy", .tp_basicsize = sizeof(PyObject), .tp_flags = Py_TPFLAGS_DEFAULT,
};

PyObject *Py_GenericAlias(PyObject *origin, PyObject *args) { (void)args; return Py_NewRef(origin); }

#undef PyMutex_Lock
#undef PyMutex_Unlock
void PyMutex_Lock(PyMutex *m) { m->_bits = 1; }
void PyMutex_Unlock(PyMutex *m) { m->_bits = 0; }

int PyTraceMalloc_Track(unsigned int domain, uintptr_t ptr, size_t size) { (void)domain; (void)ptr; (void)size; return -2; }
int PyTraceMalloc_Untrack(unsigned int domain, uintptr_t ptr) { (void)domain; (void)ptr; return -2; }

int PyUnstable_Object_IsUniquelyReferenced(PyObject *o) { return Py_REFCNT(o) == 1; }
int PyUnstable_Object_IsUniqueReferencedTemporary(PyObject *o) { (void)o; return 0; }

PyObject *PyObject_Format(PyObject *o, PyObject *spec)
{
    if (!spec || (PyUnicode_Check(spec) && PyUnicode_GET_LENGTH(spec) == 0)) {
        if (PyUnicode_CheckExact(o)) return Py_NewRef(o);
        if (PyLong_CheckExact(o) || PyFloat_CheckExact(o)) return PyObject_Str(o);
    }
    PyObject *empty = spec ? NULL : PyUnicode_FromString("");
    PyObject *r = PyObject_CallMethod(o, "__format__", "O", spec ? spec : empty);
    Py_XDECREF(empty);
    return r;
}

int PyObject_Print(PyObject *o, FILE *fp, int flags)
{
    PyObject *text = (flags & Py_PRINT_RAW) ? PyObject_Str(o) : PyObject_Repr(o);
    if (!text) return -1;
    fputs(PyUnicode_AsUTF8(text), fp);
    Py_DECREF(text);
    return 0;
}

long PyOS_strtol(const char *s, char **end, int base) { return strtol(s, end, base); }
unsigned long PyOS_strtoul(const char *s, char **end, int base) { return strtoul(s, end, base); }

/* ---- Text --------------------------------------------------------- */

const unsigned char _Py_ascii_whitespace[128] = {
    [9] = 1, [10] = 1, [11] = 1, [12] = 1, [13] = 1, [28] = 1, [29] = 1, [30] = 1, [31] = 1, [32] = 1,
};

/* ASCII and Latin-1 by the C library; other characters by wide
   character classes, which cover letters, digits and spaces. */
int _PyUnicode_IsAlpha(Py_UCS4 c) { return iswalpha((wint_t)c) != 0; }
int _PyUnicode_IsDecimalDigit(Py_UCS4 c) { return c >= '0' && c <= '9'; }
int _PyUnicode_IsDigit(Py_UCS4 c) { return iswdigit((wint_t)c) != 0; }
int _PyUnicode_IsNumeric(Py_UCS4 c) { return iswdigit((wint_t)c) != 0; }
int _PyUnicode_IsLowercase(Py_UCS4 c) { return iswlower((wint_t)c) != 0; }
int _PyUnicode_IsUppercase(Py_UCS4 c) { return iswupper((wint_t)c) != 0; }
int _PyUnicode_IsTitlecase(Py_UCS4 c) { (void)c; return 0; }
int _PyUnicode_IsWhitespace(Py_UCS4 c)
{
    if (c < 128) return _Py_ascii_whitespace[c];
    return c == 0x85 || c == 0xa0 || iswspace((wint_t)c) != 0;
}
int _PyUnicode_IsLinebreak(Py_UCS4 c) { return c == '\n' || c == '\r' || c == 0x0b || c == 0x0c || c == 0x1c || c == 0x1d || c == 0x1e || c == 0x85 || c == 0x2028 || c == 0x2029; }
Py_UCS4 _PyUnicode_ToLowercase(Py_UCS4 c) { return (Py_UCS4)towlower((wint_t)c); }
Py_UCS4 _PyUnicode_ToUppercase(Py_UCS4 c) { return (Py_UCS4)towupper((wint_t)c); }
int _PyUnicode_ToDecimalDigit(Py_UCS4 c) { return (c >= '0' && c <= '9') ? (int)(c - '0') : -1; }
int _PyUnicode_ToDigit(Py_UCS4 c) { return (c >= '0' && c <= '9') ? (int)(c - '0') : -1; }

Py_UCS4 *PyUnicode_AsUCS4(PyObject *u, Py_UCS4 *buffer, Py_ssize_t buflen, int copy_null)
{
    Py_ssize_t n = PyUnicode_GET_LENGTH(u);
    if (buflen < n + (copy_null ? 1 : 0)) { PyErr_SetString(PyExc_SystemError, "string is longer than the buffer"); return NULL; }
    int kind = PyUnicode_KIND(u);
    const void *data = PyUnicode_DATA(u);
    for (Py_ssize_t i = 0; i < n; i++) buffer[i] = PyUnicode_READ(kind, data, i);
    if (copy_null) buffer[n] = 0;
    return buffer;
}
Py_UCS4 *PyUnicode_AsUCS4Copy(PyObject *u)
{
    Py_ssize_t n = PyUnicode_GET_LENGTH(u);
    Py_UCS4 *buffer = PyMem_Malloc(sizeof(Py_UCS4) * (size_t)(n + 1));
    if (!buffer) { PyErr_NoMemory(); return NULL; }
    return PyUnicode_AsUCS4(u, buffer, n + 1, 1);
}
PyObject *PyUnicode_FromObject(PyObject *o)
{
    if (PyUnicode_CheckExact(o)) return Py_NewRef(o);
    if (PyUnicode_Check(o)) return PyUnicode_FromKindAndData(PyUnicode_KIND(o), PyUnicode_DATA(o), PyUnicode_GET_LENGTH(o));
    PyErr_Format(PyExc_TypeError, "Can't convert '%.100s' object to str implicitly", Py_TYPE(o)->tp_name);
    return NULL;
}
PyObject *PyUnicode_FromEncodedObject(PyObject *o, const char *encoding, const char *errors)
{
    if (PyBytes_Check(o)) return PyUnicode_Decode(PyBytes_AS_STRING(o), PyBytes_GET_SIZE(o), encoding, errors);
    if (PyUnicode_Check(o)) { PyErr_SetString(PyExc_TypeError, "decoding str is not supported"); return NULL; }
    Py_buffer view;
    if (PyObject_GetBuffer(o, &view, PyBUF_SIMPLE) < 0) return NULL;
    PyObject *r = PyUnicode_Decode(view.buf, view.len, encoding, errors);
    PyBuffer_Release(&view);
    return r;
}
PyObject *PyUnicode_Replace(PyObject *text, PyObject *old, PyObject *fresh, Py_ssize_t maxcount)
{
    return PyObject_CallMethod(text, "replace", "OOn", old, fresh, maxcount);
}
Py_ssize_t PyUnicode_Tailmatch(PyObject *text, PyObject *sub, Py_ssize_t start, Py_ssize_t end, int direction)
{
    Py_ssize_t n = PyUnicode_GET_LENGTH(text), m = PyUnicode_GET_LENGTH(sub);
    if (start < 0) { start += n; if (start < 0) start = 0; }
    if (end > n) end = n;
    if (end < 0) { end += n; if (end < 0) end = 0; }
    if (end - start < m) return 0;
    Py_ssize_t at = direction > 0 ? end - m : start;
    for (Py_ssize_t i = 0; i < m; i++)
        if (PyUnicode_READ_CHAR(text, at + i) != PyUnicode_READ_CHAR(sub, i)) return 0;
    return 1;
}
