/* SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0 */

/* The abstract object API, calls, the error indicator, argument parsing
   and value building. */

#include "egpy.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

/* ---- The error indicator ------------------------------------------ */

static PyObject *current_exception;     /* the raised exception instance, or NULL */

PyObject *PyErr_Occurred(void)
{
    return current_exception ? (PyObject *)Py_TYPE(current_exception) : NULL;
}

void PyErr_Clear(void) { Py_CLEAR(current_exception); }

void PyErr_SetRaisedException(PyObject *e)
{
    Py_XSETREF(current_exception, e);
}

PyObject *PyErr_GetRaisedException(void)
{
    PyObject *e = current_exception;
    current_exception = NULL;
    return e;
}

void PyErr_SetObject(PyObject *type, PyObject *value)
{
    PyObject *e;
    if (value && PyExceptionInstance_Check(value)) e = Py_NewRef(value);
    else e = egpy_new_exception(type, value == Py_None ? NULL : value);
    if (!e) return;                       /* the failure is now the error */
    if (current_exception && current_exception != e && !((PyBaseExceptionObject *)e)->context)
        ((PyBaseExceptionObject *)e)->context = Py_NewRef(current_exception);
    PyErr_SetRaisedException(e);
}

void PyErr_SetNone(PyObject *type) { PyErr_SetObject(type, NULL); }

void PyErr_SetString(PyObject *type, const char *message)
{
    PyObject *text = PyUnicode_FromString(message);
    PyErr_SetObject(type, text);
    Py_XDECREF(text);
}

PyObject *PyErr_FormatV(PyObject *type, const char *format, va_list va)
{
    PyObject *text = PyUnicode_FromFormatV(format, va);
    PyErr_Clear();
    PyErr_SetObject(type, text);
    Py_XDECREF(text);
    return NULL;
}

PyObject *PyErr_Format(PyObject *type, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    PyErr_FormatV(type, format, va);
    va_end(va);
    return NULL;
}

PyObject *PyErr_NoMemory(void) { PyErr_SetNone(PyExc_MemoryError); return NULL; }
int PyErr_BadArgument(void) { PyErr_SetString(PyExc_TypeError, "bad argument type for built-in operation"); return 0; }
void _PyErr_BadInternalCall(const char *file, int line) { PyErr_Format(PyExc_SystemError, "%s:%d: bad argument to internal function", file, line); }
#undef PyErr_BadInternalCall
void PyErr_BadInternalCall(void) { PyErr_SetString(PyExc_SystemError, "bad argument to internal function"); }

int PyErr_GivenExceptionMatches(PyObject *given, PyObject *type)
{
    if (!given || !type) return 0;
    if (PyExceptionInstance_Check(given)) given = (PyObject *)Py_TYPE(given);
    if (PyTuple_Check(type)) {
        for (Py_ssize_t i = 0; i < PyTuple_GET_SIZE(type); i++)
            if (PyErr_GivenExceptionMatches(given, PyTuple_GET_ITEM(type, i))) return 1;
        return 0;
    }
    if (PyType_Check(given) && PyType_Check(type)) return PyType_IsSubtype((PyTypeObject *)given, (PyTypeObject *)type);
    return given == type;
}
int PyErr_ExceptionMatches(PyObject *type) { return PyErr_GivenExceptionMatches(PyErr_Occurred(), type); }

void PyErr_Fetch(PyObject **type, PyObject **value, PyObject **traceback)
{
    PyObject *e = PyErr_GetRaisedException();
    *value = e;
    *type = e ? Py_NewRef((PyObject *)Py_TYPE(e)) : NULL;
    *traceback = NULL;
}
void PyErr_Restore(PyObject *type, PyObject *value, PyObject *traceback)
{
    Py_XDECREF(traceback);
    if (!type) { Py_XDECREF(value); PyErr_Clear(); return; }
    if (value && PyExceptionInstance_Check(value)) PyErr_SetRaisedException(value);
    else { PyErr_SetObject(type, value); Py_XDECREF(value); }
    Py_DECREF(type);
}
void PyErr_NormalizeException(PyObject **type, PyObject **value, PyObject **traceback)
{
    (void)traceback;
    if (*type && (!*value || !PyExceptionInstance_Check(*value))) {
        PyObject *e = egpy_new_exception(*type, *value);
        Py_XSETREF(*value, e);
    }
}
PyObject *PyErr_GetHandledException(void) { return NULL; }
void PyErr_SetHandledException(PyObject *e) { (void)e; }
void PyErr_GetExcInfo(PyObject **type, PyObject **value, PyObject **traceback) { *type = *value = *traceback = NULL; }
void PyErr_SetExcInfo(PyObject *type, PyObject *value, PyObject *traceback) { Py_XDECREF(type); Py_XDECREF(value); Py_XDECREF(traceback); }

PyObject *PyErr_SetFromErrnoWithFilenameObjects(PyObject *type, PyObject *name, PyObject *name2)
{
    int code = errno;
    PyObject *message = PyUnicode_FromString(strerror(code));
    PyObject *number = PyLong_FromLong(code);
    PyObject *args = name2 ? PyTuple_Pack(5, number, message, name ? name : Py_None, Py_None, name2)
        : name ? PyTuple_Pack(3, number, message, name) : PyTuple_Pack(2, number, message);
    /* The class for this errno, as OSError(errno, ...) chooses in CPython. */
    if (type == PyExc_OSError) {
        switch (code) {
        case ENOENT: type = PyExc_FileNotFoundError; break;
        case EEXIST: type = PyExc_FileExistsError; break;
        case EACCES: case EPERM: type = PyExc_PermissionError; break;
        case EISDIR: type = PyExc_IsADirectoryError; break;
        case ENOTDIR: type = PyExc_NotADirectoryError; break;
        case EINTR: type = PyExc_InterruptedError; break;
        case EAGAIN: case EALREADY: case EINPROGRESS: type = PyExc_BlockingIOError; break;
        case EPIPE: case ESHUTDOWN: type = PyExc_BrokenPipeError; break;
        case ECONNABORTED: type = PyExc_ConnectionAbortedError; break;
        case ECONNREFUSED: type = PyExc_ConnectionRefusedError; break;
        case ECONNRESET: type = PyExc_ConnectionResetError; break;
        case ETIMEDOUT: type = PyExc_TimeoutError; break;
        case ECHILD: type = PyExc_ChildProcessError; break;
        case ESRCH: type = PyExc_ProcessLookupError; break;
        }
    }
    if (args) PyErr_SetObject(type, args);
    Py_XDECREF(args); Py_XDECREF(message); Py_XDECREF(number);
    return NULL;
}
PyObject *PyErr_SetFromErrnoWithFilenameObject(PyObject *type, PyObject *name) { return PyErr_SetFromErrnoWithFilenameObjects(type, name, NULL); }
PyObject *PyErr_SetFromErrno(PyObject *type) { return PyErr_SetFromErrnoWithFilenameObjects(type, NULL, NULL); }
PyObject *PyErr_SetFromErrnoWithFilename(PyObject *type, const char *name)
{
    PyObject *n = name ? PyUnicode_FromString(name) : NULL;
    PyErr_SetFromErrnoWithFilenameObjects(type, n, NULL);
    Py_XDECREF(n);
    return NULL;
}

PyObject *PyErr_NewException(const char *name, PyObject *base, PyObject *dict)
{
    (void)dict;
    if (!base) base = PyExc_Exception;
    PyObject *bases = PyTuple_Check(base) ? Py_NewRef(base) : PyTuple_Pack(1, base);
    PyType_Slot slots[] = { { 0, NULL } };
    PyType_Spec spec = { name, (int)((PyTypeObject *)PyTuple_GET_ITEM(bases, 0))->tp_basicsize, 0,
                         Py_TPFLAGS_DEFAULT | Py_TPFLAGS_BASETYPE, slots };
    PyObject *type = PyType_FromSpecWithBases(&spec, bases);
    Py_DECREF(bases);
    return type;
}
PyObject *PyErr_NewExceptionWithDoc(const char *name, const char *doc, PyObject *base, PyObject *dict)
{
    (void)doc;
    return PyErr_NewException(name, base, dict);
}

int PyErr_CheckSignals(void) { return 0; }
void PyErr_SetInterrupt(void) {}
int PyErr_WarnEx(PyObject *category, const char *message, Py_ssize_t stack_level)
{
    (void)stack_level;
    PyObject *text = PyUnicode_FromString(message);
    PyObject *r = text ? egpy_up(OP_WARN, 0, category ? category : PyExc_RuntimeWarning, text, NULL) : NULL;
    Py_XDECREF(text);
    if (!r) return -1;
    Py_DECREF(r);
    return 0;
}
int PyErr_WarnFormat(PyObject *category, Py_ssize_t stack_level, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    PyObject *text = PyUnicode_FromFormatV(format, va);
    va_end(va);
    if (!text) return -1;
    int r = PyErr_WarnEx(category, PyUnicode_AsUTF8(text), stack_level);
    Py_DECREF(text);
    return r;
}
int PyErr_ResourceWarning(PyObject *source, Py_ssize_t stack_level, const char *format, ...)
{
    (void)source; (void)stack_level; (void)format;
    return 0;
}
int PyErr_WarnExplicit(PyObject *category, const char *message, const char *filename, int lineno, const char *module, PyObject *registry)
{
    (void)filename; (void)lineno; (void)module; (void)registry;
    return PyErr_WarnEx(category, message, 1);
}
void PyErr_WriteUnraisable(PyObject *o)
{
    (void)o;
    PyObject *e = PyErr_GetRaisedException();
    if (e) {
        PyObject *text = PyObject_Str(e);
        fprintf(stderr, "Exception ignored: %s: %s\n", Py_TYPE(e)->tp_name, text ? PyUnicode_AsUTF8(text) : "?");
        Py_XDECREF(text);
        Py_DECREF(e);
    }
    PyErr_Clear();
}
void PyErr_FormatUnraisable(const char *format, ...) { (void)format; PyErr_WriteUnraisable(NULL); }
void PyErr_Print(void) { PyErr_WriteUnraisable(NULL); }
void PyErr_PrintEx(int set_sys_last_vars) { (void)set_sys_last_vars; PyErr_WriteUnraisable(NULL); }
void PyErr_Display(PyObject *type, PyObject *value, PyObject *traceback) { (void)type; (void)value; (void)traceback; }
void PyErr_DisplayException(PyObject *e) { (void)e; }
void _PyErr_ChainExceptions1(PyObject *e)
{
    if (!e) return;
    if (current_exception) { PyException_SetContext(current_exception, e); return; }
    PyErr_SetRaisedException(e);
}
void PyErr_SyntaxLocation(const char *filename, int lineno) { (void)filename; (void)lineno; }
int PyTraceBack_Here(PyFrameObject *frame) { (void)frame; return 0; }
void _PyTraceback_Add(const char *funcname, const char *filename, int lineno) { (void)funcname; (void)filename; (void)lineno; }

/* ---- Formatting text ---------------------------------------------- */

static void text_put(egpy_buf *b, const char *s, size_t n) { egpy_buf_put(b, s, n); }

PyObject *PyUnicode_FromFormatV(const char *format, va_list va)
{
    egpy_buf out = { NULL, 0, 0 };
    char spec[64], piece[128];
    for (const char *f = format; *f;) {
        if (*f != '%') {
            const char *start = f;
            while (*f && *f != '%') f++;
            text_put(&out, start, (size_t)(f - start));
            continue;
        }
        const char *start = f++;
        if (*f == '%') { text_put(&out, "%", 1); f++; continue; }
        while (*f == '-' || *f == '0') f++;
        while (*f >= '0' && *f <= '9') f++;
        int precision = -1;
        if (*f == '.') {
            f++;
            precision = 0;
            while (*f >= '0' && *f <= '9') precision = precision * 10 + (*f++ - '0');
        }
        int longs = 0, size_t_flag = 0;
        while (*f == 'l') { longs++; f++; }
        if (*f == 'z') { size_t_flag = 1; f++; }
        if (*f == 'j' || *f == 't') { size_t_flag = 1; f++; }
        char conv = *f++;
        size_t flen = (size_t)(f - start);
        if (flen >= sizeof(spec)) flen = sizeof(spec) - 1;
        memcpy(spec, start, flen);
        spec[flen] = 0;
        switch (conv) {
        case 'd': case 'i': case 'u': case 'x': case 'X': case 'o': {
            int n;
            if (size_t_flag) n = snprintf(piece, sizeof piece, spec, va_arg(va, size_t));
            else if (longs >= 2) n = snprintf(piece, sizeof piece, spec, va_arg(va, long long));
            else if (longs == 1) n = snprintf(piece, sizeof piece, spec, va_arg(va, long));
            else n = snprintf(piece, sizeof piece, spec, va_arg(va, int));
            text_put(&out, piece, (size_t)n);
            break;
        }
        case 'c': {
            Py_UCS4 c = (Py_UCS4)va_arg(va, int);
            PyObject *u = PyUnicode_FromOrdinal((int)c);
            Py_ssize_t n;
            const char *s = u ? PyUnicode_AsUTF8AndSize(u, &n) : NULL;
            if (s) text_put(&out, s, (size_t)n);
            Py_XDECREF(u);
            break;
        }
        case 'p': {
            int n = snprintf(piece, sizeof piece, "%p", va_arg(va, void *));
            text_put(&out, piece, (size_t)n);
            break;
        }
        case 's': {
            const char *s = va_arg(va, const char *);
            if (!s) s = "(null)";
            size_t n = strlen(s);
            if (precision >= 0 && (size_t)precision < n) n = (size_t)precision;
            text_put(&out, s, n);
            break;
        }
        case 'U': case 'S': case 'R': case 'A': case 'V': case 'T': case 'N': {
            PyObject *o = va_arg(va, PyObject *);
            PyObject *text = NULL;
            if (conv == 'V') {
                const char *alt = va_arg(va, const char *);
                text = o ? Py_NewRef(o) : PyUnicode_FromString(alt);
            } else if (conv == 'U') text = Py_XNewRef(o);
            else if (conv == 'S') text = PyObject_Str(o);
            else if (conv == 'T') text = PyUnicode_FromString(Py_TYPE(o)->tp_name);
            else if (conv == 'N') text = PyUnicode_FromString(((PyTypeObject *)o)->tp_name);
            else text = PyObject_Repr(o);
            if (!text) { free(out.data); return NULL; }
            Py_ssize_t n;
            const char *s = PyUnicode_AsUTF8AndSize(text, &n);
            if (s) {
                if (precision >= 0 && precision < n) n = precision;
                text_put(&out, s, (size_t)n);
            }
            Py_DECREF(text);
            break;
        }
        default:
            text_put(&out, start, (size_t)(f - start));
        }
    }
    PyObject *r = PyUnicode_FromStringAndSize((const char *)out.data ? (const char *)out.data : "", (Py_ssize_t)out.len);
    free(out.data);
    return r;
}

PyObject *PyUnicode_FromFormat(const char *format, ...)
{
    va_list va;
    va_start(va, format);
    PyObject *r = PyUnicode_FromFormatV(format, va);
    va_end(va);
    return r;
}

int PyOS_snprintf(char *str, size_t size, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    int n = vsnprintf(str, size, format, va);
    va_end(va);
    return n;
}
int PyOS_vsnprintf(char *str, size_t size, const char *format, va_list va) { return vsnprintf(str, size, format, va); }
double PyOS_string_to_double(const char *s, char **endptr, PyObject *overflow_exception)
{
    (void)overflow_exception;
    char *end;
    double x = strtod(s, &end);
    if (endptr) *endptr = end;
    else if (*end) { PyErr_Format(PyExc_ValueError, "could not convert string to float: '%.200s'", s); return -1.0; }
    return x;
}
char *PyOS_double_to_string(double val, char format_code, int precision, int flags, int *type)
{
    (void)flags;
    char spec[16], *out = PyMem_Malloc(64);
    if (format_code == 'r') { snprintf(out, 64, "%.17g", val); for (int p = 1; p < 17; p++) { char t[64]; snprintf(t, 64, "%.*g", p, val); if (strtod(t, NULL) == val) { strcpy(out, t); break; } } }
    else { snprintf(spec, sizeof spec, "%%.%d%c", precision, format_code); snprintf(out, 64, spec, val); }
    if (type) *type = 0;
    return out;
}

/* ---- Objects ------------------------------------------------------ */

PyObject *PyObject_Repr(PyObject *o)
{
    if (!o) return PyUnicode_FromString("<NULL>");
    if (!Py_TYPE(o)->tp_repr) return PyUnicode_FromFormat("<%s object at %p>", Py_TYPE(o)->tp_name, (void *)o);
    return Py_TYPE(o)->tp_repr(o);
}
PyObject *PyObject_Str(PyObject *o)
{
    if (!o) return PyUnicode_FromString("<NULL>");
    if (PyUnicode_CheckExact(o)) return Py_NewRef(o);
    if (Py_TYPE(o)->tp_str) return Py_TYPE(o)->tp_str(o);
    return PyObject_Repr(o);
}
PyObject *PyObject_ASCII(PyObject *o) { return PyObject_Repr(o); }
PyObject *PyObject_Bytes(PyObject *o)
{
    if (PyBytes_CheckExact(o)) return Py_NewRef(o);
    return egpy_up(OP_CALL, 0, (PyObject *)&PyBytes_Type, o, NULL);
}

Py_hash_t PyObject_Hash(PyObject *o)
{
    hashfunc hash = Py_TYPE(o)->tp_hash;
    if (!hash) {
        if (!Py_TYPE(o)->tp_dict && PyType_Ready(Py_TYPE(o)) == 0) hash = Py_TYPE(o)->tp_hash;
        if (!hash) return PyObject_HashNotImplemented(o);
    }
    return hash(o);
}
Py_hash_t PyObject_HashNotImplemented(PyObject *o)
{
    PyErr_Format(PyExc_TypeError, "unhashable type: '%.200s'", Py_TYPE(o)->tp_name);
    return -1;
}
Py_hash_t Py_HashPointer(const void *p) { Py_hash_t h = (Py_hash_t)((uintptr_t)p >> 4); return h == -1 ? -2 : h; }
Py_hash_t PyObject_GenericHash(PyObject *o) { return Py_HashPointer(o); }
Py_hash_t Py_HashBuffer(const void *p, Py_ssize_t n)
{
    uint64_t h = 1469598103934665603ULL;
    for (Py_ssize_t i = 0; i < n; i++) { h ^= ((const unsigned char *)p)[i]; h *= 1099511628211ULL; }
    Py_hash_t r = (Py_hash_t)(h >> 1);
    return r == -1 ? -2 : r;
}
Py_hash_t _Py_HashBytes(const void *p, Py_ssize_t n) { return Py_HashBuffer(p, n); }
Py_hash_t _Py_HashDouble(PyObject *inst, double v)
{
    (void)inst;
    PyObject *f = PyFloat_FromDouble(v);
    Py_hash_t h = f ? PyObject_Hash(f) : -1;
    Py_XDECREF(f);
    return h;
}

int PyObject_IsTrue(PyObject *o)
{
    if (o == Py_True) return 1;
    if (o == Py_False || o == Py_None) return 0;
    PyTypeObject *t = Py_TYPE(o);
    if (t->tp_as_number && t->tp_as_number->nb_bool) return t->tp_as_number->nb_bool(o);
    if (t->tp_as_mapping && t->tp_as_mapping->mp_length) { Py_ssize_t n = t->tp_as_mapping->mp_length(o); return n < 0 ? -1 : n > 0; }
    if (t->tp_as_sequence && t->tp_as_sequence->sq_length) { Py_ssize_t n = t->tp_as_sequence->sq_length(o); return n < 0 ? -1 : n > 0; }
    return 1;
}
int PyObject_Not(PyObject *o) { int r = PyObject_IsTrue(o); return r < 0 ? r : !r; }

PyObject *PyObject_RichCompare(PyObject *a, PyObject *b, int op)
{
    static const int swapped[] = { Py_GT, Py_GE, Py_EQ, Py_NE, Py_LT, Py_LE };
    richcmpfunc fa = Py_TYPE(a)->tp_richcompare, fb = Py_TYPE(b)->tp_richcompare;
    int tried_b = 0;
    if (Py_TYPE(a) != Py_TYPE(b) && fb && PyType_IsSubtype(Py_TYPE(b), Py_TYPE(a))) {
        PyObject *r = fb(b, a, swapped[op]);
        if (r != Py_NotImplemented) return r;
        Py_DECREF(r);
        tried_b = 1;
    }
    if (fa) {
        PyObject *r = fa(a, b, op);
        if (r != Py_NotImplemented) return r;
        Py_DECREF(r);
    }
    if (!tried_b && fb) {
        PyObject *r = fb(b, a, swapped[op]);
        if (r != Py_NotImplemented) return r;
        Py_DECREF(r);
    }
    if (op == Py_EQ) return PyBool_FromLong(a == b);
    if (op == Py_NE) return PyBool_FromLong(a != b);
    static const char *const names[] = { "<", "<=", "==", "!=", ">", ">=" };
    PyErr_Format(PyExc_TypeError, "'%s' not supported between instances of '%.100s' and '%.100s'",
                 names[op], Py_TYPE(a)->tp_name, Py_TYPE(b)->tp_name);
    return NULL;
}
int PyObject_RichCompareBool(PyObject *a, PyObject *b, int op)
{
    if (a == b) { if (op == Py_EQ) return 1; if (op == Py_NE) return 0; }
    PyObject *r = PyObject_RichCompare(a, b, op);
    if (!r) return -1;
    int t = PyObject_IsTrue(r);
    Py_DECREF(r);
    return t;
}

PyObject *PyObject_GetAttr(PyObject *o, PyObject *name)
{
    PyTypeObject *t = Py_TYPE(o);
    if (t->tp_getattro) return t->tp_getattro(o, name);
    if (t->tp_getattr) return t->tp_getattr(o, (char *)PyUnicode_AsUTF8(name));
    PyErr_Format(PyExc_AttributeError, "'%.100s' object has no attribute '%U'", t->tp_name, name);
    return NULL;
}
PyObject *PyObject_GetAttrString(PyObject *o, const char *name)
{
    PyObject *n = PyUnicode_FromString(name);
    PyObject *r = n ? PyObject_GetAttr(o, n) : NULL;
    Py_XDECREF(n);
    return r;
}
int PyObject_GetOptionalAttr(PyObject *o, PyObject *name, PyObject **result)
{
    *result = PyObject_GetAttr(o, name);
    if (*result) return 1;
    if (PyErr_ExceptionMatches(PyExc_AttributeError)) { PyErr_Clear(); return 0; }
    return -1;
}
int PyObject_GetOptionalAttrString(PyObject *o, const char *name, PyObject **result)
{
    PyObject *n = PyUnicode_FromString(name);
    if (!n) { *result = NULL; return -1; }
    int r = PyObject_GetOptionalAttr(o, n, result);
    Py_DECREF(n);
    return r;
}
int _PyObject_LookupAttr(PyObject *o, PyObject *name, PyObject **result) { return PyObject_GetOptionalAttr(o, name, result); }
int PyObject_HasAttr(PyObject *o, PyObject *name)
{
    PyObject *r = PyObject_GetAttr(o, name);
    if (r) { Py_DECREF(r); return 1; }
    PyErr_Clear();
    return 0;
}
int PyObject_HasAttrString(PyObject *o, const char *name)
{
    PyObject *r = PyObject_GetAttrString(o, name);
    if (r) { Py_DECREF(r); return 1; }
    PyErr_Clear();
    return 0;
}
int PyObject_HasAttrWithError(PyObject *o, PyObject *name)
{
    PyObject *r;
    int found = PyObject_GetOptionalAttr(o, name, &r);
    Py_XDECREF(r);
    return found;
}
int PyObject_HasAttrStringWithError(PyObject *o, const char *name)
{
    PyObject *r;
    int found = PyObject_GetOptionalAttrString(o, name, &r);
    Py_XDECREF(r);
    return found;
}
int PyObject_SetAttr(PyObject *o, PyObject *name, PyObject *value)
{
    PyTypeObject *t = Py_TYPE(o);
    if (t->tp_setattro) return t->tp_setattro(o, name, value);
    if (t->tp_setattr) return t->tp_setattr(o, (char *)PyUnicode_AsUTF8(name), value);
    PyErr_Format(PyExc_TypeError, "'%.100s' object has no attributes", t->tp_name);
    return -1;
}
int PyObject_SetAttrString(PyObject *o, const char *name, PyObject *value)
{
    PyObject *n = PyUnicode_FromString(name);
    if (!n) return -1;
    int r = PyObject_SetAttr(o, n, value);
    Py_DECREF(n);
    return r;
}
int PyObject_DelAttr(PyObject *o, PyObject *name) { return PyObject_SetAttr(o, name, NULL); }
int PyObject_DelAttrString(PyObject *o, const char *name) { return PyObject_SetAttrString(o, name, NULL); }
PyObject *PyObject_Dir(PyObject *o) { return egpy_up(OP_UNARY, U_DIR, o, NULL, NULL); }
PyObject *PyObject_Type(PyObject *o) { return Py_NewRef((PyObject *)Py_TYPE(o)); }
PyObject *PyObject_SelfIter(PyObject *o) { return Py_NewRef(o); }
int PyCallable_Check(PyObject *o) { return o && (Py_TYPE(o)->tp_call || egpy_is_proxy(o)); }

int PyObject_IsInstance(PyObject *o, PyObject *cls)
{
    if (PyTuple_Check(cls)) {
        for (Py_ssize_t i = 0; i < PyTuple_GET_SIZE(cls); i++) {
            int r = PyObject_IsInstance(o, PyTuple_GET_ITEM(cls, i));
            if (r) return r;
        }
        return 0;
    }
    if (PyType_Check(cls) && !egpy_is_proxy(o)) return PyType_IsSubtype(Py_TYPE(o), (PyTypeObject *)cls);
    PyObject *r = egpy_up(OP_ISINSTANCE, 0, o, cls, NULL);
    if (!r) return -1;
    int t = r == Py_True;
    Py_DECREF(r);
    return t;
}
int PyObject_IsSubclass(PyObject *a, PyObject *b)
{
    if (PyTuple_Check(b)) {
        for (Py_ssize_t i = 0; i < PyTuple_GET_SIZE(b); i++) {
            int r = PyObject_IsSubclass(a, PyTuple_GET_ITEM(b, i));
            if (r) return r;
        }
        return 0;
    }
    if (PyType_Check(a) && PyType_Check(b)) return PyType_IsSubtype((PyTypeObject *)a, (PyTypeObject *)b);
    PyObject *r = egpy_up(OP_ISINSTANCE, 1, a, b, NULL);
    if (!r) return -1;
    int t = r == Py_True;
    Py_DECREF(r);
    return t;
}

int PyObject_AsFileDescriptor(PyObject *o)
{
    int fd;
    if (PyLong_Check(o)) fd = PyLong_AsInt(o);
    else {
        PyObject *r = PyObject_CallMethod(o, "fileno", NULL);
        if (!r) { PyErr_Clear(); PyErr_SetString(PyExc_TypeError, "argument must be an int, or have a fileno() method."); return -1; }
        fd = PyLong_AsInt(r);
        Py_DECREF(r);
    }
    if (fd == -1 && PyErr_Occurred()) return -1;
    if (fd < 0) { PyErr_Format(PyExc_ValueError, "file descriptor cannot be a negative integer (%i)", fd); return -1; }
    return fd;
}

/* ---- Calls -------------------------------------------------------- */

PyObject *PyObject_Call(PyObject *callable, PyObject *args, PyObject *kwds)
{
    ternaryfunc call = Py_TYPE(callable)->tp_call;
    if (!call) {
        vectorcallfunc v = PyVectorcall_Function(callable);
        if (v) return PyVectorcall_Call(callable, args, kwds);
        PyErr_Format(PyExc_TypeError, "'%.200s' object is not callable", Py_TYPE(callable)->tp_name);
        return NULL;
    }
    PyObject *r = call(callable, args, kwds);
    if (!r && !PyErr_Occurred()) PyErr_SetString(PyExc_SystemError, "NULL result without error in PyObject_Call");
    return r;
}

vectorcallfunc PyVectorcall_Function(PyObject *callable)
{
    PyTypeObject *t = Py_TYPE(callable);
    if (!(t->tp_flags & Py_TPFLAGS_HAVE_VECTORCALL) || t->tp_vectorcall_offset <= 0) return NULL;
    vectorcallfunc f;
    memcpy(&f, (char *)callable + t->tp_vectorcall_offset, sizeof f);
    return f;
}

PyObject *PyVectorcall_Call(PyObject *callable, PyObject *args, PyObject *kwds)
{
    vectorcallfunc f = PyVectorcall_Function(callable);
    if (!f) { PyErr_Format(PyExc_TypeError, "'%.200s' object does not support vectorcall", Py_TYPE(callable)->tp_name); return NULL; }
    Py_ssize_t n = PyTuple_GET_SIZE(args), nkw = kwds ? PyDict_Size(kwds) : 0;
    PyObject **stack = malloc(sizeof(PyObject *) * (size_t)(n + nkw + 1));
    memcpy(stack, ((PyTupleObject *)args)->ob_item, sizeof(PyObject *) * (size_t)n);
    PyObject *names = nkw ? PyTuple_New(nkw) : NULL, *k, *v;
    Py_ssize_t pos = 0, i = 0;
    while (nkw && PyDict_Next(kwds, &pos, &k, &v)) { PyTuple_SET_ITEM(names, i, Py_NewRef(k)); stack[n + i++] = v; }
    PyObject *r = f(callable, stack, (size_t)n, names);
    Py_XDECREF(names);
    free(stack);
    return r;
}

PyObject *PyObject_Vectorcall(PyObject *callable, PyObject *const *args, size_t nargsf, PyObject *kwnames)
{
    vectorcallfunc f = PyVectorcall_Function(callable);
    if (f) return f(callable, args, nargsf, kwnames);
    Py_ssize_t n = PyVectorcall_NARGS(nargsf), nkw = kwnames ? PyTuple_GET_SIZE(kwnames) : 0;
    PyObject *tuple = PyTuple_New(n);
    if (!tuple) return NULL;
    for (Py_ssize_t i = 0; i < n; i++) PyTuple_SET_ITEM(tuple, i, Py_NewRef(args[i]));
    PyObject *kwds = nkw ? PyDict_New() : NULL;
    for (Py_ssize_t i = 0; i < nkw; i++) PyDict_SetItem(kwds, PyTuple_GET_ITEM(kwnames, i), args[n + i]);
    PyObject *r = PyObject_Call(callable, tuple, kwds);
    Py_XDECREF(kwds);
    Py_DECREF(tuple);
    return r;
}
PyObject *PyObject_VectorcallDict(PyObject *callable, PyObject *const *args, size_t nargsf, PyObject *kwds)
{
    Py_ssize_t n = PyVectorcall_NARGS(nargsf);
    PyObject *tuple = PyTuple_New(n);
    if (!tuple) return NULL;
    for (Py_ssize_t i = 0; i < n; i++) PyTuple_SET_ITEM(tuple, i, Py_NewRef(args[i]));
    PyObject *r = PyObject_Call(callable, tuple, kwds);
    Py_DECREF(tuple);
    return r;
}
PyObject *PyObject_VectorcallMethod(PyObject *name, PyObject *const *args, size_t nargsf, PyObject *kwnames)
{
    PyObject *method = PyObject_GetAttr(args[0], name);
    if (!method) return NULL;
    PyObject *r = PyObject_Vectorcall(method, args + 1, (size_t)(PyVectorcall_NARGS(nargsf) - 1), kwnames);
    Py_DECREF(method);
    return r;
}
PyObject *_PyObject_MakeTpCall(PyThreadState *tstate, PyObject *callable, PyObject *const *args, Py_ssize_t nargs, PyObject *keywords)
{
    (void)tstate;
    return PyObject_Vectorcall(callable, args, (size_t)nargs, keywords);
}
PyObject *_Py_CheckFunctionResult(PyThreadState *tstate, PyObject *callable, PyObject *result, const char *where)
{
    (void)tstate; (void)callable; (void)where;
    return result;
}

PyObject *PyObject_CallObject(PyObject *callable, PyObject *args)
{
    PyObject *tuple = args ? Py_NewRef(args) : PyTuple_New(0);
    if (!tuple) return NULL;
    PyObject *r = PyObject_Call(callable, tuple, NULL);
    Py_DECREF(tuple);
    return r;
}
PyObject *PyEval_CallObjectWithKeywords(PyObject *callable, PyObject *args, PyObject *kwds)
{
    PyObject *tuple = args ? Py_NewRef(args) : PyTuple_New(0);
    PyObject *r = tuple ? PyObject_Call(callable, tuple, kwds) : NULL;
    Py_XDECREF(tuple);
    return r;
}
PyObject *PyObject_CallNoArgs(PyObject *callable) { return PyObject_CallObject(callable, NULL); }
PyObject *PyObject_CallOneArg(PyObject *callable, PyObject *arg)
{
    PyObject *tuple = PyTuple_Pack(1, arg);
    PyObject *r = tuple ? PyObject_Call(callable, tuple, NULL) : NULL;
    Py_XDECREF(tuple);
    return r;
}

static PyObject *objargs_tuple(va_list va)
{
    PyObject *list = PyList_New(0), *o;
    while (list && (o = va_arg(va, PyObject *)))
        if (PyList_Append(list, o) < 0) Py_CLEAR(list);
    PyObject *tuple = list ? PyList_AsTuple(list) : NULL;
    Py_XDECREF(list);
    return tuple;
}
PyObject *PyObject_CallFunctionObjArgs(PyObject *callable, ...)
{
    va_list va;
    va_start(va, callable);
    PyObject *tuple = objargs_tuple(va);
    va_end(va);
    PyObject *r = tuple ? PyObject_Call(callable, tuple, NULL) : NULL;
    Py_XDECREF(tuple);
    return r;
}
PyObject *PyObject_CallMethodObjArgs(PyObject *o, PyObject *name, ...)
{
    PyObject *method = PyObject_GetAttr(o, name);
    if (!method) return NULL;
    va_list va;
    va_start(va, name);
    PyObject *tuple = objargs_tuple(va);
    va_end(va);
    PyObject *r = tuple ? PyObject_Call(method, tuple, NULL) : NULL;
    Py_XDECREF(tuple);
    Py_DECREF(method);
    return r;
}

static PyObject *call_with_format(PyObject *callable, const char *format, va_list va)
{
    PyObject *args;
    if (!format || !*format) args = PyTuple_New(0);
    else {
        args = Py_VaBuildValue(format, va);
        if (args && !PyTuple_Check(args)) { PyObject *t = PyTuple_Pack(1, args); Py_DECREF(args); args = t; }
    }
    PyObject *r = args ? PyObject_Call(callable, args, NULL) : NULL;
    Py_XDECREF(args);
    return r;
}
PyObject *PyObject_CallFunction(PyObject *callable, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    PyObject *r = call_with_format(callable, format, va);
    va_end(va);
    return r;
}
PyObject *_PyObject_CallFunction_SizeT(PyObject *callable, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    PyObject *r = call_with_format(callable, format, va);
    va_end(va);
    return r;
}
PyObject *PyObject_CallMethod(PyObject *o, const char *name, const char *format, ...)
{
    PyObject *method = PyObject_GetAttrString(o, name);
    if (!method) return NULL;
    va_list va;
    va_start(va, format);
    PyObject *r = call_with_format(method, format, va);
    va_end(va);
    Py_DECREF(method);
    return r;
}
PyObject *_PyObject_CallMethod_SizeT(PyObject *o, const char *name, const char *format, ...)
{
    PyObject *method = PyObject_GetAttrString(o, name);
    if (!method) return NULL;
    va_list va;
    va_start(va, format);
    PyObject *r = call_with_format(method, format, va);
    va_end(va);
    Py_DECREF(method);
    return r;
}
PyObject *PyEval_CallFunction(PyObject *callable, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    PyObject *r = call_with_format(callable, format, va);
    va_end(va);
    return r;
}

/* ---- Numbers ------------------------------------------------------ */

#define NB_SLOT(field) offsetof(PyNumberMethods, field)

static binaryfunc number_slot(PyObject *o, size_t offset)
{
    PyNumberMethods *nb = Py_TYPE(o)->tp_as_number;
    return nb ? *(binaryfunc *)((char *)nb + offset) : NULL;
}

static PyObject *binary_op1(PyObject *a, PyObject *b, size_t offset)
{
    binaryfunc fa = number_slot(a, offset), fb = Py_TYPE(a) != Py_TYPE(b) ? number_slot(b, offset) : NULL;
    if (fb == fa) fb = NULL;
    if (fa) {
        if (fb && PyType_IsSubtype(Py_TYPE(b), Py_TYPE(a))) {
            PyObject *r = fb(a, b);
            if (r != Py_NotImplemented) return r;
            Py_DECREF(r);
            fb = NULL;
        }
        PyObject *r = fa(a, b);
        if (r != Py_NotImplemented) return r;
        Py_DECREF(r);
    }
    if (fb) {
        PyObject *r = fb(a, b);
        if (r != Py_NotImplemented) return r;
        Py_DECREF(r);
    }
    Py_RETURN_NOTIMPLEMENTED;
}

static PyObject *binary_op(PyObject *a, PyObject *b, size_t offset, const char *symbol)
{
    PyObject *r = binary_op1(a, b, offset);
    if (r == Py_NotImplemented) {
        Py_DECREF(r);
        PyErr_Format(PyExc_TypeError, "unsupported operand type(s) for %s: '%.100s' and '%.100s'",
                     symbol, Py_TYPE(a)->tp_name, Py_TYPE(b)->tp_name);
        return NULL;
    }
    return r;
}

#define BINARY(name, field, symbol) \
    PyObject *name(PyObject *a, PyObject *b) { return binary_op(a, b, NB_SLOT(field), symbol); }
BINARY(PyNumber_Subtract, nb_subtract, "-") BINARY(PyNumber_Remainder, nb_remainder, "%")
BINARY(PyNumber_Divmod, nb_divmod, "divmod()") BINARY(PyNumber_Lshift, nb_lshift, "<<")
BINARY(PyNumber_Rshift, nb_rshift, ">>") BINARY(PyNumber_And, nb_and, "&") BINARY(PyNumber_Xor, nb_xor, "^")
BINARY(PyNumber_Or, nb_or, "|") BINARY(PyNumber_FloorDivide, nb_floor_divide, "//")
BINARY(PyNumber_TrueDivide, nb_true_divide, "/") BINARY(PyNumber_MatrixMultiply, nb_matrix_multiply, "@")

PyObject *PyNumber_Add(PyObject *a, PyObject *b)
{
    PyObject *r = binary_op1(a, b, NB_SLOT(nb_add));
    if (r != Py_NotImplemented) return r;
    Py_DECREF(r);
    PySequenceMethods *sq = Py_TYPE(a)->tp_as_sequence;
    if (sq && sq->sq_concat) return sq->sq_concat(a, b);
    PyErr_Format(PyExc_TypeError, "unsupported operand type(s) for +: '%.100s' and '%.100s'", Py_TYPE(a)->tp_name, Py_TYPE(b)->tp_name);
    return NULL;
}
PyObject *PyNumber_Multiply(PyObject *a, PyObject *b)
{
    PyObject *r = binary_op1(a, b, NB_SLOT(nb_multiply));
    if (r != Py_NotImplemented) return r;
    Py_DECREF(r);
    PySequenceMethods *sa = Py_TYPE(a)->tp_as_sequence, *sb = Py_TYPE(b)->tp_as_sequence;
    if (sa && sa->sq_repeat && PyIndex_Check(b)) return sa->sq_repeat(a, PyNumber_AsSsize_t(b, PyExc_OverflowError));
    if (sb && sb->sq_repeat && PyIndex_Check(a)) return sb->sq_repeat(b, PyNumber_AsSsize_t(a, PyExc_OverflowError));
    if ((PyTuple_Check(a) || PyList_Check(a) || PyUnicode_Check(a) || PyBytes_Check(a)
         || PyTuple_Check(b) || PyList_Check(b) || PyUnicode_Check(b) || PyBytes_Check(b)))
        return egpy_up(OP_BINARY, B_MUL, a, b, NULL);
    PyErr_Format(PyExc_TypeError, "unsupported operand type(s) for *: '%.100s' and '%.100s'", Py_TYPE(a)->tp_name, Py_TYPE(b)->tp_name);
    return NULL;
}
PyObject *PyNumber_Power(PyObject *a, PyObject *b, PyObject *c)
{
    PyNumberMethods *na = Py_TYPE(a)->tp_as_number, *nb = Py_TYPE(b)->tp_as_number;
    if (na && na->nb_power) {
        PyObject *r = na->nb_power(a, b, c);
        if (r != Py_NotImplemented) return r;
        Py_DECREF(r);
    }
    if (nb && nb->nb_power && Py_TYPE(a) != Py_TYPE(b)) {
        PyObject *r = nb->nb_power(a, b, c);
        if (r != Py_NotImplemented) return r;
        Py_DECREF(r);
    }
    PyErr_Format(PyExc_TypeError, "unsupported operand type(s) for ** or pow(): '%.100s' and '%.100s'", Py_TYPE(a)->tp_name, Py_TYPE(b)->tp_name);
    return NULL;
}

/* In place: the in-place slot, then the plain one. */
static PyObject *inplace_op(PyObject *a, PyObject *b, size_t inplace, size_t plain, const char *symbol)
{
    binaryfunc f = number_slot(a, inplace);
    if (f) {
        PyObject *r = f(a, b);
        if (r != Py_NotImplemented) return r;
        Py_DECREF(r);
    }
    return binary_op(a, b, plain, symbol);
}
#define INPLACE(name, ifield, field, symbol) \
    PyObject *name(PyObject *a, PyObject *b) { return inplace_op(a, b, NB_SLOT(ifield), NB_SLOT(field), symbol); }
INPLACE(PyNumber_InPlaceSubtract, nb_inplace_subtract, nb_subtract, "-=")
INPLACE(PyNumber_InPlaceRemainder, nb_inplace_remainder, nb_remainder, "%=")
INPLACE(PyNumber_InPlaceLshift, nb_inplace_lshift, nb_lshift, "<<=")
INPLACE(PyNumber_InPlaceRshift, nb_inplace_rshift, nb_rshift, ">>=")
INPLACE(PyNumber_InPlaceAnd, nb_inplace_and, nb_and, "&=")
INPLACE(PyNumber_InPlaceXor, nb_inplace_xor, nb_xor, "^=")
INPLACE(PyNumber_InPlaceOr, nb_inplace_or, nb_or, "|=")
INPLACE(PyNumber_InPlaceFloorDivide, nb_inplace_floor_divide, nb_floor_divide, "//=")
INPLACE(PyNumber_InPlaceTrueDivide, nb_inplace_true_divide, nb_true_divide, "/=")
INPLACE(PyNumber_InPlaceMatrixMultiply, nb_inplace_matrix_multiply, nb_matrix_multiply, "@=")
PyObject *PyNumber_InPlaceAdd(PyObject *a, PyObject *b)
{
    binaryfunc f = number_slot(a, NB_SLOT(nb_inplace_add));
    if (f) { PyObject *r = f(a, b); if (r != Py_NotImplemented) return r; Py_DECREF(r); }
    PySequenceMethods *sq = Py_TYPE(a)->tp_as_sequence;
    if (sq && sq->sq_inplace_concat) return sq->sq_inplace_concat(a, b);
    return PyNumber_Add(a, b);
}
PyObject *PyNumber_InPlaceMultiply(PyObject *a, PyObject *b)
{
    binaryfunc f = number_slot(a, NB_SLOT(nb_inplace_multiply));
    if (f) { PyObject *r = f(a, b); if (r != Py_NotImplemented) return r; Py_DECREF(r); }
    return PyNumber_Multiply(a, b);
}
PyObject *PyNumber_InPlacePower(PyObject *a, PyObject *b, PyObject *c)
{
    PyNumberMethods *nb = Py_TYPE(a)->tp_as_number;
    if (nb && nb->nb_inplace_power) { PyObject *r = nb->nb_inplace_power(a, b, c); if (r != Py_NotImplemented) return r; Py_DECREF(r); }
    return PyNumber_Power(a, b, c);
}

#define UNARY(name, field, symbol) \
    PyObject *name(PyObject *o) { \
        PyNumberMethods *nb = Py_TYPE(o)->tp_as_number; \
        if (nb && nb->field) return nb->field(o); \
        PyErr_Format(PyExc_TypeError, "bad operand type for %s: '%.200s'", symbol, Py_TYPE(o)->tp_name); \
        return NULL; }
UNARY(PyNumber_Negative, nb_negative, "unary -") UNARY(PyNumber_Positive, nb_positive, "unary +")
UNARY(PyNumber_Absolute, nb_absolute, "abs()") UNARY(PyNumber_Invert, nb_invert, "unary ~")

int PyNumber_Check(PyObject *o)
{
    PyNumberMethods *nb = Py_TYPE(o)->tp_as_number;
    return (nb && (nb->nb_index || nb->nb_int || nb->nb_float)) || PyComplex_Check(o);
}
int PyIndex_Check(PyObject *o)
{
    PyNumberMethods *nb = Py_TYPE(o)->tp_as_number;
    return nb && nb->nb_index;
}
PyObject *PyNumber_Index(PyObject *o)
{
    if (!o) { PyErr_BadInternalCall(); return NULL; }
    if (PyLong_Check(o)) return Py_NewRef(o);
    PyNumberMethods *nb = Py_TYPE(o)->tp_as_number;
    if (!nb || !nb->nb_index) {
        PyErr_Format(PyExc_TypeError, "'%.200s' object cannot be interpreted as an integer", Py_TYPE(o)->tp_name);
        return NULL;
    }
    PyObject *r = nb->nb_index(o);
    if (r && !PyLong_Check(r)) { Py_DECREF(r); PyErr_SetString(PyExc_TypeError, "__index__ returned non-int"); return NULL; }
    return r;
}
PyObject *_PyNumber_Index(PyObject *o) { return PyNumber_Index(o); }
PyObject *PyNumber_Long(PyObject *o)
{
    if (PyLong_CheckExact(o)) return Py_NewRef(o);
    PyNumberMethods *nb = Py_TYPE(o)->tp_as_number;
    if (nb && nb->nb_int) return nb->nb_int(o);
    if (nb && nb->nb_index) return PyNumber_Index(o);
    if (PyUnicode_Check(o) || PyBytes_Check(o) || PyByteArray_Check(o)) return egpy_up(OP_UNARY, U_INT, o, NULL, NULL);
    PyErr_Format(PyExc_TypeError, "int() argument must be a string, a bytes-like object or a real number, not '%.200s'", Py_TYPE(o)->tp_name);
    return NULL;
}
PyObject *PyNumber_Float(PyObject *o)
{
    if (PyFloat_CheckExact(o)) return Py_NewRef(o);
    PyNumberMethods *nb = Py_TYPE(o)->tp_as_number;
    if (nb && nb->nb_float) return nb->nb_float(o);
    if (nb && nb->nb_index) { double x = PyFloat_AsDouble(o); return (x == -1 && PyErr_Occurred()) ? NULL : PyFloat_FromDouble(x); }
    if (PyUnicode_Check(o) || PyBytes_Check(o)) return egpy_up(OP_UNARY, U_FLOAT, o, NULL, NULL);
    PyErr_Format(PyExc_TypeError, "float() argument must be a string or a real number, not '%.200s'", Py_TYPE(o)->tp_name);
    return NULL;
}
Py_ssize_t PyNumber_AsSsize_t(PyObject *o, PyObject *exc)
{
    PyObject *v = PyNumber_Index(o);
    if (!v) return -1;
    int64_t out;
    if (egpy_long_fits_int64(v, &out)) { Py_DECREF(v); return (Py_ssize_t)out; }
    int negative = _PyLong_Sign(v) < 0;
    Py_DECREF(v);
    if (exc) { PyErr_Format(exc, "cannot fit '%.200s' into an index-sized integer", Py_TYPE(o)->tp_name); return -1; }
    return negative ? PY_SSIZE_T_MIN : PY_SSIZE_T_MAX;
}
PyObject *PyNumber_ToBase(PyObject *n, int base)
{
    PyObject *b = PyLong_FromLong(base);
    PyObject *name = PyUnicode_FromString(base == 2 ? "bin" : base == 8 ? "oct" : base == 16 ? "hex" : "str");
    PyObject *builtins = PyImport_ImportModule("builtins");
    PyObject *r = builtins ? PyObject_CallMethodObjArgs(builtins, name, n, NULL) : NULL;
    Py_XDECREF(builtins); Py_XDECREF(name); Py_XDECREF(b);
    return r;
}

PyObject *PyLong_FromString(const char *text, char **end, int base)
{
    PyObject *s = PyUnicode_FromString(text);
    PyObject *b = PyLong_FromLong(base);
    PyObject *args = s && b ? PyTuple_Pack(2, s, b) : NULL;
    PyObject *r = args ? egpy_up(OP_CALL, 0, (PyObject *)&PyLong_Type, args, NULL) : NULL;
    Py_XDECREF(args); Py_XDECREF(b); Py_XDECREF(s);
    if (end) *end = (char *)text + strlen(text);
    return r;
}
PyObject *PyLong_FromUnicodeObject(PyObject *u, int base)
{
    PyObject *b = PyLong_FromLong(base);
    PyObject *args = b ? PyTuple_Pack(2, u, b) : NULL;
    PyObject *r = args ? egpy_up(OP_CALL, 0, (PyObject *)&PyLong_Type, args, NULL) : NULL;
    Py_XDECREF(args); Py_XDECREF(b);
    return r;
}
PyObject *PyFloat_FromString(PyObject *text) { return egpy_up(OP_UNARY, U_FLOAT, text, NULL, NULL); }

/* ---- Sequences, mappings and iteration ---------------------------- */

Py_ssize_t PyObject_Size(PyObject *o)
{
    PyTypeObject *t = Py_TYPE(o);
    if (t->tp_as_sequence && t->tp_as_sequence->sq_length) return t->tp_as_sequence->sq_length(o);
    if (t->tp_as_mapping && t->tp_as_mapping->mp_length) return t->tp_as_mapping->mp_length(o);
    PyErr_Format(PyExc_TypeError, "object of type '%.200s' has no len()", t->tp_name);
    return -1;
}
#undef PyObject_Length
Py_ssize_t PyObject_Length(PyObject *o) { return PyObject_Size(o); }
Py_ssize_t PyObject_LengthHint(PyObject *o, Py_ssize_t fallback)
{
    Py_ssize_t n = PyObject_Size(o);
    if (n >= 0) return n;
    PyErr_Clear();
    return fallback;
}
Py_ssize_t PySequence_Size(PyObject *o)
{
    PySequenceMethods *sq = Py_TYPE(o)->tp_as_sequence;
    if (sq && sq->sq_length) return sq->sq_length(o);
    return PyObject_Size(o);
}
#undef PySequence_Length
Py_ssize_t PySequence_Length(PyObject *o) { return PySequence_Size(o); }
Py_ssize_t PyMapping_Size(PyObject *o)
{
    PyMappingMethods *mp = Py_TYPE(o)->tp_as_mapping;
    if (mp && mp->mp_length) return mp->mp_length(o);
    return PyObject_Size(o);
}
#undef PyMapping_Length
Py_ssize_t PyMapping_Length(PyObject *o) { return PyMapping_Size(o); }

PyObject *PyObject_GetItem(PyObject *o, PyObject *key)
{
    PyTypeObject *t = Py_TYPE(o);
    if (t->tp_as_mapping && t->tp_as_mapping->mp_subscript) return t->tp_as_mapping->mp_subscript(o, key);
    if (t->tp_as_sequence && t->tp_as_sequence->sq_item) {
        if (PyIndex_Check(key)) {
            Py_ssize_t i = PyNumber_AsSsize_t(key, PyExc_IndexError);
            if (i == -1 && PyErr_Occurred()) return NULL;
            return PySequence_GetItem(o, i);
        }
        PyErr_Format(PyExc_TypeError, "sequence index must be integer, not '%.200s'", Py_TYPE(key)->tp_name);
        return NULL;
    }
    if (PyType_Check(o)) return egpy_up(OP_GETITEM, 0, o, key, NULL);
    PyErr_Format(PyExc_TypeError, "'%.200s' object is not subscriptable", t->tp_name);
    return NULL;
}
int PyObject_SetItem(PyObject *o, PyObject *key, PyObject *value)
{
    PyTypeObject *t = Py_TYPE(o);
    if (t->tp_as_mapping && t->tp_as_mapping->mp_ass_subscript) return t->tp_as_mapping->mp_ass_subscript(o, key, value);
    if (t->tp_as_sequence && t->tp_as_sequence->sq_ass_item && PyIndex_Check(key)) {
        Py_ssize_t i = PyNumber_AsSsize_t(key, PyExc_IndexError);
        if (i == -1 && PyErr_Occurred()) return -1;
        return PySequence_SetItem(o, i, value);
    }
    PyErr_Format(PyExc_TypeError, "'%.200s' object does not support item assignment", t->tp_name);
    return -1;
}
int PyObject_DelItem(PyObject *o, PyObject *key) { return PyObject_SetItem(o, key, NULL); }
int PyObject_DelItemString(PyObject *o, const char *key)
{
    PyObject *k = PyUnicode_FromString(key);
    if (!k) return -1;
    int r = PyObject_DelItem(o, k);
    Py_DECREF(k);
    return r;
}

int PySequence_Check(PyObject *o)
{
    if (PyDict_Check(o)) return 0;
    PySequenceMethods *sq = Py_TYPE(o)->tp_as_sequence;
    return sq && sq->sq_item;
}
PyObject *PySequence_GetItem(PyObject *o, Py_ssize_t i)
{
    PySequenceMethods *sq = Py_TYPE(o)->tp_as_sequence;
    if (sq && sq->sq_item) {
        if (i < 0 && sq->sq_length) { Py_ssize_t n = sq->sq_length(o); if (n < 0) return NULL; i += n; }
        return sq->sq_item(o, i);
    }
    PyObject *key = PyLong_FromSsize_t(i);
    PyObject *r = key ? PyObject_GetItem(o, key) : NULL;
    Py_XDECREF(key);
    return r;
}
int PySequence_SetItem(PyObject *o, Py_ssize_t i, PyObject *value)
{
    PySequenceMethods *sq = Py_TYPE(o)->tp_as_sequence;
    if (sq && sq->sq_ass_item) {
        if (i < 0 && sq->sq_length) { Py_ssize_t n = sq->sq_length(o); if (n < 0) return -1; i += n; }
        return sq->sq_ass_item(o, i, value);
    }
    PyObject *key = PyLong_FromSsize_t(i);
    int r = key ? PyObject_SetItem(o, key, value) : -1;
    Py_XDECREF(key);
    return r;
}
int PySequence_DelItem(PyObject *o, Py_ssize_t i) { return PySequence_SetItem(o, i, NULL); }
int PySequence_Contains(PyObject *o, PyObject *value)
{
    PySequenceMethods *sq = Py_TYPE(o)->tp_as_sequence;
    if (sq && sq->sq_contains) return sq->sq_contains(o, value);
    PyObject *iter = PyObject_GetIter(o), *item;
    if (!iter) return -1;
    int found = 0;
    while (!found && (item = PyIter_Next(iter))) { found = PyObject_RichCompareBool(item, value, Py_EQ); Py_DECREF(item); }
    Py_DECREF(iter);
    return PyErr_Occurred() ? -1 : found;
}
#undef PySequence_In
int PySequence_In(PyObject *o, PyObject *value) { return PySequence_Contains(o, value); }
PyObject *PySequence_Concat(PyObject *a, PyObject *b) { return PyNumber_Add(a, b); }
PyObject *PySequence_GetSlice(PyObject *o, Py_ssize_t low, Py_ssize_t high)
{
    PyObject *lo = PyLong_FromSsize_t(low), *hi = PyLong_FromSsize_t(high);
    PyObject *slice = lo && hi ? PySlice_New(lo, hi, NULL) : NULL;
    PyObject *r = slice ? PyObject_GetItem(o, slice) : NULL;
    Py_XDECREF(slice); Py_XDECREF(hi); Py_XDECREF(lo);
    return r;
}

PyObject *PyObject_GetIter(PyObject *o)
{
    PyTypeObject *t = Py_TYPE(o);
    if (t->tp_iter) return t->tp_iter(o);
    if (PyTuple_Check(o) || PyList_Check(o) || PyDict_Check(o) || PyUnicode_Check(o) || PyBytes_Check(o)
        || PyByteArray_Check(o) || egpy_is_proxy(o) || (t->tp_as_sequence && t->tp_as_sequence->sq_item))
        return egpy_up(OP_UNARY, U_ITER, o, NULL, NULL);
    PyErr_Format(PyExc_TypeError, "'%.200s' object is not iterable", t->tp_name);
    return NULL;
}
int PyIter_Check(PyObject *o) { return Py_TYPE(o)->tp_iternext != NULL; }
PyObject *PyIter_Next(PyObject *iter)
{
    iternextfunc next = Py_TYPE(iter)->tp_iternext;
    if (!next) { PyErr_Format(PyExc_TypeError, "'%.200s' object is not an iterator", Py_TYPE(iter)->tp_name); return NULL; }
    PyObject *r = next(iter);
    if (!r && PyErr_Occurred() && PyErr_ExceptionMatches(PyExc_StopIteration)) PyErr_Clear();
    return r;
}
int PyIter_NextItem(PyObject *iter, PyObject **item)
{
    *item = PyIter_Next(iter);
    if (*item) return 1;
    return PyErr_Occurred() ? -1 : 0;
}

PyObject *PySequence_List(PyObject *o)
{
    if (PyList_CheckExact(o)) return PyList_GetSlice(o, 0, PyList_GET_SIZE(o));
    PyObject *list = PyList_New(0);
    if (!list) return NULL;
    if (PyTuple_Check(o)) {
        for (Py_ssize_t i = 0; i < PyTuple_GET_SIZE(o); i++)
            if (PyList_Append(list, PyTuple_GET_ITEM(o, i)) < 0) { Py_DECREF(list); return NULL; }
        return list;
    }
    PyObject *iter = PyObject_GetIter(o), *item;
    if (!iter) { Py_DECREF(list); return NULL; }
    while ((item = PyIter_Next(iter))) {
        int r = PyList_Append(list, item);
        Py_DECREF(item);
        if (r < 0) break;
    }
    Py_DECREF(iter);
    if (PyErr_Occurred()) { Py_DECREF(list); return NULL; }
    return list;
}
PyObject *PySequence_Tuple(PyObject *o)
{
    if (PyTuple_CheckExact(o)) return Py_NewRef(o);
    if (PyList_Check(o)) return PyList_AsTuple(o);
    PyObject *list = PySequence_List(o);
    PyObject *tuple = list ? PyList_AsTuple(list) : NULL;
    Py_XDECREF(list);
    return tuple;
}
PyObject *PySequence_Fast(PyObject *o, const char *message)
{
    if (PyList_CheckExact(o) || PyTuple_CheckExact(o)) return Py_NewRef(o);
    PyObject *list = PySequence_List(o);
    if (!list && PyErr_ExceptionMatches(PyExc_TypeError)) { PyErr_Clear(); PyErr_SetString(PyExc_TypeError, message); }
    return list;
}
Py_ssize_t PySequence_Index(PyObject *o, PyObject *value)
{
    Py_ssize_t n = PySequence_Size(o);
    for (Py_ssize_t i = 0; i < n; i++) {
        PyObject *item = PySequence_GetItem(o, i);
        if (!item) return -1;
        int eq = PyObject_RichCompareBool(item, value, Py_EQ);
        Py_DECREF(item);
        if (eq) return eq < 0 ? -1 : i;
    }
    PyErr_SetString(PyExc_ValueError, "sequence.index(x): x not in sequence");
    return -1;
}

int PyMapping_Check(PyObject *o)
{
    PyMappingMethods *mp = Py_TYPE(o)->tp_as_mapping;
    return mp && mp->mp_subscript;
}
PyObject *PyMapping_GetItemString(PyObject *o, const char *key)
{
    PyObject *k = PyUnicode_FromString(key);
    PyObject *r = k ? PyObject_GetItem(o, k) : NULL;
    Py_XDECREF(k);
    return r;
}
int PyMapping_SetItemString(PyObject *o, const char *key, PyObject *value)
{
    PyObject *k = PyUnicode_FromString(key);
    if (!k) return -1;
    int r = PyObject_SetItem(o, k, value);
    Py_DECREF(k);
    return r;
}
int PyMapping_GetOptionalItem(PyObject *o, PyObject *key, PyObject **result)
{
    if (PyDict_CheckExact(o)) return PyDict_GetItemRef(o, key, result);
    *result = PyObject_GetItem(o, key);
    if (*result) return 1;
    if (PyErr_ExceptionMatches(PyExc_KeyError)) { PyErr_Clear(); return 0; }
    return -1;
}
int PyMapping_GetOptionalItemString(PyObject *o, const char *key, PyObject **result)
{
    PyObject *k = PyUnicode_FromString(key);
    if (!k) { *result = NULL; return -1; }
    int r = PyMapping_GetOptionalItem(o, k, result);
    Py_DECREF(k);
    return r;
}
int PyMapping_HasKey(PyObject *o, PyObject *key)
{
    PyObject *v = PyObject_GetItem(o, key);
    if (v) { Py_DECREF(v); return 1; }
    PyErr_Clear();
    return 0;
}
int PyMapping_HasKeyString(PyObject *o, const char *key)
{
    PyObject *v = PyMapping_GetItemString(o, key);
    if (v) { Py_DECREF(v); return 1; }
    PyErr_Clear();
    return 0;
}
static PyObject *mapping_method_list(PyObject *o, const char *method)
{
    PyObject *view = PyObject_CallMethod(o, method, NULL);
    PyObject *list = view ? PySequence_List(view) : NULL;
    Py_XDECREF(view);
    return list;
}
PyObject *PyMapping_Keys(PyObject *o) { return PyDict_CheckExact(o) ? PyDict_Keys(o) : mapping_method_list(o, "keys"); }
PyObject *PyMapping_Values(PyObject *o) { return PyDict_CheckExact(o) ? PyDict_Values(o) : mapping_method_list(o, "values"); }
PyObject *PyMapping_Items(PyObject *o) { return PyDict_CheckExact(o) ? PyDict_Items(o) : mapping_method_list(o, "items"); }

/* ---- Imports and the interpreter state stand-ins ------------------ */

PyObject *PyImport_Import(PyObject *name) { return egpy_up(OP_IMPORT, 0, name, NULL, NULL); }
PyObject *PyImport_ImportModule(const char *name)
{
    PyObject *n = PyUnicode_FromString(name);
    PyObject *r = n ? PyImport_Import(n) : NULL;
    Py_XDECREF(n);
    return r;
}
PyObject *PyImport_ImportModuleNoBlock(const char *name) { return PyImport_ImportModule(name); }
PyObject *PyImport_ImportModuleLevelObject(PyObject *name, PyObject *globals, PyObject *locals, PyObject *fromlist, int level)
{
    (void)globals; (void)locals; (void)fromlist; (void)level;
    return PyImport_Import(name);
}
PyObject *PyImport_ImportModuleLevel(const char *name, PyObject *globals, PyObject *locals, PyObject *fromlist, int level)
{
    (void)globals; (void)locals; (void)fromlist; (void)level;
    return PyImport_ImportModule(name);
}
PyObject *PyImport_AddModuleRef(const char *name) { return PyImport_ImportModule(name); }
PyObject *PyImport_GetModule(PyObject *name) { return PyImport_Import(name); }
PyObject *PyImport_GetModuleDict(void) { return PyObject_GetAttrString(PyImport_ImportModule("sys"), "modules"); }

static PyThreadState *dummy_thread_state;
static PyThreadState *thread_state(void)
{
    if (!dummy_thread_state) dummy_thread_state = calloc(1, 65536);
    return dummy_thread_state;
}
PyThreadState *PyThreadState_Get(void) { return thread_state(); }
PyThreadState *PyThreadState_GetUnchecked(void) { return thread_state(); }
PyThreadState *_PyThreadState_GetCurrent(void) { return thread_state(); }
PyInterpreterState *PyThreadState_GetInterpreter(PyThreadState *tstate) { (void)tstate; return (PyInterpreterState *)thread_state(); }
PyInterpreterState *PyInterpreterState_Get(void) { return (PyInterpreterState *)thread_state(); }
PyInterpreterState *PyInterpreterState_Main(void) { return (PyInterpreterState *)thread_state(); }
int64_t PyInterpreterState_GetID(PyInterpreterState *interp) { (void)interp; return 0; }
PyObject *PyThreadState_GetDict(void)
{
    static PyObject *dict;
    if (!dict) dict = PyDict_New();
    return dict;
}
PyThreadState *PyEval_SaveThread(void) { return thread_state(); }
void PyEval_RestoreThread(PyThreadState *tstate) { (void)tstate; }
PyGILState_STATE PyGILState_Ensure(void) { return PyGILState_UNLOCKED; }
void PyGILState_Release(PyGILState_STATE state) { (void)state; }
int PyGILState_Check(void) { return 1; }
int Py_EnterRecursiveCall(const char *where) { (void)where; return 0; }
void Py_LeaveRecursiveCall(void) {}
int Py_IsInitialized(void) { return 1; }
int Py_IsFinalizing(void) { return 0; }
int _Py_IsFinalizing(void) { return 0; }
int Py_AtExit(void (*func)(void)) { (void)func; return 0; }
int PySys_Audit(const char *event, const char *format, ...) { (void)event; (void)format; return 0; }
int PySys_AuditTuple(const char *event, PyObject *args) { (void)event; (void)args; return 0; }
PyObject *PySys_GetObject(const char *name)
{
    static PyObject *sys;
    if (!sys) sys = PyImport_ImportModule("sys");
    if (!sys) { PyErr_Clear(); return NULL; }
    PyObject *v = PyObject_GetAttrString(sys, name);
    if (!v) { PyErr_Clear(); return NULL; }
    /* The reference is borrowed: in CPython sys keeps the object alive.
       Here the C object may exist only for this call, so a table holds
       the last one returned for each name. */
    static PyObject *held;
    if (!held) held = PyDict_New();
    if (!held || PyDict_SetItemString(held, name, v) < 0) PyErr_Clear();
    else Py_DECREF(v);
    return v;
}
PyObject *PyEval_GetBuiltins(void)
{
    static PyObject *dict;
    if (!dict) {
        PyObject *builtins = PyImport_ImportModule("builtins");
        dict = builtins ? PyObject_GetAttrString(builtins, "__dict__") : NULL;
        Py_XDECREF(builtins);
    }
    return dict;
}
PyObject *PyEval_GetGlobals(void) { return NULL; }
PyObject *PyEval_GetLocals(void) { return NULL; }
PyFrameObject *PyEval_GetFrame(void) { return NULL; }
void PyOS_AfterFork_Child(void) {}
void PyOS_AfterFork_Parent(void) {}
void PyOS_BeforeFork(void) {}
int PyOS_InterruptOccurred(void) { return 0; }
#undef Py_FatalError
void Py_FatalError(const char *message) { egpy_fatal(message); abort(); }
void _Py_FatalErrorFunc(const char *func, const char *message) { fprintf(stderr, "%s: ", func); egpy_fatal(message); abort(); }
const char *Py_GetVersion(void) { return "3.14.0 (egpy)"; }
const unsigned long Py_Version = 0x030E00F0;

/* ---- Argument parsing --------------------------------------------- */

typedef struct {
    const char *fname;
    const char *message;
    PyObject **cleanup_buffers[16];
    int ncleanup;
} parse_state;

static int bad_arg(parse_state *st, int index, const char *expected, PyObject *arg)
{
    if (st->message) { PyErr_SetString(PyExc_TypeError, st->message); return 0; }
    PyErr_Format(PyExc_TypeError, "%s%sargument %d must be %s, not %.50s",
                 st->fname ? st->fname : "function", st->fname ? "() " : " ", index + 1, expected,
                 arg == Py_None ? "None" : Py_TYPE(arg)->tp_name);
    return 0;
}

#define INT_RANGE(type, lo, hi, what) do { \
        long long v = PyLong_AsLongLong(arg); \
        if (v == -1 && PyErr_Occurred()) return 0; \
        if (v < (lo) || v > (hi)) { PyErr_SetString(PyExc_OverflowError, what); return 0; } \
        *va_arg(*va, type *) = (type)v; } while (0)

/* Convert ARG by the unit at *FORMAT, storing through the next pointers
   in VA. Advances FORMAT. */
static int convert_item(parse_state *st, PyObject *arg, const char **format, va_list *va, int index);

static int convert_tuple(parse_state *st, PyObject *arg, const char **format, va_list *va, int index)
{
    if (!PyTuple_Check(arg) && !PyList_Check(arg)) return bad_arg(st, index, "a tuple", arg);
    PyObject *fast = PySequence_Fast(arg, "expected a sequence");
    if (!fast) return 0;
    Py_ssize_t n = PySequence_Fast_GET_SIZE(fast), i = 0;
    while (**format && **format != ')') {
        if (i >= n) { Py_DECREF(fast); PyErr_SetString(PyExc_TypeError, "tuple argument is too short"); return 0; }
        if (!convert_item(st, PySequence_Fast_GET_ITEM(fast, i++), format, va, index)) { Py_DECREF(fast); return 0; }
    }
    Py_DECREF(fast);
    if (**format == ')') (*format)++;
    if (i != n) { PyErr_SetString(PyExc_TypeError, "tuple argument has the wrong length"); return 0; }
    return 1;
}

static int convert_item(parse_state *st, PyObject *arg, const char **format, va_list *va, int index)
{
    char c = *(*format)++;
    switch (c) {
    case '(': return convert_tuple(st, arg, format, va, index);
    case 'b': INT_RANGE(unsigned char, 0, 255, "unsigned byte integer is out of range"); break;
    case 'B': *va_arg(*va, unsigned char *) = (unsigned char)PyLong_AsUnsignedLongMask(arg); if (PyErr_Occurred()) return 0; break;
    case 'h': INT_RANGE(short, SHRT_MIN, SHRT_MAX, "signed short integer is out of range"); break;
    case 'H': *va_arg(*va, unsigned short *) = (unsigned short)PyLong_AsUnsignedLongMask(arg); if (PyErr_Occurred()) return 0; break;
    case 'i': INT_RANGE(int, INT_MIN, INT_MAX, "signed integer is out of range"); break;
    case 'I': *va_arg(*va, unsigned int *) = (unsigned int)PyLong_AsUnsignedLongMask(arg); if (PyErr_Occurred()) return 0; break;
    case 'l': { long v = PyLong_AsLong(arg); if (v == -1 && PyErr_Occurred()) return 0; *va_arg(*va, long *) = v; break; }
    case 'k': *va_arg(*va, unsigned long *) = PyLong_AsUnsignedLongMask(arg); if (PyErr_Occurred()) return 0; break;
    case 'L': { long long v = PyLong_AsLongLong(arg); if (v == -1 && PyErr_Occurred()) return 0; *va_arg(*va, long long *) = v; break; }
    case 'K': *va_arg(*va, unsigned long long *) = PyLong_AsUnsignedLongLongMask(arg); if (PyErr_Occurred()) return 0; break;
    case 'n': { Py_ssize_t v = PyNumber_AsSsize_t(arg, PyExc_OverflowError); if (v == -1 && PyErr_Occurred()) return 0; *va_arg(*va, Py_ssize_t *) = v; break; }
    case 'f': { double v = PyFloat_AsDouble(arg); if (v == -1 && PyErr_Occurred()) return 0; *va_arg(*va, float *) = (float)v; break; }
    case 'd': { double v = PyFloat_AsDouble(arg); if (v == -1 && PyErr_Occurred()) return 0; *va_arg(*va, double *) = v; break; }
    case 'D': { Py_complex v = PyComplex_AsCComplex(arg); if (PyErr_Occurred()) return 0; *va_arg(*va, Py_complex *) = v; break; }
    case 'p': { int v = PyObject_IsTrue(arg); if (v < 0) return 0; *va_arg(*va, int *) = v; break; }
    case 'c':
        if (PyBytes_Check(arg) && PyBytes_GET_SIZE(arg) == 1) *va_arg(*va, char *) = PyBytes_AS_STRING(arg)[0];
        else if (PyByteArray_Check(arg) && PyByteArray_GET_SIZE(arg) == 1) *va_arg(*va, char *) = PyByteArray_AS_STRING(arg)[0];
        else return bad_arg(st, index, "a byte string of length 1", arg);
        break;
    case 'C':
        if (!PyUnicode_Check(arg) || PyUnicode_GET_LENGTH(arg) != 1) return bad_arg(st, index, "a unicode character", arg);
        *va_arg(*va, int *) = (int)PyUnicode_READ_CHAR(arg, 0);
        break;
    case 'O':
        if (**format == '!') {
            (*format)++;
            PyTypeObject *type = va_arg(*va, PyTypeObject *);
            PyObject **out = va_arg(*va, PyObject **);
            if (!PyType_IsSubtype(Py_TYPE(arg), type)) return bad_arg(st, index, type->tp_name, arg);
            *out = arg;
        } else if (**format == '&') {
            (*format)++;
            int (*converter)(PyObject *, void *) = va_arg(*va, int (*)(PyObject *, void *));
            void *out = va_arg(*va, void *);
            int r = converter(arg, out);
            if (!r) return 0;
            if (r == Py_CLEANUP_SUPPORTED && st->ncleanup < 16) st->cleanup_buffers[st->ncleanup++] = out;
        } else *va_arg(*va, PyObject **) = arg;
        break;
    case 'S':
        if (!PyBytes_Check(arg)) return bad_arg(st, index, "bytes", arg);
        *va_arg(*va, PyObject **) = arg;
        break;
    case 'Y':
        if (!PyByteArray_Check(arg)) return bad_arg(st, index, "bytearray", arg);
        *va_arg(*va, PyObject **) = arg;
        break;
    case 'U':
        if (!PyUnicode_Check(arg)) return bad_arg(st, index, "str", arg);
        *va_arg(*va, PyObject **) = arg;
        break;
    case 's': case 'z': case 'y': {
        int none_ok = c == 'z';
        if (**format == '*') {
            (*format)++;
            Py_buffer *view = va_arg(*va, Py_buffer *);
            if (none_ok && arg == Py_None) { memset(view, 0, sizeof *view); break; }
            if (c != 'y' && PyUnicode_Check(arg)) {
                Py_ssize_t n;
                const char *s = PyUnicode_AsUTF8AndSize(arg, &n);
                if (!s) return 0;
                if (PyBuffer_FillInfo(view, arg, (void *)s, n, 1, 0) < 0) return 0;
            } else if (PyObject_GetBuffer(arg, view, PyBUF_SIMPLE) < 0) {
                PyErr_Clear();
                return bad_arg(st, index, c == 'y' ? "a bytes-like object" : "str or a bytes-like object", arg);
            }
            break;
        }
        const char **out = va_arg(*va, const char **);
        Py_ssize_t *size = NULL;
        if (**format == '#') { (*format)++; size = va_arg(*va, Py_ssize_t *); }
        if (none_ok && arg == Py_None) { *out = NULL; if (size) *size = 0; break; }
        const char *data;
        Py_ssize_t n;
        if (c != 'y' && PyUnicode_Check(arg)) {
            data = PyUnicode_AsUTF8AndSize(arg, &n);
            if (!data) return 0;
        } else if (PyBytes_Check(arg)) { data = PyBytes_AS_STRING(arg); n = PyBytes_GET_SIZE(arg); }
        else if (size && PyByteArray_Check(arg)) { data = PyByteArray_AS_STRING(arg); n = PyByteArray_GET_SIZE(arg); }
        else return bad_arg(st, index, c == 'y' ? "bytes" : none_ok ? "str or None" : "str", arg);
        if (!size && strlen(data) != (size_t)n) { PyErr_SetString(PyExc_ValueError, "embedded null character"); return 0; }
        *out = data;
        if (size) *size = n;
        break;
    }
    case 'w': {
        if (**format != '*') { PyErr_SetString(PyExc_SystemError, "invalid use of 'w' format character"); return 0; }
        (*format)++;
        Py_buffer *view = va_arg(*va, Py_buffer *);
        if (PyObject_GetBuffer(arg, view, PyBUF_WRITABLE) < 0) { PyErr_Clear(); return bad_arg(st, index, "read-write bytes-like object", arg); }
        break;
    }
    case 'e': {
        /* "es", "et", with an optional '#': text in a named encoding. */
        char kind = *(*format)++;
        const char *encoding = va_arg(*va, const char *);
        char **out = va_arg(*va, char **);
        Py_ssize_t *size = NULL;
        if (**format == '#') { (*format)++; size = va_arg(*va, Py_ssize_t *); }
        PyObject *bytes;
        if (kind == 't' && (PyBytes_Check(arg) || PyByteArray_Check(arg))) bytes = PyBytes_Check(arg) ? Py_NewRef(arg) : PyBytes_FromStringAndSize(PyByteArray_AS_STRING(arg), PyByteArray_GET_SIZE(arg));
        else if (PyUnicode_Check(arg)) bytes = PyUnicode_AsEncodedString(arg, encoding, NULL);
        else return bad_arg(st, index, "str", arg);
        if (!bytes) return 0;
        Py_ssize_t n = PyBytes_GET_SIZE(bytes);
        if (size && *out) {
            if (n + 1 > *size) { Py_DECREF(bytes); PyErr_SetString(PyExc_ValueError, "encoded string too long"); return 0; }
        } else {
            *out = PyMem_Malloc((size_t)n + 1);
        }
        memcpy(*out, PyBytes_AS_STRING(bytes), (size_t)n + 1);
        if (size) *size = n;
        Py_DECREF(bytes);
        break;
    }
    default:
        PyErr_Format(PyExc_SystemError, "unsupported format character '%c' in argument parsing", c);
        return 0;
    }
    return 1;
}

/* Skip one format unit and the varargs it would consume. */
static void skip_item(const char **format, va_list *va)
{
    char c = *(*format)++;
    switch (c) {
    case '(':
        while (**format && **format != ')') skip_item(format, va);
        if (**format == ')') (*format)++;
        return;
    case 'O':
        if (**format == '!' || **format == '&') { (*format)++; (void)va_arg(*va, void *); }
        (void)va_arg(*va, void *);
        return;
    case 's': case 'z': case 'y':
        (void)va_arg(*va, void *);
        if (**format == '#') { (*format)++; (void)va_arg(*va, void *); }
        else if (**format == '*') (*format)++;
        return;
    case 'w':
        if (**format == '*') (*format)++;
        (void)va_arg(*va, void *);
        return;
    case 'e':
        (*format)++;
        (void)va_arg(*va, void *); (void)va_arg(*va, void *);
        if (**format == '#') { (*format)++; (void)va_arg(*va, void *); }
        return;
    default:
        (void)va_arg(*va, void *);
    }
}

static void parse_tail(parse_state *st, const char *format)
{
    const char *colon = strchr(format, ':'), *semi = strchr(format, ';');
    if (colon) st->fname = colon + 1;
    if (semi) st->message = semi + 1;
}

static int end_of_units(char c) { return c == 0 || c == ':' || c == ';'; }

/* How many arguments FORMAT requires and allows. */
static void count_units(const char *format, int *min, int *max)
{
    int n = 0, depth = 0;
    *min = -1;
    for (const char *f = format; !(depth == 0 && end_of_units(*f)); f++) {
        char c = *f;
        if (c == '(') { if (depth++ == 0) n++; continue; }
        if (c == ')') { depth--; continue; }
        if (depth) continue;
        if (c == '|') { if (*min < 0) *min = n; continue; }
        if (c == '$') { if (*min < 0) *min = n; continue; }
        if (c == '#' || c == '*' || c == '!' || c == '&') continue;
        if (c == 'e') { f++; n++; continue; }
        n++;
    }
    if (*min < 0) *min = n;
    *max = n;
}

static int vgetargs(PyObject *args, PyObject *kwds, const char *format, char **kwlist, va_list *va)
{
    parse_state st = { NULL, NULL, { NULL }, 0 };
    parse_tail(&st, format);
    Py_ssize_t nargs = PyTuple_GET_SIZE(args);
    if (!kwlist) {
        /* Positional only: report the count as CPython does. */
        int min, max;
        count_units(format, &min, &max);
        if (nargs < min || nargs > max) {
            if (st.message) { PyErr_SetString(PyExc_TypeError, st.message); return 0; }
            PyErr_Format(PyExc_TypeError, "%s%s takes %s %d argument%s (%zd given)",
                         st.fname ? st.fname : "function", st.fname ? "()" : "",
                         min == max ? "exactly" : nargs < min ? "at least" : "at most",
                         nargs < min ? min : max, (nargs < min ? min : max) == 1 ? "" : "s", nargs);
            return 0;
        }
    }
    Py_ssize_t nkw = kwds ? PyDict_Size(kwds) : 0, used = 0;
    int index = 0, optional = 0, keyword_only = 0;
    const char *f = format;
    while (!end_of_units(*f)) {
        if (*f == '|') { optional = 1; f++; continue; }
        if (*f == '$') { keyword_only = 1; f++; continue; }
        PyObject *arg = NULL;
        if (!keyword_only && index < nargs) arg = PyTuple_GET_ITEM(args, index);
        if (kwlist && kwlist[index] && kwlist[index][0] && nkw) {
            PyObject *v = PyDict_GetItemString(kwds, kwlist[index]);
            if (v) {
                if (arg) {
                    PyErr_Format(PyExc_TypeError, "argument for %s() given by name ('%s') and position (%d)",
                                 st.fname ? st.fname : "function", kwlist[index], index + 1);
                    return 0;
                }
                arg = v;
                used++;
            }
        }
        if (!arg) {
            if (!optional) {
                if (kwlist && kwlist[index] && kwlist[index][0])
                    PyErr_Format(PyExc_TypeError, "%s() missing required argument '%s' (pos %d)",
                                 st.fname ? st.fname : "function", kwlist[index], index + 1);
                else
                    PyErr_Format(PyExc_TypeError, "%s() takes at least %d positional argument%s (%zd given)",
                                 st.fname ? st.fname : "function", index + 1, index ? "s" : "", nargs);
                return 0;
            }
            skip_item(&f, va);
        } else if (!convert_item(&st, arg, &f, va, index)) {
            return 0;
        }
        index++;
    }
    if (nargs > index) {
        PyErr_Format(PyExc_TypeError, "%s() takes at most %d argument%s (%zd given)",
                     st.fname ? st.fname : "function", index, index == 1 ? "" : "s", nargs);
        return 0;
    }
    if (used < nkw) {
        /* A keyword that names no parameter. */
        Py_ssize_t pos = 0;
        PyObject *k, *v;
        while (PyDict_Next(kwds, &pos, &k, &v)) {
            int known = 0;
            for (int i = 0; kwlist && i < index && kwlist[i]; i++)
                if (kwlist[i][0] && PyUnicode_CompareWithASCIIString(k, kwlist[i]) == 0) known = 1;
            if (!known) {
                PyErr_Format(PyExc_TypeError, "%s() got an unexpected keyword argument '%U'", st.fname ? st.fname : "function", k);
                return 0;
            }
        }
    }
    return 1;
}

int PyArg_ParseTuple(PyObject *args, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    int r = vgetargs(args, NULL, format, NULL, &va);
    va_end(va);
    return r;
}
int _PyArg_ParseTuple_SizeT(PyObject *args, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    int r = vgetargs(args, NULL, format, NULL, &va);
    va_end(va);
    return r;
}
int PyArg_VaParse(PyObject *args, const char *format, va_list va)
{
    va_list copy;
    va_copy(copy, va);
    int r = vgetargs(args, NULL, format, NULL, &copy);
    va_end(copy);
    return r;
}
int PyArg_ParseTupleAndKeywords(PyObject *args, PyObject *kwds, const char *format, char *const *kwlist, ...)
{
    va_list va;
    va_start(va, kwlist);
    int r = vgetargs(args, kwds, format, (char **)kwlist, &va);
    va_end(va);
    return r;
}
int _PyArg_ParseTupleAndKeywords_SizeT(PyObject *args, PyObject *kwds, const char *format, char *const *kwlist, ...)
{
    va_list va;
    va_start(va, kwlist);
    int r = vgetargs(args, kwds, format, (char **)kwlist, &va);
    va_end(va);
    return r;
}
int PyArg_VaParseTupleAndKeywords(PyObject *args, PyObject *kwds, const char *format, char *const *kwlist, va_list va)
{
    va_list copy;
    va_copy(copy, va);
    int r = vgetargs(args, kwds, format, (char **)kwlist, &copy);
    va_end(copy);
    return r;
}
/* One object by a single format unit, or several as a tuple. */
int PyArg_Parse(PyObject *arg, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    int r;
    const char *f = format;
    if (*f == '(' || (f[0] && !end_of_units(f[1]) && f[1] != '#' && f[1] != '*' && f[1] != '!' && f[1] != '&' && PyTuple_Check(arg)))
        r = vgetargs(arg, NULL, format, NULL, &va);
    else {
        parse_state st = { NULL, NULL, { NULL }, 0 };
        parse_tail(&st, format);
        r = convert_item(&st, arg, &f, &va, 0);
    }
    va_end(va);
    return r;
}
int _PyArg_Parse_SizeT(PyObject *arg, const char *format, ...)
{
    va_list va;
    va_start(va, format);
    parse_state st = { NULL, NULL, { NULL }, 0 };
    const char *f = format;
    parse_tail(&st, format);
    int r = convert_item(&st, arg, &f, &va, 0);
    va_end(va);
    return r;
}

int PyArg_UnpackTuple(PyObject *args, const char *name, Py_ssize_t min, Py_ssize_t max, ...)
{
    Py_ssize_t n = PyTuple_GET_SIZE(args);
    if (n < min || n > max) {
        PyErr_Format(PyExc_TypeError, "%s expected %s%zd argument%s, got %zd", name,
                     min == max ? "" : n < min ? "at least " : "at most ", n < min ? min : max,
                     (n < min ? min : max) == 1 ? "" : "s", n);
        return 0;
    }
    va_list va;
    va_start(va, max);
    for (Py_ssize_t i = 0; i < n; i++) *va_arg(va, PyObject **) = PyTuple_GET_ITEM(args, i);
    va_end(va);
    return 1;
}

int PyArg_ValidateKeywordArguments(PyObject *kwds)
{
    if (!PyDict_Check(kwds)) { PyErr_BadInternalCall(); return 0; }
    return 1;
}

/* ---- Building values ---------------------------------------------- */

static PyObject *build_item(const char **format, va_list *va);

static PyObject *build_sequence(const char **format, va_list *va, char close, int kind)
{
    PyObject *list = PyList_New(0);
    while (list && **format && **format != close) {
        if (**format == ',' || **format == ' ' || **format == ':' || **format == '\t') { (*format)++; continue; }
        PyObject *item = build_item(format, va);
        if (!item || PyList_Append(list, item) < 0) Py_CLEAR(list);
        Py_XDECREF(item);
    }
    if (!list) {
        /* Consume the rest so the caller's va_list stays in step. */
        return NULL;
    }
    if (**format == close) (*format)++;
    PyObject *r;
    if (kind == 't') r = PyList_AsTuple(list);
    else if (kind == 'l') r = Py_NewRef(list);
    else {
        r = PyDict_New();
        for (Py_ssize_t i = 0; r && i + 1 < PyList_GET_SIZE(list); i += 2)
            if (PyDict_SetItem(r, PyList_GET_ITEM(list, i), PyList_GET_ITEM(list, i + 1)) < 0) Py_CLEAR(r);
    }
    Py_DECREF(list);
    return r;
}

static PyObject *build_item(const char **format, va_list *va)
{
    char c = *(*format)++;
    switch (c) {
    case '(': return build_sequence(format, va, ')', 't');
    case '[': return build_sequence(format, va, ']', 'l');
    case '{': return build_sequence(format, va, '}', 'd');
    case 'b': case 'B': case 'h': case 'i': return PyLong_FromLong(va_arg(*va, int));
    case 'H': return PyLong_FromLong((unsigned short)va_arg(*va, unsigned int));
    case 'I': return PyLong_FromUnsignedLong(va_arg(*va, unsigned int));
    case 'l': return PyLong_FromLong(va_arg(*va, long));
    case 'k': return PyLong_FromUnsignedLong(va_arg(*va, unsigned long));
    case 'L': return PyLong_FromLongLong(va_arg(*va, long long));
    case 'K': return PyLong_FromUnsignedLongLong(va_arg(*va, unsigned long long));
    case 'n': return PyLong_FromSsize_t(va_arg(*va, Py_ssize_t));
    case 'f': case 'd': return PyFloat_FromDouble(va_arg(*va, double));
    case 'D': { Py_complex *v = va_arg(*va, Py_complex *); return PyComplex_FromCComplex(*v); }
    case 'p': return PyBool_FromLong(va_arg(*va, int));
    case 'c': { char ch = (char)va_arg(*va, int); return PyBytes_FromStringAndSize(&ch, 1); }
    case 'C': return PyUnicode_FromOrdinal(va_arg(*va, int));
    case 's': case 'z': case 'U': case 'y': {
        const char *s = va_arg(*va, const char *);
        Py_ssize_t n = -1;
        if (**format == '#') { (*format)++; n = va_arg(*va, Py_ssize_t); }
        if (!s) Py_RETURN_NONE;
        if (n < 0) n = (Py_ssize_t)strlen(s);
        return c == 'y' ? PyBytes_FromStringAndSize(s, n) : PyUnicode_FromStringAndSize(s, n);
    }
    case 'N': case 'S': case 'O': {
        if (**format == '&') {
            (*format)++;
            PyObject *(*converter)(void *) = va_arg(*va, PyObject *(*)(void *));
            return converter(va_arg(*va, void *));
        }
        PyObject *o = va_arg(*va, PyObject *);
        if (!o) {
            if (!PyErr_Occurred()) PyErr_SetString(PyExc_SystemError, "NULL object passed to Py_BuildValue");
            return NULL;
        }
        return c == 'N' ? o : Py_NewRef(o);
    }
    default:
        PyErr_Format(PyExc_SystemError, "bad format char '%c' passed to Py_BuildValue", c);
        return NULL;
    }
}

PyObject *Py_VaBuildValue(const char *format, va_list va)
{
    va_list copy;
    va_copy(copy, va);
    const char *f = format;
    PyObject *first = NULL, *list = NULL;
    int count = 0;
    while (*f) {
        if (*f == ',' || *f == ' ' || *f == ':' || *f == '\t') { f++; continue; }
        PyObject *item = build_item(&f, &copy);
        if (!item) { Py_XDECREF(first); Py_XDECREF(list); va_end(copy); return NULL; }
        if (count == 0) first = item;
        else {
            if (!list) { list = PyList_New(0); PyList_Append(list, first); Py_CLEAR(first); }
            PyList_Append(list, item);
            Py_DECREF(item);
        }
        count++;
    }
    va_end(copy);
    if (count == 0) Py_RETURN_NONE;
    if (count == 1) return first;
    PyObject *tuple = PyList_AsTuple(list);
    Py_DECREF(list);
    return tuple;
}
PyObject *Py_BuildValue(const char *format, ...)
{
    va_list va;
    va_start(va, format);
    PyObject *r = Py_VaBuildValue(format, va);
    va_end(va);
    return r;
}
PyObject *_Py_BuildValue_SizeT(const char *format, ...)
{
    va_list va;
    va_start(va, format);
    PyObject *r = Py_VaBuildValue(format, va);
    va_end(va);
    return r;
}
PyObject *_Py_VaBuildValue_SizeT(const char *format, va_list va) { return Py_VaBuildValue(format, va); }
