/* SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0 */

/* The boundary with egpy. Both sides read and write one shared buffer
   that egpy owns and pins. egpy enters C through egpy_call; C asks egpy
   through one callback. A message is complete in the buffer before the
   other side runs, and is fully decoded before anything else may reuse
   the buffer. */

#define _GNU_SOURCE
#include "egpy.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

Py_ssize_t egpy_live_count(void);
PyObject *egpy_finish_module(PyObject *result, const char *name);
const char *egpy_builtin_type_name(int i);
PyObject *egpy_set_items(PyObject *o);

static uint8_t *shared;
static size_t shared_capacity;
static void (*upcall)(void);

/* ---- Buffers ------------------------------------------------------ */

void egpy_buf_put(egpy_buf *b, const void *bytes, size_t n)
{
    if (b->len + n > b->cap) {
        size_t cap = b->cap ? b->cap * 2 : 256;
        while (cap < b->len + n) cap *= 2;
        b->data = realloc(b->data, cap);
        b->cap = cap;
    }
    if (n) memcpy(b->data + b->len, bytes, n);
    b->len += n;
}
void egpy_buf_u8(egpy_buf *b, unsigned v) { uint8_t x = (uint8_t)v; egpy_buf_put(b, &x, 1); }
void egpy_buf_u32(egpy_buf *b, uint32_t v) { egpy_buf_put(b, &v, 4); }
void egpy_buf_u64(egpy_buf *b, uint64_t v) { egpy_buf_put(b, &v, 8); }

static uint32_t get_u32(const uint8_t **p) { uint32_t v; memcpy(&v, *p, 4); *p += 4; return v; }
static uint64_t get_u64(const uint8_t **p) { uint64_t v; memcpy(&v, *p, 8); *p += 8; return v; }

/* ---- Proxies of egpy objects -------------------------------------- */

typedef struct {
    PyObject_HEAD
    uint64_t handle;
} egpy_proxy;

/* The live proxy for each handle. egpy keeps handles small. */
static PyObject **proxies;
static size_t proxy_capacity;
/* Handles whose proxies died, to tell egpy at the next safe point. */
static uint64_t *released;
static size_t released_count, released_capacity;

int egpy_is_proxy(PyObject *o) { return Py_TYPE(o) == &EgpyProxy_Type; }

static PyObject *proxy_for(uint64_t handle)
{
    if (handle < proxy_capacity && proxies[handle]) return Py_NewRef(proxies[handle]);
    if (handle >= proxy_capacity) {
        size_t cap = proxy_capacity ? proxy_capacity : 256;
        while (cap <= handle) cap *= 2;
        proxies = realloc(proxies, sizeof(PyObject *) * cap);
        memset(proxies + proxy_capacity, 0, sizeof(PyObject *) * (cap - proxy_capacity));
        proxy_capacity = cap;
    }
    egpy_proxy *p = (egpy_proxy *)PyType_GenericAlloc(&EgpyProxy_Type, 0);
    if (!p) return NULL;
    p->handle = handle;
    proxies[handle] = (PyObject *)p;
    return (PyObject *)p;
}

static void proxy_dealloc(PyObject *o)
{
    uint64_t handle = ((egpy_proxy *)o)->handle;
    if (handle < proxy_capacity && proxies[handle] == o) proxies[handle] = NULL;
    if (released_count == released_capacity) {
        released_capacity = released_capacity ? released_capacity * 2 : 64;
        released = realloc(released, sizeof(uint64_t) * released_capacity);
    }
    released[released_count++] = handle;
    Py_TYPE(o)->tp_free(o);
}

/* ---- Encoding ----------------------------------------------------- */

/* Set while the arguments of a request from a builtin type's slot are
   encoded, see egpy_up_value. */
static int value_arguments;

/* The value of an int, float, complex, str or bytes object, taking it
   as an object of the exact type T. Returns 0 when T is none of them. */
static int encode_plain(egpy_buf *b, PyObject *o, PyTypeObject *t)
{
    if (t == &PyLong_Type) {
        int64_t v;
        if (egpy_long_fits_int64(o, &v)) { egpy_buf_u8(b, T_INT64); egpy_buf_u64(b, (uint64_t)v); }
        else {
            char *hex = egpy_long_to_hex(o);
            size_t n = strlen(hex);
            egpy_buf_u8(b, T_BIGINT); egpy_buf_u32(b, (uint32_t)n); egpy_buf_put(b, hex, n);
            free(hex);
        }
        return 1;
    }
    if (t == &PyFloat_Type) { egpy_buf_u8(b, T_FLOAT); egpy_buf_put(b, &((PyFloatObject *)o)->ob_fval, 8); return 1; }
    if (t == &PyComplex_Type) { egpy_buf_u8(b, T_COMPLEX); egpy_buf_put(b, &((PyComplexObject *)o)->cval, 16); return 1; }
    if (t == &PyUnicode_Type) {
        Py_ssize_t n;
        const char *s = PyUnicode_AsUTF8AndSize(o, &n);
        egpy_buf_u8(b, T_STR); egpy_buf_u32(b, (uint32_t)n); egpy_buf_put(b, s, (size_t)n);
        return 1;
    }
    if (t == &PyBytes_Type) {
        egpy_buf_u8(b, T_BYTES); egpy_buf_u32(b, (uint32_t)PyBytes_GET_SIZE(o));
        egpy_buf_put(b, PyBytes_AS_STRING(o), (size_t)PyBytes_GET_SIZE(o));
        return 1;
    }
    return 0;
}

void egpy_encode(egpy_buf *b, PyObject *o)
{
    if (!o) { egpy_buf_u8(b, T_NULL); return; }
    if (o == Py_None) { egpy_buf_u8(b, T_NONE); return; }
    if (o == Py_True) { egpy_buf_u8(b, T_TRUE); return; }
    if (o == Py_False) { egpy_buf_u8(b, T_FALSE); return; }
    if (o == Py_NotImplemented) { egpy_buf_u8(b, T_NOTIMPLEMENTED); return; }
    if (o == Py_Ellipsis) { egpy_buf_u8(b, T_ELLIPSIS); return; }
    PyTypeObject *t = Py_TYPE(o);
    if (encode_plain(b, o, t)) return;
    if (t == &PyTuple_Type || t == &PyList_Type) {
        Py_ssize_t n = Py_SIZE(o);
        PyObject **items = t == &PyTuple_Type ? ((PyTupleObject *)o)->ob_item : ((PyListObject *)o)->ob_item;
        egpy_buf_u8(b, t == &PyTuple_Type ? T_TUPLE : T_LIST); egpy_buf_u32(b, (uint32_t)n);
        for (Py_ssize_t i = 0; i < n; i++) egpy_encode(b, items[i]);
        return;
    }
    if (t == &PyDict_Type) {
        egpy_buf_u8(b, T_DICT); egpy_buf_u32(b, (uint32_t)PyDict_Size(o));
        Py_ssize_t pos = 0;
        PyObject *k, *v;
        while (PyDict_Next(o, &pos, &k, &v)) { egpy_encode(b, k); egpy_encode(b, v); }
        return;
    }
    if (t == &PySlice_Type) {
        egpy_buf_u8(b, T_SLICE);
        egpy_encode(b, ((PySliceObject *)o)->start); egpy_encode(b, ((PySliceObject *)o)->stop);
        egpy_encode(b, ((PySliceObject *)o)->step);
        return;
    }
    if (t == &PySet_Type || t == &PyFrozenSet_Type) {
        PyObject *items = egpy_set_items(o);
        Py_ssize_t n = PyList_GET_SIZE(items);
        egpy_buf_u8(b, t == &PySet_Type ? T_SET : T_FROZENSET); egpy_buf_u32(b, (uint32_t)n);
        for (Py_ssize_t i = 0; i < n; i++) egpy_encode(b, PyList_GET_ITEM(items, i));
        Py_DECREF(items);
        return;
    }
    if (t == &EgpyProxy_Type) { egpy_buf_u8(b, T_HANDLE); egpy_buf_u64(b, ((egpy_proxy *)o)->handle); return; }
    if (PyType_Check(o)) {
        int index = egpy_builtin_type_index((PyTypeObject *)o);
        if (index >= 0) { egpy_buf_u8(b, T_TYPE); egpy_buf_u32(b, (uint32_t)index); return; }
        Py_INCREF(o);
        egpy_buf_u8(b, T_TYPEOBJ); egpy_buf_u64(b, (uint64_t)(uintptr_t)o);
        return;
    }
    /* Any other object goes by reference. egpy now owns one reference. */
    Py_INCREF(o);
    /* An object of an extension type derived from a builtin value type,
       such as numpy.float64 from float, also sends its value, so that
       the methods it inherits from the builtin type work in egpy. */
    PyTypeObject *base = PyFloat_Check(o) ? &PyFloat_Type : PyComplex_Check(o) ? &PyComplex_Type
                       : PyUnicode_Check(o) ? &PyUnicode_Type : PyBytes_Check(o) ? &PyBytes_Type
                       : PyLong_Check(o) ? &PyLong_Type : NULL;
    if (base && value_arguments) {
        /* A slot of the builtin type is asking egpy about this object:
           it means the value. Sent as the object, egpy would ask the
           object's type, whose slot is the one asking. */
        Py_DECREF(o);
        encode_plain(b, o, base);
        return;
    }
    egpy_buf_u8(b, base ? T_VALUED : T_OBJ);
    egpy_buf_u64(b, (uint64_t)(uintptr_t)o); egpy_buf_u64(b, (uint64_t)(uintptr_t)t);
    if (base) encode_plain(b, o, base);
}

PyObject *egpy_decode(const uint8_t **p)
{
    unsigned tag = *(*p)++;
    switch (tag) {
    case T_NULL: return NULL;
    case T_NONE: return Py_NewRef(Py_None);
    case T_TRUE: return Py_NewRef(Py_True);
    case T_FALSE: return Py_NewRef(Py_False);
    case T_NOTIMPLEMENTED: return Py_NewRef(Py_NotImplemented);
    case T_ELLIPSIS: return Py_NewRef(Py_Ellipsis);
    case T_INT64: return PyLong_FromLongLong((long long)get_u64(p));
    case T_BIGINT: {
        uint32_t n = get_u32(p);
        PyObject *v = egpy_long_from_hex((const char *)*p, n);
        *p += n;
        return v;
    }
    case T_FLOAT: { double x; memcpy(&x, *p, 8); *p += 8; return PyFloat_FromDouble(x); }
    case T_COMPLEX: { double x[2]; memcpy(x, *p, 16); *p += 16; return PyComplex_FromDoubles(x[0], x[1]); }
    case T_STR: {
        uint32_t n = get_u32(p);
        PyObject *v = PyUnicode_FromStringAndSize((const char *)*p, n);
        *p += n;
        return v;
    }
    case T_BYTES: case T_BYTEARRAY: {
        uint32_t n = get_u32(p);
        PyObject *v = tag == T_BYTES ? PyBytes_FromStringAndSize((const char *)*p, n)
                                     : PyByteArray_FromStringAndSize((const char *)*p, n);
        *p += n;
        return v;
    }
    case T_TUPLE: case T_LIST: {
        uint32_t n = get_u32(p);
        PyObject *v = tag == T_TUPLE ? PyTuple_New(n) : PyList_New(n);
        for (uint32_t i = 0; i < n; i++) {
            PyObject *item = egpy_decode(p);
            if (!item) item = Py_NewRef(Py_None);
            if (tag == T_TUPLE) PyTuple_SET_ITEM(v, i, item); else PyList_SET_ITEM(v, i, item);
        }
        return v;
    }
    case T_SET: case T_FROZENSET: {
        uint32_t n = get_u32(p);
        PyObject *v = tag == T_SET ? PySet_New(NULL) : PyFrozenSet_New(NULL);
        for (uint32_t i = 0; i < n; i++) {
            PyObject *item = egpy_decode(p);
            if (item) PySet_Add(v, item);
            Py_XDECREF(item);
        }
        return v;
    }
    case T_DICT: {
        uint32_t n = get_u32(p);
        PyObject *v = PyDict_New();
        for (uint32_t i = 0; i < n; i++) {
            PyObject *k = egpy_decode(p), *val = egpy_decode(p);
            if (k && val) PyDict_SetItem(v, k, val);
            Py_XDECREF(k); Py_XDECREF(val);
        }
        return v;
    }
    case T_SLICE: {
        PyObject *start = egpy_decode(p), *stop = egpy_decode(p), *step = egpy_decode(p);
        PyObject *v = PySlice_New(start, stop, step);
        Py_XDECREF(start); Py_XDECREF(stop); Py_XDECREF(step);
        return v;
    }
    case T_OBJ: {
        PyObject *o = (PyObject *)(uintptr_t)get_u64(p);
        (void)get_u64(p);
        return Py_NewRef(o);
    }
    case T_TYPEOBJ: return Py_NewRef((PyObject *)(uintptr_t)get_u64(p));
    case T_HANDLE: return proxy_for(get_u64(p));
    case T_TYPE: return Py_NewRef((PyObject *)egpy_builtin_types[get_u32(p)]);
    default: {
        char text[80];
        snprintf(text, sizeof text, "bad tag %d in a message from egpy", tag);
        egpy_fatal(text);
        return NULL;
    }
    }
}

/* ---- Asking egpy -------------------------------------------------- */

static void send_to_shared(egpy_buf *b)
{
    if (b->len > shared_capacity) {
        /* Ask for a larger buffer first. egpy calls egpy_set_buffer. */
        uint8_t request[9] = { OP_GROW };
        uint64_t size = b->len;
        memcpy(request + 1, &size, 8);
        memcpy(shared, request, sizeof request);
        upcall();
        if (b->len > shared_capacity) egpy_fatal("egpy did not grow the shared buffer");
    }
    memcpy(shared, b->data, b->len);
}

static void flush_released(void)
{
    while (released_count) {
        egpy_buf b = { NULL, 0, 0 };
        size_t n = released_count;
        egpy_buf_u8(&b, OP_RELEASE);
        egpy_buf_u32(&b, (uint32_t)n);
        for (size_t i = 0; i < n; i++) egpy_buf_u64(&b, released[i]);
        released_count = 0;
        send_to_shared(&b);
        free(b.data);
        upcall();
    }
}

/* Set the error indicator from an encoded exception: its type, then
   its arguments. */
static void raise_decoded(const uint8_t **p)
{
    PyObject *type = egpy_decode(p), *args = egpy_decode(p);
    if (!type || !PyType_Check(type) || !PyType_IsSubtype((PyTypeObject *)type, (PyTypeObject *)PyExc_BaseException)) {
        Py_XSETREF(type, Py_NewRef(PyExc_RuntimeError));
    }
    PyErr_SetObject(type, args);
    Py_XDECREF(type);
    Py_XDECREF(args);
}

static PyObject *ask_egpy(int op, int code, PyObject *a, PyObject *b, PyObject *c, int values)
{
    if (!upcall) egpy_fatal("the C API was used before egpy_init");
    flush_released();
    egpy_buf buf = { NULL, 0, 0 };
    egpy_buf_u8(&buf, (unsigned)op);
    egpy_buf_u32(&buf, (uint32_t)code);
    value_arguments = values;
    egpy_encode(&buf, a);
    egpy_encode(&buf, b);
    egpy_encode(&buf, c);
    value_arguments = 0;
    send_to_shared(&buf);
    free(buf.data);
    upcall();
    const uint8_t *p = shared;
    unsigned status = *p++;
    if (status == 0) {
        PyObject *r = egpy_decode(&p);
        if (!r && op != OP_UNARY) r = Py_NewRef(Py_None);   /* U_NEXT answers NULL at the end */
        return r;
    }
    raise_decoded(&p);
    return NULL;
}

PyObject *egpy_up(int op, int code, PyObject *a, PyObject *b, PyObject *c)
{
    return ask_egpy(op, code, a, b, c, 0);
}

/* As egpy_up, from a slot of a builtin value type. An object of an
   extension type that inherits the slot, such as numpy.float64 with
   float's hash, is sent as its value. */
PyObject *egpy_up_value(int op, int code, PyObject *a, PyObject *b, PyObject *c)
{
    return ask_egpy(op, code, a, b, c, 1);
}

/* The slots of a proxy all ask egpy. */
static PyObject *proxy_getattro(PyObject *o, PyObject *name) { return egpy_up(OP_GETATTR, 0, o, name, NULL); }
static int proxy_setattro(PyObject *o, PyObject *name, PyObject *value)
{
    PyObject *r = egpy_up(OP_SETATTR, 0, o, name, value);
    if (!r) return -1;
    Py_DECREF(r);
    return 0;
}
static PyObject *proxy_call(PyObject *o, PyObject *args, PyObject *kwds) { return egpy_up(OP_CALL, 0, o, args, kwds); }
static PyObject *proxy_repr(PyObject *o) { return egpy_up(OP_UNARY, U_REPR, o, NULL, NULL); }
static PyObject *proxy_str(PyObject *o) { return egpy_up(OP_UNARY, U_STR, o, NULL, NULL); }
static Py_hash_t proxy_hash(PyObject *o)
{
    PyObject *r = egpy_up(OP_UNARY, U_HASH, o, NULL, NULL);
    if (!r) return -1;
    Py_hash_t h = (Py_hash_t)PyLong_AsUnsignedLongLongMask(r);
    Py_DECREF(r);
    return h == -1 ? -2 : h;
}
static PyObject *proxy_richcompare(PyObject *a, PyObject *b, int op) { return egpy_up(OP_COMPARE, op, a, b, NULL); }
static PyObject *proxy_iter(PyObject *o) { return egpy_up(OP_UNARY, U_ITER, o, NULL, NULL); }
static PyObject *proxy_iternext(PyObject *o) { return egpy_up(OP_UNARY, U_NEXT, o, NULL, NULL); }
static Py_ssize_t proxy_length(PyObject *o)
{
    PyObject *r = egpy_up(OP_UNARY, U_LEN, o, NULL, NULL);
    if (!r) return -1;
    Py_ssize_t n = PyLong_AsSsize_t(r);
    Py_DECREF(r);
    return n;
}
static PyObject *proxy_subscript(PyObject *o, PyObject *key) { return egpy_up(OP_GETITEM, 0, o, key, NULL); }
static int proxy_ass_subscript(PyObject *o, PyObject *key, PyObject *value)
{
    PyObject *r = egpy_up(OP_SETITEM, 0, o, key, value);
    if (!r) return -1;
    Py_DECREF(r);
    return 0;
}
static int proxy_contains(PyObject *o, PyObject *x)
{
    PyObject *r = egpy_up(OP_CONTAINS, 0, o, x, NULL);
    if (!r) return -1;
    int t = r == Py_True;
    Py_DECREF(r);
    return t;
}
static int proxy_bool(PyObject *o)
{
    PyObject *r = egpy_up(OP_UNARY, U_BOOL, o, NULL, NULL);
    if (!r) return -1;
    int t = r == Py_True;
    Py_DECREF(r);
    return t;
}
#define PROXY_BINARY(name, code) static PyObject *name(PyObject *a, PyObject *b) { \
    if (egpy_extension_object(a) || egpy_extension_object(b)) Py_RETURN_NOTIMPLEMENTED; \
    return egpy_up(OP_BINARY, code, a, b, NULL); }
#define PROXY_UNARY(name, code) static PyObject *name(PyObject *a) { return egpy_up(OP_UNARY, code, a, NULL, NULL); }
PROXY_BINARY(proxy_add, B_ADD) PROXY_BINARY(proxy_sub, B_SUB) PROXY_BINARY(proxy_mul, B_MUL)
PROXY_BINARY(proxy_rem, B_REM) PROXY_BINARY(proxy_divmod, B_DIVMOD) PROXY_BINARY(proxy_lshift, B_LSHIFT)
PROXY_BINARY(proxy_rshift, B_RSHIFT) PROXY_BINARY(proxy_and, B_AND) PROXY_BINARY(proxy_xor, B_XOR)
PROXY_BINARY(proxy_or, B_OR) PROXY_BINARY(proxy_floordiv, B_FLOORDIV) PROXY_BINARY(proxy_truediv, B_TRUEDIV)
PROXY_BINARY(proxy_matmul, B_MATMUL)
PROXY_UNARY(proxy_neg, U_NEG) PROXY_UNARY(proxy_pos, U_POS) PROXY_UNARY(proxy_abs, U_ABS)
PROXY_UNARY(proxy_invert, U_INVERT) PROXY_UNARY(proxy_int, U_INT) PROXY_UNARY(proxy_float, U_FLOAT)
PROXY_UNARY(proxy_index, U_INDEX)
static PyObject *proxy_pow(PyObject *a, PyObject *b, PyObject *c)
{
    if (egpy_extension_object(a) || egpy_extension_object(b)) Py_RETURN_NOTIMPLEMENTED;
    return egpy_up(OP_BINARY, B_POW, a, b, c == Py_None ? NULL : c);
}

static PyNumberMethods proxy_as_number = {
    .nb_add = proxy_add, .nb_subtract = proxy_sub, .nb_multiply = proxy_mul, .nb_remainder = proxy_rem,
    .nb_divmod = proxy_divmod, .nb_power = proxy_pow, .nb_negative = proxy_neg, .nb_positive = proxy_pos,
    .nb_absolute = proxy_abs, .nb_bool = proxy_bool, .nb_invert = proxy_invert, .nb_lshift = proxy_lshift,
    .nb_rshift = proxy_rshift, .nb_and = proxy_and, .nb_xor = proxy_xor, .nb_or = proxy_or,
    .nb_int = proxy_int, .nb_float = proxy_float, .nb_floor_divide = proxy_floordiv,
    .nb_true_divide = proxy_truediv, .nb_index = proxy_index, .nb_matrix_multiply = proxy_matmul,
};
static PyMappingMethods proxy_as_mapping = {
    .mp_length = proxy_length, .mp_subscript = proxy_subscript, .mp_ass_subscript = proxy_ass_subscript,
};
static PySequenceMethods proxy_as_sequence = { .sq_contains = proxy_contains };

PyTypeObject EgpyProxy_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "egpy.object", .tp_basicsize = sizeof(egpy_proxy), .tp_dealloc = proxy_dealloc,
    .tp_repr = proxy_repr, .tp_as_number = &proxy_as_number, .tp_as_sequence = &proxy_as_sequence,
    .tp_as_mapping = &proxy_as_mapping, .tp_hash = proxy_hash, .tp_call = proxy_call, .tp_str = proxy_str,
    .tp_getattro = proxy_getattro, .tp_setattro = proxy_setattro, .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_richcompare = proxy_richcompare, .tp_iter = proxy_iter, .tp_iternext = proxy_iternext,
};

/* ---- Requests from egpy ------------------------------------------- */

static egpy_buf pending;       /* a response that did not fit the shared buffer */

static PyObject *load_extension(PyObject *path, PyObject *init_name, PyObject *module_name)
{
    const char *file = PyUnicode_AsUTF8(path), *symbol = PyUnicode_AsUTF8(init_name);
    void *library = dlopen(file, RTLD_NOW | RTLD_LOCAL);
    if (!library) { PyErr_Format(PyExc_ImportError, "%s", dlerror()); return NULL; }
    PyObject *(*init)(void) = (PyObject *(*)(void))dlsym(library, symbol);
    if (!init) {
        PyErr_Format(PyExc_ImportError, "dynamic module does not define module export function (%s)", symbol);
        return NULL;
    }
    PyObject *module = egpy_finish_module(init(), PyUnicode_AsUTF8(module_name));
    if (!module) {
        if (!PyErr_Occurred()) PyErr_Format(PyExc_SystemError, "initialization of %U failed without raising an exception", module_name);
        return NULL;
    }
    if (PyModule_Check(module)) PyDict_SetItemString(PyModule_GetDict(module), "__file__", path);
    return module;
}

/* What egpy needs to mirror a C type: its name, bases and which
   protocols it has. */
enum {
    S_CALL = 1, S_LEN = 2, S_GETITEM = 4, S_SETITEM = 8, S_CONTAINS = 16, S_ITER = 32, S_NEXT = 64,
    S_HASH = 128, S_COMPARE = 256, S_NUMBER = 512, S_BOOL = 1024, S_INT = 2048, S_FLOAT = 4096,
    S_INDEX = 8192, S_NEW = 16384, S_EXCEPTION = 32768, S_TYPE = 65536, S_GET = 131072, S_SET = 262144
};

static PyObject *type_info(PyObject *o)
{
    if (!PyType_Check(o)) { PyErr_SetString(PyExc_TypeError, "not a type"); return NULL; }
    PyTypeObject *t = (PyTypeObject *)o;
    if (!(t->tp_flags & Py_TPFLAGS_READY) && PyType_Ready(t) < 0) return NULL;
    long slots = 0;
    PyNumberMethods *nb = t->tp_as_number;
    PySequenceMethods *sq = t->tp_as_sequence;
    PyMappingMethods *mp = t->tp_as_mapping;
    if (t->tp_call) slots |= S_CALL;
    if ((sq && sq->sq_length) || (mp && mp->mp_length)) slots |= S_LEN;
    if ((sq && sq->sq_item) || (mp && mp->mp_subscript)) slots |= S_GETITEM;
    if ((sq && sq->sq_ass_item) || (mp && mp->mp_ass_subscript)) slots |= S_SETITEM;
    if (sq && sq->sq_contains) slots |= S_CONTAINS;
    if (t->tp_iter) slots |= S_ITER;
    if (t->tp_iternext) slots |= S_NEXT;
    if (t->tp_hash && t->tp_hash != PyObject_HashNotImplemented) slots |= S_HASH;
    if (t->tp_richcompare) slots |= S_COMPARE;
    if (nb) {
        slots |= S_NUMBER;
        if (nb->nb_bool) slots |= S_BOOL;
        if (nb->nb_int) slots |= S_INT;
        if (nb->nb_float) slots |= S_FLOAT;
        if (nb->nb_index) slots |= S_INDEX;
    }
    if (t->tp_new) slots |= S_NEW;
    if (t->tp_flags & Py_TPFLAGS_BASE_EXC_SUBCLASS) slots |= S_EXCEPTION;
    if (t->tp_flags & Py_TPFLAGS_TYPE_SUBCLASS) slots |= S_TYPE;
    if (t->tp_descr_get) slots |= S_GET;
    if (t->tp_descr_set) slots |= S_SET;
    /* The special methods the type defines as ordinary methods, such as
       __format__ and __reduce__: no slot stands for them. */
    PyObject *names = PyList_New(0);
    if (!names) return NULL;
    for (PyMethodDef *m = t->tp_methods; m && m->ml_name; m++) {
        size_t n = strlen(m->ml_name);
        if (n > 4 && m->ml_name[0] == '_' && m->ml_name[1] == '_'
            && m->ml_name[n - 1] == '_' && m->ml_name[n - 2] == '_'
            && !(m->ml_flags & (METH_CLASS | METH_STATIC))) {
            PyObject *name = PyUnicode_FromString(m->ml_name);
            if (!name || PyList_Append(names, name) < 0) { Py_XDECREF(name); Py_DECREF(names); return NULL; }
            Py_DECREF(name);
        }
    }
    PyObject *info = Py_BuildValue("(sOlO)", t->tp_name, t->tp_bases, slots, names);
    Py_DECREF(names);
    return info;
}

static binaryfunc binary_functions[] = {
    PyNumber_Add, PyNumber_Subtract, PyNumber_Multiply, PyNumber_Remainder, PyNumber_Divmod, NULL,
    PyNumber_Lshift, PyNumber_Rshift, PyNumber_And, PyNumber_Xor, PyNumber_Or, PyNumber_FloorDivide,
    PyNumber_TrueDivide, PyNumber_MatrixMultiply,
};
static binaryfunc inplace_functions[] = {
    PyNumber_InPlaceAdd, PyNumber_InPlaceSubtract, PyNumber_InPlaceMultiply, PyNumber_InPlaceRemainder,
    NULL, NULL, PyNumber_InPlaceLshift, PyNumber_InPlaceRshift, PyNumber_InPlaceAnd, PyNumber_InPlaceXor,
    PyNumber_InPlaceOr, PyNumber_InPlaceFloorDivide, PyNumber_InPlaceTrueDivide, PyNumber_InPlaceMatrixMultiply,
};

static PyObject *run_request(int op, int code, PyObject *a, PyObject *b, PyObject *c, int *ended)
{
    switch (op) {
    case OP_LOAD: return load_extension(a, b, c);
    case OP_CALL: return PyObject_Call(a, b, c);
    case OP_GETATTR: return PyObject_GetAttr(a, b);
    case OP_SETATTR: return PyObject_SetAttr(a, b, c) < 0 ? NULL : Py_NewRef(Py_None);
    case OP_GETITEM: return PyObject_GetItem(a, b);
    case OP_SETITEM: return (c ? PyObject_SetItem(a, b, c) : PyObject_DelItem(a, b)) < 0 ? NULL : Py_NewRef(Py_None);
    case OP_CONTAINS: { int r = PySequence_Contains(a, b); return r < 0 ? NULL : PyBool_FromLong(r); }
    case OP_COMPARE: return PyObject_RichCompare(a, b, code);
    case OP_ISINSTANCE: { int r = code ? PyObject_IsSubclass(a, b) : PyObject_IsInstance(a, b); return r < 0 ? NULL : PyBool_FromLong(r); }
    case OP_BINARY:
        if (code == B_POW) return PyNumber_Power(a, b, c ? c : Py_None);
        if (code == B_INPLACE + B_POW) return PyNumber_InPlacePower(a, b, c ? c : Py_None);
        if (code >= B_INPLACE) return inplace_functions[code - B_INPLACE](a, b);
        return binary_functions[code](a, b);
    case OP_UNARY:
        switch (code) {
        case U_REPR: return PyObject_Repr(a);
        case U_STR: return PyObject_Str(a);
        case U_HASH: { Py_hash_t h = PyObject_Hash(a); return (h == -1 && PyErr_Occurred()) ? NULL : PyLong_FromSsize_t(h); }
        case U_LEN: { Py_ssize_t n = PyObject_Size(a); return n < 0 ? NULL : PyLong_FromSsize_t(n); }
        case U_ITER: return PyObject_GetIter(a);
        case U_NEXT: {
            PyObject *r = PyIter_Next(a);
            if (!r && !PyErr_Occurred()) *ended = 1;
            return r;
        }
        case U_BOOL: { int r = PyObject_IsTrue(a); return r < 0 ? NULL : PyBool_FromLong(r); }
        case U_NEG: return PyNumber_Negative(a);
        case U_POS: return PyNumber_Positive(a);
        case U_ABS: return PyNumber_Absolute(a);
        case U_INVERT: return PyNumber_Invert(a);
        case U_INT: return PyNumber_Long(a);
        case U_FLOAT: return PyNumber_Float(a);
        case U_INDEX: return PyNumber_Index(a);
        case U_TYPE: return Py_NewRef((PyObject *)Py_TYPE(a));
        }
        break;
    case OP_DECREF:
        for (Py_ssize_t i = 0; i < PyTuple_GET_SIZE(a); i++)
            Py_DECREF((PyObject *)(uintptr_t)PyLong_AsUnsignedLongLong(PyTuple_GET_ITEM(a, i)));
        return Py_NewRef(Py_None);
    case OP_TYPEINFO: return type_info(a);
    case OP_MODULE_DICT:
        if (!PyModule_Check(a)) { PyErr_SetString(PyExc_TypeError, "not a module"); return NULL; }
        return Py_NewRef(PyModule_GetDict(a));
    case OP_COUNTS: return PyLong_FromSsize_t(egpy_live_count());
    }
    PyErr_Format(PyExc_SystemError, "unknown request %d/%d from egpy", op, code);
    return NULL;
}

/* A request from egpy is in the shared buffer: the operation, a code,
   then up to four objects. The answer replaces it. Returns 0 for a
   value, 1 for an exception, 2 when the answer needs a larger buffer
   (its size is in the buffer; egpy grows it and sends OP_FETCH). */
uint64_t egpy_call(void)
{
    const uint8_t *p = shared;
    int op = *p++;
    int code = (int)get_u32(&p);
    egpy_buf out = { NULL, 0, 0 };
    int status = 0;
    if (op == OP_FETCH) {
        out = pending;
        pending.data = NULL; pending.len = pending.cap = 0;
        status = out.data ? out.data[out.len - 1] : 0;
        if (out.len) out.len--;
    } else {
        PyObject *a = egpy_decode(&p), *b = egpy_decode(&p), *c = egpy_decode(&p);
        int ended = 0;
        PyObject *r = run_request(op, code, a, b, c, &ended);
        if (r || ended) {
            if (PyErr_Occurred()) PyErr_Clear();
            egpy_encode(&out, r);
        } else {
            status = 1;
            PyObject *e = PyErr_GetRaisedException();
            if (!e) e = egpy_new_exception(PyExc_SystemError, NULL);
            egpy_encode(&out, (PyObject *)Py_TYPE(e));
            egpy_encode(&out, ((PyBaseExceptionObject *)e)->args);
            Py_DECREF(e);
        }
        Py_XDECREF(r); Py_XDECREF(a); Py_XDECREF(b); Py_XDECREF(c);
        flush_released();
    }
    if (out.len > shared_capacity) {
        egpy_buf_u8(&out, (unsigned)status);      /* remembered after the payload */
        pending = out;
        uint64_t size = out.len;
        memcpy(shared, &size, 8);
        return 2;
    }
    if (out.len) memcpy(shared, out.data, out.len);
    free(out.data);
    return (uint64_t)status;
}

void egpy_set_buffer(uint64_t address, uint64_t capacity)
{
    shared = (uint8_t *)(uintptr_t)address;
    shared_capacity = capacity;
}

/* Called once by egpy with the shared buffer and its callback. */
uint64_t egpy_init(uint64_t address, uint64_t capacity, uint64_t callback)
{
    egpy_set_buffer(address, capacity);
    upcall = (void (*)(void))(uintptr_t)callback;
    /* Extension modules find the Py* symbols in the global scope. The
       runtime loaded this library privately. */
    Dl_info info;
    if (dladdr((void *)egpy_init, &info) && info.dli_fname)
        dlopen(info.dli_fname, RTLD_NOW | RTLD_GLOBAL | RTLD_NOLOAD);
    egpy_init_types();
    return (uint64_t)egpy_builtin_type_count;
}

/* The name of builtin type I, written to the shared buffer. */
uint64_t egpy_type_name(uint64_t i)
{
    const char *name = egpy_builtin_type_name((int)i);
    size_t n = strlen(name);
    memcpy(shared, name, n + 1);
    return n;
}
