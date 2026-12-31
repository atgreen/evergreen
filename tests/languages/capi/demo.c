/* SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0 */

/* A small extension module for tests/languages/python-capi.py. It is
   compiled against CPython 3.14 and loaded, unchanged, by both CPython
   and egpy. */

#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <stddef.h>

static PyObject *DemoError;

static PyObject *demo_add(PyObject *self, PyObject *args)
{
    long a, b;
    if (!PyArg_ParseTuple(args, "ll:add", &a, &b)) return NULL;
    return PyLong_FromLong(a + b);
}

static PyObject *demo_greet(PyObject *self, PyObject *args, PyObject *kwds)
{
    static char *names[] = { "name", "times", NULL };
    const char *name;
    int times = 1;
    if (!PyArg_ParseTupleAndKeywords(args, kwds, "s|i:greet", names, &name, &times)) return NULL;
    PyObject *one = PyUnicode_FromFormat("hello %s", name);
    if (!one) return NULL;
    PyObject *list = PyList_New(0);
    for (int i = 0; list && i < times; i++)
        if (PyList_Append(list, one) < 0) Py_CLEAR(list);
    Py_DECREF(one);
    return list;
}

static PyObject *demo_divide(PyObject *self, PyObject *args)
{
    double a, b;
    if (!PyArg_ParseTuple(args, "dd", &a, &b)) return NULL;
    if (b == 0.0) { PyErr_SetString(PyExc_ZeroDivisionError, "demo division by zero"); return NULL; }
    if (b < 0.0) { PyErr_Format(DemoError, "negative divisor %R", PyTuple_GET_ITEM(args, 1)); return NULL; }
    return PyFloat_FromDouble(a / b);
}

/* Values of each kind, there and back. */
static PyObject *demo_describe(PyObject *self, PyObject *o)
{
    const char *kind = PyBool_Check(o) ? "bool" : PyLong_Check(o) ? "int" : PyFloat_Check(o) ? "float"
        : PyUnicode_Check(o) ? "str" : PyBytes_Check(o) ? "bytes" : PyTuple_Check(o) ? "tuple"
        : PyList_Check(o) ? "list" : PyDict_Check(o) ? "dict" : o == Py_None ? "None" : "object";
    Py_ssize_t size = -1;
    if (PyUnicode_Check(o)) size = PyUnicode_GET_LENGTH(o);
    else if (PyBytes_Check(o)) size = PyBytes_GET_SIZE(o);
    else if (PyTuple_Check(o)) size = PyTuple_GET_SIZE(o);
    else if (PyList_Check(o)) size = PyList_GET_SIZE(o);
    else if (PyDict_Check(o)) size = PyDict_Size(o);
    return Py_BuildValue("(snO)", kind, size, o);
}

static PyObject *demo_double_it(PyObject *self, PyObject *o)
{
    return PyNumber_Add(o, o);
}

/* Call back into Python: fn(x) for each x, summed with PyNumber_Add. */
static PyObject *demo_apply(PyObject *self, PyObject *args)
{
    PyObject *fn, *items;
    if (!PyArg_ParseTuple(args, "OO", &fn, &items)) return NULL;
    PyObject *iter = PyObject_GetIter(items), *item, *total = PyLong_FromLong(0);
    if (!iter) { Py_XDECREF(total); return NULL; }
    while (total && (item = PyIter_Next(iter))) {
        PyObject *value = PyObject_CallOneArg(fn, item);
        Py_DECREF(item);
        if (!value) { Py_CLEAR(total); break; }
        Py_SETREF(total, PyNumber_Add(total, value));
        Py_DECREF(value);
    }
    Py_DECREF(iter);
    if (total && PyErr_Occurred()) Py_CLEAR(total);
    return total;
}

/* Read an attribute and call a method of a Python object. */
static PyObject *demo_inspect(PyObject *self, PyObject *o)
{
    PyObject *name = PyObject_GetAttrString(o, "name");
    if (!name) return NULL;
    PyObject *text = PyObject_CallMethod(o, "describe", "i", 3);
    if (!text) { Py_DECREF(name); return NULL; }
    PyObject *r = PyTuple_Pack(3, name, text, o);
    Py_DECREF(name);
    Py_DECREF(text);
    return r;
}

static PyMethodDef demo_methods[] = {
    { "add", demo_add, METH_VARARGS, "add(a, b)" },
    { "greet", (PyCFunction)(void (*)(void))demo_greet, METH_VARARGS | METH_KEYWORDS, NULL },
    { "divide", demo_divide, METH_VARARGS, NULL },
    { "describe", demo_describe, METH_O, NULL },
    { "double_it", demo_double_it, METH_O, NULL },
    { "apply", demo_apply, METH_VARARGS, NULL },
    { "inspect", demo_inspect, METH_O, NULL },
    { NULL, NULL, 0, NULL }
};

/* A type with a method, a member and a computed attribute. */
typedef struct {
    PyObject_HEAD
    long count;
    PyObject *label;
} Counter;

static int Counter_init(PyObject *self, PyObject *args, PyObject *kwds)
{
    static char *names[] = { "start", "label", NULL };
    Counter *c = (Counter *)self;
    PyObject *label = NULL;
    c->count = 0;
    if (!PyArg_ParseTupleAndKeywords(args, kwds, "|lO:Counter", names, &c->count, &label)) return -1;
    Py_XSETREF(c->label, Py_NewRef(label ? label : Py_None));
    return 0;
}

static void Counter_dealloc(PyObject *self)
{
    PyTypeObject *type = Py_TYPE(self);
    Py_XDECREF(((Counter *)self)->label);
    type->tp_free(self);
    Py_DECREF(type);
}

static PyObject *Counter_bump(PyObject *self, PyObject *args)
{
    long by = 1;
    if (!PyArg_ParseTuple(args, "|l:bump", &by)) return NULL;
    ((Counter *)self)->count += by;
    return PyLong_FromLong(((Counter *)self)->count);
}

static PyObject *Counter_doubled(PyObject *self, void *closure)
{
    return PyLong_FromLong(((Counter *)self)->count * 2);
}

static PyObject *Counter_repr(PyObject *self)
{
    return PyUnicode_FromFormat("Counter(%ld, %R)", ((Counter *)self)->count, ((Counter *)self)->label);
}

static Py_ssize_t Counter_length(PyObject *self) { return ((Counter *)self)->count; }

static PyObject *Counter_richcompare(PyObject *a, PyObject *b, int op)
{
    if (Py_TYPE(a) != Py_TYPE(b)) Py_RETURN_NOTIMPLEMENTED;
    long x = ((Counter *)a)->count, y = ((Counter *)b)->count;
    Py_RETURN_RICHCOMPARE(x, y, op);
}

static PyMethodDef Counter_methods[] = {
    { "bump", Counter_bump, METH_VARARGS, NULL },
    { NULL, NULL, 0, NULL }
};
static PyMemberDef Counter_members[] = {
    { "count", Py_T_LONG, offsetof(Counter, count), 0, NULL },
    { "label", Py_T_OBJECT_EX, offsetof(Counter, label), 0, NULL },
    { NULL, 0, 0, 0, NULL }
};
static PyGetSetDef Counter_getset[] = {
    { "doubled", Counter_doubled, NULL, NULL, NULL },
    { NULL, NULL, NULL, NULL, NULL }
};
static PyType_Slot Counter_slots[] = {
    { Py_tp_init, Counter_init }, { Py_tp_dealloc, Counter_dealloc }, { Py_tp_repr, Counter_repr },
    { Py_tp_methods, Counter_methods }, { Py_tp_members, Counter_members }, { Py_tp_getset, Counter_getset },
    { Py_sq_length, Counter_length }, { Py_tp_richcompare, Counter_richcompare },
    { Py_tp_new, PyType_GenericNew }, { 0, NULL }
};
static PyType_Spec Counter_spec = { "demo.Counter", sizeof(Counter), 0, Py_TPFLAGS_DEFAULT, Counter_slots };

static int demo_exec(PyObject *module)
{
    DemoError = PyErr_NewException("demo.Error", PyExc_ValueError, NULL);
    if (PyModule_AddObjectRef(module, "Error", DemoError) < 0) return -1;
    PyObject *counter = PyType_FromSpec(&Counter_spec);
    if (!counter || PyModule_AddObjectRef(module, "Counter", counter) < 0) return -1;
    Py_DECREF(counter);
    if (PyModule_AddIntConstant(module, "ANSWER", 42) < 0) return -1;
    if (PyModule_AddStringConstant(module, "NAME", "demo \xc3\xa9") < 0) return -1;
    return PyModule_Add(module, "BIG", PyLong_FromString("123456789012345678901234567890", NULL, 10));
}

static PyModuleDef_Slot demo_slots[] = { { Py_mod_exec, demo_exec }, { 0, NULL } };
static PyModuleDef demo_module = { PyModuleDef_HEAD_INIT, "demo", "A test extension.", 0, demo_methods, demo_slots, NULL, NULL, NULL };

PyMODINIT_FUNC PyInit_demo(void) { return PyModuleDef_Init(&demo_module); }
