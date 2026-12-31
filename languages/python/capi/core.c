/* SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0 */

/* Objects and types with CPython 3.14's layouts: allocation, reference
   counting, the type machinery, and the builtin types extension code
   reads directly. */

#include "egpy.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

void egpy_fatal(const char *what)
{
    fprintf(stderr, "egpy C API: %s\n", what);
    abort();
}

/* ---- Memory ------------------------------------------------------- */

void *PyMem_Malloc(size_t n) { return malloc(n ? n : 1); }
void *PyMem_Calloc(size_t n, size_t size) { return calloc(n ? n : 1, size ? size : 1); }
void *PyMem_Realloc(void *p, size_t n) { return realloc(p, n ? n : 1); }
void PyMem_Free(void *p) { free(p); }
void *PyMem_RawMalloc(size_t n) { return malloc(n ? n : 1); }
void *PyMem_RawCalloc(size_t n, size_t size) { return calloc(n ? n : 1, size ? size : 1); }
void *PyMem_RawRealloc(void *p, size_t n) { return realloc(p, n ? n : 1); }
void PyMem_RawFree(void *p) { free(p); }
void *PyObject_Malloc(size_t n) { return malloc(n ? n : 1); }
void *PyObject_Calloc(size_t n, size_t size) { return calloc(n ? n : 1, size ? size : 1); }
void *PyObject_Realloc(void *p, size_t n) { return realloc(p, n ? n : 1); }
void PyObject_Free(void *p) { free(p); }

/* An object of a type with Py_TPFLAGS_HAVE_GC or a managed dict has a
   header before it, as in CPython. Inline code in extensions reads it. */
#define PRE_WORDS 4   /* managed dict and weakref slots, then PyGC_Head */

static size_t pre_size(PyTypeObject *type)
{
    return (type->tp_flags & (Py_TPFLAGS_HAVE_GC | Py_TPFLAGS_MANAGED_DICT | Py_TPFLAGS_MANAGED_WEAKREF))
               ? PRE_WORDS * sizeof(void *) : 0;
}

static Py_ssize_t egpy_live_objects;

Py_ssize_t egpy_live_count(void) { return egpy_live_objects; }

PyObject *PyType_GenericAlloc(PyTypeObject *type, Py_ssize_t nitems)
{
    size_t pre = pre_size(type);
    size_t size = (size_t)type->tp_basicsize + (size_t)(nitems + 1) * (size_t)type->tp_itemsize;
    char *memory = calloc(1, pre + size);
    if (!memory) return PyErr_NoMemory();
    PyObject *o = (PyObject *)(memory + pre);
    if (type->tp_itemsize) Py_SET_SIZE((PyVarObject *)o, nitems);
    Py_SET_TYPE(o, type);
    if (type->tp_flags & Py_TPFLAGS_HEAPTYPE) Py_INCREF(type);
    o->ob_refcnt = 1;
    egpy_live_objects++;
    return o;
}

static void object_free(void *p)
{
    PyObject *o = p;
    egpy_live_objects--;
    free((char *)p - pre_size(Py_TYPE(o)));
}

PyObject *PyObject_Init(PyObject *o, PyTypeObject *type)
{
    Py_SET_TYPE(o, type);
    if (type->tp_flags & Py_TPFLAGS_HEAPTYPE) Py_INCREF(type);
    o->ob_refcnt = 1;
    return o;
}

PyVarObject *PyObject_InitVar(PyVarObject *o, PyTypeObject *type, Py_ssize_t size)
{
    PyObject_Init((PyObject *)o, type);
    Py_SET_SIZE(o, size);
    return o;
}

PyObject *_PyObject_New(PyTypeObject *type) { return PyType_GenericAlloc(type, 0); }
PyVarObject *_PyObject_NewVar(PyTypeObject *type, Py_ssize_t n) { return (PyVarObject *)PyType_GenericAlloc(type, n); }
PyObject *_PyObject_GC_New(PyTypeObject *type) { return PyType_GenericAlloc(type, 0); }
PyVarObject *_PyObject_GC_NewVar(PyTypeObject *type, Py_ssize_t n) { return (PyVarObject *)PyType_GenericAlloc(type, n); }
void PyObject_GC_Track(void *o) { (void)o; }
void PyObject_GC_UnTrack(void *o) { (void)o; }
void PyObject_GC_Del(void *o) { object_free(o); }
int PyObject_GC_IsTracked(PyObject *o) { (void)o; return 0; }
int PyObject_IS_GC(PyObject *o) { return PyType_IS_GC(Py_TYPE(o)); }
void PyObject_ClearWeakRefs(PyObject *o) { (void)o; }
int PyObject_CallFinalizerFromDealloc(PyObject *o)
{
    destructor finalize = Py_TYPE(o)->tp_finalize;
    if (finalize) {
        o->ob_refcnt = 1;
        finalize(o);
        if (--o->ob_refcnt > 0) return -1;   /* resurrected */
    }
    return 0;
}
void PyObject_CallFinalizer(PyObject *o) { if (Py_TYPE(o)->tp_finalize) Py_TYPE(o)->tp_finalize(o); }

void _Py_Dealloc(PyObject *o)
{
    destructor dealloc = Py_TYPE(o)->tp_dealloc;
    if (!dealloc) egpy_fatal("object without tp_dealloc");
    dealloc(o);
}

#undef Py_IncRef
#undef Py_DecRef
void Py_IncRef(PyObject *o) { Py_XINCREF(o); }
void Py_DecRef(PyObject *o) { Py_XDECREF(o); }
#undef Py_NewRef
#undef Py_XNewRef
PyObject *Py_NewRef(PyObject *o) { Py_INCREF(o); return o; }
PyObject *Py_XNewRef(PyObject *o) { Py_XINCREF(o); return o; }
void _Py_IncRef(PyObject *o) { Py_INCREF(o); }
void _Py_DecRef(PyObject *o) { Py_DECREF(o); }
#undef Py_Is
int Py_Is(PyObject *x, PyObject *y) { return x == y; }
#undef Py_IsNone
int Py_IsNone(PyObject *x) { return x == Py_None; }
#undef Py_IsTrue
int Py_IsTrue(PyObject *x) { return x == Py_True; }
#undef Py_IsFalse
int Py_IsFalse(PyObject *x) { return x == Py_False; }
PyObject *Py_GetConstant(unsigned int id);
PyObject *Py_GetConstantBorrowed(unsigned int id);
#undef Py_TYPE
PyTypeObject *Py_TYPE(PyObject *o) { return o->ob_type; }
#undef Py_REFCNT
Py_ssize_t Py_REFCNT(PyObject *o) { return o->ob_refcnt; }
#define Py_TYPE(o) (((PyObject *)(o))->ob_type)
#define Py_REFCNT(o) (((PyObject *)(o))->ob_refcnt)

/* ---- object and type ---------------------------------------------- */

static void object_dealloc(PyObject *o) { Py_TYPE(o)->tp_free(o); }

static PyObject *object_repr(PyObject *o)
{
    return PyUnicode_FromFormat("<%s object at %p>", Py_TYPE(o)->tp_name, (void *)o);
}

static Py_hash_t object_hash(PyObject *o)
{
    Py_hash_t h = (Py_hash_t)((uintptr_t)o >> 4);
    return h == -1 ? -2 : h;
}

static PyObject *object_richcompare(PyObject *a, PyObject *b, int op)
{
    if (op == Py_EQ) { if (a == b) Py_RETURN_TRUE; Py_RETURN_NOTIMPLEMENTED; }
    if (op == Py_NE) { if (a == b) Py_RETURN_FALSE; Py_RETURN_NOTIMPLEMENTED; }
    Py_RETURN_NOTIMPLEMENTED;
}

static int object_init(PyObject *self, PyObject *args, PyObject *kwds)
{
    (void)self; (void)args; (void)kwds;
    return 0;
}

static PyObject *object_new(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    (void)args; (void)kwds;
    return type->tp_alloc(type, 0);
}

PyTypeObject PyBaseObject_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "object", .tp_basicsize = sizeof(PyObject),
    .tp_dealloc = object_dealloc, .tp_repr = object_repr, .tp_hash = object_hash,
    .tp_getattro = PyObject_GenericGetAttr, .tp_setattro = PyObject_GenericSetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE,
    .tp_richcompare = object_richcompare, .tp_init = object_init,
    .tp_alloc = PyType_GenericAlloc, .tp_new = object_new, .tp_free = object_free,
};

int PyType_IsSubtype(PyTypeObject *a, PyTypeObject *b)
{
    if (a == b) return 1;
    PyObject *mro = a->tp_mro;
    if (mro) {
        Py_ssize_t n = PyTuple_GET_SIZE(mro);
        for (Py_ssize_t i = 0; i < n; i++)
            if (PyTuple_GET_ITEM(mro, i) == (PyObject *)b) return 1;
        return 0;
    }
    do { if (a == b) return 1; a = a->tp_base; } while (a);
    return b == &PyBaseObject_Type;
}

unsigned long PyType_GetFlags(PyTypeObject *type) { return type->tp_flags; }

/* The first entry for NAME along the method resolution order. */
PyObject *egpy_type_lookup(PyTypeObject *type, PyObject *name)
{
    PyObject *mro = type->tp_mro;
    if (!mro) return NULL;
    Py_ssize_t n = PyTuple_GET_SIZE(mro);
    for (Py_ssize_t i = 0; i < n; i++) {
        PyObject *dict = ((PyTypeObject *)PyTuple_GET_ITEM(mro, i))->tp_dict;
        if (dict) {
            PyObject *v = PyDict_GetItemWithError(dict, name);
            if (v) return v;
        }
    }
    return NULL;
}

PyObject *_PyType_Lookup(PyTypeObject *type, PyObject *name) { return egpy_type_lookup(type, name); }
PyObject *_PyType_LookupRef(PyTypeObject *type, PyObject *name) { return Py_XNewRef(egpy_type_lookup(type, name)); }

/* Descriptors made from a type's method, member and getset tables. */
typedef struct {
    PyObject_HEAD
    int kind;               /* 'm' method, 'c' class method, 's' static method, 'M' member, 'g' getset */
    PyTypeObject *owner;
    PyObject *name;
    union { PyMethodDef *method; PyMemberDef *member; PyGetSetDef *getset; } d;
} egpy_descr;

static void descr_dealloc(PyObject *o)
{
    Py_XDECREF(((egpy_descr *)o)->name);
    object_free(o);
}

static PyObject *member_get(PyObject *obj, PyMemberDef *m)
{
    const char *addr = (const char *)obj + m->offset;
    switch (m->type) {
    case Py_T_BOOL: return PyBool_FromLong(*(const char *)addr);
    case Py_T_BYTE: return PyLong_FromLong(*(const signed char *)addr);
    case Py_T_UBYTE: return PyLong_FromLong(*(const unsigned char *)addr);
    case Py_T_SHORT: return PyLong_FromLong(*(const short *)addr);
    case Py_T_USHORT: return PyLong_FromLong(*(const unsigned short *)addr);
    case Py_T_INT: return PyLong_FromLong(*(const int *)addr);
    case Py_T_UINT: return PyLong_FromUnsignedLong(*(const unsigned int *)addr);
    case Py_T_LONG: return PyLong_FromLong(*(const long *)addr);
    case Py_T_ULONG: return PyLong_FromUnsignedLong(*(const unsigned long *)addr);
    case Py_T_LONGLONG: return PyLong_FromLongLong(*(const long long *)addr);
    case Py_T_ULONGLONG: return PyLong_FromUnsignedLongLong(*(const unsigned long long *)addr);
    case Py_T_PYSSIZET: return PyLong_FromSsize_t(*(const Py_ssize_t *)addr);
    case Py_T_FLOAT: return PyFloat_FromDouble(*(const float *)addr);
    case Py_T_DOUBLE: return PyFloat_FromDouble(*(const double *)addr);
    case Py_T_STRING: {
        const char *s = *(const char *const *)addr;
        if (!s) Py_RETURN_NONE;
        return PyUnicode_FromString(s);
    }
    case Py_T_STRING_INPLACE: return PyUnicode_FromString(addr);
    case Py_T_CHAR: return PyUnicode_FromStringAndSize(addr, 1);
    case _Py_T_OBJECT: {
        PyObject *v = *(PyObject *const *)addr;
        return Py_NewRef(v ? v : Py_None);
    }
    case Py_T_OBJECT_EX: {
        PyObject *v = *(PyObject *const *)addr;
        if (!v) { PyErr_SetString(PyExc_AttributeError, m->name); return NULL; }
        return Py_NewRef(v);
    }
    default:
        PyErr_SetString(PyExc_SystemError, "bad member descriptor type");
        return NULL;
    }
}

static int member_set(PyObject *obj, PyMemberDef *m, PyObject *value)
{
    char *addr = (char *)obj + m->offset;
    if (m->flags & Py_READONLY) {
        PyErr_SetString(PyExc_AttributeError, "readonly attribute");
        return -1;
    }
    if (!value && m->type != Py_T_OBJECT_EX && m->type != _Py_T_OBJECT) {
        PyErr_SetString(PyExc_TypeError, "can't delete numeric/char attribute");
        return -1;
    }
    switch (m->type) {
    case Py_T_BOOL: *(char *)addr = (char)PyObject_IsTrue(value); break;
    case Py_T_BYTE: case Py_T_UBYTE: *(char *)addr = (char)PyLong_AsLong(value); break;
    case Py_T_SHORT: case Py_T_USHORT: *(short *)addr = (short)PyLong_AsLong(value); break;
    case Py_T_INT: *(int *)addr = (int)PyLong_AsLong(value); break;
    case Py_T_UINT: *(unsigned int *)addr = (unsigned int)PyLong_AsUnsignedLong(value); break;
    case Py_T_LONG: *(long *)addr = PyLong_AsLong(value); break;
    case Py_T_ULONG: *(unsigned long *)addr = PyLong_AsUnsignedLong(value); break;
    case Py_T_LONGLONG: *(long long *)addr = PyLong_AsLongLong(value); break;
    case Py_T_ULONGLONG: *(unsigned long long *)addr = PyLong_AsUnsignedLongLong(value); break;
    case Py_T_PYSSIZET: *(Py_ssize_t *)addr = PyLong_AsSsize_t(value); break;
    case Py_T_FLOAT: *(float *)addr = (float)PyFloat_AsDouble(value); break;
    case Py_T_DOUBLE: *(double *)addr = PyFloat_AsDouble(value); break;
    case _Py_T_OBJECT: case Py_T_OBJECT_EX: {
        PyObject *old = *(PyObject **)addr;
        *(PyObject **)addr = Py_XNewRef(value);
        Py_XDECREF(old);
        break;
    }
    default:
        PyErr_SetString(PyExc_SystemError, "bad member descriptor type");
        return -1;
    }
    return PyErr_Occurred() ? -1 : 0;
}

PyObject *PyMember_GetOne(const char *obj, PyMemberDef *m) { return member_get((PyObject *)obj, m); }
int PyMember_SetOne(char *obj, PyMemberDef *m, PyObject *v) { return member_set((PyObject *)obj, m, v); }

static PyObject *descr_get(PyObject *self, PyObject *obj, PyObject *type)
{
    egpy_descr *d = (egpy_descr *)self;
    switch (d->kind) {
    case 'm':
        if (!obj) return Py_NewRef(self);
        return PyCMethod_New(d->d.method, obj, NULL, d->owner);
    case 'c':
        return PyCMethod_New(d->d.method, type ? type : (PyObject *)Py_TYPE(obj), NULL, d->owner);
    case 's':
        return PyCMethod_New(d->d.method, NULL, NULL, d->owner);
    case 'M':
        if (!obj) return Py_NewRef(self);
        return member_get(obj, d->d.member);
    case 'g':
        if (!obj) return Py_NewRef(self);
        if (!d->d.getset->get) {
            PyErr_Format(PyExc_AttributeError, "attribute '%s' is not readable", d->d.getset->name);
            return NULL;
        }
        return d->d.getset->get(obj, d->d.getset->closure);
    }
    return NULL;
}

static int descr_set(PyObject *self, PyObject *obj, PyObject *value)
{
    egpy_descr *d = (egpy_descr *)self;
    if (d->kind == 'M') return member_set(obj, d->d.member, value);
    if (d->kind == 'g') {
        if (!d->d.getset->set) {
            PyErr_Format(PyExc_AttributeError, "attribute '%s' of '%s' objects is not writable",
                         d->d.getset->name, d->owner->tp_name);
            return -1;
        }
        return d->d.getset->set(obj, value, d->d.getset->closure);
    }
    PyErr_SetString(PyExc_AttributeError, "read-only attribute");
    return -1;
}

/* Calling an unbound method descriptor: the first argument is self. */
static PyObject *descr_call(PyObject *self, PyObject *args, PyObject *kwds)
{
    egpy_descr *d = (egpy_descr *)self;
    if (d->kind != 'm' || PyTuple_GET_SIZE(args) < 1) {
        PyErr_SetString(PyExc_TypeError, "descriptor needs an argument");
        return NULL;
    }
    PyObject *bound = PyCMethod_New(d->d.method, PyTuple_GET_ITEM(args, 0), NULL, d->owner);
    if (!bound) return NULL;
    PyObject *rest = PyTuple_GetSlice(args, 1, PyTuple_GET_SIZE(args));
    PyObject *result = rest ? PyObject_Call(bound, rest, kwds) : NULL;
    Py_XDECREF(rest);
    Py_DECREF(bound);
    return result;
}

static PyObject *descr_repr(PyObject *self)
{
    egpy_descr *d = (egpy_descr *)self;
    return PyUnicode_FromFormat("<%s '%U' of '%s' objects>",
                                d->kind == 'M' ? "member" : d->kind == 'g' ? "attribute" : "method",
                                d->name, d->owner->tp_name);
}

PyTypeObject PyMethodDescr_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "method_descriptor", .tp_basicsize = sizeof(egpy_descr),
    .tp_dealloc = descr_dealloc, .tp_repr = descr_repr, .tp_call = descr_call,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_descr_get = descr_get,
};
PyTypeObject PyMemberDescr_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "member_descriptor", .tp_basicsize = sizeof(egpy_descr),
    .tp_dealloc = descr_dealloc, .tp_repr = descr_repr,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_descr_get = descr_get, .tp_descr_set = descr_set,
};
PyTypeObject PyGetSetDescr_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "getset_descriptor", .tp_basicsize = sizeof(egpy_descr),
    .tp_dealloc = descr_dealloc, .tp_repr = descr_repr,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_descr_get = descr_get, .tp_descr_set = descr_set,
};
PyTypeObject PyClassMethodDescr_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "classmethod_descriptor", .tp_basicsize = sizeof(egpy_descr),
    .tp_dealloc = descr_dealloc, .tp_repr = descr_repr,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_descr_get = descr_get,
};

static PyObject *new_descr(PyTypeObject *descr_type, int kind, PyTypeObject *owner, const char *name)
{
    egpy_descr *d = (egpy_descr *)PyType_GenericAlloc(descr_type, 0);
    if (!d) return NULL;
    d->kind = kind;
    d->owner = owner;
    d->name = PyUnicode_FromString(name);
    return (PyObject *)d;
}

PyObject *PyDescr_NewMethod(PyTypeObject *type, PyMethodDef *m)
{
    egpy_descr *d = (egpy_descr *)new_descr(&PyMethodDescr_Type, 'm', type, m->ml_name);
    if (d) d->d.method = m;
    return (PyObject *)d;
}
PyObject *PyDescr_NewClassMethod(PyTypeObject *type, PyMethodDef *m)
{
    egpy_descr *d = (egpy_descr *)new_descr(&PyClassMethodDescr_Type, 'c', type, m->ml_name);
    if (d) d->d.method = m;
    return (PyObject *)d;
}
PyObject *PyDescr_NewMember(PyTypeObject *type, PyMemberDef *m)
{
    egpy_descr *d = (egpy_descr *)new_descr(&PyMemberDescr_Type, 'M', type, m->name);
    if (d) d->d.member = m;
    return (PyObject *)d;
}
PyObject *PyDescr_NewGetSet(PyTypeObject *type, PyGetSetDef *g)
{
    egpy_descr *d = (egpy_descr *)new_descr(&PyGetSetDescr_Type, 'g', type, g->name);
    if (d) d->d.getset = g;
    return (PyObject *)d;
}

/* Where an instance keeps its attribute dictionary, or NULL. */
static PyObject **instance_dict_pointer(PyObject *o)
{
    PyTypeObject *type = Py_TYPE(o);
    if (type->tp_flags & Py_TPFLAGS_MANAGED_DICT) return ((PyObject **)o) - 3;
    Py_ssize_t offset = type->tp_dictoffset;
    if (offset > 0) return (PyObject **)((char *)o + offset);
    if (offset < 0) {
        /* Counted from the end of a variable-size object. */
        Py_ssize_t size = Py_SIZE(o);
        if (size < 0) size = -size;
        size_t end = (size_t)type->tp_basicsize + (size_t)size * (size_t)type->tp_itemsize;
        end = (end + sizeof(void *) - 1) & ~(sizeof(void *) - 1);
        return (PyObject **)((char *)o + end + offset);
    }
    return NULL;
}

PyObject **_PyObject_GetDictPtr(PyObject *o) { return instance_dict_pointer(o); }

PyObject *PyObject_GenericGetDict(PyObject *o, void *context)
{
    (void)context;
    PyObject **slot = instance_dict_pointer(o);
    if (!slot) { PyErr_SetString(PyExc_AttributeError, "This object has no __dict__"); return NULL; }
    if (!*slot) { *slot = PyDict_New(); if (!*slot) return NULL; }
    return Py_NewRef(*slot);
}

int PyObject_GenericSetDict(PyObject *o, PyObject *value, void *context)
{
    (void)context;
    PyObject **slot = instance_dict_pointer(o);
    if (!slot || !value || !PyDict_Check(value)) {
        PyErr_SetString(PyExc_TypeError, "__dict__ must be set to a dictionary");
        return -1;
    }
    Py_XSETREF(*slot, Py_NewRef(value));
    return 0;
}

PyObject *PyObject_GenericGetAttr(PyObject *o, PyObject *name)
{
    PyTypeObject *type = Py_TYPE(o);
    if (!type->tp_dict && PyType_Ready(type) < 0) return NULL;
    PyObject *attr = egpy_type_lookup(type, name);
    descrgetfunc get = NULL;
    if (attr) {
        get = Py_TYPE(attr)->tp_descr_get;
        if (get && Py_TYPE(attr)->tp_descr_set) return get(attr, o, (PyObject *)type);
    }
    PyObject **slot = instance_dict_pointer(o);
    if (slot && *slot) {
        PyObject *v = PyDict_GetItemWithError(*slot, name);
        if (v) return Py_NewRef(v);
        if (PyErr_Occurred()) return NULL;
    }
    if (get) return get(attr, o, (PyObject *)type);
    if (attr) return Py_NewRef(attr);
    PyErr_Format(PyExc_AttributeError, "'%s' object has no attribute '%U'", type->tp_name, name);
    return NULL;
}

int PyObject_GenericSetAttr(PyObject *o, PyObject *name, PyObject *value)
{
    PyTypeObject *type = Py_TYPE(o);
    if (!type->tp_dict && PyType_Ready(type) < 0) return -1;
    PyObject *attr = egpy_type_lookup(type, name);
    if (attr && Py_TYPE(attr)->tp_descr_set) return Py_TYPE(attr)->tp_descr_set(attr, o, value);
    PyObject **slot = instance_dict_pointer(o);
    if (slot) {
        if (!*slot) { *slot = PyDict_New(); if (!*slot) return -1; }
        if (value) return PyDict_SetItem(*slot, name, value);
        if (PyDict_DelItem(*slot, name) < 0) {
            PyErr_Clear();
            PyErr_Format(PyExc_AttributeError, "'%s' object has no attribute '%U'", type->tp_name, name);
            return -1;
        }
        return 0;
    }
    PyErr_Format(PyExc_AttributeError, "'%s' object has no attribute '%U'", type->tp_name, name);
    return -1;
}

/* type objects */

static PyObject *type_call(PyObject *self, PyObject *args, PyObject *kwds)
{
    PyTypeObject *type = (PyTypeObject *)self;
    if (type == &PyType_Type && PyTuple_GET_SIZE(args) == 1 && !kwds)
        return Py_NewRef((PyObject *)Py_TYPE(PyTuple_GET_ITEM(args, 0)));
    if (!type->tp_new) {
        PyErr_Format(PyExc_TypeError, "cannot create '%s' instances", type->tp_name);
        return NULL;
    }
    PyObject *o = type->tp_new(type, args, kwds);
    if (!o) return NULL;
    if (!PyType_IsSubtype(Py_TYPE(o), type)) return o;
    if (Py_TYPE(o)->tp_init && Py_TYPE(o)->tp_init(o, args, kwds) < 0) { Py_DECREF(o); return NULL; }
    return o;
}

static PyObject *type_getattro(PyObject *self, PyObject *name)
{
    PyTypeObject *type = (PyTypeObject *)self;
    if (!type->tp_dict && PyType_Ready(type) < 0) return NULL;
    PyObject *attr = egpy_type_lookup(type, name);
    if (attr) {
        descrgetfunc get = Py_TYPE(attr)->tp_descr_get;
        if (get) return get(attr, NULL, self);
        return Py_NewRef(attr);
    }
    const char *text = PyUnicode_AsUTF8(name);
    if (text) {
        if (!strcmp(text, "__name__")) {
            const char *dot = strrchr(type->tp_name, '.');
            return PyUnicode_FromString(dot ? dot + 1 : type->tp_name);
        }
        if (!strcmp(text, "__qualname__")) {
            if (type->tp_flags & Py_TPFLAGS_HEAPTYPE) return Py_NewRef(((PyHeapTypeObject *)type)->ht_qualname);
            const char *dot = strrchr(type->tp_name, '.');
            return PyUnicode_FromString(dot ? dot + 1 : type->tp_name);
        }
        if (!strcmp(text, "__module__")) {
            const char *dot = strrchr(type->tp_name, '.');
            if (!dot) return PyUnicode_FromString("builtins");
            return PyUnicode_FromStringAndSize(type->tp_name, dot - type->tp_name);
        }
        if (!strcmp(text, "__mro__")) return Py_NewRef(type->tp_mro);
        if (!strcmp(text, "__bases__")) return Py_NewRef(type->tp_bases);
        if (!strcmp(text, "__base__")) return Py_NewRef(type->tp_base ? (PyObject *)type->tp_base : Py_None);
        if (!strcmp(text, "__dict__")) return Py_NewRef(type->tp_dict);
        if (!strcmp(text, "__doc__")) return type->tp_doc ? PyUnicode_FromString(type->tp_doc) : Py_NewRef(Py_None);
        if (!strcmp(text, "__basicsize__")) return PyLong_FromSsize_t(type->tp_basicsize);
        if (!strcmp(text, "__itemsize__")) return PyLong_FromSsize_t(type->tp_itemsize);
        if (!strcmp(text, "__flags__")) return PyLong_FromUnsignedLong(type->tp_flags);
    }
    /* Attributes of the metatype, bound to the type. */
    attr = egpy_type_lookup(Py_TYPE(self), name);
    if (attr) {
        descrgetfunc get = Py_TYPE(attr)->tp_descr_get;
        if (get) return get(attr, self, (PyObject *)Py_TYPE(self));
        return Py_NewRef(attr);
    }
    PyErr_Format(PyExc_AttributeError, "type object '%s' has no attribute '%U'", type->tp_name, name);
    return NULL;
}

static int type_setattro(PyObject *self, PyObject *name, PyObject *value)
{
    PyTypeObject *type = (PyTypeObject *)self;
    if (!(type->tp_flags & Py_TPFLAGS_HEAPTYPE)) {
        PyErr_Format(PyExc_TypeError, "cannot set attributes of immutable type '%s'", type->tp_name);
        return -1;
    }
    if (value) return PyDict_SetItem(type->tp_dict, name, value);
    return PyDict_DelItem(type->tp_dict, name);
}

static PyObject *type_repr(PyObject *self)
{
    return PyUnicode_FromFormat("<class '%s'>", ((PyTypeObject *)self)->tp_name);
}

static void type_dealloc(PyObject *self)
{
    PyTypeObject *type = (PyTypeObject *)self;
    if (!(type->tp_flags & Py_TPFLAGS_HEAPTYPE)) return;
    PyHeapTypeObject *heap = (PyHeapTypeObject *)type;
    Py_XDECREF(type->tp_dict);
    Py_XDECREF(type->tp_bases);
    Py_XDECREF(type->tp_mro);
    Py_XDECREF(heap->ht_name);
    Py_XDECREF(heap->ht_qualname);
    Py_XDECREF(heap->ht_module);
    free(heap->_ht_tpname);
    object_free(self);
}

PyTypeObject PyType_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "type", .tp_basicsize = sizeof(PyHeapTypeObject), .tp_itemsize = sizeof(PyMemberDef),
    .tp_dealloc = type_dealloc, .tp_repr = type_repr, .tp_hash = object_hash, .tp_call = type_call,
    .tp_getattro = type_getattro, .tp_setattro = type_setattro,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_TYPE_SUBCLASS,
    .tp_richcompare = object_richcompare, .tp_alloc = PyType_GenericAlloc, .tp_free = object_free,
};

/* Inherit what a type leaves unset from its base, as PyType_Ready does. */
#define INHERIT(field) if (!type->field) type->field = base->field
#define INHERIT_SUB(table, field) \
    if (type->table && base->table && !type->table->field) type->table->field = base->table->field

static void inherit_slots(PyTypeObject *type, PyTypeObject *base)
{
    INHERIT(tp_as_async); INHERIT(tp_as_number); INHERIT(tp_as_sequence);
    INHERIT(tp_as_mapping); INHERIT(tp_as_buffer);
    if (type->tp_as_number && base->tp_as_number && type->tp_as_number != base->tp_as_number) {
        INHERIT_SUB(tp_as_number, nb_add); INHERIT_SUB(tp_as_number, nb_subtract);
        INHERIT_SUB(tp_as_number, nb_multiply); INHERIT_SUB(tp_as_number, nb_remainder);
        INHERIT_SUB(tp_as_number, nb_divmod); INHERIT_SUB(tp_as_number, nb_power);
        INHERIT_SUB(tp_as_number, nb_negative); INHERIT_SUB(tp_as_number, nb_positive);
        INHERIT_SUB(tp_as_number, nb_absolute); INHERIT_SUB(tp_as_number, nb_bool);
        INHERIT_SUB(tp_as_number, nb_invert); INHERIT_SUB(tp_as_number, nb_lshift);
        INHERIT_SUB(tp_as_number, nb_rshift); INHERIT_SUB(tp_as_number, nb_and);
        INHERIT_SUB(tp_as_number, nb_xor); INHERIT_SUB(tp_as_number, nb_or);
        INHERIT_SUB(tp_as_number, nb_int); INHERIT_SUB(tp_as_number, nb_float);
        INHERIT_SUB(tp_as_number, nb_inplace_add); INHERIT_SUB(tp_as_number, nb_inplace_subtract);
        INHERIT_SUB(tp_as_number, nb_inplace_multiply); INHERIT_SUB(tp_as_number, nb_inplace_remainder);
        INHERIT_SUB(tp_as_number, nb_inplace_power); INHERIT_SUB(tp_as_number, nb_inplace_lshift);
        INHERIT_SUB(tp_as_number, nb_inplace_rshift); INHERIT_SUB(tp_as_number, nb_inplace_and);
        INHERIT_SUB(tp_as_number, nb_inplace_xor); INHERIT_SUB(tp_as_number, nb_inplace_or);
        INHERIT_SUB(tp_as_number, nb_floor_divide); INHERIT_SUB(tp_as_number, nb_true_divide);
        INHERIT_SUB(tp_as_number, nb_inplace_floor_divide); INHERIT_SUB(tp_as_number, nb_inplace_true_divide);
        INHERIT_SUB(tp_as_number, nb_index); INHERIT_SUB(tp_as_number, nb_matrix_multiply);
        INHERIT_SUB(tp_as_number, nb_inplace_matrix_multiply);
    }
    if (type->tp_as_sequence && base->tp_as_sequence && type->tp_as_sequence != base->tp_as_sequence) {
        INHERIT_SUB(tp_as_sequence, sq_length); INHERIT_SUB(tp_as_sequence, sq_concat);
        INHERIT_SUB(tp_as_sequence, sq_repeat); INHERIT_SUB(tp_as_sequence, sq_item);
        INHERIT_SUB(tp_as_sequence, sq_ass_item); INHERIT_SUB(tp_as_sequence, sq_contains);
        INHERIT_SUB(tp_as_sequence, sq_inplace_concat); INHERIT_SUB(tp_as_sequence, sq_inplace_repeat);
    }
    if (type->tp_as_mapping && base->tp_as_mapping && type->tp_as_mapping != base->tp_as_mapping) {
        INHERIT_SUB(tp_as_mapping, mp_length); INHERIT_SUB(tp_as_mapping, mp_subscript);
        INHERIT_SUB(tp_as_mapping, mp_ass_subscript);
    }
    if (type->tp_as_buffer && base->tp_as_buffer && type->tp_as_buffer != base->tp_as_buffer) {
        INHERIT_SUB(tp_as_buffer, bf_getbuffer); INHERIT_SUB(tp_as_buffer, bf_releasebuffer);
    }
    INHERIT(tp_dealloc); INHERIT(tp_repr); INHERIT(tp_call); INHERIT(tp_str);
    INHERIT(tp_iter); INHERIT(tp_iternext); INHERIT(tp_descr_get); INHERIT(tp_descr_set);
    INHERIT(tp_init); INHERIT(tp_alloc); INHERIT(tp_free); INHERIT(tp_finalize);
    INHERIT(tp_traverse); INHERIT(tp_clear); INHERIT(tp_vectorcall_offset);
    if (!type->tp_getattro && !type->tp_getattr) { type->tp_getattro = base->tp_getattro; type->tp_getattr = base->tp_getattr; }
    if (!type->tp_setattro && !type->tp_setattr) { type->tp_setattro = base->tp_setattro; type->tp_setattr = base->tp_setattr; }
    if (!type->tp_richcompare && !type->tp_hash) { type->tp_richcompare = base->tp_richcompare; type->tp_hash = base->tp_hash; }
    if (!type->tp_new && !(type->tp_flags & Py_TPFLAGS_DISALLOW_INSTANTIATION)
        && (base != &PyBaseObject_Type || (type->tp_flags & Py_TPFLAGS_HEAPTYPE)))
        type->tp_new = base->tp_new;
    if (!type->tp_dictoffset) type->tp_dictoffset = base->tp_dictoffset;
    if (!type->tp_weaklistoffset) type->tp_weaklistoffset = base->tp_weaklistoffset;
    if (type->tp_basicsize < base->tp_basicsize) type->tp_basicsize = base->tp_basicsize;
    if (!type->tp_itemsize) type->tp_itemsize = base->tp_itemsize;
    type->tp_flags |= base->tp_flags & (Py_TPFLAGS_LONG_SUBCLASS | Py_TPFLAGS_LIST_SUBCLASS
        | Py_TPFLAGS_TUPLE_SUBCLASS | Py_TPFLAGS_BYTES_SUBCLASS | Py_TPFLAGS_UNICODE_SUBCLASS
        | Py_TPFLAGS_DICT_SUBCLASS | Py_TPFLAGS_BASE_EXC_SUBCLASS | Py_TPFLAGS_TYPE_SUBCLASS
        | Py_TPFLAGS_MANAGED_DICT | Py_TPFLAGS_MANAGED_WEAKREF);
    if ((base->tp_flags & Py_TPFLAGS_HAVE_GC) && !(type->tp_flags & Py_TPFLAGS_HAVE_GC)
        && !type->tp_traverse && !type->tp_clear)
        type->tp_flags |= Py_TPFLAGS_HAVE_GC;
}

static int add_to_dict(PyObject *dict, const char *name, PyObject *value)
{
    if (!value) return -1;
    int r = 0;
    PyObject *key = PyUnicode_FromString(name);
    if (!key) r = -1;
    else if (!PyDict_Contains(dict, key)) r = PyDict_SetItem(dict, key, value);
    Py_XDECREF(key);
    Py_DECREF(value);
    return r;
}

int PyType_Ready(PyTypeObject *type)
{
    if (type->tp_flags & Py_TPFLAGS_READY) return 0;
    type->tp_flags |= Py_TPFLAGS_READYING;
    if (!Py_TYPE(type)) Py_SET_TYPE(type, &PyType_Type);
    if (!type->tp_base && type != &PyBaseObject_Type) type->tp_base = &PyBaseObject_Type;
    PyTypeObject *base = type->tp_base;
    if (base && PyType_Ready(base) < 0) return -1;
    if (!type->tp_bases) {
        type->tp_bases = base ? PyTuple_Pack(1, (PyObject *)base) : PyTuple_New(0);
        if (!type->tp_bases) return -1;
    }
    /* Linear: the type, then each base's order with duplicates dropped. */
    if (!type->tp_mro) {
        PyObject *order = PyList_New(0);
        if (!order || PyList_Append(order, (PyObject *)type) < 0) return -1;
        Py_ssize_t nbases = PyTuple_GET_SIZE(type->tp_bases);
        for (Py_ssize_t b = 0; b < nbases; b++) {
            PyTypeObject *each = (PyTypeObject *)PyTuple_GET_ITEM(type->tp_bases, b);
            if (PyType_Ready(each) < 0) return -1;
            Py_ssize_t n = PyTuple_GET_SIZE(each->tp_mro);
            for (Py_ssize_t i = 0; i < n; i++) {
                PyObject *c = PyTuple_GET_ITEM(each->tp_mro, i);
                if (c == (PyObject *)&PyBaseObject_Type) continue;
                int seen = 0;
                for (Py_ssize_t k = 0; k < PyList_GET_SIZE(order); k++)
                    if (PyList_GET_ITEM(order, k) == c) seen = 1;
                if (!seen && PyList_Append(order, c) < 0) return -1;
            }
        }
        if (type != &PyBaseObject_Type && PyList_Append(order, (PyObject *)&PyBaseObject_Type) < 0) return -1;
        type->tp_mro = PyList_AsTuple(order);
        Py_DECREF(order);
        if (!type->tp_mro) return -1;
    }
    if (!type->tp_dict) { type->tp_dict = PyDict_New(); if (!type->tp_dict) return -1; }
    if (base) {
        Py_ssize_t n = PyTuple_GET_SIZE(type->tp_mro);
        for (Py_ssize_t i = 1; i < n; i++)
            inherit_slots(type, (PyTypeObject *)PyTuple_GET_ITEM(type->tp_mro, i));
    }
    if (!type->tp_alloc) type->tp_alloc = PyType_GenericAlloc;
    if (!type->tp_free) type->tp_free = object_free;
    if (!type->tp_dealloc) type->tp_dealloc = object_dealloc;
    if (!type->tp_hash && !type->tp_richcompare) { type->tp_hash = object_hash; type->tp_richcompare = object_richcompare; }
    if (!type->tp_getattro && !type->tp_getattr) type->tp_getattro = PyObject_GenericGetAttr;
    if (!type->tp_setattro && !type->tp_setattr) type->tp_setattro = PyObject_GenericSetAttr;
    if (type->tp_methods)
        for (PyMethodDef *m = type->tp_methods; m->ml_name; m++) {
            PyObject *d = (m->ml_flags & METH_CLASS) ? PyDescr_NewClassMethod(type, m)
                : (m->ml_flags & METH_STATIC) ? PyCMethod_New(m, NULL, NULL, NULL)
                : PyDescr_NewMethod(type, m);
            if (add_to_dict(type->tp_dict, m->ml_name, d) < 0) return -1;
        }
    if (type->tp_members)
        for (PyMemberDef *m = type->tp_members; m->name; m++) {
            if (!strcmp(m->name, "__dictoffset__")) { type->tp_dictoffset = m->offset; continue; }
            if (!strcmp(m->name, "__weaklistoffset__")) { type->tp_weaklistoffset = m->offset; continue; }
            if (!strcmp(m->name, "__vectorcalloffset__")) { type->tp_vectorcall_offset = m->offset; continue; }
            if (add_to_dict(type->tp_dict, m->name, PyDescr_NewMember(type, m)) < 0) return -1;
        }
    if (type->tp_getset)
        for (PyGetSetDef *g = type->tp_getset; g->name; g++)
            if (add_to_dict(type->tp_dict, g->name, PyDescr_NewGetSet(type, g)) < 0) return -1;
    type->tp_flags = (type->tp_flags & ~Py_TPFLAGS_READYING) | Py_TPFLAGS_READY;
    return 0;
}

static void heap_instance_dealloc(PyObject *o)
{
    PyTypeObject *type = Py_TYPE(o);
    PyObject **slot = instance_dict_pointer(o);
    if (slot) Py_CLEAR(*slot);
    type->tp_free(o);
    Py_DECREF(type);
}

PyObject *PyType_FromMetaclass(PyTypeObject *meta, PyObject *module, PyType_Spec *spec, PyObject *bases)
{
    if (!meta) meta = &PyType_Type;
    Py_ssize_t nmembers = 0;
    for (PyType_Slot *s = spec->slots; s->slot; s++)
        if (s->slot == Py_tp_members)
            for (PyMemberDef *m = s->pfunc; m->name; m++) nmembers++;
    PyHeapTypeObject *heap = (PyHeapTypeObject *)PyType_GenericAlloc(meta, nmembers + 1);
    if (!heap) return NULL;
    PyTypeObject *type = &heap->ht_type;
    const char *dot = strrchr(spec->name, '.');
    const char *shortname = dot ? dot + 1 : spec->name;
    heap->_ht_tpname = strdup(spec->name);
    type->tp_name = heap->_ht_tpname;
    heap->ht_name = PyUnicode_FromString(shortname);
    heap->ht_qualname = PyUnicode_FromString(shortname);
    heap->ht_module = Py_XNewRef(module);
    type->tp_basicsize = spec->basicsize;
    type->tp_itemsize = spec->itemsize;
    type->tp_flags = spec->flags | Py_TPFLAGS_HEAPTYPE;
    type->tp_as_async = &heap->as_async;
    type->tp_as_number = &heap->as_number;
    type->tp_as_sequence = &heap->as_sequence;
    type->tp_as_mapping = &heap->as_mapping;
    type->tp_as_buffer = &heap->as_buffer;
    if (bases && PyTuple_Check(bases)) {
        if (PyTuple_GET_SIZE(bases)) type->tp_base = (PyTypeObject *)PyTuple_GET_ITEM(bases, 0);
        type->tp_bases = Py_NewRef(bases);
    } else if (bases) {
        type->tp_base = (PyTypeObject *)bases;
    }
    for (PyType_Slot *s = spec->slots; s->slot; s++) {
        void *p = s->pfunc;
        switch (s->slot) {
#define SLOT(id, field) case id: type->field = p; break;
#define SUB(id, table, field) case id: heap->table.field = p; break;
        SUB(Py_bf_getbuffer, as_buffer, bf_getbuffer) SUB(Py_bf_releasebuffer, as_buffer, bf_releasebuffer)
        SUB(Py_mp_ass_subscript, as_mapping, mp_ass_subscript) SUB(Py_mp_length, as_mapping, mp_length)
        SUB(Py_mp_subscript, as_mapping, mp_subscript)
        SUB(Py_nb_absolute, as_number, nb_absolute) SUB(Py_nb_add, as_number, nb_add)
        SUB(Py_nb_and, as_number, nb_and) SUB(Py_nb_bool, as_number, nb_bool)
        SUB(Py_nb_divmod, as_number, nb_divmod) SUB(Py_nb_float, as_number, nb_float)
        SUB(Py_nb_floor_divide, as_number, nb_floor_divide) SUB(Py_nb_index, as_number, nb_index)
        SUB(Py_nb_inplace_add, as_number, nb_inplace_add) SUB(Py_nb_inplace_and, as_number, nb_inplace_and)
        SUB(Py_nb_inplace_floor_divide, as_number, nb_inplace_floor_divide)
        SUB(Py_nb_inplace_lshift, as_number, nb_inplace_lshift)
        SUB(Py_nb_inplace_multiply, as_number, nb_inplace_multiply)
        SUB(Py_nb_inplace_or, as_number, nb_inplace_or) SUB(Py_nb_inplace_power, as_number, nb_inplace_power)
        SUB(Py_nb_inplace_remainder, as_number, nb_inplace_remainder)
        SUB(Py_nb_inplace_rshift, as_number, nb_inplace_rshift)
        SUB(Py_nb_inplace_subtract, as_number, nb_inplace_subtract)
        SUB(Py_nb_inplace_true_divide, as_number, nb_inplace_true_divide)
        SUB(Py_nb_inplace_xor, as_number, nb_inplace_xor) SUB(Py_nb_int, as_number, nb_int)
        SUB(Py_nb_invert, as_number, nb_invert) SUB(Py_nb_lshift, as_number, nb_lshift)
        SUB(Py_nb_multiply, as_number, nb_multiply) SUB(Py_nb_negative, as_number, nb_negative)
        SUB(Py_nb_or, as_number, nb_or) SUB(Py_nb_positive, as_number, nb_positive)
        SUB(Py_nb_power, as_number, nb_power) SUB(Py_nb_remainder, as_number, nb_remainder)
        SUB(Py_nb_rshift, as_number, nb_rshift) SUB(Py_nb_subtract, as_number, nb_subtract)
        SUB(Py_nb_true_divide, as_number, nb_true_divide) SUB(Py_nb_xor, as_number, nb_xor)
        SUB(Py_nb_matrix_multiply, as_number, nb_matrix_multiply)
        SUB(Py_nb_inplace_matrix_multiply, as_number, nb_inplace_matrix_multiply)
        SUB(Py_sq_ass_item, as_sequence, sq_ass_item) SUB(Py_sq_concat, as_sequence, sq_concat)
        SUB(Py_sq_contains, as_sequence, sq_contains) SUB(Py_sq_inplace_concat, as_sequence, sq_inplace_concat)
        SUB(Py_sq_inplace_repeat, as_sequence, sq_inplace_repeat) SUB(Py_sq_item, as_sequence, sq_item)
        SUB(Py_sq_length, as_sequence, sq_length) SUB(Py_sq_repeat, as_sequence, sq_repeat)
        SUB(Py_am_await, as_async, am_await) SUB(Py_am_aiter, as_async, am_aiter)
        SUB(Py_am_anext, as_async, am_anext) SUB(Py_am_send, as_async, am_send)
        SLOT(Py_tp_alloc, tp_alloc) SLOT(Py_tp_call, tp_call) SLOT(Py_tp_clear, tp_clear)
        SLOT(Py_tp_dealloc, tp_dealloc) SLOT(Py_tp_del, tp_del) SLOT(Py_tp_descr_get, tp_descr_get)
        SLOT(Py_tp_descr_set, tp_descr_set) SLOT(Py_tp_getattr, tp_getattr)
        SLOT(Py_tp_getattro, tp_getattro) SLOT(Py_tp_hash, tp_hash) SLOT(Py_tp_init, tp_init)
        SLOT(Py_tp_is_gc, tp_is_gc) SLOT(Py_tp_iter, tp_iter) SLOT(Py_tp_iternext, tp_iternext)
        SLOT(Py_tp_methods, tp_methods) SLOT(Py_tp_new, tp_new) SLOT(Py_tp_repr, tp_repr)
        SLOT(Py_tp_richcompare, tp_richcompare) SLOT(Py_tp_setattr, tp_setattr)
        SLOT(Py_tp_setattro, tp_setattro) SLOT(Py_tp_str, tp_str) SLOT(Py_tp_traverse, tp_traverse)
        SLOT(Py_tp_getset, tp_getset) SLOT(Py_tp_free, tp_free) SLOT(Py_tp_finalize, tp_finalize)
        SLOT(Py_tp_vectorcall, tp_vectorcall)
#undef SLOT
#undef SUB
        case Py_tp_doc: type->tp_doc = p ? strdup(p) : NULL; break;
        case Py_tp_base: type->tp_base = p; break;
        case Py_tp_bases: type->tp_bases = Py_NewRef((PyObject *)p); type->tp_base = (PyTypeObject *)PyTuple_GET_ITEM((PyObject *)p, 0); break;
        case Py_tp_token: heap->ht_token = p ? p : spec; break;
        case Py_tp_members: {
            /* Copied after the type: the table must outlive the spec. */
            PyMemberDef *copy = (PyMemberDef *)((char *)heap + Py_TYPE(heap)->tp_basicsize);
            memcpy(copy, p, sizeof(PyMemberDef) * (size_t)(nmembers + 1));
            type->tp_members = copy;
            break;
        }
        default:
            PyErr_Format(PyExc_RuntimeError, "unsupported type slot %d in '%s'", s->slot, spec->name);
            Py_DECREF(heap);
            return NULL;
        }
    }
    if (!type->tp_dealloc) type->tp_dealloc = heap_instance_dealloc;
    if (PyType_Ready(type) < 0) { Py_DECREF(heap); return NULL; }
    if (dot) {
        PyObject *modname = PyUnicode_FromStringAndSize(spec->name, dot - spec->name);
        PyDict_SetItemString(type->tp_dict, "__module__", modname);
        Py_XDECREF(modname);
    }
    return (PyObject *)type;
}

PyObject *PyType_FromModuleAndSpec(PyObject *module, PyType_Spec *spec, PyObject *bases)
{
    return PyType_FromMetaclass(NULL, module, spec, bases);
}
PyObject *PyType_FromSpecWithBases(PyType_Spec *spec, PyObject *bases) { return PyType_FromMetaclass(NULL, NULL, spec, bases); }
PyObject *PyType_FromSpec(PyType_Spec *spec) { return PyType_FromMetaclass(NULL, NULL, spec, NULL); }

PyObject *PyType_GetModule(PyTypeObject *type)
{
    if (!(type->tp_flags & Py_TPFLAGS_HEAPTYPE) || !((PyHeapTypeObject *)type)->ht_module) {
        PyErr_Format(PyExc_TypeError, "PyType_GetModule: Type '%s' has no associated module", type->tp_name);
        return NULL;
    }
    return ((PyHeapTypeObject *)type)->ht_module;
}

void *PyType_GetModuleState(PyTypeObject *type)
{
    PyObject *m = PyType_GetModule(type);
    return m ? PyModule_GetState(m) : NULL;
}

PyObject *PyType_GetModuleByDef(PyTypeObject *type, PyModuleDef *def)
{
    PyObject *mro = type->tp_mro;
    for (Py_ssize_t i = 0; i < PyTuple_GET_SIZE(mro); i++) {
        PyTypeObject *t = (PyTypeObject *)PyTuple_GET_ITEM(mro, i);
        if ((t->tp_flags & Py_TPFLAGS_HEAPTYPE) && ((PyHeapTypeObject *)t)->ht_module
            && PyModule_GetDef(((PyHeapTypeObject *)t)->ht_module) == def)
            return ((PyHeapTypeObject *)t)->ht_module;
    }
    PyErr_Format(PyExc_TypeError, "PyType_GetModuleByDef: No superclass of '%s' has the given module", type->tp_name);
    return NULL;
}

void *PyType_GetSlot(PyTypeObject *type, int slot)
{
    switch (slot) {
    case Py_tp_alloc: return type->tp_alloc;
    case Py_tp_free: return type->tp_free;
    case Py_tp_new: return type->tp_new;
    case Py_tp_init: return type->tp_init;
    case Py_tp_dealloc: return type->tp_dealloc;
    case Py_tp_base: return type->tp_base;
    case Py_tp_call: return type->tp_call;
    case Py_tp_repr: return type->tp_repr;
    case Py_tp_str: return type->tp_str;
    case Py_tp_hash: return type->tp_hash;
    case Py_tp_getattro: return type->tp_getattro;
    case Py_tp_setattro: return type->tp_setattro;
    case Py_tp_iter: return type->tp_iter;
    case Py_tp_iternext: return type->tp_iternext;
    case Py_tp_traverse: return type->tp_traverse;
    case Py_tp_clear: return type->tp_clear;
    case Py_tp_finalize: return type->tp_finalize;
    case Py_tp_richcompare: return type->tp_richcompare;
    case Py_tp_descr_get: return type->tp_descr_get;
    case Py_tp_descr_set: return type->tp_descr_set;
    default: return NULL;
    }
}

PyObject *PyType_GetName(PyTypeObject *type)
{
    const char *dot = strrchr(type->tp_name, '.');
    return PyUnicode_FromString(dot ? dot + 1 : type->tp_name);
}
PyObject *PyType_GetQualName(PyTypeObject *type) { return PyType_GetName(type); }
PyObject *PyType_GetFullyQualifiedName(PyTypeObject *type) { return PyUnicode_FromString(type->tp_name); }
const char *_PyType_Name(PyTypeObject *type)
{
    const char *dot = strrchr(type->tp_name, '.');
    return dot ? dot + 1 : type->tp_name;
}
void PyType_Modified(PyTypeObject *type) { (void)type; }
PyObject *PyType_GenericNew(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    (void)args; (void)kwds;
    return type->tp_alloc(type, 0);
}

/* ---- None, NotImplemented, Ellipsis ------------------------------- */

static void immortal_dealloc(PyObject *o) { o->ob_refcnt = _Py_IMMORTAL_INITIAL_REFCNT; }
static PyObject *none_repr(PyObject *o) { (void)o; return PyUnicode_FromString("None"); }
static PyObject *notimplemented_repr(PyObject *o) { (void)o; return PyUnicode_FromString("NotImplemented"); }
static PyObject *ellipsis_repr(PyObject *o) { (void)o; return PyUnicode_FromString("Ellipsis"); }
static int none_bool(PyObject *o) { (void)o; return 0; }
static PyNumberMethods none_as_number = { .nb_bool = none_bool };

PyTypeObject _PyNone_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "NoneType", .tp_basicsize = sizeof(PyObject), .tp_dealloc = immortal_dealloc,
    .tp_repr = none_repr, .tp_as_number = &none_as_number, .tp_flags = Py_TPFLAGS_DEFAULT,
};
PyTypeObject _PyNotImplemented_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "NotImplementedType", .tp_basicsize = sizeof(PyObject), .tp_dealloc = immortal_dealloc,
    .tp_repr = notimplemented_repr, .tp_flags = Py_TPFLAGS_DEFAULT,
};
PyTypeObject PyEllipsis_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "ellipsis", .tp_basicsize = sizeof(PyObject), .tp_dealloc = immortal_dealloc,
    .tp_repr = ellipsis_repr, .tp_flags = Py_TPFLAGS_DEFAULT,
};
PyObject _Py_NoneStruct = { { _Py_STATIC_IMMORTAL_INITIAL_REFCNT }, &_PyNone_Type };
PyObject _Py_NotImplementedStruct = { { _Py_STATIC_IMMORTAL_INITIAL_REFCNT }, &_PyNotImplemented_Type };
PyObject _Py_EllipsisObject = { { _Py_STATIC_IMMORTAL_INITIAL_REFCNT }, &PyEllipsis_Type };

/* ---- int and bool ------------------------------------------------- */

#define DIGIT_BITS PyLong_SHIFT
#define DIGIT_MASK ((digit)PyLong_MASK)
#define TAG_SIGN(v) ((v)->long_value.lv_tag & 3)          /* 0 positive, 1 zero, 2 negative */
#define TAG_NDIGITS(v) ((Py_ssize_t)((v)->long_value.lv_tag >> 3))

static PyLongObject *long_alloc(PyTypeObject *type, Py_ssize_t ndigits)
{
    size_t size = offsetof(PyLongObject, long_value.ob_digit) + sizeof(digit) * (size_t)(ndigits ? ndigits : 1);
    PyLongObject *v = calloc(1, size);
    if (!v) return (PyLongObject *)PyErr_NoMemory();
    Py_SET_TYPE(v, type);
    ((PyObject *)v)->ob_refcnt = 1;
    egpy_live_objects++;
    return v;
}

static void long_dealloc(PyObject *o) { egpy_live_objects--; free(o); }

static PyObject *long_from_magnitude(unsigned long long magnitude, int negative)
{
    digit digits[4];
    Py_ssize_t n = 0;
    while (magnitude) { digits[n++] = (digit)(magnitude & DIGIT_MASK); magnitude >>= DIGIT_BITS; }
    PyLongObject *v = long_alloc(&PyLong_Type, n);
    if (!v) return NULL;
    for (Py_ssize_t i = 0; i < n; i++) v->long_value.ob_digit[i] = digits[i];
    v->long_value.lv_tag = ((uintptr_t)n << 3) | (n == 0 ? 1 : negative ? 2 : 0);
    return (PyObject *)v;
}

PyObject *PyLong_FromLongLong(long long x)
{
    return x < 0 ? long_from_magnitude(0ULL - (unsigned long long)x, 1) : long_from_magnitude((unsigned long long)x, 0);
}
PyObject *PyLong_FromUnsignedLongLong(unsigned long long x) { return long_from_magnitude(x, 0); }
PyObject *PyLong_FromLong(long x) { return PyLong_FromLongLong(x); }
PyObject *PyLong_FromUnsignedLong(unsigned long x) { return long_from_magnitude(x, 0); }
PyObject *PyLong_FromSsize_t(Py_ssize_t x) { return PyLong_FromLongLong(x); }
PyObject *PyLong_FromSize_t(size_t x) { return long_from_magnitude(x, 0); }
PyObject *PyLong_FromVoidPtr(void *p) { return long_from_magnitude((uintptr_t)p, 0); }
PyObject *PyLong_FromInt32(int32_t x) { return PyLong_FromLongLong(x); }
PyObject *PyLong_FromUInt32(uint32_t x) { return long_from_magnitude(x, 0); }
PyObject *PyLong_FromInt64(int64_t x) { return PyLong_FromLongLong(x); }
PyObject *PyLong_FromUInt64(uint64_t x) { return long_from_magnitude(x, 0); }
PyObject *PyLong_FromDouble(double x)
{
    if (x > -9.2e18 && x < 9.2e18) return PyLong_FromLongLong((long long)x);
    PyObject *f = PyFloat_FromDouble(x);
    PyObject *r = f ? egpy_up_value(OP_UNARY, U_INT, f, NULL, NULL) : NULL;
    Py_XDECREF(f);
    return r;
}

PyObject *PyBool_FromLong(long x) { return Py_NewRef(x ? Py_True : Py_False); }

/* Hexadecimal text, with an optional sign, to an int of any size. */
PyObject *egpy_long_from_hex(const char *text, size_t n)
{
    int negative = 0;
    if (n && text[0] == '-') { negative = 1; text++; n--; }
    Py_ssize_t ndigits = (Py_ssize_t)((n * 4 + DIGIT_BITS - 1) / DIGIT_BITS);
    PyLongObject *v = long_alloc(&PyLong_Type, ndigits);
    if (!v) return NULL;
    unsigned long long accum = 0;
    int bits = 0;
    Py_ssize_t at = 0;
    for (size_t i = n; i-- > 0;) {
        char c = text[i];
        unsigned d = c <= '9' ? (unsigned)(c - '0') : (unsigned)((c | 32) - 'a' + 10);
        accum |= (unsigned long long)d << bits;
        bits += 4;
        if (bits >= DIGIT_BITS) {
            v->long_value.ob_digit[at++] = (digit)(accum & DIGIT_MASK);
            accum >>= DIGIT_BITS;
            bits -= DIGIT_BITS;
        }
    }
    if (bits && at < ndigits) v->long_value.ob_digit[at++] = (digit)(accum & DIGIT_MASK);
    while (at > 0 && v->long_value.ob_digit[at - 1] == 0) at--;
    v->long_value.lv_tag = ((uintptr_t)at << 3) | (at == 0 ? 1 : negative ? 2 : 0);
    return (PyObject *)v;
}

char *egpy_long_to_hex(PyObject *o)
{
    PyLongObject *v = (PyLongObject *)o;
    Py_ssize_t n = TAG_NDIGITS(v);
    size_t cap = (size_t)n * DIGIT_BITS / 4 + 4;
    char *out = malloc(cap), *p = out + cap;
    *--p = 0;
    unsigned long long accum = 0;
    int bits = 0;
    for (Py_ssize_t i = 0; i < n; i++) {
        accum |= (unsigned long long)v->long_value.ob_digit[i] << bits;
        bits += DIGIT_BITS;
        while (bits >= 4) { *--p = "0123456789abcdef"[accum & 15]; accum >>= 4; bits -= 4; }
    }
    if (bits) *--p = "0123456789abcdef"[accum & 15];
    while (*p == '0' && p[1]) p++;
    if (!*p) *--p = '0';
    if (TAG_SIGN(v) == 2) *--p = '-';
    memmove(out, p, strlen(p) + 1);
    return out;
}

/* The value as a magnitude and sign. False when it needs more than 64 bits. */
static int long_magnitude(PyObject *o, unsigned long long *magnitude, int *negative)
{
    PyLongObject *v = (PyLongObject *)o;
    Py_ssize_t n = TAG_NDIGITS(v);
    unsigned long long m = 0;
    if (n > 3) return 0;
    for (Py_ssize_t i = n; i-- > 0;) {
        if (m >> (64 - DIGIT_BITS)) return 0;
        m = (m << DIGIT_BITS) | v->long_value.ob_digit[i];
    }
    *magnitude = m;
    *negative = TAG_SIGN(v) == 2;
    return 1;
}

int egpy_long_fits_int64(PyObject *o, int64_t *out)
{
    unsigned long long m;
    int negative;
    if (!long_magnitude(o, &m, &negative)) return 0;
    if (negative) { if (m > 9223372036854775808ULL) return 0; *out = (int64_t)(0ULL - m); }
    else { if (m > 9223372036854775807ULL) return 0; *out = (int64_t)m; }
    return 1;
}

/* An int for O, by __index__. A new reference. */
static PyObject *as_exact_long(PyObject *o)
{
    if (!o) { PyErr_BadInternalCall(); return NULL; }
    if (PyLong_Check(o)) return Py_NewRef(o);
    PyNumberMethods *nb = Py_TYPE(o)->tp_as_number;
    if (nb && nb->nb_index) {
        PyObject *r = nb->nb_index(o);
        if (r && !PyLong_Check(r)) {
            Py_DECREF(r);
            PyErr_SetString(PyExc_TypeError, "__index__ returned non-int");
            return NULL;
        }
        return r;
    }
    PyErr_Format(PyExc_TypeError, "'%s' object cannot be interpreted as an integer", Py_TYPE(o)->tp_name);
    return NULL;
}

#define OVERFLOW(what) (PyErr_SetString(PyExc_OverflowError, "Python int too large to convert to C " what), -1)

long long PyLong_AsLongLong(PyObject *o)
{
    PyObject *v = as_exact_long(o);
    if (!v) return -1;
    int64_t out;
    int ok = egpy_long_fits_int64(v, &out);
    Py_DECREF(v);
    if (!ok) return OVERFLOW("long");
    return out;
}
long PyLong_AsLong(PyObject *o) { return (long)PyLong_AsLongLong(o); }
Py_ssize_t PyLong_AsSsize_t(PyObject *o) { return (Py_ssize_t)PyLong_AsLongLong(o); }
int PyLong_AsInt(PyObject *o)
{
    long long v = PyLong_AsLongLong(o);
    if (v == -1 && PyErr_Occurred()) return -1;
    if (v < INT_MIN || v > INT_MAX) return OVERFLOW("int");
    return (int)v;
}
int _PyLong_AsInt(PyObject *o) { return PyLong_AsInt(o); }
long PyLong_AsLongAndOverflow(PyObject *o, int *overflow)
{
    PyObject *v = as_exact_long(o);
    *overflow = 0;
    if (!v) return -1;
    int64_t out;
    int ok = egpy_long_fits_int64(v, &out);
    int sign = TAG_SIGN((PyLongObject *)v);
    Py_DECREF(v);
    if (!ok) { *overflow = sign == 2 ? -1 : 1; return -1; }
    return (long)out;
}
long long PyLong_AsLongLongAndOverflow(PyObject *o, int *overflow) { return PyLong_AsLongAndOverflow(o, overflow); }

unsigned long long PyLong_AsUnsignedLongLong(PyObject *o)
{
    if (!o || !PyLong_Check(o)) { PyErr_SetString(PyExc_TypeError, "an integer is required"); return (unsigned long long)-1; }
    unsigned long long m;
    int negative;
    if (!long_magnitude(o, &m, &negative)) return (unsigned long long)OVERFLOW("unsigned long");
    if (negative) { PyErr_SetString(PyExc_OverflowError, "can't convert negative int to unsigned"); return (unsigned long long)-1; }
    return m;
}
unsigned long PyLong_AsUnsignedLong(PyObject *o) { return (unsigned long)PyLong_AsUnsignedLongLong(o); }
size_t PyLong_AsSize_t(PyObject *o) { return (size_t)PyLong_AsUnsignedLongLong(o); }
void *PyLong_AsVoidPtr(PyObject *o) { return (void *)(uintptr_t)PyLong_AsUnsignedLongLong(o); }

/* The low 64 bits, two's complement, without an overflow check. */
unsigned long long PyLong_AsUnsignedLongLongMask(PyObject *o)
{
    PyObject *x = as_exact_long(o);
    if (!x) return (unsigned long long)-1;
    PyLongObject *v = (PyLongObject *)x;
    unsigned long long m = 0;
    for (Py_ssize_t i = TAG_NDIGITS(v); i-- > 0;) m = (m << DIGIT_BITS) | v->long_value.ob_digit[i];
    if (TAG_SIGN(v) == 2) m = 0ULL - m;
    Py_DECREF(x);
    return m;
}
unsigned long PyLong_AsUnsignedLongMask(PyObject *o) { return (unsigned long)PyLong_AsUnsignedLongLongMask(o); }

double PyLong_AsDouble(PyObject *o)
{
    PyLongObject *v = (PyLongObject *)o;
    double x = 0;
    for (Py_ssize_t i = TAG_NDIGITS(v); i-- > 0;) x = x * (double)(1UL << DIGIT_BITS) + v->long_value.ob_digit[i];
    return TAG_SIGN(v) == 2 ? -x : x;
}

int _PyLong_Sign(PyObject *o) { int s = TAG_SIGN((PyLongObject *)o); return s == 1 ? 0 : s == 2 ? -1 : 1; }
int PyLong_GetSign(PyObject *o, int *sign)
{
    if (!PyLong_Check(o)) { PyErr_SetString(PyExc_TypeError, "expect int"); return -1; }
    *sign = _PyLong_Sign(o);
    return 0;
}
int PyLong_IsNegative(PyObject *o) { return PyLong_Check(o) ? TAG_SIGN((PyLongObject *)o) == 2 : -1; }
int PyLong_IsZero(PyObject *o) { return PyLong_Check(o) ? TAG_SIGN((PyLongObject *)o) == 1 : -1; }
int PyLong_IsPositive(PyObject *o) { return PyLong_Check(o) ? TAG_SIGN((PyLongObject *)o) == 0 : -1; }

int64_t _PyLong_NumBits(PyObject *o)
{
    PyLongObject *v = (PyLongObject *)o;
    Py_ssize_t n = TAG_NDIGITS(v);
    if (!n) return 0;
    digit top = v->long_value.ob_digit[n - 1];
    int64_t bits = (int64_t)(n - 1) * DIGIT_BITS;
    while (top) { bits++; top >>= 1; }
    return bits;
}

/* The value as BYTES bytes, two's complement. */
int _PyLong_AsByteArray(PyLongObject *v, unsigned char *bytes, size_t n,
                        int little_endian, int is_signed, int with_exceptions)
{
    Py_ssize_t ndigits = TAG_NDIGITS(v);
    int negative = TAG_SIGN(v) == 2;
    if (negative && !is_signed) {
        if (with_exceptions) PyErr_SetString(PyExc_OverflowError, "can't convert negative int to unsigned");
        return -1;
    }
    unsigned __int128 accum = 0;
    int bits = 0;
    Py_ssize_t at = 0;
    unsigned carry = 1;
    for (size_t i = 0; i < n; i++) {
        while (bits < 8 && at < ndigits) {
            accum |= (unsigned __int128)v->long_value.ob_digit[at++] << bits;
            bits += DIGIT_BITS;
        }
        unsigned byte = (unsigned)(accum & 0xff);
        accum >>= 8;
        bits = bits >= 8 ? bits - 8 : 0;
        if (negative) { byte = (~byte & 0xff) + carry; carry = byte >> 8; byte &= 0xff; }
        bytes[little_endian ? i : n - 1 - i] = (unsigned char)byte;
    }
    int lost = accum != 0 || at < ndigits;
    if (!lost && is_signed && n) {
        unsigned top = bytes[little_endian ? n - 1 : 0];
        if (negative ? !(top & 0x80) : (top & 0x80)) lost = 1;
    }
    if (lost) {
        if (with_exceptions) PyErr_SetString(PyExc_OverflowError, "int too big to convert");
        return -1;
    }
    return 0;
}

PyObject *_PyLong_FromByteArray(const unsigned char *bytes, size_t n, int little_endian, int is_signed)
{
    int negative = is_signed && n && (bytes[little_endian ? n - 1 : 0] & 0x80);
    char *hex = malloc(n * 2 + 2), *p = hex;
    unsigned char *copy = malloc(n ? n : 1);
    /* Big-endian magnitude. */
    for (size_t i = 0; i < n; i++) copy[i] = bytes[little_endian ? n - 1 - i : i];
    if (negative) {
        unsigned carry = 1;
        for (size_t i = n; i-- > 0;) { unsigned b = (~copy[i] & 0xffu) + carry; copy[i] = (unsigned char)b; carry = b >> 8; }
        *p++ = '-';
    }
    for (size_t i = 0; i < n; i++) { *p++ = "0123456789abcdef"[copy[i] >> 4]; *p++ = "0123456789abcdef"[copy[i] & 15]; }
    PyObject *r = egpy_long_from_hex(hex, (size_t)(p - hex));
    free(hex);
    free(copy);
    return r;
}

static Py_hash_t long_hash(PyObject *o)
{
    PyLongObject *v = (PyLongObject *)o;
    const unsigned long long P = (1ULL << 61) - 1;
    unsigned __int128 h = 0;
    for (Py_ssize_t i = TAG_NDIGITS(v); i-- > 0;) h = ((h << DIGIT_BITS) + v->long_value.ob_digit[i]) % P;
    Py_hash_t r = (Py_hash_t)h;
    if (TAG_SIGN(v) == 2) r = -r;
    return r == -1 ? -2 : r;
}

static int long_compare(PyLongObject *a, PyLongObject *b)
{
    int sa = TAG_SIGN(a) == 2 ? -1 : TAG_SIGN(a) == 1 ? 0 : 1;
    int sb = TAG_SIGN(b) == 2 ? -1 : TAG_SIGN(b) == 1 ? 0 : 1;
    if (sa != sb) return sa < sb ? -1 : 1;
    Py_ssize_t na = TAG_NDIGITS(a), nb = TAG_NDIGITS(b);
    int magnitude = 0;
    if (na != nb) magnitude = na < nb ? -1 : 1;
    else
        for (Py_ssize_t i = na; i-- > 0;)
            if (a->long_value.ob_digit[i] != b->long_value.ob_digit[i]) {
                magnitude = a->long_value.ob_digit[i] < b->long_value.ob_digit[i] ? -1 : 1;
                break;
            }
    return sa < 0 ? -magnitude : magnitude;
}

static PyObject *compare_result(int c, int op)
{
    int r = op == Py_EQ ? c == 0 : op == Py_NE ? c != 0 : op == Py_LT ? c < 0
          : op == Py_LE ? c <= 0 : op == Py_GT ? c > 0 : c >= 0;
    return PyBool_FromLong(r);
}

static PyObject *long_richcompare(PyObject *a, PyObject *b, int op)
{
    if (!PyLong_Check(a) || !PyLong_Check(b)) {
        if (PyFloat_Check(b) || PyFloat_Check(a)) return egpy_up_value(OP_COMPARE, op, a, b, NULL);
        Py_RETURN_NOTIMPLEMENTED;
    }
    return compare_result(long_compare((PyLongObject *)a, (PyLongObject *)b), op);
}

/* Number slots of the builtin types ask egpy, with the operands by value. */
/* The builtin types ask egpy to do arithmetic. Not when an operand is an
   object of an extension type: egpy would only ask that object, which
   comes back here. Py_NotImplemented lets the caller try the other
   operand's own slot, as int and float do in CPython. */
int egpy_extension_object(PyObject *o)
{
    PyTypeObject *t = Py_TYPE(o);
    return t != &EgpyProxy_Type && egpy_builtin_type_index(t) < 0;
}
#define UP_BINARY(name, code) static PyObject *name(PyObject *a, PyObject *b) { \
    if (egpy_extension_object(a) || egpy_extension_object(b)) Py_RETURN_NOTIMPLEMENTED; \
    return egpy_up_value(OP_BINARY, code, a, b, NULL); }
#define UP_UNARY(name, code) static PyObject *name(PyObject *a) { return egpy_up_value(OP_UNARY, code, a, NULL, NULL); }
UP_BINARY(up_add, B_ADD) UP_BINARY(up_sub, B_SUB) UP_BINARY(up_mul, B_MUL) UP_BINARY(up_rem, B_REM)
UP_BINARY(up_divmod, B_DIVMOD) UP_BINARY(up_lshift, B_LSHIFT) UP_BINARY(up_rshift, B_RSHIFT)
UP_BINARY(up_and, B_AND) UP_BINARY(up_xor, B_XOR) UP_BINARY(up_or, B_OR)
UP_BINARY(up_floordiv, B_FLOORDIV) UP_BINARY(up_truediv, B_TRUEDIV)
UP_UNARY(up_neg, U_NEG) UP_UNARY(up_pos, U_POS) UP_UNARY(up_abs, U_ABS) UP_UNARY(up_invert, U_INVERT)
UP_UNARY(up_int, U_INT) UP_UNARY(up_float, U_FLOAT) UP_UNARY(up_repr, U_REPR) UP_UNARY(up_str, U_STR)
static PyObject *up_pow(PyObject *a, PyObject *b, PyObject *c)
{
    if (egpy_extension_object(a) || egpy_extension_object(b)) Py_RETURN_NOTIMPLEMENTED;
    return egpy_up_value(OP_BINARY, B_POW, a, b, c == Py_None ? NULL : c);
}
static PyObject *up_richcompare(PyObject *a, PyObject *b, int op) { return egpy_up_value(OP_COMPARE, op, a, b, NULL); }
static PyObject *up_getitem(PyObject *a, PyObject *k) { return egpy_up_value(OP_GETITEM, 0, a, k, NULL); }
static int up_contains(PyObject *a, PyObject *x)
{
    PyObject *r = egpy_up_value(OP_CONTAINS, 0, a, x, NULL);
    if (!r) return -1;
    int t = r == Py_True;
    Py_DECREF(r);
    return t;
}
static Py_hash_t up_hash(PyObject *a)
{
    PyObject *r = egpy_up_value(OP_UNARY, U_HASH, a, NULL, NULL);
    if (!r) return -1;
    Py_hash_t h = (Py_hash_t)PyLong_AsUnsignedLongLongMask(r);
    Py_DECREF(r);
    return h == -1 ? -2 : h;
}

static int long_bool(PyObject *o) { return TAG_SIGN((PyLongObject *)o) != 1; }
static PyObject *long_index(PyObject *o) { return PyLong_CheckExact(o) ? Py_NewRef(o) : _PyLong_Copy((PyLongObject *)o); }

PyObject *_PyLong_Copy(PyLongObject *src)
{
    Py_ssize_t n = TAG_NDIGITS(src);
    PyLongObject *v = long_alloc(&PyLong_Type, n);
    if (!v) return NULL;
    memcpy(v->long_value.ob_digit, src->long_value.ob_digit, sizeof(digit) * (size_t)n);
    v->long_value.lv_tag = src->long_value.lv_tag;
    return (PyObject *)v;
}

static PyNumberMethods long_as_number = {
    .nb_add = up_add, .nb_subtract = up_sub, .nb_multiply = up_mul, .nb_remainder = up_rem,
    .nb_divmod = up_divmod, .nb_power = up_pow, .nb_negative = up_neg, .nb_positive = up_pos,
    .nb_absolute = up_abs, .nb_bool = long_bool, .nb_invert = up_invert, .nb_lshift = up_lshift,
    .nb_rshift = up_rshift, .nb_and = up_and, .nb_xor = up_xor, .nb_or = up_or,
    .nb_int = long_index, .nb_float = up_float, .nb_floor_divide = up_floordiv,
    .nb_true_divide = up_truediv, .nb_index = long_index,
};

static PyObject *long_new(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    (void)kwds;
    PyObject *x = PyTuple_GET_SIZE(args) ? PyTuple_GET_ITEM(args, 0) : NULL;
    PyObject *value = !x ? PyLong_FromLong(0) : PyTuple_GET_SIZE(args) > 1
        ? egpy_up_value(OP_CALL, 0, (PyObject *)&PyLong_Type, args, NULL) : PyNumber_Long(x);
    if (!value || type == &PyLong_Type) return value;
    /* A subclass instance with the same digits. */
    Py_ssize_t n = TAG_NDIGITS((PyLongObject *)value);
    PyLongObject *v = (PyLongObject *)type->tp_alloc(type, n);
    if (v) {
        memcpy(v->long_value.ob_digit, ((PyLongObject *)value)->long_value.ob_digit, sizeof(digit) * (size_t)n);
        v->long_value.lv_tag = ((PyLongObject *)value)->long_value.lv_tag;
    }
    Py_DECREF(value);
    return (PyObject *)v;
}

PyTypeObject PyLong_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "int", .tp_basicsize = offsetof(PyLongObject, long_value.ob_digit), .tp_itemsize = sizeof(digit),
    .tp_dealloc = long_dealloc, .tp_repr = up_repr, .tp_as_number = &long_as_number, .tp_hash = long_hash,
    .tp_getattro = PyObject_GenericGetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_LONG_SUBCLASS,
    .tp_richcompare = long_richcompare, .tp_new = long_new,
};

static PyObject *bool_repr(PyObject *o) { return PyUnicode_FromString(o == Py_True ? "True" : "False"); }
PyTypeObject PyBool_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "bool", .tp_basicsize = offsetof(PyLongObject, long_value.ob_digit), .tp_itemsize = sizeof(digit),
    .tp_dealloc = immortal_dealloc, .tp_repr = bool_repr, .tp_as_number = &long_as_number, .tp_hash = long_hash,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_LONG_SUBCLASS, .tp_base = &PyLong_Type,
    .tp_richcompare = long_richcompare,
};
PyLongObject _Py_TrueStruct = { PyObject_HEAD_INIT(&PyBool_Type) { (1 << 3), { 1 } } };
PyLongObject _Py_FalseStruct = { PyObject_HEAD_INIT(&PyBool_Type) { 1, { 0 } } };

/* ---- float and complex -------------------------------------------- */

static void simple_dealloc(PyObject *o) { egpy_live_objects--; free(o); }

static void *simple_alloc(PyTypeObject *type, size_t size)
{
    PyObject *o = calloc(1, size);
    if (!o) return PyErr_NoMemory();
    Py_SET_TYPE(o, type);
    o->ob_refcnt = 1;
    egpy_live_objects++;
    return o;
}

PyObject *PyFloat_FromDouble(double x)
{
    PyFloatObject *f = simple_alloc(&PyFloat_Type, sizeof(PyFloatObject));
    if (f) f->ob_fval = x;
    return (PyObject *)f;
}

double PyFloat_AsDouble(PyObject *o)
{
    if (!o) { PyErr_BadArgument(); return -1; }
    if (PyFloat_Check(o)) return ((PyFloatObject *)o)->ob_fval;
    PyNumberMethods *nb = Py_TYPE(o)->tp_as_number;
    if (nb && nb->nb_float) {
        PyObject *f = nb->nb_float(o);
        if (!f) return -1;
        double x = PyFloat_Check(f) ? ((PyFloatObject *)f)->ob_fval : -1;
        Py_DECREF(f);
        return x;
    }
    if (nb && nb->nb_index) {
        PyObject *i = nb->nb_index(o);
        if (!i) return -1;
        double x = PyLong_AsDouble(i);
        Py_DECREF(i);
        return x;
    }
    PyErr_Format(PyExc_TypeError, "must be real number, not %s", Py_TYPE(o)->tp_name);
    return -1;
}

double PyFloat_GetMax(void) { return 1.7976931348623157e308; }
double PyFloat_GetMin(void) { return 2.2250738585072014e-308; }

static Py_hash_t float_hash(PyObject *o)
{
    double x = ((PyFloatObject *)o)->ob_fval;
    if (x == (double)(long long)x && x > -9e18 && x < 9e18) {
        PyObject *i = PyLong_FromLongLong((long long)x);
        Py_hash_t h = long_hash(i);
        Py_DECREF(i);
        return h;
    }
    return up_hash(o);
}

static PyObject *float_richcompare(PyObject *a, PyObject *b, int op)
{
    if (PyFloat_Check(a) && PyFloat_Check(b)) {
        double x = ((PyFloatObject *)a)->ob_fval, y = ((PyFloatObject *)b)->ob_fval;
        int r = op == Py_EQ ? x == y : op == Py_NE ? x != y : op == Py_LT ? x < y
              : op == Py_LE ? x <= y : op == Py_GT ? x > y : x >= y;
        return PyBool_FromLong(r);
    }
    if (PyLong_Check(a) || PyLong_Check(b)) return egpy_up_value(OP_COMPARE, op, a, b, NULL);
    Py_RETURN_NOTIMPLEMENTED;
}

static int float_bool(PyObject *o) { return ((PyFloatObject *)o)->ob_fval != 0.0; }
static PyObject *float_float(PyObject *o) { return PyFloat_FromDouble(((PyFloatObject *)o)->ob_fval); }
static PyNumberMethods float_as_number = {
    .nb_add = up_add, .nb_subtract = up_sub, .nb_multiply = up_mul, .nb_remainder = up_rem,
    .nb_divmod = up_divmod, .nb_power = up_pow, .nb_negative = up_neg, .nb_positive = up_pos,
    .nb_absolute = up_abs, .nb_bool = float_bool, .nb_int = up_int, .nb_float = float_float,
    .nb_floor_divide = up_floordiv, .nb_true_divide = up_truediv,
};

static PyObject *float_new(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    (void)kwds;
    PyObject *x = PyTuple_GET_SIZE(args) ? PyTuple_GET_ITEM(args, 0) : NULL;
    PyObject *value = !x ? PyFloat_FromDouble(0.0) : PyNumber_Float(x);
    if (!value || type == &PyFloat_Type) return value;
    PyFloatObject *f = (PyFloatObject *)type->tp_alloc(type, 0);
    if (f) f->ob_fval = ((PyFloatObject *)value)->ob_fval;
    Py_DECREF(value);
    return (PyObject *)f;
}

PyTypeObject PyFloat_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "float", .tp_basicsize = sizeof(PyFloatObject),
    .tp_dealloc = simple_dealloc, .tp_repr = up_repr, .tp_as_number = &float_as_number, .tp_hash = float_hash,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE,
    .tp_richcompare = float_richcompare, .tp_new = float_new,
};

PyObject *PyComplex_FromDoubles(double real, double imag)
{
    PyComplexObject *c = simple_alloc(&PyComplex_Type, sizeof(PyComplexObject));
    if (c) { c->cval.real = real; c->cval.imag = imag; }
    return (PyObject *)c;
}
PyObject *PyComplex_FromCComplex(Py_complex v) { return PyComplex_FromDoubles(v.real, v.imag); }
Py_complex PyComplex_AsCComplex(PyObject *o)
{
    Py_complex v = { 0, 0 };
    if (PyComplex_Check(o)) return ((PyComplexObject *)o)->cval;
    v.real = PyFloat_AsDouble(o);
    return v;
}
double PyComplex_RealAsDouble(PyObject *o) { return PyComplex_Check(o) ? ((PyComplexObject *)o)->cval.real : PyFloat_AsDouble(o); }
double PyComplex_ImagAsDouble(PyObject *o) { return PyComplex_Check(o) ? ((PyComplexObject *)o)->cval.imag : 0.0; }
static PyNumberMethods complex_as_number = {
    .nb_add = up_add, .nb_subtract = up_sub, .nb_multiply = up_mul, .nb_power = up_pow,
    .nb_negative = up_neg, .nb_positive = up_pos, .nb_absolute = up_abs, .nb_true_divide = up_truediv,
};
/* tp_new of a builtin value type: egpy computes the value from the
   arguments. An extension type derived from the builtin one, such as
   numpy.complex128, calls this with itself as TYPE and gets an object
   of its own with the value copied in. */
static PyObject *complex_new(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    PyObject *value = egpy_up_value(OP_CALL, 0, (PyObject *)&PyComplex_Type, args, kwds);
    if (!value || type == &PyComplex_Type) return value;
    PyComplexObject *c = (PyComplexObject *)type->tp_alloc(type, 0);
    if (c) c->cval = ((PyComplexObject *)value)->cval;
    Py_DECREF(value);
    return (PyObject *)c;
}

PyTypeObject PyComplex_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "complex", .tp_basicsize = sizeof(PyComplexObject),
    .tp_dealloc = simple_dealloc, .tp_repr = up_repr, .tp_as_number = &complex_as_number, .tp_hash = up_hash,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE,
    .tp_richcompare = up_richcompare, .tp_new = complex_new,
};

/* ---- bytes and bytearray ------------------------------------------ */

PyObject *PyBytes_FromStringAndSize(const char *data, Py_ssize_t n)
{
    if (n < 0) { PyErr_SetString(PyExc_SystemError, "Negative size passed to PyBytes_FromStringAndSize"); return NULL; }
    PyBytesObject *b = simple_alloc(&PyBytes_Type, offsetof(PyBytesObject, ob_sval) + (size_t)n + 1);
    if (!b) return NULL;
    Py_SET_SIZE(b, n);
    b->ob_shash = -1;
    if (data) memcpy(b->ob_sval, data, (size_t)n);
    return (PyObject *)b;
}
PyObject *PyBytes_FromString(const char *text) { return PyBytes_FromStringAndSize(text, (Py_ssize_t)strlen(text)); }

static int bytes_like(PyObject *o, const char **data, Py_ssize_t *n)
{
    if (PyBytes_Check(o)) { *data = ((PyBytesObject *)o)->ob_sval; *n = Py_SIZE(o); return 1; }
    if (PyByteArray_Check(o)) { *data = ((PyByteArrayObject *)o)->ob_start; *n = Py_SIZE(o); return 1; }
    return 0;
}

char *PyBytes_AsString(PyObject *o)
{
    if (!PyBytes_Check(o)) { PyErr_Format(PyExc_TypeError, "expected bytes, %s found", Py_TYPE(o)->tp_name); return NULL; }
    return ((PyBytesObject *)o)->ob_sval;
}
Py_ssize_t PyBytes_Size(PyObject *o)
{
    if (!PyBytes_Check(o)) { PyErr_Format(PyExc_TypeError, "expected bytes, %s found", Py_TYPE(o)->tp_name); return -1; }
    return Py_SIZE(o);
}
int PyBytes_AsStringAndSize(PyObject *o, char **data, Py_ssize_t *n)
{
    if (!PyBytes_Check(o)) { PyErr_Format(PyExc_TypeError, "expected bytes, %s found", Py_TYPE(o)->tp_name); return -1; }
    *data = ((PyBytesObject *)o)->ob_sval;
    if (n) *n = Py_SIZE(o);
    return 0;
}

int _PyBytes_Resize(PyObject **pv, Py_ssize_t n)
{
    PyObject *v = *pv;
    if (!PyBytes_Check(v) || Py_REFCNT(v) != 1 || n < 0) {
        *pv = NULL;
        Py_DECREF(v);
        PyErr_BadInternalCall();
        return -1;
    }
    PyBytesObject *b = realloc(v, offsetof(PyBytesObject, ob_sval) + (size_t)n + 1);
    if (!b) { *pv = NULL; egpy_live_objects--; free(v); PyErr_NoMemory(); return -1; }
    Py_SET_SIZE(b, n);
    b->ob_sval[n] = 0;
    b->ob_shash = -1;
    *pv = (PyObject *)b;
    return 0;
}

void PyBytes_Concat(PyObject **pv, PyObject *w)
{
    if (!*pv) return;
    const char *wd;
    Py_ssize_t wn;
    if (!w || !bytes_like(w, &wd, &wn)) { Py_CLEAR(*pv); return; }
    Py_ssize_t vn = Py_SIZE(*pv);
    PyObject *r = PyBytes_FromStringAndSize(NULL, vn + wn);
    if (r) {
        memcpy(((PyBytesObject *)r)->ob_sval, ((PyBytesObject *)*pv)->ob_sval, (size_t)vn);
        memcpy(((PyBytesObject *)r)->ob_sval + vn, wd, (size_t)wn);
    }
    Py_SETREF(*pv, r);
}
void PyBytes_ConcatAndDel(PyObject **pv, PyObject *w) { PyBytes_Concat(pv, w); Py_XDECREF(w); }

static Py_hash_t bytes_hash_of(const unsigned char *p, Py_ssize_t n)
{
    uint64_t h = 1469598103934665603ULL;
    for (Py_ssize_t i = 0; i < n; i++) { h ^= p[i]; h *= 1099511628211ULL; }
    Py_hash_t r = (Py_hash_t)(h >> 1);
    return r == -1 ? -2 : r;
}

static Py_hash_t bytes_hash(PyObject *o)
{
    PyBytesObject *b = (PyBytesObject *)o;
    if (b->ob_shash == -1) b->ob_shash = bytes_hash_of((const unsigned char *)b->ob_sval, Py_SIZE(b));
    return b->ob_shash;
}

static PyObject *bytes_richcompare(PyObject *a, PyObject *b, int op)
{
    const char *ad, *bd;
    Py_ssize_t an, bn;
    if (!bytes_like(a, &ad, &an) || !bytes_like(b, &bd, &bn)) Py_RETURN_NOTIMPLEMENTED;
    int c = memcmp(ad, bd, (size_t)(an < bn ? an : bn));
    if (!c) c = an < bn ? -1 : an > bn ? 1 : 0;
    return compare_result(c, op);
}

static Py_ssize_t var_length(PyObject *o) { return Py_SIZE(o); }
char _PyByteArray_empty_string[] = "";

static PyObject *bytes_item(PyObject *o, Py_ssize_t i)
{
    const char *d = NULL;
    Py_ssize_t n = 0;
    bytes_like(o, &d, &n);
    if (i < 0 || i >= n) { PyErr_SetString(PyExc_IndexError, "index out of range"); return NULL; }
    return PyLong_FromLong((unsigned char)d[i]);
}

static int bytes_getbuffer(PyObject *o, Py_buffer *view, int flags)
{
    const char *d;
    Py_ssize_t n;
    bytes_like(o, &d, &n);
    int readonly = PyBytes_Check(o);
    if (PyByteArray_Check(o)) ((PyByteArrayObject *)o)->ob_exports++;
    return PyBuffer_FillInfo(view, o, (void *)d, n, readonly, flags);
}
static void bytearray_releasebuffer(PyObject *o, Py_buffer *view)
{
    (void)view;
    if (PyByteArray_Check(o)) ((PyByteArrayObject *)o)->ob_exports--;
}

static PySequenceMethods bytes_as_sequence = { .sq_length = var_length, .sq_item = bytes_item, .sq_contains = up_contains };
static PyMappingMethods bytes_as_mapping = { .mp_length = var_length, .mp_subscript = up_getitem };
static PyBufferProcs bytes_as_buffer = { .bf_getbuffer = bytes_getbuffer };
static PyNumberMethods bytes_as_number = { .nb_remainder = up_rem };

static PyObject *bytes_new(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    PyObject *value = egpy_up_value(OP_CALL, 0, (PyObject *)&PyBytes_Type, args, kwds);
    if (!value || type == &PyBytes_Type) return value;
    Py_ssize_t n = PyBytes_GET_SIZE(value);
    PyBytesObject *b = (PyBytesObject *)type->tp_alloc(type, n);
    if (b) {
        memcpy(b->ob_sval, PyBytes_AS_STRING(value), (size_t)n + 1);
        b->ob_shash = -1;
    }
    Py_DECREF(value);
    return (PyObject *)b;
}

PyTypeObject PyBytes_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "bytes", .tp_basicsize = offsetof(PyBytesObject, ob_sval) + 1, .tp_itemsize = 1,
    .tp_dealloc = simple_dealloc, .tp_repr = up_repr, .tp_as_number = &bytes_as_number,
    .tp_as_sequence = &bytes_as_sequence, .tp_as_mapping = &bytes_as_mapping, .tp_hash = bytes_hash,
    .tp_str = up_str, .tp_getattro = PyObject_GenericGetAttr, .tp_as_buffer = &bytes_as_buffer,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_BYTES_SUBCLASS,
    .tp_richcompare = bytes_richcompare, .tp_new = bytes_new,
};

static void bytearray_dealloc(PyObject *o)
{
    free(((PyByteArrayObject *)o)->ob_bytes);
    simple_dealloc(o);
}

PyObject *PyByteArray_FromStringAndSize(const char *data, Py_ssize_t n)
{
    PyByteArrayObject *b = simple_alloc(&PyByteArray_Type, sizeof(PyByteArrayObject));
    if (!b) return NULL;
    b->ob_bytes = calloc(1, (size_t)n + 1);
    b->ob_start = b->ob_bytes;
    b->ob_alloc = n + 1;
    Py_SET_SIZE(b, n);
    if (data) memcpy(b->ob_bytes, data, (size_t)n);
    return (PyObject *)b;
}
char *PyByteArray_AsString(PyObject *o) { return ((PyByteArrayObject *)o)->ob_start; }
Py_ssize_t PyByteArray_Size(PyObject *o) { return Py_SIZE(o); }
int PyByteArray_Resize(PyObject *o, Py_ssize_t n)
{
    PyByteArrayObject *b = (PyByteArrayObject *)o;
    if (b->ob_exports > 0) { PyErr_SetString(PyExc_BufferError, "Existing exports of data: object cannot be re-sized"); return -1; }
    Py_ssize_t old = Py_SIZE(b);
    char *fresh = calloc(1, (size_t)n + 1);
    if (!fresh) { PyErr_NoMemory(); return -1; }
    memcpy(fresh, b->ob_start, (size_t)(old < n ? old : n));
    free(b->ob_bytes);
    b->ob_bytes = b->ob_start = fresh;
    b->ob_alloc = n + 1;
    Py_SET_SIZE(b, n);
    return 0;
}
static PyBufferProcs bytearray_as_buffer = { .bf_getbuffer = bytes_getbuffer, .bf_releasebuffer = bytearray_releasebuffer };
PyTypeObject PyByteArray_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "bytearray", .tp_basicsize = sizeof(PyByteArrayObject),
    .tp_dealloc = bytearray_dealloc, .tp_repr = up_repr, .tp_as_sequence = &bytes_as_sequence,
    .tp_as_mapping = &bytes_as_mapping, .tp_getattro = PyObject_GenericGetAttr,
    .tp_as_buffer = &bytearray_as_buffer, .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE,
    .tp_richcompare = bytes_richcompare,
};

/* ---- Buffers ------------------------------------------------------ */

int PyObject_CheckBuffer(PyObject *o)
{
    PyBufferProcs *b = Py_TYPE(o)->tp_as_buffer;
    return b && b->bf_getbuffer;
}

int PyObject_GetBuffer(PyObject *o, Py_buffer *view, int flags)
{
    PyBufferProcs *b = Py_TYPE(o)->tp_as_buffer;
    if (!b || !b->bf_getbuffer) {
        PyErr_Format(PyExc_TypeError, "a bytes-like object is required, not '%s'", Py_TYPE(o)->tp_name);
        return -1;
    }
    return b->bf_getbuffer(o, view, flags);
}

void PyBuffer_Release(Py_buffer *view)
{
    PyObject *o = view->obj;
    if (!o) return;
    PyBufferProcs *b = Py_TYPE(o)->tp_as_buffer;
    if (b && b->bf_releasebuffer) b->bf_releasebuffer(o, view);
    view->obj = NULL;
    Py_DECREF(o);
}

int PyBuffer_FillInfo(Py_buffer *view, PyObject *o, void *data, Py_ssize_t n, int readonly, int flags)
{
    if (!view) { PyErr_SetString(PyExc_BufferError, "PyBuffer_FillInfo: view==NULL argument is obsolete"); return -1; }
    if ((flags & PyBUF_WRITABLE) && readonly) {
        PyErr_SetString(PyExc_BufferError, "Object is not writable.");
        return -1;
    }
    view->obj = Py_XNewRef(o);
    view->buf = data;
    view->len = n;
    view->readonly = readonly;
    view->itemsize = 1;
    view->format = (flags & PyBUF_FORMAT) ? "B" : NULL;
    view->ndim = 1;
    view->shape = (flags & PyBUF_ND) ? &view->len : NULL;
    view->strides = ((flags & PyBUF_STRIDES) == PyBUF_STRIDES) ? &view->itemsize : NULL;
    view->suboffsets = NULL;
    view->internal = NULL;
    return 0;
}

int PyBuffer_IsContiguous(const Py_buffer *view, char order) { (void)order; return view->ndim <= 1; }

/* ---- str ---------------------------------------------------------- */

PyObject *PyUnicode_New(Py_ssize_t size, Py_UCS4 maxchar)
{
    int kind = maxchar < 256 ? PyUnicode_1BYTE_KIND : maxchar < 65536 ? PyUnicode_2BYTE_KIND : PyUnicode_4BYTE_KIND;
    int ascii = maxchar < 128;
    size_t header = ascii ? sizeof(PyASCIIObject) : sizeof(PyCompactUnicodeObject);
    PyASCIIObject *u = simple_alloc(&PyUnicode_Type, header + ((size_t)size + 1) * (size_t)kind);
    if (!u) return NULL;
    u->length = size;
    u->hash = -1;
    u->state.kind = (unsigned)kind;
    u->state.compact = 1;
    u->state.ascii = (unsigned)ascii;
    return (PyObject *)u;
}

static void unicode_dealloc(PyObject *o)
{
    PyCompactUnicodeObject *c = (PyCompactUnicodeObject *)o;
    if (!PyUnicode_IS_COMPACT(o)) {
        /* An object of a type derived from str: unicode_new made it. */
        void *data = ((PyUnicodeObject *)o)->data.any;
        if (c->utf8 && (void *)c->utf8 != data) free(c->utf8);
        free(data);
        Py_TYPE(o)->tp_free(o);
        return;
    }
    if (!PyUnicode_IS_ASCII(o)) free(c->utf8);
    simple_dealloc(o);
}

/* Decode UTF-8, also the surrogate code points egpy strings may hold. */
PyObject *PyUnicode_FromStringAndSize(const char *data, Py_ssize_t n)
{
    if (n < 0) { PyErr_SetString(PyExc_SystemError, "Negative size passed to PyUnicode_FromStringAndSize"); return NULL; }
    const unsigned char *s = (const unsigned char *)data;
    Py_ssize_t count = 0;
    Py_UCS4 maxchar = 0;
    for (Py_ssize_t i = 0; i < n;) {
        unsigned c = s[i];
        Py_UCS4 ch;
        int len = c < 0x80 ? 1 : c < 0xe0 ? 2 : c < 0xf0 ? 3 : 4;
        if (i + len > n) len = 1;
        if (len == 1) ch = c;
        else if (len == 2) ch = ((c & 0x1f) << 6) | (s[i + 1] & 0x3f);
        else if (len == 3) ch = ((c & 0x0f) << 12) | ((s[i + 1] & 0x3f) << 6) | (s[i + 2] & 0x3f);
        else ch = ((c & 0x07) << 18) | ((s[i + 1] & 0x3f) << 12) | ((s[i + 2] & 0x3f) << 6) | (s[i + 3] & 0x3f);
        if (ch > maxchar) maxchar = ch;
        count++;
        i += len;
    }
    PyObject *u = PyUnicode_New(count, maxchar);
    if (!u) return NULL;
    int kind = PyUnicode_KIND(u);
    void *out = PyUnicode_DATA(u);
    Py_ssize_t at = 0;
    for (Py_ssize_t i = 0; i < n;) {
        unsigned c = s[i];
        Py_UCS4 ch;
        int len = c < 0x80 ? 1 : c < 0xe0 ? 2 : c < 0xf0 ? 3 : 4;
        if (i + len > n) len = 1;
        if (len == 1) ch = c;
        else if (len == 2) ch = ((c & 0x1f) << 6) | (s[i + 1] & 0x3f);
        else if (len == 3) ch = ((c & 0x0f) << 12) | ((s[i + 1] & 0x3f) << 6) | (s[i + 2] & 0x3f);
        else ch = ((c & 0x07) << 18) | ((s[i + 1] & 0x3f) << 12) | ((s[i + 2] & 0x3f) << 6) | (s[i + 3] & 0x3f);
        PyUnicode_WRITE(kind, out, at++, ch);
        i += len;
    }
    PyUnicode_WRITE(kind, out, at, 0);
    return u;
}

PyObject *PyUnicode_FromString(const char *text) { return PyUnicode_FromStringAndSize(text, (Py_ssize_t)strlen(text)); }
PyObject *PyUnicode_DecodeUTF8(const char *s, Py_ssize_t n, const char *errors) { (void)errors; return PyUnicode_FromStringAndSize(s, n); }
PyObject *PyUnicode_DecodeASCII(const char *s, Py_ssize_t n, const char *errors) { (void)errors; return PyUnicode_FromStringAndSize(s, n); }
PyObject *PyUnicode_DecodeFSDefault(const char *s) { return PyUnicode_FromString(s); }
PyObject *PyUnicode_DecodeFSDefaultAndSize(const char *s, Py_ssize_t n) { return PyUnicode_FromStringAndSize(s, n); }
PyObject *PyUnicode_DecodeLocale(const char *s, const char *errors) { (void)errors; return PyUnicode_FromString(s); }
PyObject *PyUnicode_DecodeLatin1(const char *s, Py_ssize_t n, const char *errors)
{
    (void)errors;
    Py_UCS4 maxchar = 0;
    for (Py_ssize_t i = 0; i < n; i++) if ((unsigned char)s[i] > maxchar) maxchar = (unsigned char)s[i];
    PyObject *u = PyUnicode_New(n, maxchar);
    if (u) { memcpy(PyUnicode_DATA(u), s, (size_t)n); ((char *)PyUnicode_DATA(u))[n] = 0; }
    return u;
}
PyObject *PyUnicode_FromKindAndData(int kind, const void *buffer, Py_ssize_t n)
{
    Py_UCS4 maxchar = 0;
    for (Py_ssize_t i = 0; i < n; i++) { Py_UCS4 c = PyUnicode_READ(kind, buffer, i); if (c > maxchar) maxchar = c; }
    PyObject *u = PyUnicode_New(n, maxchar);
    if (!u) return NULL;
    for (Py_ssize_t i = 0; i < n; i++) PyUnicode_WRITE(PyUnicode_KIND(u), PyUnicode_DATA(u), i, PyUnicode_READ(kind, buffer, i));
    PyUnicode_WRITE(PyUnicode_KIND(u), PyUnicode_DATA(u), n, 0);
    return u;
}
PyObject *PyUnicode_FromOrdinal(int ordinal)
{
    Py_UCS4 c = (Py_UCS4)ordinal;
    return PyUnicode_FromKindAndData(PyUnicode_4BYTE_KIND, &c, 1);
}

/* UTF-8 text of a str, cached on the object as CPython does. */
const char *PyUnicode_AsUTF8AndSize(PyObject *o, Py_ssize_t *size)
{
    if (!PyUnicode_Check(o)) { PyErr_BadArgument(); if (size) *size = -1; return NULL; }
    if (PyUnicode_IS_ASCII(o)) {
        if (size) *size = PyUnicode_GET_LENGTH(o);
        return PyUnicode_DATA(o);
    }
    PyCompactUnicodeObject *c = (PyCompactUnicodeObject *)o;
    if (!c->utf8) {
        Py_ssize_t n = PyUnicode_GET_LENGTH(o);
        int kind = PyUnicode_KIND(o);
        const void *data = PyUnicode_DATA(o);
        char *out = malloc((size_t)n * 4 + 1), *p = out;
        for (Py_ssize_t i = 0; i < n; i++) {
            Py_UCS4 ch = PyUnicode_READ(kind, data, i);
            if (ch < 0x80) *p++ = (char)ch;
            else if (ch < 0x800) { *p++ = (char)(0xc0 | (ch >> 6)); *p++ = (char)(0x80 | (ch & 0x3f)); }
            else if (ch < 0x10000) { *p++ = (char)(0xe0 | (ch >> 12)); *p++ = (char)(0x80 | ((ch >> 6) & 0x3f)); *p++ = (char)(0x80 | (ch & 0x3f)); }
            else { *p++ = (char)(0xf0 | (ch >> 18)); *p++ = (char)(0x80 | ((ch >> 12) & 0x3f)); *p++ = (char)(0x80 | ((ch >> 6) & 0x3f)); *p++ = (char)(0x80 | (ch & 0x3f)); }
        }
        *p = 0;
        c->utf8 = out;
        c->utf8_length = p - out;
    }
    if (size) *size = c->utf8_length;
    return c->utf8;
}
const char *PyUnicode_AsUTF8(PyObject *o) { return PyUnicode_AsUTF8AndSize(o, NULL); }

PyObject *PyUnicode_AsUTF8String(PyObject *o)
{
    Py_ssize_t n;
    const char *s = PyUnicode_AsUTF8AndSize(o, &n);
    return s ? PyBytes_FromStringAndSize(s, n) : NULL;
}
PyObject *PyUnicode_AsASCIIString(PyObject *o)
{
    if (!PyUnicode_Check(o)) { PyErr_BadArgument(); return NULL; }
    if (!PyUnicode_IS_ASCII(o)) {
        PyErr_SetString(PyExc_UnicodeEncodeError, "'ascii' codec can't encode characters: ordinal not in range(128)");
        return NULL;
    }
    return PyBytes_FromStringAndSize(PyUnicode_DATA(o), PyUnicode_GET_LENGTH(o));
}
PyObject *PyUnicode_AsLatin1String(PyObject *o)
{
    if (PyUnicode_KIND(o) != PyUnicode_1BYTE_KIND) {
        PyErr_SetString(PyExc_UnicodeEncodeError, "'latin-1' codec can't encode characters: ordinal not in range(256)");
        return NULL;
    }
    return PyBytes_FromStringAndSize(PyUnicode_DATA(o), PyUnicode_GET_LENGTH(o));
}
PyObject *PyUnicode_AsEncodedString(PyObject *o, const char *encoding, const char *errors)
{
    (void)errors;
    if (!encoding || !strcasecmp(encoding, "utf-8") || !strcasecmp(encoding, "utf8")) return PyUnicode_AsUTF8String(o);
    if (!strcasecmp(encoding, "ascii")) return PyUnicode_AsASCIIString(o);
    if (!strcasecmp(encoding, "latin-1") || !strcasecmp(encoding, "latin1")) return PyUnicode_AsLatin1String(o);
    if (!strcasecmp(encoding, "idna")) return PyUnicode_AsASCIIString(o);
    PyObject *name = PyUnicode_FromString(encoding);
    PyObject *r = name ? PyObject_CallMethod(o, "encode", "O", name) : NULL;
    Py_XDECREF(name);
    return r;
}
PyObject *PyUnicode_EncodeFSDefault(PyObject *o) { return PyUnicode_AsUTF8String(o); }
PyObject *PyUnicode_EncodeLocale(PyObject *o, const char *errors) { (void)errors; return PyUnicode_AsUTF8String(o); }
PyObject *PyUnicode_Decode(const char *s, Py_ssize_t n, const char *encoding, const char *errors)
{
    (void)errors;
    if (encoding && (!strcasecmp(encoding, "latin-1") || !strcasecmp(encoding, "latin1"))) return PyUnicode_DecodeLatin1(s, n, NULL);
    return PyUnicode_FromStringAndSize(s, n);
}

int PyUnicode_FSConverter(PyObject *arg, void *addr)
{
    if (!arg) { Py_DECREF(*(PyObject **)addr); *(PyObject **)addr = NULL; return 1; }
    PyObject *out;
    if (PyBytes_Check(arg)) out = Py_NewRef(arg);
    else if (PyUnicode_Check(arg)) out = PyUnicode_EncodeFSDefault(arg);
    else {
        PyErr_Format(PyExc_TypeError, "expected str, bytes or os.PathLike object, not %s", Py_TYPE(arg)->tp_name);
        return 0;
    }
    if (!out) return 0;
    if ((size_t)Py_SIZE(out) != strlen(((PyBytesObject *)out)->ob_sval)) {
        PyErr_SetString(PyExc_ValueError, "embedded null byte");
        Py_DECREF(out);
        return 0;
    }
    *(PyObject **)addr = out;
    return Py_CLEANUP_SUPPORTED;
}
int PyUnicode_FSDecoder(PyObject *arg, void *addr)
{
    if (!arg) { Py_DECREF(*(PyObject **)addr); *(PyObject **)addr = NULL; return 1; }
    PyObject *out = PyUnicode_Check(arg) ? Py_NewRef(arg)
        : PyBytes_Check(arg) ? PyUnicode_FromStringAndSize(((PyBytesObject *)arg)->ob_sval, Py_SIZE(arg)) : NULL;
    if (!out) { if (!PyErr_Occurred()) PyErr_SetString(PyExc_TypeError, "expected str or bytes"); return 0; }
    *(PyObject **)addr = out;
    return Py_CLEANUP_SUPPORTED;
}

PyObject *PyUnicode_InternFromString(const char *text) { return PyUnicode_FromString(text); }
void PyUnicode_InternInPlace(PyObject **p) { (void)p; }
void _PyUnicode_InternMortal(PyInterpreterState *interp, PyObject **p) { (void)interp; (void)p; }
void _PyUnicode_InternImmortal(PyInterpreterState *interp, PyObject **p) { (void)interp; (void)p; }
Py_ssize_t PyUnicode_GetLength(PyObject *o) { return PyUnicode_GET_LENGTH(o); }
Py_UCS4 PyUnicode_ReadChar(PyObject *o, Py_ssize_t i)
{
    if (i < 0 || i >= PyUnicode_GET_LENGTH(o)) { PyErr_SetString(PyExc_IndexError, "string index out of range"); return (Py_UCS4)-1; }
    return PyUnicode_READ_CHAR(o, i);
}

static Py_hash_t unicode_hash(PyObject *o)
{
    PyASCIIObject *u = (PyASCIIObject *)o;
    if (u->hash == -1) {
        Py_ssize_t n = PyUnicode_GET_LENGTH(o);
        int kind = PyUnicode_KIND(o);
        const void *data = PyUnicode_DATA(o);
        uint64_t h = 1469598103934665603ULL;
        for (Py_ssize_t i = 0; i < n; i++) { h ^= PyUnicode_READ(kind, data, i); h *= 1099511628211ULL; }
        Py_hash_t r = (Py_hash_t)(h >> 1);
        u->hash = r == -1 ? -2 : r;
    }
    return u->hash;
}

int PyUnicode_Compare(PyObject *a, PyObject *b)
{
    Py_ssize_t an = PyUnicode_GET_LENGTH(a), bn = PyUnicode_GET_LENGTH(b);
    int ak = PyUnicode_KIND(a), bk = PyUnicode_KIND(b);
    const void *ad = PyUnicode_DATA(a), *bd = PyUnicode_DATA(b);
    Py_ssize_t n = an < bn ? an : bn;
    for (Py_ssize_t i = 0; i < n; i++) {
        Py_UCS4 x = PyUnicode_READ(ak, ad, i), y = PyUnicode_READ(bk, bd, i);
        if (x != y) return x < y ? -1 : 1;
    }
    return an < bn ? -1 : an > bn ? 1 : 0;
}
int PyUnicode_CompareWithASCIIString(PyObject *a, const char *text)
{
    Py_ssize_t n = PyUnicode_GET_LENGTH(a);
    int kind = PyUnicode_KIND(a);
    const void *data = PyUnicode_DATA(a);
    Py_ssize_t i = 0;
    for (; i < n && text[i]; i++) {
        Py_UCS4 x = PyUnicode_READ(kind, data, i);
        if (x != (unsigned char)text[i]) return x < (unsigned char)text[i] ? -1 : 1;
    }
    return i < n ? 1 : text[i] ? -1 : 0;
}
int PyUnicode_EqualToUTF8(PyObject *a, const char *text)
{
    Py_ssize_t n;
    const char *s = PyUnicode_AsUTF8AndSize(a, &n);
    return s && strlen(text) == (size_t)n && !memcmp(s, text, (size_t)n);
}
int PyUnicode_EqualToUTF8AndSize(PyObject *a, const char *text, Py_ssize_t size)
{
    Py_ssize_t n;
    const char *s = PyUnicode_AsUTF8AndSize(a, &n);
    return s && size == n && !memcmp(s, text, (size_t)n);
}
int _PyUnicode_Equal(PyObject *a, PyObject *b) { return PyUnicode_Compare(a, b) == 0; }
int PyUnicode_Equal(PyObject *a, PyObject *b) { return PyUnicode_Compare(a, b) == 0; }
int _PyUnicode_EqualToASCIIString(PyObject *a, const char *text) { return PyUnicode_CompareWithASCIIString(a, text) == 0; }

static PyObject *unicode_richcompare(PyObject *a, PyObject *b, int op)
{
    if (!PyUnicode_Check(a) || !PyUnicode_Check(b)) Py_RETURN_NOTIMPLEMENTED;
    return compare_result(PyUnicode_Compare(a, b), op);
}
PyObject *PyUnicode_RichCompare(PyObject *a, PyObject *b, int op) { return unicode_richcompare(a, b, op); }

static Py_ssize_t unicode_length(PyObject *o) { return PyUnicode_GET_LENGTH(o); }
static PyObject *unicode_str(PyObject *o) { return PyUnicode_CheckExact(o) ? Py_NewRef(o) : PyUnicode_FromKindAndData(PyUnicode_KIND(o), PyUnicode_DATA(o), PyUnicode_GET_LENGTH(o)); }
static PySequenceMethods unicode_as_sequence = { .sq_length = unicode_length, .sq_concat = up_add, .sq_contains = up_contains };
static PyMappingMethods unicode_as_mapping = { .mp_length = unicode_length, .mp_subscript = up_getitem };
static PyNumberMethods unicode_as_number = { .nb_remainder = up_rem };

/* A type derived from str gets CPython's non-compact layout: the
   characters are in a block of their own, which data.any points to. */
static PyObject *unicode_new(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    PyObject *value = egpy_up_value(OP_CALL, 0, (PyObject *)&PyUnicode_Type, args, kwds);
    if (!value || type == &PyUnicode_Type) return value;
    Py_ssize_t length = PyUnicode_GET_LENGTH(value);
    int kind = PyUnicode_KIND(value), ascii = PyUnicode_IS_ASCII(value);
    size_t size = (size_t)(length + 1) * (size_t)kind;
    PyUnicodeObject *u = (PyUnicodeObject *)type->tp_alloc(type, 0);
    void *data = u ? malloc(size) : NULL;
    if (!data) { Py_XDECREF(u); Py_DECREF(value); return u ? PyErr_NoMemory() : NULL; }
    memcpy(data, PyUnicode_DATA(value), size);
    u->_base._base.length = length;
    u->_base._base.hash = -1;
    u->_base._base.state.kind = (unsigned)kind;
    u->_base._base.state.compact = 0;
    u->_base._base.state.ascii = (unsigned)ascii;
    u->_base._base.state.statically_allocated = 0;
    u->_base.utf8 = ascii ? data : NULL;
    u->_base.utf8_length = ascii ? length : 0;
    u->data.any = data;
    Py_DECREF(value);
    return (PyObject *)u;
}

PyTypeObject PyUnicode_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "str", .tp_basicsize = sizeof(PyUnicodeObject),
    .tp_dealloc = unicode_dealloc, .tp_repr = up_repr, .tp_as_number = &unicode_as_number,
    .tp_as_sequence = &unicode_as_sequence, .tp_as_mapping = &unicode_as_mapping, .tp_hash = unicode_hash,
    .tp_str = unicode_str, .tp_getattro = PyObject_GenericGetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_UNICODE_SUBCLASS,
    .tp_richcompare = unicode_richcompare, .tp_new = unicode_new,
};

PyObject *PyUnicode_Concat(PyObject *a, PyObject *b) { return egpy_up_value(OP_BINARY, B_ADD, a, b, NULL); }
void PyUnicode_Append(PyObject **p, PyObject *right)
{
    if (!*p) return;
    PyObject *r = right ? PyUnicode_Concat(*p, right) : NULL;
    Py_SETREF(*p, r);
}
void PyUnicode_AppendAndDel(PyObject **p, PyObject *right) { PyUnicode_Append(p, right); Py_XDECREF(right); }
PyObject *PyUnicode_Format(PyObject *format, PyObject *args) { return egpy_up_value(OP_BINARY, B_REM, format, args, NULL); }
PyObject *PyUnicode_Substring(PyObject *o, Py_ssize_t start, Py_ssize_t end)
{
    Py_ssize_t n = PyUnicode_GET_LENGTH(o);
    if (end > n) end = n;
    if (start > end) start = end;
    return PyUnicode_FromKindAndData(PyUnicode_KIND(o), (const char *)PyUnicode_DATA(o) + start * PyUnicode_KIND(o), end - start);
}
int PyUnicode_Contains(PyObject *a, PyObject *b) { return up_contains(a, b); }

/* ---- tuple -------------------------------------------------------- */

PyObject *PyTuple_New(Py_ssize_t n)
{
    PyTupleObject *t = simple_alloc(&PyTuple_Type, offsetof(PyTupleObject, ob_item) + sizeof(PyObject *) * (size_t)(n ? n : 1));
    if (!t) return NULL;
    Py_SET_SIZE(t, n);
    t->ob_hash = -1;
    return (PyObject *)t;
}
static void tuple_dealloc(PyObject *o)
{
    Py_ssize_t n = Py_SIZE(o);
    for (Py_ssize_t i = 0; i < n; i++) Py_XDECREF(((PyTupleObject *)o)->ob_item[i]);
    simple_dealloc(o);
}
Py_ssize_t PyTuple_Size(PyObject *o)
{
    if (!PyTuple_Check(o)) { PyErr_BadInternalCall(); return -1; }
    return Py_SIZE(o);
}
PyObject *PyTuple_GetItem(PyObject *o, Py_ssize_t i)
{
    if (!PyTuple_Check(o)) { PyErr_BadInternalCall(); return NULL; }
    if (i < 0 || i >= Py_SIZE(o)) { PyErr_SetString(PyExc_IndexError, "tuple index out of range"); return NULL; }
    return ((PyTupleObject *)o)->ob_item[i];
}
int PyTuple_SetItem(PyObject *o, Py_ssize_t i, PyObject *v)
{
    if (!PyTuple_Check(o) || i < 0 || i >= Py_SIZE(o)) { Py_XDECREF(v); PyErr_BadInternalCall(); return -1; }
    Py_XSETREF(((PyTupleObject *)o)->ob_item[i], v);
    return 0;
}
PyObject *PyTuple_Pack(Py_ssize_t n, ...)
{
    va_list va;
    PyObject *t = PyTuple_New(n);
    if (!t) return NULL;
    va_start(va, n);
    for (Py_ssize_t i = 0; i < n; i++) ((PyTupleObject *)t)->ob_item[i] = Py_NewRef(va_arg(va, PyObject *));
    va_end(va);
    return t;
}
PyObject *PyTuple_GetSlice(PyObject *o, Py_ssize_t low, Py_ssize_t high)
{
    Py_ssize_t n = Py_SIZE(o);
    if (low < 0) low = 0;
    if (high > n) high = n;
    if (high < low) high = low;
    PyObject *t = PyTuple_New(high - low);
    if (!t) return NULL;
    for (Py_ssize_t i = low; i < high; i++) ((PyTupleObject *)t)->ob_item[i - low] = Py_NewRef(((PyTupleObject *)o)->ob_item[i]);
    return t;
}
int _PyTuple_Resize(PyObject **pv, Py_ssize_t n)
{
    PyObject *old = *pv;
    PyObject *t = PyTuple_New(n);
    if (!t) { *pv = NULL; Py_DECREF(old); return -1; }
    Py_ssize_t keep = Py_SIZE(old) < n ? Py_SIZE(old) : n;
    for (Py_ssize_t i = 0; i < keep; i++) ((PyTupleObject *)t)->ob_item[i] = Py_XNewRef(((PyTupleObject *)old)->ob_item[i]);
    Py_DECREF(old);
    *pv = t;
    return 0;
}
static PyObject *tuple_item(PyObject *o, Py_ssize_t i)
{
    if (i < 0 || i >= Py_SIZE(o)) { PyErr_SetString(PyExc_IndexError, "tuple index out of range"); return NULL; }
    return Py_NewRef(((PyTupleObject *)o)->ob_item[i]);
}
static PySequenceMethods tuple_as_sequence = { .sq_length = var_length, .sq_concat = up_add, .sq_item = tuple_item, .sq_contains = up_contains };
static PyMappingMethods tuple_as_mapping = { .mp_length = var_length, .mp_subscript = up_getitem };
PyTypeObject PyTuple_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "tuple", .tp_basicsize = offsetof(PyTupleObject, ob_item), .tp_itemsize = sizeof(PyObject *),
    .tp_dealloc = tuple_dealloc, .tp_repr = up_repr, .tp_as_sequence = &tuple_as_sequence,
    .tp_as_mapping = &tuple_as_mapping, .tp_hash = up_hash, .tp_getattro = PyObject_GenericGetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_TUPLE_SUBCLASS,
    .tp_richcompare = up_richcompare,
};

/* ---- list --------------------------------------------------------- */

PyObject *PyList_New(Py_ssize_t n)
{
    PyListObject *l = simple_alloc(&PyList_Type, sizeof(PyListObject));
    if (!l) return NULL;
    l->ob_item = n ? calloc((size_t)n, sizeof(PyObject *)) : NULL;
    l->allocated = n;
    Py_SET_SIZE(l, n);
    return (PyObject *)l;
}
static void list_dealloc(PyObject *o)
{
    PyListObject *l = (PyListObject *)o;
    for (Py_ssize_t i = 0; i < Py_SIZE(l); i++) Py_XDECREF(l->ob_item[i]);
    free(l->ob_item);
    simple_dealloc(o);
}
Py_ssize_t PyList_Size(PyObject *o)
{
    if (!PyList_Check(o)) { PyErr_BadInternalCall(); return -1; }
    return Py_SIZE(o);
}
PyObject *PyList_GetItem(PyObject *o, Py_ssize_t i)
{
    if (!PyList_Check(o)) { PyErr_BadInternalCall(); return NULL; }
    if (i < 0 || i >= Py_SIZE(o)) { PyErr_SetString(PyExc_IndexError, "list index out of range"); return NULL; }
    return ((PyListObject *)o)->ob_item[i];
}
PyObject *PyList_GetItemRef(PyObject *o, Py_ssize_t i) { return Py_XNewRef(PyList_GetItem(o, i)); }
int PyList_SetItem(PyObject *o, Py_ssize_t i, PyObject *v)
{
    if (!PyList_Check(o) || i < 0 || i >= Py_SIZE(o)) {
        Py_XDECREF(v);
        PyErr_SetString(PyExc_IndexError, "list assignment index out of range");
        return -1;
    }
    Py_XSETREF(((PyListObject *)o)->ob_item[i], v);
    return 0;
}
static int list_reserve(PyListObject *l, Py_ssize_t n)
{
    if (n <= l->allocated) return 0;
    Py_ssize_t cap = n + (n >> 3) + 6;
    PyObject **items = realloc(l->ob_item, sizeof(PyObject *) * (size_t)cap);
    if (!items) { PyErr_NoMemory(); return -1; }
    l->ob_item = items;
    l->allocated = cap;
    return 0;
}
int PyList_Insert(PyObject *o, Py_ssize_t where, PyObject *v)
{
    PyListObject *l = (PyListObject *)o;
    Py_ssize_t n = Py_SIZE(l);
    if (list_reserve(l, n + 1) < 0) return -1;
    if (where < 0) { where += n; if (where < 0) where = 0; }
    if (where > n) where = n;
    memmove(l->ob_item + where + 1, l->ob_item + where, sizeof(PyObject *) * (size_t)(n - where));
    l->ob_item[where] = Py_NewRef(v);
    Py_SET_SIZE(l, n + 1);
    return 0;
}
int PyList_Append(PyObject *o, PyObject *v)
{
    if (!PyList_Check(o) || !v) { PyErr_BadInternalCall(); return -1; }
    return PyList_Insert(o, Py_SIZE(o), v);
}
PyObject *PyList_AsTuple(PyObject *o)
{
    Py_ssize_t n = Py_SIZE(o);
    PyObject *t = PyTuple_New(n);
    if (!t) return NULL;
    for (Py_ssize_t i = 0; i < n; i++) ((PyTupleObject *)t)->ob_item[i] = Py_NewRef(((PyListObject *)o)->ob_item[i]);
    return t;
}
PyObject *PyList_GetSlice(PyObject *o, Py_ssize_t low, Py_ssize_t high)
{
    Py_ssize_t n = Py_SIZE(o);
    if (low < 0) low = 0;
    if (high > n) high = n;
    if (high < low) high = low;
    PyObject *l = PyList_New(high - low);
    if (!l) return NULL;
    for (Py_ssize_t i = low; i < high; i++) ((PyListObject *)l)->ob_item[i - low] = Py_NewRef(((PyListObject *)o)->ob_item[i]);
    return l;
}
int PyList_SetSlice(PyObject *o, Py_ssize_t low, Py_ssize_t high, PyObject *items)
{
    PyListObject *l = (PyListObject *)o;
    Py_ssize_t n = Py_SIZE(l);
    if (low < 0) low = 0;
    if (high > n) high = n;
    if (high < low) high = low;
    PyObject *fast = items ? PySequence_Fast(items, "can only assign an iterable") : NULL;
    if (items && !fast) return -1;
    Py_ssize_t count = fast ? PySequence_Fast_GET_SIZE(fast) : 0;
    Py_ssize_t fresh = n - (high - low) + count;
    PyObject **out = calloc((size_t)(fresh ? fresh : 1), sizeof(PyObject *));
    memcpy(out, l->ob_item, sizeof(PyObject *) * (size_t)low);
    for (Py_ssize_t i = 0; i < count; i++) out[low + i] = Py_NewRef(PySequence_Fast_GET_ITEM(fast, i));
    memcpy(out + low + count, l->ob_item + high, sizeof(PyObject *) * (size_t)(n - high));
    for (Py_ssize_t i = low; i < high; i++) Py_XDECREF(l->ob_item[i]);
    free(l->ob_item);
    l->ob_item = out;
    l->allocated = fresh ? fresh : 1;
    Py_SET_SIZE(l, fresh);
    Py_XDECREF(fast);
    return 0;
}
int PyList_Reverse(PyObject *o)
{
    PyListObject *l = (PyListObject *)o;
    for (Py_ssize_t i = 0, j = Py_SIZE(l) - 1; i < j; i++, j--) {
        PyObject *t = l->ob_item[i]; l->ob_item[i] = l->ob_item[j]; l->ob_item[j] = t;
    }
    return 0;
}
int PyList_Clear(PyObject *o) { return PyList_SetSlice(o, 0, Py_SIZE(o), NULL); }
int PyList_Extend(PyObject *o, PyObject *items) { return PyList_SetSlice(o, Py_SIZE(o), Py_SIZE(o), items); }
static PyObject *list_item(PyObject *o, Py_ssize_t i)
{
    if (i < 0 || i >= Py_SIZE(o)) { PyErr_SetString(PyExc_IndexError, "list index out of range"); return NULL; }
    return Py_NewRef(((PyListObject *)o)->ob_item[i]);
}
static int list_ass_item(PyObject *o, Py_ssize_t i, PyObject *v)
{
    if (i < 0 || i >= Py_SIZE(o)) { PyErr_SetString(PyExc_IndexError, "list assignment index out of range"); return -1; }
    if (!v) return PyList_SetSlice(o, i, i + 1, NULL);
    Py_XSETREF(((PyListObject *)o)->ob_item[i], Py_NewRef(v));
    return 0;
}
static PySequenceMethods list_as_sequence = { .sq_length = var_length, .sq_concat = up_add, .sq_item = list_item, .sq_ass_item = list_ass_item, .sq_contains = up_contains };
static PyMappingMethods list_as_mapping = { .mp_length = var_length, .mp_subscript = up_getitem };
PyTypeObject PyList_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "list", .tp_basicsize = sizeof(PyListObject),
    .tp_dealloc = list_dealloc, .tp_repr = up_repr, .tp_as_sequence = &list_as_sequence,
    .tp_as_mapping = &list_as_mapping, .tp_hash = PyObject_HashNotImplemented,
    .tp_getattro = PyObject_GenericGetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_LIST_SUBCLASS,
    .tp_richcompare = up_richcompare,
};

/* ---- dict --------------------------------------------------------- */

/* Insertion ordered: an entry array and an open addressing index of
   positions in it. A deleted entry has a NULL key. */
typedef struct { PyObject *key, *value; Py_hash_t hash; } dict_entry;
typedef struct {
    dict_entry *entries;
    Py_ssize_t count, capacity;      /* entries used, including deleted */
    int32_t *index;
    Py_ssize_t index_size;           /* a power of two */
} dict_table;
#define TABLE(d) ((dict_table *)((PyDictObject *)(d))->ma_keys)

PyObject *PyDict_New(void)
{
    PyDictObject *d = simple_alloc(&PyDict_Type, sizeof(PyDictObject));
    if (!d) return NULL;
    dict_table *t = calloc(1, sizeof(dict_table));
    t->index_size = 8;
    t->index = malloc(sizeof(int32_t) * 8);
    memset(t->index, 0xff, sizeof(int32_t) * 8);
    d->ma_keys = (PyDictKeysObject *)t;
    return (PyObject *)d;
}

static void dict_clear_table(PyObject *o)
{
    dict_table *t = TABLE(o);
    for (Py_ssize_t i = 0; i < t->count; i++)
        if (t->entries[i].key) { Py_DECREF(t->entries[i].key); Py_XDECREF(t->entries[i].value); }
    t->count = 0;
    memset(t->index, 0xff, sizeof(int32_t) * (size_t)t->index_size);
    ((PyDictObject *)o)->ma_used = 0;
}

static void dict_dealloc(PyObject *o)
{
    dict_table *t = TABLE(o);
    dict_clear_table(o);
    free(t->entries);
    free(t->index);
    free(t);
    simple_dealloc(o);
}

static int keys_equal(PyObject *a, PyObject *b)
{
    if (a == b) return 1;
    if (PyUnicode_CheckExact(a) && PyUnicode_CheckExact(b)) return PyUnicode_Compare(a, b) == 0;
    return PyObject_RichCompareBool(a, b, Py_EQ);
}

/* The position of KEY in the entries, -1 when absent, -2 on error. */
static Py_ssize_t dict_find(PyObject *o, PyObject *key, Py_hash_t hash)
{
    dict_table *t = TABLE(o);
    size_t mask = (size_t)t->index_size - 1;
    for (size_t slot = (size_t)hash & mask;; slot = (slot + 1) & mask) {
        int32_t at = t->index[slot];
        if (at < 0) return -1;
        dict_entry *e = &t->entries[at];
        if (e->key && e->hash == hash) {
            int eq = keys_equal(e->key, key);
            if (eq < 0) return -2;
            if (eq) return at;
        }
    }
}

static void dict_index_insert(dict_table *t, Py_hash_t hash, int32_t at)
{
    size_t mask = (size_t)t->index_size - 1;
    size_t slot = (size_t)hash & mask;
    while (t->index[slot] >= 0) slot = (slot + 1) & mask;
    t->index[slot] = at;
}

static void dict_rebuild(dict_table *t, Py_ssize_t index_size)
{
    /* Drop deleted entries, then index what is left. */
    Py_ssize_t live = 0;
    for (Py_ssize_t i = 0; i < t->count; i++)
        if (t->entries[i].key) t->entries[live++] = t->entries[i];
    t->count = live;
    free(t->index);
    t->index_size = index_size;
    t->index = malloc(sizeof(int32_t) * (size_t)index_size);
    memset(t->index, 0xff, sizeof(int32_t) * (size_t)index_size);
    for (Py_ssize_t i = 0; i < live; i++) dict_index_insert(t, t->entries[i].hash, (int32_t)i);
}

int _PyDict_SetItem_KnownHash(PyObject *o, PyObject *key, PyObject *value, Py_hash_t hash)
{
    dict_table *t = TABLE(o);
    Py_ssize_t at = dict_find(o, key, hash);
    if (at == -2) return -1;
    if (at >= 0) { Py_SETREF(t->entries[at].value, Py_NewRef(value)); return 0; }
    if ((t->count + 1) * 2 >= t->index_size) {
        Py_ssize_t size = t->index_size;
        while ((((PyDictObject *)o)->ma_used + 1) * 3 >= size) size *= 2;
        dict_rebuild(t, size * 2);
    }
    if (t->count == t->capacity) {
        t->capacity = t->capacity ? t->capacity * 2 : 8;
        t->entries = realloc(t->entries, sizeof(dict_entry) * (size_t)t->capacity);
    }
    t->entries[t->count].key = Py_NewRef(key);
    t->entries[t->count].value = Py_NewRef(value);
    t->entries[t->count].hash = hash;
    dict_index_insert(t, hash, (int32_t)t->count);
    t->count++;
    ((PyDictObject *)o)->ma_used++;
    return 0;
}

int PyDict_SetItem(PyObject *o, PyObject *key, PyObject *value)
{
    if (!PyDict_Check(o)) { PyErr_BadInternalCall(); return -1; }
    Py_hash_t hash = PyObject_Hash(key);
    if (hash == -1 && PyErr_Occurred()) return -1;
    return _PyDict_SetItem_KnownHash(o, key, value, hash);
}

/* Borrowed, NULL when absent or on error. */
PyObject *PyDict_GetItemWithError(PyObject *o, PyObject *key)
{
    if (!PyDict_Check(o)) { PyErr_BadInternalCall(); return NULL; }
    Py_hash_t hash = PyObject_Hash(key);
    if (hash == -1 && PyErr_Occurred()) return NULL;
    Py_ssize_t at = dict_find(o, key, hash);
    return at >= 0 ? TABLE(o)->entries[at].value : NULL;
}
PyObject *_PyDict_GetItem_KnownHash(PyObject *o, PyObject *key, Py_hash_t hash)
{
    Py_ssize_t at = dict_find(o, key, hash);
    return at >= 0 ? TABLE(o)->entries[at].value : NULL;
}
PyObject *PyDict_GetItem(PyObject *o, PyObject *key)
{
    PyObject *v = PyDict_GetItemWithError(o, key);
    if (!v && PyErr_Occurred()) PyErr_Clear();
    return v;
}
int PyDict_GetItemRef(PyObject *o, PyObject *key, PyObject **result)
{
    PyObject *v = PyDict_GetItemWithError(o, key);
    *result = Py_XNewRef(v);
    if (v) return 1;
    return PyErr_Occurred() ? -1 : 0;
}
PyObject *PyDict_GetItemString(PyObject *o, const char *key)
{
    PyObject *k = PyUnicode_FromString(key);
    PyObject *v = k ? PyDict_GetItem(o, k) : NULL;
    Py_XDECREF(k);
    return v;
}
int PyDict_GetItemStringRef(PyObject *o, const char *key, PyObject **result)
{
    PyObject *k = PyUnicode_FromString(key);
    if (!k) { *result = NULL; return -1; }
    int r = PyDict_GetItemRef(o, k, result);
    Py_DECREF(k);
    return r;
}
int PyDict_SetItemString(PyObject *o, const char *key, PyObject *value)
{
    PyObject *k = PyUnicode_FromString(key);
    if (!k) return -1;
    int r = PyDict_SetItem(o, k, value);
    Py_DECREF(k);
    return r;
}
int PyDict_Contains(PyObject *o, PyObject *key)
{
    Py_hash_t hash = PyObject_Hash(key);
    if (hash == -1 && PyErr_Occurred()) return -1;
    Py_ssize_t at = dict_find(o, key, hash);
    return at == -2 ? -1 : at >= 0;
}
int PyDict_ContainsString(PyObject *o, const char *key)
{
    PyObject *k = PyUnicode_FromString(key);
    if (!k) return -1;
    int r = PyDict_Contains(o, k);
    Py_DECREF(k);
    return r;
}
int PyDict_DelItem(PyObject *o, PyObject *key)
{
    Py_hash_t hash = PyObject_Hash(key);
    if (hash == -1 && PyErr_Occurred()) return -1;
    Py_ssize_t at = dict_find(o, key, hash);
    if (at == -2) return -1;
    if (at < 0) { PyErr_SetObject(PyExc_KeyError, key); return -1; }
    dict_entry *e = &TABLE(o)->entries[at];
    PyObject *k = e->key, *v = e->value;
    e->key = NULL;
    e->value = NULL;
    ((PyDictObject *)o)->ma_used--;
    Py_DECREF(k);
    Py_XDECREF(v);
    return 0;
}
int PyDict_DelItemString(PyObject *o, const char *key)
{
    PyObject *k = PyUnicode_FromString(key);
    if (!k) return -1;
    int r = PyDict_DelItem(o, k);
    Py_DECREF(k);
    return r;
}
int PyDict_Pop(PyObject *o, PyObject *key, PyObject **result)
{
    PyObject *v = PyDict_GetItemWithError(o, key);
    if (!v) { if (result) *result = NULL; return PyErr_Occurred() ? -1 : 0; }
    Py_INCREF(v);
    PyDict_DelItem(o, key);
    if (result) *result = v; else Py_DECREF(v);
    return 1;
}
int PyDict_SetDefaultRef(PyObject *o, PyObject *key, PyObject *value, PyObject **result)
{
    PyObject *v = PyDict_GetItemWithError(o, key);
    if (v) { if (result) *result = Py_NewRef(v); return 1; }
    if (PyErr_Occurred() || PyDict_SetItem(o, key, value) < 0) { if (result) *result = NULL; return -1; }
    if (result) *result = Py_NewRef(value);
    return 0;
}
PyObject *PyDict_SetDefault(PyObject *o, PyObject *key, PyObject *value)
{
    PyObject *v = PyDict_GetItemWithError(o, key);
    if (v) return v;
    if (PyErr_Occurred() || PyDict_SetItem(o, key, value) < 0) return NULL;
    return value;
}
void PyDict_Clear(PyObject *o) { dict_clear_table(o); }
Py_ssize_t PyDict_Size(PyObject *o) { return ((PyDictObject *)o)->ma_used; }
int PyDict_Next(PyObject *o, Py_ssize_t *pos, PyObject **key, PyObject **value)
{
    dict_table *t = TABLE(o);
    Py_ssize_t i = *pos;
    while (i < t->count && !t->entries[i].key) i++;
    if (i >= t->count) return 0;
    if (key) *key = t->entries[i].key;
    if (value) *value = t->entries[i].value;
    *pos = i + 1;
    return 1;
}
int _PyDict_Next(PyObject *o, Py_ssize_t *pos, PyObject **key, PyObject **value, Py_hash_t *hash)
{
    Py_ssize_t before = *pos;
    int r = PyDict_Next(o, pos, key, value);
    (void)before;
    if (r && hash) *hash = TABLE(o)->entries[*pos - 1].hash;
    return r;
}
int PyDict_Merge(PyObject *a, PyObject *b, int override)
{
    if (PyDict_Check(b)) {
        Py_ssize_t pos = 0;
        PyObject *k, *v;
        while (PyDict_Next(b, &pos, &k, &v)) {
            if (!override && PyDict_Contains(a, k)) continue;
            if (PyDict_SetItem(a, k, v) < 0) return -1;
        }
        return 0;
    }
    PyObject *keys = PyMapping_Keys(b);
    if (!keys) return -1;
    PyObject *iter = PyObject_GetIter(keys), *k;
    Py_DECREF(keys);
    if (!iter) return -1;
    while ((k = PyIter_Next(iter))) {
        PyObject *v = PyObject_GetItem(b, k);
        int r = v ? ((!override && PyDict_Contains(a, k)) ? 0 : PyDict_SetItem(a, k, v)) : -1;
        Py_XDECREF(v);
        Py_DECREF(k);
        if (r < 0) { Py_DECREF(iter); return -1; }
    }
    Py_DECREF(iter);
    return PyErr_Occurred() ? -1 : 0;
}
int PyDict_Update(PyObject *a, PyObject *b) { return PyDict_Merge(a, b, 1); }
PyObject *PyDict_Copy(PyObject *o)
{
    PyObject *d = PyDict_New();
    if (d && PyDict_Merge(d, o, 1) < 0) Py_CLEAR(d);
    return d;
}
static PyObject *dict_collect(PyObject *o, int what)
{
    PyObject *l = PyList_New(0);
    Py_ssize_t pos = 0;
    PyObject *k, *v;
    while (l && PyDict_Next(o, &pos, &k, &v)) {
        PyObject *item = what == 0 ? Py_NewRef(k) : what == 1 ? Py_NewRef(v) : PyTuple_Pack(2, k, v);
        if (!item || PyList_Append(l, item) < 0) Py_CLEAR(l);
        Py_XDECREF(item);
    }
    return l;
}
PyObject *PyDict_Keys(PyObject *o) { return dict_collect(o, 0); }
PyObject *PyDict_Values(PyObject *o) { return dict_collect(o, 1); }
PyObject *PyDict_Items(PyObject *o) { return dict_collect(o, 2); }
PyObject *PyDictProxy_New(PyObject *mapping) { return Py_NewRef(mapping); }

static Py_ssize_t dict_length(PyObject *o) { return ((PyDictObject *)o)->ma_used; }
static PyObject *dict_subscript(PyObject *o, PyObject *key)
{
    PyObject *v = PyDict_GetItemWithError(o, key);
    if (!v) { if (!PyErr_Occurred()) PyErr_SetObject(PyExc_KeyError, key); return NULL; }
    return Py_NewRef(v);
}
static int dict_ass_subscript(PyObject *o, PyObject *key, PyObject *value)
{
    return value ? PyDict_SetItem(o, key, value) : PyDict_DelItem(o, key);
}
static PyMappingMethods dict_as_mapping = { .mp_length = dict_length, .mp_subscript = dict_subscript, .mp_ass_subscript = dict_ass_subscript };
static PySequenceMethods dict_as_sequence = { .sq_contains = PyDict_Contains };
PyTypeObject PyDict_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "dict", .tp_basicsize = sizeof(PyDictObject),
    .tp_dealloc = dict_dealloc, .tp_repr = up_repr, .tp_as_sequence = &dict_as_sequence,
    .tp_as_mapping = &dict_as_mapping, .tp_hash = PyObject_HashNotImplemented,
    .tp_getattro = PyObject_GenericGetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_DICT_SUBCLASS,
    .tp_richcompare = up_richcompare,
};

/* ---- slice and capsule -------------------------------------------- */

PyObject *PySlice_New(PyObject *start, PyObject *stop, PyObject *step)
{
    PySliceObject *s = simple_alloc(&PySlice_Type, sizeof(PySliceObject));
    if (!s) return NULL;
    s->start = Py_NewRef(start ? start : Py_None);
    s->stop = Py_NewRef(stop ? stop : Py_None);
    s->step = Py_NewRef(step ? step : Py_None);
    return (PyObject *)s;
}
static void slice_dealloc(PyObject *o)
{
    PySliceObject *s = (PySliceObject *)o;
    Py_DECREF(s->start); Py_DECREF(s->stop); Py_DECREF(s->step);
    simple_dealloc(o);
}
int PySlice_Unpack(PyObject *o, Py_ssize_t *start, Py_ssize_t *stop, Py_ssize_t *step)
{
    PySliceObject *s = (PySliceObject *)o;
    *step = 1;
    if (s->step != Py_None) {
        *step = PyNumber_AsSsize_t(s->step, NULL);
        if (*step == -1 && PyErr_Occurred()) return -1;
        if (*step == 0) { PyErr_SetString(PyExc_ValueError, "slice step cannot be zero"); return -1; }
    }
    *start = s->start == Py_None ? (*step < 0 ? PY_SSIZE_T_MAX : 0) : PyNumber_AsSsize_t(s->start, NULL);
    if (*start == -1 && PyErr_Occurred()) return -1;
    *stop = s->stop == Py_None ? (*step < 0 ? PY_SSIZE_T_MIN : PY_SSIZE_T_MAX) : PyNumber_AsSsize_t(s->stop, NULL);
    if (*stop == -1 && PyErr_Occurred()) return -1;
    return 0;
}
Py_ssize_t PySlice_AdjustIndices(Py_ssize_t length, Py_ssize_t *start, Py_ssize_t *stop, Py_ssize_t step)
{
    if (*start < 0) { *start += length; if (*start < 0) *start = step < 0 ? -1 : 0; }
    else if (*start >= length) *start = step < 0 ? length - 1 : length;
    if (*stop < 0) { *stop += length; if (*stop < 0) *stop = step < 0 ? -1 : 0; }
    else if (*stop >= length) *stop = step < 0 ? length - 1 : length;
    if (step < 0) return *stop < *start ? (*start - *stop - 1) / (-step) + 1 : 0;
    return *start < *stop ? (*stop - *start - 1) / step + 1 : 0;
}
#undef PySlice_GetIndicesEx
int PySlice_GetIndicesEx(PyObject *o, Py_ssize_t length, Py_ssize_t *start, Py_ssize_t *stop, Py_ssize_t *step, Py_ssize_t *count)
{
    if (PySlice_Unpack(o, start, stop, step) < 0) return -1;
    *count = PySlice_AdjustIndices(length, start, stop, *step);
    return 0;
}
PyTypeObject PySlice_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "slice", .tp_basicsize = sizeof(PySliceObject), .tp_dealloc = slice_dealloc,
    .tp_repr = up_repr, .tp_hash = PyObject_HashNotImplemented, .tp_getattro = PyObject_GenericGetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT, .tp_richcompare = up_richcompare,
};

typedef struct {
    PyObject_HEAD
    void *pointer;
    const char *name;
    void *context;
    PyCapsule_Destructor destructor;
} egpy_capsule;

PyObject *PyCapsule_New(void *pointer, const char *name, PyCapsule_Destructor destructor)
{
    if (!pointer) { PyErr_SetString(PyExc_ValueError, "PyCapsule_New called with null pointer"); return NULL; }
    egpy_capsule *c = simple_alloc(&PyCapsule_Type, sizeof(egpy_capsule));
    if (!c) return NULL;
    c->pointer = pointer;
    c->name = name;
    c->destructor = destructor;
    return (PyObject *)c;
}
static void capsule_dealloc(PyObject *o)
{
    egpy_capsule *c = (egpy_capsule *)o;
    if (c->destructor) c->destructor(o);
    simple_dealloc(o);
}
static int capsule_ok(PyObject *o, const char *name)
{
    if (!o || !PyCapsule_CheckExact(o)) return 0;
    const char *own = ((egpy_capsule *)o)->name;
    return own == name || (own && name && !strcmp(own, name));
}
int PyCapsule_IsValid(PyObject *o, const char *name) { return capsule_ok(o, name) && ((egpy_capsule *)o)->pointer; }
void *PyCapsule_GetPointer(PyObject *o, const char *name)
{
    if (!capsule_ok(o, name)) { PyErr_SetString(PyExc_ValueError, "PyCapsule_GetPointer called with incorrect name"); return NULL; }
    return ((egpy_capsule *)o)->pointer;
}
const char *PyCapsule_GetName(PyObject *o) { return ((egpy_capsule *)o)->name; }
void *PyCapsule_GetContext(PyObject *o) { return ((egpy_capsule *)o)->context; }
PyCapsule_Destructor PyCapsule_GetDestructor(PyObject *o) { return ((egpy_capsule *)o)->destructor; }
int PyCapsule_SetPointer(PyObject *o, void *p) { ((egpy_capsule *)o)->pointer = p; return 0; }
int PyCapsule_SetName(PyObject *o, const char *name) { ((egpy_capsule *)o)->name = name; return 0; }
int PyCapsule_SetContext(PyObject *o, void *context) { ((egpy_capsule *)o)->context = context; return 0; }
int PyCapsule_SetDestructor(PyObject *o, PyCapsule_Destructor d) { ((egpy_capsule *)o)->destructor = d; return 0; }
int _PyCapsule_SetTraverse(PyObject *o, traverseproc traverse, inquiry clear) { (void)o; (void)traverse; (void)clear; return 0; }
void *PyCapsule_Import(const char *name, int no_block)
{
    (void)no_block;
    /* A capsule of a C module that is part of CPython itself. */
    void *builtin = egpy_builtin_capsule(name);
    if (builtin || PyErr_Occurred()) return builtin;
    char *copy = strdup(name), *dot = strrchr(copy, '.');
    void *result = NULL;
    if (dot) {
        *dot = 0;
        PyObject *module = PyImport_ImportModule(copy);
        PyObject *capsule = module ? PyObject_GetAttrString(module, dot + 1) : NULL;
        if (capsule) result = PyCapsule_GetPointer(capsule, name);
        Py_XDECREF(capsule);
        Py_XDECREF(module);
    } else {
        PyErr_SetString(PyExc_AttributeError, "PyCapsule_Import needs a dotted name");
    }
    free(copy);
    return result;
}
PyTypeObject PyCapsule_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "PyCapsule", .tp_basicsize = sizeof(egpy_capsule), .tp_dealloc = capsule_dealloc,
    .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT,
};

/* ---- Builtin functions -------------------------------------------- */

static void cfunction_dealloc(PyObject *o)
{
    PyCFunctionObject *f = (PyCFunctionObject *)o;
    Py_XDECREF(f->m_self);
    Py_XDECREF(f->m_module);
    simple_dealloc(o);
}

PyObject *PyCMethod_New(PyMethodDef *ml, PyObject *self, PyObject *module, PyTypeObject *cls)
{
    int method = (ml->ml_flags & METH_METHOD) != 0;
    PyCFunctionObject *f = simple_alloc(method ? &PyCMethod_Type : &PyCFunction_Type,
                                        method ? sizeof(PyCMethodObject) : sizeof(PyCFunctionObject));
    if (!f) return NULL;
    f->m_ml = ml;
    f->m_self = Py_XNewRef(self);
    f->m_module = Py_XNewRef(module);
    if (method) ((PyCMethodObject *)f)->mm_class = cls;
    return (PyObject *)f;
}
#undef PyCFunction_NewEx
#undef PyCFunction_New
PyObject *PyCFunction_NewEx(PyMethodDef *ml, PyObject *self, PyObject *module) { return PyCMethod_New(ml, self, module, NULL); }
PyObject *PyCFunction_New(PyMethodDef *ml, PyObject *self) { return PyCMethod_New(ml, self, NULL, NULL); }
PyCFunction PyCFunction_GetFunction(PyObject *o) { return ((PyCFunctionObject *)o)->m_ml->ml_meth; }
PyObject *PyCFunction_GetSelf(PyObject *o) { return ((PyCFunctionObject *)o)->m_self; }
int PyCFunction_GetFlags(PyObject *o) { return ((PyCFunctionObject *)o)->m_ml->ml_flags; }

static PyObject *cfunction_call(PyObject *o, PyObject *args, PyObject *kwds)
{
    PyCFunctionObject *f = (PyCFunctionObject *)o;
    PyMethodDef *ml = f->m_ml;
    PyObject *self = f->m_self;
    int flags = ml->ml_flags & (METH_VARARGS | METH_KEYWORDS | METH_NOARGS | METH_O | METH_FASTCALL | METH_METHOD);
    Py_ssize_t n = PyTuple_GET_SIZE(args);
    Py_ssize_t nkw = kwds ? PyDict_Size(kwds) : 0;
    if (nkw && !(flags & METH_KEYWORDS)) {
        PyErr_Format(PyExc_TypeError, "%s() takes no keyword arguments", ml->ml_name);
        return NULL;
    }
    switch (flags) {
    case METH_VARARGS: return ml->ml_meth(self, args);
    case METH_VARARGS | METH_KEYWORDS: return ((PyCFunctionWithKeywords)(void (*)(void))ml->ml_meth)(self, args, kwds);
    case METH_NOARGS:
        if (n) { PyErr_Format(PyExc_TypeError, "%s() takes no arguments (%zd given)", ml->ml_name, n); return NULL; }
        return ml->ml_meth(self, NULL);
    case METH_O:
        if (n != 1) { PyErr_Format(PyExc_TypeError, "%s() takes exactly one argument (%zd given)", ml->ml_name, n); return NULL; }
        return ml->ml_meth(self, PyTuple_GET_ITEM(args, 0));
    case METH_FASTCALL:
        return ((PyCFunctionFast)(void (*)(void))ml->ml_meth)(self, ((PyTupleObject *)args)->ob_item, n);
    case METH_FASTCALL | METH_KEYWORDS:
    case METH_FASTCALL | METH_KEYWORDS | METH_METHOD: {
        /* Positional arguments, then keyword values, with a tuple of names. */
        PyObject **stack = malloc(sizeof(PyObject *) * (size_t)(n + nkw + 1));
        PyObject *names = nkw ? PyTuple_New(nkw) : NULL;
        memcpy(stack, ((PyTupleObject *)args)->ob_item, sizeof(PyObject *) * (size_t)n);
        Py_ssize_t pos = 0, i = 0;
        PyObject *k, *v;
        while (nkw && PyDict_Next(kwds, &pos, &k, &v)) {
            PyTuple_SET_ITEM(names, i, Py_NewRef(k));
            stack[n + i++] = v;
        }
        PyObject *r = (flags & METH_METHOD)
            ? ((PyCMethod)(void (*)(void))ml->ml_meth)(self, ((PyCMethodObject *)f)->mm_class, stack, (size_t)n, names)
            : ((PyCFunctionFastWithKeywords)(void (*)(void))ml->ml_meth)(self, stack, n, names);
        Py_XDECREF(names);
        free(stack);
        return r;
    }
    default:
        PyErr_Format(PyExc_SystemError, "%s() has unsupported calling flags %d", ml->ml_name, ml->ml_flags);
        return NULL;
    }
}

static PyObject *cfunction_repr(PyObject *o)
{
    PyCFunctionObject *f = (PyCFunctionObject *)o;
    if (!f->m_self || PyModule_Check(f->m_self)) return PyUnicode_FromFormat("<built-in function %s>", f->m_ml->ml_name);
    return PyUnicode_FromFormat("<built-in method %s of %s object at %p>", f->m_ml->ml_name,
                                Py_TYPE(f->m_self)->tp_name, (void *)f->m_self);
}

static PyObject *cfunction_get_name(PyObject *o, void *closure) { (void)closure; return PyUnicode_FromString(((PyCFunctionObject *)o)->m_ml->ml_name); }
static PyObject *cfunction_get_doc(PyObject *o, void *closure)
{
    (void)closure;
    const char *doc = ((PyCFunctionObject *)o)->m_ml->ml_doc;
    return doc ? PyUnicode_FromString(doc) : Py_NewRef(Py_None);
}
static PyObject *cfunction_get_self(PyObject *o, void *closure)
{
    (void)closure;
    PyObject *self = ((PyCFunctionObject *)o)->m_self;
    return Py_NewRef(self ? self : Py_None);
}
static PyObject *cfunction_get_module(PyObject *o, void *closure)
{
    (void)closure;
    PyObject *m = ((PyCFunctionObject *)o)->m_module;
    return Py_NewRef(m ? m : Py_None);
}
static int cfunction_set_module(PyObject *o, PyObject *value, void *closure)
{
    (void)closure;
    PyCFunctionObject *f = (PyCFunctionObject *)o;
    Py_XSETREF(f->m_module, Py_XNewRef(value));
    return 0;
}
static PyGetSetDef cfunction_getset[] = {
    { "__name__", cfunction_get_name, NULL, NULL, NULL },
    { "__qualname__", cfunction_get_name, NULL, NULL, NULL },
    { "__doc__", cfunction_get_doc, NULL, NULL, NULL },
    { "__self__", cfunction_get_self, NULL, NULL, NULL },
    { "__module__", cfunction_get_module, cfunction_set_module, NULL, NULL },
    { NULL, NULL, NULL, NULL, NULL }
};

PyTypeObject PyCFunction_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "builtin_function_or_method", .tp_basicsize = sizeof(PyCFunctionObject),
    .tp_dealloc = cfunction_dealloc, .tp_repr = cfunction_repr, .tp_hash = object_hash,
    .tp_call = cfunction_call, .tp_getattro = PyObject_GenericGetAttr, .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_richcompare = object_richcompare, .tp_getset = cfunction_getset,
};
PyTypeObject PyCMethod_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "builtin_method", .tp_basicsize = sizeof(PyCMethodObject), .tp_base = &PyCFunction_Type,
    .tp_dealloc = cfunction_dealloc, .tp_flags = Py_TPFLAGS_DEFAULT,
};

/* ---- Modules ------------------------------------------------------ */

/* CPython's internal PyModuleObject. Its own extension modules read
   md_state and md_def through inlined accessors. */
typedef struct {
    PyObject_HEAD
    PyObject *md_dict;
    PyModuleDef *md_def;
    void *md_state;
    PyObject *md_weaklist;
    PyObject *md_name;
} egpy_module;

static void module_dealloc(PyObject *o)
{
    egpy_module *m = (egpy_module *)o;
    if (m->md_def && m->md_def->m_free) m->md_def->m_free(o);
    Py_XDECREF(m->md_dict);
    Py_XDECREF(m->md_name);
    free(m->md_state);
    simple_dealloc(o);
}

static PyObject *module_getattro(PyObject *o, PyObject *name)
{
    PyObject *v = PyDict_GetItemWithError(((egpy_module *)o)->md_dict, name);
    if (v) return Py_NewRef(v);
    if (PyErr_Occurred()) return NULL;
    const char *text = PyUnicode_AsUTF8(name);
    if (text && !strcmp(text, "__dict__")) return Py_NewRef(((egpy_module *)o)->md_dict);
    PyErr_Format(PyExc_AttributeError, "module '%U' has no attribute '%U'", ((egpy_module *)o)->md_name, name);
    return NULL;
}
static int module_setattro(PyObject *o, PyObject *name, PyObject *value)
{
    PyObject *dict = ((egpy_module *)o)->md_dict;
    return value ? PyDict_SetItem(dict, name, value) : PyDict_DelItem(dict, name);
}
static PyObject *module_repr(PyObject *o) { return PyUnicode_FromFormat("<module '%U'>", ((egpy_module *)o)->md_name); }

PyTypeObject PyModule_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "module", .tp_basicsize = sizeof(egpy_module), .tp_dealloc = module_dealloc,
    .tp_repr = module_repr, .tp_hash = object_hash, .tp_getattro = module_getattro,
    .tp_setattro = module_setattro, .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE,
    .tp_richcompare = object_richcompare,
};
PyTypeObject PyModuleDef_Type = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "moduledef", .tp_basicsize = sizeof(PyModuleDef), .tp_dealloc = immortal_dealloc,
    .tp_flags = Py_TPFLAGS_DEFAULT,
};

PyObject *PyModule_NewObject(PyObject *name)
{
    egpy_module *m = simple_alloc(&PyModule_Type, sizeof(egpy_module));
    if (!m) return NULL;
    m->md_dict = PyDict_New();
    m->md_name = Py_NewRef(name);
    PyDict_SetItemString(m->md_dict, "__name__", name);
    return (PyObject *)m;
}
PyObject *PyModule_New(const char *name)
{
    PyObject *n = PyUnicode_FromString(name);
    PyObject *m = n ? PyModule_NewObject(n) : NULL;
    Py_XDECREF(n);
    return m;
}

int PyModule_AddFunctions(PyObject *module, PyMethodDef *functions)
{
    PyObject *name = ((egpy_module *)module)->md_name;
    for (PyMethodDef *ml = functions; ml && ml->ml_name; ml++) {
        PyObject *f = PyCMethod_New(ml, module, name, NULL);
        if (!f) return -1;
        int r = PyDict_SetItemString(((egpy_module *)module)->md_dict, ml->ml_name, f);
        Py_DECREF(f);
        if (r < 0) return -1;
    }
    return 0;
}
int PyModule_SetDocString(PyObject *module, const char *doc)
{
    PyObject *d = PyUnicode_FromString(doc);
    if (!d) return -1;
    int r = PyDict_SetItemString(((egpy_module *)module)->md_dict, "__doc__", d);
    Py_DECREF(d);
    return r;
}

static PyObject *module_from_def(PyModuleDef *def, const char *name)
{
    PyObject *module = PyModule_New(name ? name : def->m_name);
    if (!module) return NULL;
    egpy_module *m = (egpy_module *)module;
    m->md_def = def;
    if (def->m_size > 0) m->md_state = calloc(1, (size_t)def->m_size);
    if (def->m_methods && PyModule_AddFunctions(module, def->m_methods) < 0) { Py_DECREF(module); return NULL; }
    if (def->m_doc && PyModule_SetDocString(module, def->m_doc) < 0) { Py_DECREF(module); return NULL; }
    return module;
}

PyObject *PyModule_Create2(PyModuleDef *def, int api_version)
{
    (void)api_version;
    return module_from_def(def, NULL);
}
PyObject *_PyModule_CreateInitialized(PyModuleDef *def, int api_version) { return PyModule_Create2(def, api_version); }

PyObject *PyModuleDef_Init(PyModuleDef *def)
{
    Py_SET_TYPE(def, &PyModuleDef_Type);
    ((PyObject *)def)->ob_refcnt = _Py_IMMORTAL_INITIAL_REFCNT;
    return (PyObject *)def;
}

int PyModule_ExecDef(PyObject *module, PyModuleDef *def)
{
    for (PyModuleDef_Slot *s = def->m_slots; s && s->slot; s++)
        if (s->slot == Py_mod_exec && ((int (*)(PyObject *))s->value)(module) < 0) {
            if (!PyErr_Occurred()) PyErr_Format(PyExc_SystemError, "execution of module %s failed without setting an exception", def->m_name);
            return -1;
        }
    return 0;
}

/* The module for what a PyInit function returned: a module, or a
   definition to create one from (multi-phase initialization). */
PyObject *egpy_finish_module(PyObject *result, const char *name)
{
    if (!result) return NULL;
    if (Py_TYPE(result) != &PyModuleDef_Type) return result;
    PyModuleDef *def = (PyModuleDef *)result;
    PyObject *module = NULL;
    for (PyModuleDef_Slot *s = def->m_slots; s && s->slot; s++)
        if (s->slot == Py_mod_create) {
            PyObject *spec = PyModule_New(name);     /* stands in for the ModuleSpec */
            module = ((PyObject *(*)(PyObject *, PyModuleDef *))s->value)(spec, def);
            Py_XDECREF(spec);
            if (!module) return NULL;
        }
    if (!module) module = module_from_def(def, name);
    if (!module) return NULL;
    if (PyModule_Check(module) && PyModule_ExecDef(module, def) < 0) { Py_DECREF(module); return NULL; }
    return module;
}

PyObject *PyModule_GetDict(PyObject *module) { return ((egpy_module *)module)->md_dict; }
void *PyModule_GetState(PyObject *module) { return PyModule_Check(module) ? ((egpy_module *)module)->md_state : NULL; }
PyModuleDef *PyModule_GetDef(PyObject *module) { return PyModule_Check(module) ? ((egpy_module *)module)->md_def : NULL; }
PyObject *PyModule_GetNameObject(PyObject *module) { return Py_NewRef(((egpy_module *)module)->md_name); }
const char *PyModule_GetName(PyObject *module) { return PyUnicode_AsUTF8(((egpy_module *)module)->md_name); }
PyObject *PyModule_GetFilenameObject(PyObject *module)
{
    PyObject *f = PyDict_GetItemString(((egpy_module *)module)->md_dict, "__file__");
    if (!f) { PyErr_SetString(PyExc_SystemError, "module filename missing"); return NULL; }
    return Py_NewRef(f);
}

int PyModule_AddObjectRef(PyObject *module, const char *name, PyObject *value)
{
    if (!value) {
        if (!PyErr_Occurred()) PyErr_SetString(PyExc_SystemError, "PyModule_AddObjectRef() must be called with an exception raised if value is NULL");
        return -1;
    }
    return PyDict_SetItemString(((egpy_module *)module)->md_dict, name, value);
}
int PyModule_Add(PyObject *module, const char *name, PyObject *value)
{
    int r = PyModule_AddObjectRef(module, name, value);
    Py_XDECREF(value);
    return r;
}
int PyModule_AddObject(PyObject *module, const char *name, PyObject *value)
{
    int r = PyModule_AddObjectRef(module, name, value);
    if (r == 0) Py_DECREF(value);
    return r;
}
int PyModule_AddIntConstant(PyObject *module, const char *name, long value) { return PyModule_Add(module, name, PyLong_FromLong(value)); }
int PyModule_AddStringConstant(PyObject *module, const char *name, const char *value) { return PyModule_Add(module, name, PyUnicode_FromString(value)); }
int PyModule_AddType(PyObject *module, PyTypeObject *type)
{
    if (!(type->tp_flags & Py_TPFLAGS_READY) && PyType_Ready(type) < 0) return -1;
    return PyModule_AddObjectRef(module, _PyType_Name(type), (PyObject *)type);
}
int PyState_AddModule(PyObject *module, PyModuleDef *def) { (void)module; (void)def; return 0; }
int PyState_RemoveModule(PyModuleDef *def) { (void)def; return 0; }
PyObject *PyState_FindModule(PyModuleDef *def) { (void)def; return NULL; }
int PyUnstable_Module_SetGIL(PyObject *module, void *gil) { (void)module; (void)gil; return 0; }

/* ---- Exceptions --------------------------------------------------- */

static PyObject *exception_new(PyTypeObject *type, PyObject *args, PyObject *kwds)
{
    (void)kwds;
    PyBaseExceptionObject *e = (PyBaseExceptionObject *)type->tp_alloc(type, 0);
    if (!e) return NULL;
    e->args = Py_NewRef(args);
    return (PyObject *)e;
}
static int exception_init(PyObject *self, PyObject *args, PyObject *kwds)
{
    (void)kwds;
    Py_XSETREF(((PyBaseExceptionObject *)self)->args, Py_NewRef(args));
    return 0;
}
static void exception_dealloc(PyObject *o)
{
    PyBaseExceptionObject *e = (PyBaseExceptionObject *)o;
    PyTypeObject *type = Py_TYPE(o);
    Py_XDECREF(e->dict); Py_XDECREF(e->args); Py_XDECREF(e->notes); Py_XDECREF(e->traceback);
    Py_XDECREF(e->context); Py_XDECREF(e->cause);
    type->tp_free(o);
    if (type->tp_flags & Py_TPFLAGS_HEAPTYPE) Py_DECREF(type);
}
static PyObject *exception_str(PyObject *o)
{
    PyObject *args = ((PyBaseExceptionObject *)o)->args;
    Py_ssize_t n = args ? PyTuple_GET_SIZE(args) : 0;
    if (n == 0) return PyUnicode_FromString("");
    if (n == 1) return PyObject_Str(PyTuple_GET_ITEM(args, 0));
    return PyObject_Str(args);
}
static PyObject *exception_repr(PyObject *o)
{
    return PyUnicode_FromFormat("%s(%S)", _PyType_Name(Py_TYPE(o)), ((PyBaseExceptionObject *)o)->args);
}
static PyMemberDef exception_members[] = {
    { "args", _Py_T_OBJECT, offsetof(PyBaseExceptionObject, args), 0, NULL },
    { "__cause__", _Py_T_OBJECT, offsetof(PyBaseExceptionObject, cause), 0, NULL },
    { "__context__", _Py_T_OBJECT, offsetof(PyBaseExceptionObject, context), 0, NULL },
    { "__traceback__", _Py_T_OBJECT, offsetof(PyBaseExceptionObject, traceback), 0, NULL },
    { NULL, 0, 0, 0, NULL }
};

/* Room for the largest builtin exception struct, so a C subclass of any
   of them can add fields after it. */
#define EXCEPTION_SIZE sizeof(PyOSErrorObject)

static PyTypeObject exc_BaseException = {
    PyVarObject_HEAD_INIT(&PyType_Type, 0)
    .tp_name = "BaseException", .tp_basicsize = EXCEPTION_SIZE, .tp_dealloc = exception_dealloc,
    .tp_repr = exception_repr, .tp_str = exception_str, .tp_getattro = PyObject_GenericGetAttr,
    .tp_setattro = PyObject_GenericSetAttr,
    .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_BASE_EXC_SUBCLASS,
    .tp_members = exception_members, .tp_dictoffset = offsetof(PyBaseExceptionObject, dict),
    .tp_init = exception_init, .tp_new = exception_new,
};
PyObject *PyExc_BaseException = (PyObject *)&exc_BaseException;

#define EXCEPTION(name, base) \
    static PyTypeObject exc_##name = { \
        PyVarObject_HEAD_INIT(&PyType_Type, 0) \
        .tp_name = #name, .tp_basicsize = EXCEPTION_SIZE, \
        .tp_flags = Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE | Py_TPFLAGS_BASE_EXC_SUBCLASS, \
        .tp_base = &exc_##base, \
    }; \
    PyObject *PyExc_##name = (PyObject *)&exc_##name;
#include "exceptions.inc"
#undef EXCEPTION
PyObject *PyExc_EnvironmentError = (PyObject *)&exc_OSError;
PyObject *PyExc_IOError = (PyObject *)&exc_OSError;

PyObject *egpy_new_exception(PyObject *type, PyObject *args)
{
    PyObject *tuple = !args ? PyTuple_New(0) : PyTuple_Check(args) ? Py_NewRef(args) : PyTuple_Pack(1, args);
    if (!tuple) return NULL;
    PyObject *e = PyObject_Call(type, tuple, NULL);
    Py_DECREF(tuple);
    return e;
}

PyObject *PyException_GetArgs(PyObject *e) { return Py_NewRef(((PyBaseExceptionObject *)e)->args); }
void PyException_SetArgs(PyObject *e, PyObject *args) { Py_XSETREF(((PyBaseExceptionObject *)e)->args, Py_NewRef(args)); }
PyObject *PyException_GetTraceback(PyObject *e) { return Py_XNewRef(((PyBaseExceptionObject *)e)->traceback); }
int PyException_SetTraceback(PyObject *e, PyObject *tb)
{
    Py_XSETREF(((PyBaseExceptionObject *)e)->traceback, tb == Py_None ? NULL : Py_XNewRef(tb));
    return 0;
}
PyObject *PyException_GetCause(PyObject *e) { return Py_XNewRef(((PyBaseExceptionObject *)e)->cause); }
void PyException_SetCause(PyObject *e, PyObject *cause)
{
    ((PyBaseExceptionObject *)e)->suppress_context = 1;
    Py_XSETREF(((PyBaseExceptionObject *)e)->cause, cause);
}
PyObject *PyException_GetContext(PyObject *e) { return Py_XNewRef(((PyBaseExceptionObject *)e)->context); }
void PyException_SetContext(PyObject *e, PyObject *context) { Py_XSETREF(((PyBaseExceptionObject *)e)->context, context); }

/* ---- The table of types both sides know by index ------------------ */

PyTypeObject *egpy_builtin_types[] = {
    &PyBaseObject_Type, &PyType_Type, &PyLong_Type, &PyBool_Type, &PyFloat_Type, &PyComplex_Type,
    &PyUnicode_Type, &PyBytes_Type, &PyByteArray_Type, &PyTuple_Type, &PyList_Type, &PyDict_Type,
    &PySlice_Type, &_PyNone_Type, &_PyNotImplemented_Type, &PyEllipsis_Type, &PyModule_Type,
    &PyCFunction_Type, &PyCMethod_Type, &PyMethodDescr_Type, &PyMemberDescr_Type, &PyGetSetDescr_Type,
    &PyClassMethodDescr_Type, &PyCapsule_Type, &PyModuleDef_Type, &PySet_Type, &PyFrozenSet_Type,
    &PyMemoryView_Type, &PyMethod_Type, &PySeqIter_Type, &PyContextVar_Type, &PyDictProxy_Type,
    /* Exceptions follow, in the order of exceptions.inc. */
    &exc_BaseException,
#define EXCEPTION(name, base) &exc_##name,
#include "exceptions.inc"
#undef EXCEPTION
};
int egpy_builtin_type_count = sizeof(egpy_builtin_types) / sizeof(egpy_builtin_types[0]);

int egpy_builtin_type_index(PyTypeObject *t)
{
    for (int i = 0; i < egpy_builtin_type_count; i++)
        if (egpy_builtin_types[i] == t) return i;
    return -1;
}

const char *egpy_builtin_type_name(int i) { return egpy_builtin_types[i]->tp_name; }

void egpy_init_types(void)
{
    for (int i = 0; i < egpy_builtin_type_count; i++)
        if (PyType_Ready(egpy_builtin_types[i]) < 0) egpy_fatal("cannot initialize a builtin type");
    if (PyType_Ready(&EgpyProxy_Type) < 0) egpy_fatal("cannot initialize the proxy type");
}
