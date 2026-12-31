/* SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0 */

/* Private CPython functions that the standard library's own extension
   modules import: Argument Clinic helpers, the bytes writer, float
   packing, time conversion and file descriptor helpers. The structs
   declared here follow CPython 3.14's internal headers. */

#include "egpy.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

const unsigned int _Py_ctype_table[256] = {
#include "ctype.inc"
};

/* ---- Argument Clinic ---------------------------------------------- */

#undef _PyArg_CheckPositional
int _PyArg_CheckPositional(const char *name, Py_ssize_t nargs, Py_ssize_t min, Py_ssize_t max)
{
    if (nargs < min) {
        if (name) PyErr_Format(PyExc_TypeError, "%.200s expected %s%zd argument%s, got %zd",
                               name, min == max ? "" : "at least ", min, min == 1 ? "" : "s", nargs);
        else PyErr_Format(PyExc_TypeError, "unpacked tuple should have %s%zd element%s, but has %zd",
                          min == max ? "" : "at least ", min, min == 1 ? "" : "s", nargs);
        return 0;
    }
    if (nargs > max) {
        if (name) PyErr_Format(PyExc_TypeError, "%.200s expected %s%zd argument%s, got %zd",
                               name, min == max ? "" : "at most ", max, max == 1 ? "" : "s", nargs);
        else PyErr_Format(PyExc_TypeError, "unpacked tuple should have %s%zd element%s, but has %zd",
                          min == max ? "" : "at most ", max, max == 1 ? "" : "s", nargs);
        return 0;
    }
    return 1;
}

void _PyArg_BadArgument(const char *fname, const char *displayname, const char *expected, PyObject *arg)
{
    PyErr_Format(PyExc_TypeError, "%.200s() %.200s must be %.50s, not %.50s",
                 fname, displayname, expected, arg == Py_None ? "None" : Py_TYPE(arg)->tp_name);
}

#undef _PyArg_NoKeywords
int _PyArg_NoKeywords(const char *name, PyObject *kwargs)
{
    if (!kwargs || (PyDict_Check(kwargs) && PyDict_Size(kwargs) == 0)) return 1;
    PyErr_Format(PyExc_TypeError, "%.200s() takes no keyword arguments", name);
    return 0;
}
#undef _PyArg_NoPositional
int _PyArg_NoPositional(const char *name, PyObject *args)
{
    if (!args || PyTuple_GET_SIZE(args) == 0) return 1;
    PyErr_Format(PyExc_TypeError, "%.200s() takes no positional arguments", name);
    return 0;
}
int _PyArg_NoKwnames(const char *name, PyObject *kwnames)
{
    if (!kwnames || PyTuple_GET_SIZE(kwnames) == 0) return 1;
    PyErr_Format(PyExc_TypeError, "%.200s() takes no keyword arguments", name);
    return 0;
}

/* Arguments given positionally and by keyword, in parameter order in
   BUF. A parameter not given is NULL. The keyword values are in KWARGS,
   or after the positional ones in ARGS with their names in KWNAMES. */
PyObject *const *_PyArg_UnpackKeywords(PyObject *const *args, Py_ssize_t nargs, PyObject *kwargs,
                                       PyObject *kwnames, struct _PyArg_Parser *parser,
                                       int minpos, int maxpos, int minkw, int varpos, PyObject **buf)
{
    const char *const *keywords = parser->keywords;
    const char *fname = parser->fname ? parser->fname : "function";
    int total = 0, positional_only = 0;
    while (keywords[total]) total++;
    while (positional_only < total && !keywords[positional_only][0]) positional_only++;
    Py_ssize_t nkw = kwargs ? PyDict_Size(kwargs) : kwnames ? PyTuple_GET_SIZE(kwnames) : 0;
    if (!varpos && nargs > maxpos) {
        PyErr_Format(PyExc_TypeError, "%.200s() takes %s %d positional argument%s (%zd given)", fname,
                     minpos < maxpos ? "at most" : "exactly", maxpos, maxpos == 1 ? "" : "s", nargs);
        return NULL;
    }
    Py_ssize_t npositional = nargs < maxpos ? nargs : maxpos;
    for (Py_ssize_t i = 0; i < npositional; i++) buf[i] = args[i];
    Py_ssize_t found = 0;
    for (int i = (int)npositional; i < total; i++) {
        PyObject *value = NULL;
        if (nkw && keywords[i][0]) {
            if (kwargs) value = PyDict_GetItemString(kwargs, keywords[i]);
            else
                for (Py_ssize_t k = 0; k < nkw; k++)
                    if (PyUnicode_CompareWithASCIIString(PyTuple_GET_ITEM(kwnames, k), keywords[i]) == 0) {
                        value = args[nargs + k];
                        break;
                    }
        }
        if (value) found++;
        buf[i] = value;
        if (!value && (i < minpos || (maxpos <= i && i < maxpos + minkw))) {
            if (i < positional_only)
                PyErr_Format(PyExc_TypeError, "%.200s() takes %s %d positional argument%s (%zd given)", fname,
                             minpos < maxpos ? "at least" : "exactly", minpos, minpos == 1 ? "" : "s", nargs);
            else
                PyErr_Format(PyExc_TypeError, "%.200s() missing required argument '%s' (pos %d)", fname, keywords[i], i + 1);
            return NULL;
        }
    }
    if (found < nkw) {
        /* A keyword that names a parameter already given, or none at all. */
        for (Py_ssize_t k = 0; k < nkw; k++) {
            PyObject *key = NULL;
            if (kwnames) key = PyTuple_GET_ITEM(kwnames, k);
            else { Py_ssize_t pos = 0, at = 0; PyObject *v; while (PyDict_Next(kwargs, &pos, &key, &v) && at++ < k) {} }
            int index = -1;
            for (int i = positional_only; i < total; i++)
                if (key && PyUnicode_Check(key) && PyUnicode_CompareWithASCIIString(key, keywords[i]) == 0) index = i;
            if (index < 0) {
                PyErr_Format(PyExc_TypeError, "%.200s() got an unexpected keyword argument '%S'", fname, key);
                return NULL;
            }
            if (index < npositional) {
                PyErr_Format(PyExc_TypeError, "argument for %.200s() given by name ('%s') and position (%d)",
                             fname, keywords[index], index + 1);
                return NULL;
            }
        }
    }
    return buf;
}

/* ---- The once flag ------------------------------------------------ */

int _PyOnceFlag_CallOnceSlow(_PyOnceFlag *flag, int (*fn)(void *), void *arg)
{
    if (flag->v == 4) return 0;
    int r = fn(arg);
    if (r == 0) flag->v = 4;
    return r;
}

/* ---- Integer converters ------------------------------------------- */

#define UNSIGNED_CONVERTER(name, type, max, what) \
    int name(PyObject *obj, void *ptr) \
    { \
        if (PyLong_Check(obj) && _PyLong_Sign(obj) < 0) { \
            PyErr_SetString(PyExc_ValueError, "value must be positive"); \
            return 0; \
        } \
        unsigned long long v = PyLong_AsUnsignedLongLong(obj); \
        if (v == (unsigned long long)-1 && PyErr_Occurred()) return 0; \
        if (v > (unsigned long long)(max)) { \
            PyErr_SetString(PyExc_OverflowError, "Python int too large to convert to C " what); \
            return 0; \
        } \
        *(type *)ptr = (type)v; \
        return 1; \
    }
UNSIGNED_CONVERTER(_PyLong_UnsignedShort_Converter, unsigned short, USHRT_MAX, "unsigned short")
UNSIGNED_CONVERTER(_PyLong_UnsignedInt_Converter, unsigned int, UINT_MAX, "unsigned int")
UNSIGNED_CONVERTER(_PyLong_UnsignedLong_Converter, unsigned long, ULONG_MAX, "unsigned long")
UNSIGNED_CONVERTER(_PyLong_UnsignedLongLong_Converter, unsigned long long, ULLONG_MAX, "unsigned long long")
UNSIGNED_CONVERTER(_PyLong_Size_t_Converter, size_t, SIZE_MAX, "size_t")
UNSIGNED_CONVERTER(_PyLong_UInt8_Converter, uint8_t, UINT8_MAX, "uint8_t")
UNSIGNED_CONVERTER(_PyLong_UInt16_Converter, uint16_t, UINT16_MAX, "uint16_t")
UNSIGNED_CONVERTER(_PyLong_UInt32_Converter, uint32_t, UINT32_MAX, "uint32_t")
UNSIGNED_CONVERTER(_PyLong_UInt64_Converter, uint64_t, UINT64_MAX, "uint64_t")

/* ---- Packing floats ----------------------------------------------- */

static void put_bytes(const unsigned char *native, char *p, int n, int le)
{
    /* This machine is little endian. */
    for (int i = 0; i < n; i++) p[i] = (char)native[le ? i : n - 1 - i];
}
static void get_bytes(const char *p, unsigned char *native, int n, int le)
{
    for (int i = 0; i < n; i++) native[i] = (unsigned char)p[le ? i : n - 1 - i];
}

int PyFloat_Pack8(double x, char *p, int le)
{
    unsigned char b[8];
    memcpy(b, &x, 8);
    put_bytes(b, p, 8, le);
    return 0;
}
int PyFloat_Pack4(double x, char *p, int le)
{
    float f = (float)x;
    if (isinf(f) && !isinf(x)) { PyErr_SetString(PyExc_OverflowError, "float too large to pack with f format"); return -1; }
    unsigned char b[4];
    memcpy(b, &f, 4);
    put_bytes(b, p, 4, le);
    return 0;
}
int PyFloat_Pack2(double x, char *p, int le)
{
    /* IEEE 754 binary16, rounding to nearest even. */
    unsigned short bits;
    unsigned sign = signbit(x) ? 0x8000u : 0;
    if (isnan(x)) bits = (unsigned short)(sign | 0x7e00u);
    else if (isinf(x)) bits = (unsigned short)(sign | 0x7c00u);
    else if (x == 0.0) bits = (unsigned short)sign;
    else {
        int e;
        double f = frexp(fabs(x), &e);         /* 0.5 <= f < 1 */
        f *= 2.0; e--;
        if (e >= 16) { PyErr_SetString(PyExc_OverflowError, "float too large to pack with e format"); return -1; }
        unsigned mantissa;
        if (e < -14) { f = ldexp(f, 14 + e); e = -15; mantissa = (unsigned)nearbyint(f * 1024.0); }
        else mantissa = (unsigned)nearbyint((f - 1.0) * 1024.0);
        if (e >= -14 && mantissa == 1024) { mantissa = 0; e++; }
        else if (e == -15 && mantissa == 1024) { mantissa = 0; e = -14; }
        if (e >= 16) { PyErr_SetString(PyExc_OverflowError, "float too large to pack with e format"); return -1; }
        bits = (unsigned short)(sign | ((unsigned)(e + 15) << 10) | mantissa);
    }
    unsigned char b[2] = { (unsigned char)(bits & 0xff), (unsigned char)(bits >> 8) };
    put_bytes(b, p, 2, le);
    return 0;
}
double PyFloat_Unpack8(const char *p, int le)
{
    unsigned char b[8];
    double x;
    get_bytes(p, b, 8, le);
    memcpy(&x, b, 8);
    return x;
}
double PyFloat_Unpack4(const char *p, int le)
{
    unsigned char b[4];
    float f;
    get_bytes(p, b, 4, le);
    memcpy(&f, b, 4);
    return f;
}
double PyFloat_Unpack2(const char *p, int le)
{
    unsigned char b[2];
    get_bytes(p, b, 2, le);
    unsigned bits = b[0] | ((unsigned)b[1] << 8);
    int e = (int)((bits >> 10) & 0x1f);
    unsigned mantissa = bits & 0x3ff;
    double x;
    if (e == 0x1f) x = mantissa ? NAN : INFINITY;
    else if (e == 0) x = ldexp((double)mantissa, -24);
    else x = ldexp(1.0 + mantissa / 1024.0, e - 15);
    return (bits & 0x8000) ? -x : x;
}

/* ---- The bytes writer --------------------------------------------- */

typedef struct {
    PyObject *buffer;
    Py_ssize_t allocated;
    Py_ssize_t min_size;
    int use_bytearray;
    int overallocate;
    int use_small_buffer;
    char small_buffer[512];
} _PyBytesWriter;

void _PyBytesWriter_Init(_PyBytesWriter *writer)
{
    memset(writer, 0, offsetof(_PyBytesWriter, small_buffer));
    writer->use_small_buffer = 1;
    writer->allocated = sizeof(writer->small_buffer);
}

static char *writer_start(_PyBytesWriter *writer)
{
    if (writer->use_small_buffer) return writer->small_buffer;
    return writer->use_bytearray ? PyByteArray_AS_STRING(writer->buffer) : PyBytes_AS_STRING(writer->buffer);
}

void *_PyBytesWriter_Resize(_PyBytesWriter *writer, void *str, Py_ssize_t size)
{
    Py_ssize_t used = (char *)str - writer_start(writer);
    Py_ssize_t allocated = writer->overallocate ? size + size / 4 : size;
    PyObject *fresh = writer->use_bytearray ? PyByteArray_FromStringAndSize(NULL, allocated)
                                            : PyBytes_FromStringAndSize(NULL, allocated);
    if (!fresh) return NULL;
    char *data = writer->use_bytearray ? PyByteArray_AS_STRING(fresh) : PyBytes_AS_STRING(fresh);
    memcpy(data, writer_start(writer), (size_t)used);
    Py_XSETREF(writer->buffer, fresh);
    writer->use_small_buffer = 0;
    writer->allocated = allocated;
    return data + used;
}

void *_PyBytesWriter_Prepare(_PyBytesWriter *writer, void *str, Py_ssize_t size)
{
    if (size == 0) return str;
    writer->min_size += size;
    if (writer->min_size > writer->allocated) return _PyBytesWriter_Resize(writer, str, writer->min_size);
    return str;
}

void *_PyBytesWriter_Alloc(_PyBytesWriter *writer, Py_ssize_t size)
{
    return _PyBytesWriter_Prepare(writer, writer->small_buffer, size);
}

void *_PyBytesWriter_WriteBytes(_PyBytesWriter *writer, void *str, const void *bytes, Py_ssize_t size)
{
    char *p = _PyBytesWriter_Prepare(writer, str, size);
    if (!p) return NULL;
    memcpy(p, bytes, (size_t)size);
    return p + size;
}

PyObject *_PyBytesWriter_Finish(_PyBytesWriter *writer, void *str)
{
    Py_ssize_t size = (char *)str - writer_start(writer);
    PyObject *result;
    if (writer->use_small_buffer) {
        result = writer->use_bytearray ? PyByteArray_FromStringAndSize(writer->small_buffer, size)
                                       : PyBytes_FromStringAndSize(writer->small_buffer, size);
    } else {
        result = writer->buffer;
        writer->buffer = NULL;
        if (writer->use_bytearray) { if (PyByteArray_Resize(result, size) < 0) Py_CLEAR(result); }
        else if (size != PyBytes_GET_SIZE(result) && _PyBytes_Resize(&result, size) < 0) result = NULL;
    }
    return result;
}

void _PyBytesWriter_Dealloc(_PyBytesWriter *writer) { Py_CLEAR(writer->buffer); }

/* ---- Time --------------------------------------------------------- */

typedef enum { ROUND_FLOOR = 0, ROUND_CEILING = 1, ROUND_HALF_EVEN = 2, ROUND_UP = 3 } round_mode;

static PyTime_t divide_round(PyTime_t t, PyTime_t k, round_mode round)
{
    PyTime_t q = t / k, r = t % k;
    if (r == 0) return q;
    switch (round) {
    case ROUND_FLOOR: return t < 0 ? q - 1 : q;
    case ROUND_CEILING: return t < 0 ? q : q + 1;
    case ROUND_UP: return t < 0 ? q - 1 : q + 1;
    default: {
        PyTime_t twice = (r < 0 ? -r : r) * 2;
        if (twice > k || (twice == k && (q & 1))) return t < 0 ? q - 1 : q + 1;
        return q;
    }
    }
}

static double round_double(double x, round_mode round)
{
    switch (round) {
    case ROUND_FLOOR: return floor(x);
    case ROUND_CEILING: return ceil(x);
    case ROUND_UP: return x >= 0 ? ceil(x) : floor(x);
    default: return nearbyint(x);
    }
}

static int time_from_object(PyTime_t *t, PyObject *obj, round_mode round, long unit)
{
    if (PyFloat_Check(obj)) {
        double d = PyFloat_AsDouble(obj);
        if (isnan(d)) { PyErr_SetString(PyExc_ValueError, "Invalid value NaN (not a number)"); return -1; }
        d = round_double(d * (double)unit, round);
        if (!(d > -9.2e18 && d < 9.2e18)) { PyErr_SetString(PyExc_OverflowError, "timestamp too large to convert to C PyTime_t"); return -1; }
        *t = (PyTime_t)d;
        return 0;
    }
    long long sec = PyLong_AsLongLong(obj);
    if (sec == -1 && PyErr_Occurred()) {
        if (PyErr_ExceptionMatches(PyExc_OverflowError)) {
            PyErr_Clear();
            PyErr_SetString(PyExc_OverflowError, "timestamp too large to convert to C PyTime_t");
        }
        return -1;
    }
    if (sec > INT64_MAX / unit || sec < INT64_MIN / unit) {
        PyErr_SetString(PyExc_OverflowError, "timestamp too large to convert to C PyTime_t");
        return -1;
    }
    *t = sec * unit;
    return 0;
}

PyTime_t _PyTime_FromSeconds(int seconds) { return (PyTime_t)seconds * 1000000000LL; }
int _PyTime_FromSecondsObject(PyTime_t *t, PyObject *obj, int round) { return time_from_object(t, obj, (round_mode)round, 1000000000L); }
int _PyTime_FromMillisecondsObject(PyTime_t *t, PyObject *obj, int round) { return time_from_object(t, obj, (round_mode)round, 1000000L); }
int _PyTime_FromLong(PyTime_t *t, PyObject *obj)
{
    long long v = PyLong_AsLongLong(obj);
    if (v == -1 && PyErr_Occurred()) return -1;
    *t = v;
    return 0;
}
PyObject *_PyTime_AsLong(PyTime_t t) { return PyLong_FromLongLong(t); }
PyTime_t _PyTime_AsMilliseconds(PyTime_t t, int round) { return divide_round(t, 1000000, (round_mode)round); }
PyTime_t _PyTime_AsMicroseconds(PyTime_t t, int round) { return divide_round(t, 1000, (round_mode)round); }
double PyTime_AsSecondsDouble(PyTime_t t) { return (double)t / 1e9; }

void _PyTime_AsTimeval_clamp(PyTime_t t, struct timeval *tv, int round)
{
    PyTime_t us = divide_round(t, 1000, (round_mode)round);
    PyTime_t sec = us / 1000000, usec = us % 1000000;
    if (usec < 0) { usec += 1000000; sec -= 1; }
    tv->tv_sec = (time_t)sec;
    tv->tv_usec = (suseconds_t)usec;
}
int _PyTime_AsTimeval(PyTime_t t, struct timeval *tv, int round)
{
    _PyTime_AsTimeval_clamp(t, tv, round);
    return 0;
}
int _PyTime_AsTimespec(PyTime_t t, struct timespec *ts)
{
    PyTime_t sec = t / 1000000000LL, nsec = t % 1000000000LL;
    if (nsec < 0) { nsec += 1000000000LL; sec -= 1; }
    ts->tv_sec = (time_t)sec;
    ts->tv_nsec = (long)nsec;
    return 0;
}
void _PyTime_AsTimespec_clamp(PyTime_t t, struct timespec *ts) { _PyTime_AsTimespec(t, ts); }

static PyTime_t clock_now(clockid_t clock)
{
    struct timespec ts;
    clock_gettime(clock, &ts);
    return (PyTime_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}
int PyTime_Monotonic(PyTime_t *result) { *result = clock_now(CLOCK_MONOTONIC); return 0; }
int PyTime_MonotonicRaw(PyTime_t *result) { *result = clock_now(CLOCK_MONOTONIC); return 0; }
int PyTime_PerfCounter(PyTime_t *result) { *result = clock_now(CLOCK_MONOTONIC); return 0; }
int PyTime_PerfCounterRaw(PyTime_t *result) { *result = clock_now(CLOCK_MONOTONIC); return 0; }
int PyTime_Time(PyTime_t *result) { *result = clock_now(CLOCK_REALTIME); return 0; }
int PyTime_TimeRaw(PyTime_t *result) { *result = clock_now(CLOCK_REALTIME); return 0; }
PyTime_t _PyDeadline_Init(PyTime_t timeout) { return clock_now(CLOCK_MONOTONIC) + timeout; }
PyTime_t _PyDeadline_Get(PyTime_t deadline) { return deadline - clock_now(CLOCK_MONOTONIC); }
PyObject *_PyLong_FromTime_t(time_t t) { return PyLong_FromLongLong((long long)t); }
time_t _PyLong_AsTime_t(PyObject *obj) { return (time_t)PyLong_AsLongLong(obj); }

/* ---- File descriptors --------------------------------------------- */

int _Py_set_inheritable(int fd, int inheritable, int *atomic_flag_works)
{
    (void)atomic_flag_works;
    int flags = fcntl(fd, F_GETFD);
    if (flags < 0) { PyErr_SetFromErrno(PyExc_OSError); return -1; }
    int fresh = inheritable ? (flags & ~FD_CLOEXEC) : (flags | FD_CLOEXEC);
    if (fresh != flags && fcntl(fd, F_SETFD, fresh) < 0) { PyErr_SetFromErrno(PyExc_OSError); return -1; }
    return 0;
}
int _Py_set_inheritable_async_safe(int fd, int inheritable, int *atomic_flag_works)
{
    (void)atomic_flag_works;
    int flags = fcntl(fd, F_GETFD);
    if (flags < 0) return -1;
    return fcntl(fd, F_SETFD, inheritable ? (flags & ~FD_CLOEXEC) : (flags | FD_CLOEXEC));
}
int _Py_dup(int fd)
{
    int copy = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    if (copy < 0) { PyErr_SetFromErrno(PyExc_OSError); return -1; }
    return copy;
}
int _Py_get_inheritable(int fd)
{
    int flags = fcntl(fd, F_GETFD);
    if (flags < 0) { PyErr_SetFromErrno(PyExc_OSError); return -1; }
    return !(flags & FD_CLOEXEC);
}
