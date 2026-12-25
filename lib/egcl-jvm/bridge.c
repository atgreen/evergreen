// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

/* Binary request entry for Lisp's EGCL-FFI. Keep Evergreen's JNI
 * implementation in native.c intact; only this adapter knows the wire format.
 *
 * Lisp writes a request into a nonmoving buffer and makes one foreign call,
 * passing only the buffer: each foreign argument costs about a microsecond.
 * The buffer starts with its capacity as a u32, and the request follows.
 * Values use the host's byte order. A request is
 *   u8 operation, u32 field count, fields...
 * and a field is a u8 tag followed by its payload:
 *   N false, T true, Z Java null              no payload
 *   I integer, C char, H handle               i64
 *   D double, F float                         f64
 *   S string                                  u32 length, UTF-8 bytes
 *   Y typed value                             type field (name or Class), value field
 * A reply is one field, where E, J and A carry a UTF-8 error message for a
 * bridge failure, a Java exception and an ambiguous call, then the UTF-8
 * text Java wrote to System.out and System.err, each as u32 length and bytes.
 *
 * The reply overwrites the buffer from its start, and
 * ej_request returns the reply length. A reply that does not fit stays with
 * the calling thread and ej_request returns minus its length; ej_take then
 * copies it into a larger buffer. */
#include "native.c"
#include <inttypes.h>

enum { START = 1, STOP, RUNNING, RELEASE, SAME, COPY, DRAIN, INVOKE };

typedef struct { const uint8_t *at, *end; } Reader;
typedef struct { uint8_t *data; size_t length, capacity; int failed; } Writer;
static _Thread_local Writer pending;

static int take(Reader *r, void *out, size_t n) {
    if ((size_t)(r->end - r->at) < n) { fail("Truncated JVM request"); return 0; }
    memcpy(out, r->at, n);
    r->at += n;
    return 1;
}
static int64_t take_i64(Reader *r) { int64_t v = 0; take(r, &v, 8); return v; }
static double take_f64(Reader *r) { double v = 0; take(r, &v, 8); return v; }
static uint32_t take_u32(Reader *r) { uint32_t v = 0; take(r, &v, 4); return v; }
static const uint8_t *take_bytes(Reader *r, uint32_t *length) {
    *length = take_u32(r);
    const uint8_t *start = r->at;
    if (!error_kind && (size_t)(r->end - r->at) < *length) fail("Truncated JVM request");
    else r->at += *length;
    return error_kind ? NULL : start;
}

static void put(Writer *w, const void *data, size_t n) {
    if (w->length + n > w->capacity) {
        size_t capacity = w->capacity ? w->capacity : 256;
        while (capacity < w->length + n) capacity *= 2;
        uint8_t *grown = realloc(w->data, capacity);
        if (!grown) { w->failed = 1; return; }
        w->data = grown;
        w->capacity = capacity;
    }
    memcpy(w->data + w->length, data, n);
    w->length += n;
}
static void put_u8(Writer *w, uint8_t v) { put(w, &v, 1); }
static void put_u32(Writer *w, uint32_t v) { put(w, &v, 4); }
static void put_i64(Writer *w, char tag, int64_t v) { put_u8(w, tag); put(w, &v, 8); }
static void put_f64(Writer *w, char tag, double v) { put_u8(w, tag); put(w, &v, 8); }

/* UTF-8 to UTF-16, rejecting malformed input and surrogate code points. */
static jstring utf8_string(JNIEnv *env, const uint8_t *s, uint32_t n) {
    jchar *out = malloc(((size_t)n + 1) * sizeof(jchar));
    if (!out) { fail("Native string allocation failed"); return NULL; }
    size_t k = 0;
    for (uint32_t i = 0; i < n;) {
        uint32_t c = s[i], extra = c < 0x80 ? 0 : c >= 0xc2 && c <= 0xdf ? 1 : c >= 0xe0 && c <= 0xef ? 2 : c >= 0xf0 && c <= 0xf4 ? 3 : 4;
        if (extra == 4 || i + extra >= n) { free(out); fail("Invalid Java string"); return NULL; }
        c &= extra ? 0x3f >> extra : 0x7f;
        for (uint32_t j = 1; j <= extra; ++j) {
            if ((s[i + j] & 0xc0) != 0x80) { free(out); fail("Invalid Java string"); return NULL; }
            c = (c << 6) | (s[i + j] & 0x3f);
        }
        static const uint32_t least[] = {0, 0x80, 0x800, 0x10000};
        if (c < least[extra] || c > 0x10ffff || (c >= 0xd800 && c <= 0xdfff)) { free(out); fail("Invalid Java string"); return NULL; }
        if (c >= 0x10000) { c -= 0x10000; out[k++] = 0xd800 | (c >> 10); out[k++] = 0xdc00 | (c & 0x3ff); }
        else out[k++] = (jchar)c;
        i += extra + 1;
    }
    jstring result = (*env)->NewString(env, out, (jsize)k);
    free(out);
    return exception(env) ? NULL : result;
}
/* UTF-16 to UTF-8, rejecting unpaired surrogates as the text bridge did. */
static int put_utf16(Writer *w, const jchar *text, size_t n) {
    size_t mark = w->length;
    put_u32(w, 0);
    for (size_t i = 0; i < n; ++i) {
        uint32_t c = text[i];
        if (c >= 0xd800 && c <= 0xdbff && i + 1 < n && text[i + 1] >= 0xdc00 && text[i + 1] <= 0xdfff)
            c = 0x10000 + ((c - 0xd800) << 10) + (text[++i] - 0xdc00);
        else if (c >= 0xd800 && c <= 0xdfff) { w->length = mark; return 0; }
        uint8_t b[4];
        size_t m = c < 0x80 ? (b[0] = c, 1)
                 : c < 0x800 ? (b[0] = 0xc0 | c >> 6, b[1] = 0x80 | (c & 0x3f), 2)
                 : c < 0x10000 ? (b[0] = 0xe0 | c >> 12, b[1] = 0x80 | ((c >> 6) & 0x3f), b[2] = 0x80 | (c & 0x3f), 3)
                 : (b[0] = 0xf0 | c >> 18, b[1] = 0x80 | ((c >> 12) & 0x3f), b[2] = 0x80 | ((c >> 6) & 0x3f), b[3] = 0x80 | (c & 0x3f), 4);
        put(w, b, m);
    }
    uint32_t length = (uint32_t)(w->length - mark - 4);
    if (w->data) memcpy(w->data + mark, &length, 4);
    return 1;
}
static int put_jstring(Writer *w, JNIEnv *env, jstring s) {
    jsize n = (*env)->GetStringLength(env, s);
    const jchar *chars = (*env)->GetStringCritical(env, s, NULL);
    if (!chars) { exception(env); fail("Cannot read Java string"); return 0; }
    int ok = put_utf16(w, chars, (size_t)n);
    (*env)->ReleaseStringCritical(env, s, chars);
    return ok;
}
static void put_error(Writer *w) {
    put_u8(w, error_kind == 3 ? 'A' : error_kind == 2 ? 'J' : 'E');
    if (!put_utf16(w, error_text, (size_t)error_length)) { put_u32(w, 23); put(w, "Unsupported Java string", 23); }
}

static jobject boxed(JNIEnv *env, int kind, int64_t integer, double real) {
    jobject value = (*env)->CallStaticObjectMethod(env, helper, box_id, (jint)kind, (jlong)integer, (jdouble)real, NULL);
    return exception(env) ? NULL : value;
}
static jobject read_object(JNIEnv *env, Reader *r);
static jobject read_typed(JNIEnv *env, Reader *r) {
    jobject type = read_object(env, r);
    jobject value = error_kind ? NULL : read_object(env, r);
    if (error_kind) return NULL;
    jclass object_class = (*env)->FindClass(env, "java/lang/Object");
    jobjectArray array = object_class ? (*env)->NewObjectArray(env, 1, object_class, value) : NULL;
    if (exception(env) || !array) return NULL;
    jobject typed = (*env)->CallStaticObjectMethod(env, helper, dispatch_id, (jint)11, type, NULL, NULL, array);
    return exception(env) ? NULL : typed;
}
static jobject read_object(JNIEnv *env, Reader *r) {
    uint8_t tag = 0;
    if (!take(r, &tag, 1)) return NULL;
    switch (tag) {
    case 'Z': return NULL;
    case 'N': case 'T': return boxed(env, 4, tag == 'T', 0);
    case 'I': return boxed(env, 1, take_i64(r), 0);
    case 'C': return boxed(env, 5, take_i64(r), 0);
    case 'D': return boxed(env, 2, 0, take_f64(r));
    case 'F': return boxed(env, 6, 0, take_f64(r));
    case 'H': return local(env, take_i64(r), 0);
    case 'S': { uint32_t n; const uint8_t *s = take_bytes(r, &n); return s ? utf8_string(env, s, n) : NULL; }
    case 'Y': return read_typed(env, r);
    default: fail("Invalid Java argument"); return NULL;
    }
}
static void put_object(Writer *w, JNIEnv *env, jobject value, int preserve) {
    if (preserve && value) {
        Handle h = retain(env, value, 0);
        if (h) put_i64(w, 'H', h);
        return;
    }
    int kind = (*env)->CallStaticIntMethod(env, helper, kind_id, value);
    if (exception(env)) return;
    switch (kind) {
    case 0: put_u8(w, 'Z'); return;
    case 8: put_u8(w, 'N'); return;
    case 4: case 1: case 5: {
        int64_t n = (*env)->CallStaticLongMethod(env, helper, integer_id, value);
        if (exception(env)) return;
        if (kind == 4) put_u8(w, n ? 'T' : 'N'); else put_i64(w, kind == 1 ? 'I' : 'C', n);
        return;
    }
    case 2: case 6: {
        double x = (*env)->CallStaticDoubleMethod(env, helper, real_id, value);
        if (!exception(env)) put_f64(w, kind == 2 ? 'D' : 'F', x);
        return;
    }
    case 3: {
        size_t mark = w->length;
        put_u8(w, 'S');
        if (!put_jstring(w, env, value)) { w->length = mark; if (!error_kind) fail("Unsupported Java string"); }
        return;
    }
    default: {
        Handle h = retain(env, value, 0);
        if (h) put_i64(w, 'H', h);
    }
    }
}
static void put_output(Writer *w, JNIEnv *env) {
    for (int which = 0; which < 2; ++which) {
        jobject text = env && take_output_id ? (*env)->CallStaticObjectMethod(env, helper, take_output_id, (jint)which) : NULL;
        if (env && (*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); text = NULL; }
        if (!text || !put_jstring(w, env, text)) put_u32(w, 0);
    }
}

/* Every argument is a local reference in the entry's frame, so leaving the
 * entry releases them all, including temporary boxes and typed wrappers. */
static void invoke(Writer *w, Reader *r, uint32_t fields) {
    Entry entry;
    if (fields < 4 || fields > 1028) { fail("Invalid JVM request"); put_error(w); put_output(w, NULL); return; }
    if (!enter(&entry)) { put_error(w); put_output(w, NULL); return; }
    JNIEnv *env = entry.env;
    int op = 0, count = (int)fields - 4;
    uint8_t tag = 0;
    if (take(r, &tag, 1) && tag == 'I') op = (int)take_i64(r);
    else if (!error_kind) fail("Invalid JVM operation");
    if (!error_kind && (*env)->EnsureLocalCapacity(env, 2 * count + 40) != JNI_OK) exception(env);
    jobject target = error_kind ? NULL : read_object(env, r);
    jobject name = error_kind ? NULL : read_object(env, r);
    jobject signature = error_kind ? NULL : read_object(env, r);
    jclass object_class = error_kind ? NULL : (*env)->FindClass(env, "java/lang/Object");
    jobjectArray array = object_class ? (*env)->NewObjectArray(env, count, object_class, NULL) : NULL;
    if (!error_kind && !array) exception(env);
    for (int i = 0; array && !error_kind && i < count; ++i) {
        jobject argument = read_object(env, r);
        if (!error_kind) (*env)->SetObjectArrayElement(env, array, i, argument);
        exception(env);
    }
    if (!error_kind) {
        jobject value = (*env)->CallStaticObjectMethod(env, helper, dispatch_id, (jint)op, target, name, signature, array);
        if (!exception(env)) put_object(w, env, value, op == 0 || op == 8 || op == 23);
    }
    if (error_kind) put_error(w);
    put_output(w, env);
    leave(&entry);
}

static void dispatch_request(Writer *w, uint8_t op, Reader *r, uint32_t fields) {
    if (op == INVOKE) { invoke(w, r, fields); return; }
    int64_t a[3] = {0};
    char *text[3] = {0};
    for (uint32_t i = 0; i < fields && i < 4 && !error_kind; ++i) {
        uint8_t tag = 0;
        take(r, &tag, 1);
        if (tag == 'I' || tag == 'H') { if (i < 3) a[i] = take_i64(r); else a[0] = take_i64(r); }
        else if (tag == 'S' && i < 3) {
            uint32_t n;
            const uint8_t *s = take_bytes(r, &n);
            if (s && (text[i] = malloc((size_t)n + 1))) { memcpy(text[i], s, n); text[i][n] = 0; }
            else if (!error_kind) fail("Native string allocation failed");
        } else fail("Invalid JVM request");
    }
    if (!error_kind) switch (op) {
    case START:
        if (fields != 4 || !text[0] || !text[1] || !text[2]) fail("Invalid JVM start request");
        else if (ej_start(text[0], text[1], text[2], (int)a[0])) put_u8(w, 'T');
        break;
    case STOP:
        if (ej_stop((int)a[0])) put_u8(w, 'T');
        break;
    case RUNNING: put_u8(w, ej_state() == 2 ? 'T' : 'N'); break;
    case RELEASE: if (ej_release(a[0])) put_u8(w, 'N'); break;
    case SAME: { int same = ej_same(a[0], a[1]); if (!error_kind) put_u8(w, same ? 'T' : 'N'); break; }
    case COPY: { Handle h = ej_copy(a[0], (int)a[1], (int)a[2]); if (!error_kind) { if (h) put_i64(w, 'H', h); else put_u8(w, 'N'); } break; }
    case DRAIN: {
        Entry entry;
        if (enter(&entry)) {
            jobject s = take_output_id ? (*entry.env)->CallStaticObjectMethod(entry.env, helper, take_output_id, (jint)a[0]) : NULL;
            if (!exception(entry.env)) {
                if (!s) put_u8(w, 'N');
                else { size_t mark = w->length; put_u8(w, 'S'); if (!put_jstring(w, entry.env, s)) { w->length = mark; fail("Unsupported Java string"); } }
            }
            leave(&entry);
        }
        break;
    }
    default: fail("Invalid JVM request");
    }
    for (int i = 0; i < 3; ++i) free(text[i]);
    if (error_kind || !w->length) { if (!error_kind) fail("JVM request failed"); w->length = 0; put_error(w); }
    put_u32(w, 0);
    put_u32(w, 0);
}

static int64_t deliver(Writer *w, uint8_t *buffer, int64_t capacity) {
    if (!w->data || w->failed) { free(w->data); return 0; } /* Lisp reports allocation failure */
    if ((int64_t)w->length > capacity) {
        free(pending.data);
        pending = *w;
        return -(int64_t)w->length;
    }
    memcpy(buffer, w->data, w->length);
    free(w->data);
    return (int64_t)w->length;
}
static int64_t capacity_of(const uint8_t *buffer) {
    uint32_t capacity;
    memcpy(&capacity, buffer, 4);
    return capacity;
}
int64_t ej_request(uint8_t *buffer) {
    clear_error();
    int64_t capacity = capacity_of(buffer);
    Writer w = {0};
    Reader r = {buffer + 4, buffer + (capacity < 4 ? 4 : capacity)};
    uint8_t op = 0;
    uint32_t fields = 0;
    if (take(&r, &op, 1)) fields = take_u32(&r);
    if (error_kind) { put_error(&w); put_u32(&w, 0); put_u32(&w, 0); }
    else dispatch_request(&w, op, &r, fields);
    return deliver(&w, buffer, capacity);
}
/* Copy the reply that did not fit and forget it. */
int64_t ej_take(uint8_t *buffer) {
    int64_t capacity = capacity_of(buffer);
    if (!pending.data || (int64_t)pending.length > capacity) return -(int64_t)pending.length;
    Writer w = pending;
    pending = (Writer){0};
    return deliver(&w, buffer, capacity);
}
