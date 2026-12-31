/* SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0 */

/* The egpy C-API adapter: CPython 3.14's C API for extension modules,
   over egpy. It is compiled against an installed CPython's headers, so
   every object C code can see has that CPython's layout. The objects
   here are real C objects. What they mean (arithmetic, string methods,
   attribute access on Python objects) is asked of egpy through one
   upcall. See docs/developer/python-capi.md. */

#ifndef EGPY_CAPI_H
#define EGPY_CAPI_H

#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <stdint.h>
#include <stddef.h>

/* Wire tags: how one object crosses between C and egpy. */
enum {
    T_NULL = 0, T_NONE, T_TRUE, T_FALSE, T_NOTIMPLEMENTED, T_ELLIPSIS,
    T_INT64, T_BIGINT, T_FLOAT, T_STR, T_BYTES, T_TUPLE, T_LIST, T_DICT,
    T_OBJ,      /* a C object: pointer, then its type pointer */
    T_HANDLE,   /* an egpy object, by handle */
    T_TYPE,     /* a builtin type, by index into egpy_builtin_types */
    T_COMPLEX, T_BYTEARRAY, T_SET, T_FROZENSET, T_SLICE,
    T_TYPEOBJ,  /* a C type that is not builtin: its pointer */
    T_VALUED    /* as T_OBJ, then the value the object carries as a builtin one */
};

/* Requests in either direction. */
enum {
    OP_RELEASE = 1, OP_CALL, OP_GETATTR, OP_SETATTR, OP_UNARY, OP_BINARY,
    OP_COMPARE, OP_GETITEM, OP_SETITEM, OP_CONTAINS, OP_IMPORT, OP_GROW,
    OP_WARN, OP_ISINSTANCE,
    /* egpy to C only */
    OP_LOAD = 32, OP_DECREF, OP_TYPEINFO, OP_MODULE_DICT, OP_FETCH, OP_COUNTS
};

/* Codes for OP_UNARY. */
enum {
    U_REPR = 1, U_STR, U_HASH, U_LEN, U_ITER, U_NEXT, U_BOOL, U_NEG, U_POS,
    U_ABS, U_INVERT, U_INT, U_FLOAT, U_INDEX, U_DIR, U_TYPE
};

/* Codes for OP_BINARY: the number slots in order, in-place forms from 32. */
enum {
    B_ADD = 0, B_SUB, B_MUL, B_REM, B_DIVMOD, B_POW, B_LSHIFT, B_RSHIFT,
    B_AND, B_XOR, B_OR, B_FLOORDIV, B_TRUEDIV, B_MATMUL, B_INPLACE = 32
};

typedef struct {
    uint8_t *data;
    size_t len, cap;
} egpy_buf;

/* bridge.c */
void egpy_buf_put(egpy_buf *b, const void *bytes, size_t n);
void egpy_buf_u8(egpy_buf *b, unsigned v);
void egpy_buf_u32(egpy_buf *b, uint32_t v);
void egpy_buf_u64(egpy_buf *b, uint64_t v);
void egpy_encode(egpy_buf *b, PyObject *o);         /* C object to wire */
PyObject *egpy_decode(const uint8_t **p);           /* wire to a new reference */
/* Ask egpy. ARGS are borrowed and may be NULL. Returns a new reference,
   or NULL with the error indicator set. */
PyObject *egpy_up(int op, int code, PyObject *a, PyObject *b, PyObject *c);
PyObject *egpy_up_value(int op, int code, PyObject *a, PyObject *b, PyObject *c);
int egpy_is_proxy(PyObject *o);
extern PyTypeObject EgpyProxy_Type;

/* core.c */
extern PyTypeObject *egpy_builtin_types[];
extern int egpy_builtin_type_count;
int egpy_builtin_type_index(PyTypeObject *t);
void egpy_init_types(void);
PyObject *egpy_long_from_hex(const char *text, size_t n);
char *egpy_long_to_hex(PyObject *v);                /* malloc'd */
int egpy_long_fits_int64(PyObject *v, int64_t *out);
PyObject *egpy_new_exception(PyObject *type, PyObject *args);
void egpy_fatal(const char *what);
PyObject *egpy_type_lookup(PyTypeObject *type, PyObject *name);  /* borrowed */

void *egpy_builtin_capsule(const char *name);

int egpy_extension_object(PyObject *o);

#endif
