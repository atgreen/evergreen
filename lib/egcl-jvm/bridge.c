// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

/* Keep Evergreen's JNI implementation intact. Only this adapter knows
 * about the CLI's synchronous, NUL-separated UTF-8 argument protocol. */
#include "native.c"
#include <iconv.h>
#include <inttypes.h>

static char *number(char tag, int64_t n) {
    char *out;
    return asprintf(&out, "%c%" PRId64, tag, n) < 0 ? NULL : out;
}
static char *string_result(char tag, jchar *text, int length) {
    size_t left = (size_t)length * 2, space = left * 2;
    char *out = malloc(space + 2);
    if (!out)
        return NULL;
    out[0] = tag;
    char *cursor = out + 1, *src = (char *)text;
    iconv_t cd = iconv_open("UTF-8", "UTF-16LE");
    if (cd == (iconv_t)-1 ||
        iconv(cd, &src, &left, &cursor, &space) == (size_t)-1 ||
        memchr(out, 0, cursor - out)) {
        free(out);
        out = strdup("EUnsupported Java string");
    } else
        *cursor = 0;
    if (cd != (iconv_t)-1)
        iconv_close(cd);
    return out;
}
static char *problem(void) {
    return string_result(error_kind == 3   ? 'A'
                         : error_kind == 2 ? 'J'
                                           : 'E',
                         error_text, error_length);
}
static Handle box(const char *arg) {
    const char *p = arg + 1;
    switch (*arg) {
    case 'H':
        return strtoll(p, NULL, 10);
    case 'Z':
        return 0;
    case 'T':
    case 'N':
        return tj_box(4, *arg == 'T', 0, NULL, 0);
    case 'I':
    case 'C':
        return tj_box(*arg == 'I' ? 1 : 5, strtoll(p, NULL, 10), 0, NULL, 0);
    case 'D':
    case 'F':
        return tj_box(*arg == 'D' ? 2 : 6, 0, strtod(p, NULL), NULL, 0);
    case 'S': {
        size_t left = strlen(p), space = left * 2, initial = space;
        char *buf = malloc(space + 2), *cursor = buf, *src = (char *)p;
        iconv_t cd = iconv_open("UTF-16LE", "UTF-8");
        Handle result = 0;
        if (!buf || cd == (iconv_t)-1 ||
            iconv(cd, &src, &left, &cursor, &space) == (size_t)-1)
            fail("Invalid Java string");
        else
            result = tj_box(3, 0, 0, (jchar *)buf, (initial - space) / 2);
        if (cd != (iconv_t)-1)
            iconv_close(cd);
        free(buf);
        return result;
    }
    default:
        fail("Invalid Java argument");
        return 0;
    }
}
static char *decode(Handle h, int preserve) {
    if (error_kind)
        return problem();
    if (preserve && h)
        return number('H', h);
    int kind = tj_kind(h);
    char *out = NULL;
    switch (kind) {
    case 7:
        return number('H', h);
    case 0:
        out = strdup("Z");
        break;
    case 8:
        out = strdup("N");
        break;
    case 1:
    case 5:
        out = number(kind == 1 ? 'I' : 'C', tj_integer(h));
        break;
    case 4:
        out = strdup(tj_integer(h) ? "T" : "N");
        break;
    case 2:
    case 6:
        if (asprintf(&out, "%c%.17e", kind == 2 ? 'D' : 'F', tj_real(h)) < 0)
            out = NULL;
        break;
    case 3: {
        int n = tj_text(h, NULL, 0);
        if (n < 0)
            break;
        jchar *buf = calloc((size_t)n + 1, sizeof(jchar));
        if (buf && tj_text(h, buf, n) == n)
            out = string_result('S', buf, n);
        free(buf);
        break;
    }
    }
    if (error_kind) {
        free(out);
        out = problem();
    }
    if (h)
        tj_release(h);
    return out;
}
char *egcl_bridge_v1(size_t n, const char **v) {
    clear_error();
    if (!n)
        return strdup("EEmpty request");
    if (n == 5 && !strcmp(v[0], "start"))
        return tj_start(v[1], v[2], v[3], atoi(v[4])) ? strdup("T") : problem();
    if (n == 1 && !strcmp(v[0], "running"))
        return strdup(tj_state() == 2 ? "T" : "N");
    if (n == 2 && !strcmp(v[0], "stop"))
        return tj_stop(atoi(v[1])) ? strdup("T") : problem();
    if (n == 2 && !strcmp(v[0], "release"))
        return tj_release(atoll(v[1])) ? strdup("N") : problem();
    if (n == 3 && !strcmp(v[0], "same")) {
        int same = tj_same(atoll(v[1]), atoll(v[2]));
        return error_kind ? problem() : strdup(same ? "T" : "N");
    }
    if (n == 4 && !strcmp(v[0], "copy")) {
        Handle h = tj_copy(atoll(v[1]), atoi(v[2]), atoi(v[3]));
        return error_kind ? problem() : h ? number('H', h) : strdup("N");
    }
    if (n == 2 && !strcmp(v[0], "drain")) {
        Handle h = tj_drain_output(atoi(v[1]));
        return h || error_kind ? decode(h, 0) : strdup("N");
    }
    if (n < 5 || n > 1029 || strcmp(v[0], "invoke"))
        return strdup("EInvalid JVM request");
    int op = atoi(v[1]);
    Handle args[1027] = {0};
    size_t i = 0;
    while (i < n - 2 && !error_kind) {
        args[i] = box(v[i + 2]);
        i++;
    }
    char *out;
    if (error_kind)
        out = problem();
    else {
        Handle h = tj_call(op, args[0], args[1], args[2], args + 3, n - 5);
        out = decode(h, op == 0 || op == 8 || op == 23);
    }
    for (size_t j = 0; j < i; j++)
        if (args[j] && *v[j + 2] != 'H')
            tj_release(args[j]);
    return out;
}
