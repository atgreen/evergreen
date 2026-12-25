// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Which page operations a hardened-runtime process may apply inside one
// MAP_JIT reservation, as a code window does: code, data written while
// code runs, read-only and inaccessible pages side by side.
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

static int failures;
#define CHECK(what, ok) do { int ok_ = (ok); printf("%-58s %s\n", what, ok_ ? "ok" : "FAILED"); failures += !ok_; } while (0)

// mov w0,#42 ; ret
static const uint32_t answer[] = {0x52800540, 0xd65f03c0};

static int run(void *code) { return ((int (*)(void))code)(); }

// Write the code while the page is RW, make it RX, and run it in a child:
// 42 if it ran, else the signal that stopped it.
static int child(char *page, int flags) {
    pid_t pid = fork();
    if (pid == 0) {
        if (mprotect(page, getpagesize(), PROT_READ | PROT_WRITE)) _exit(100);
        memcpy(page, answer, sizeof answer);
        if (mprotect(page, getpagesize(), PROT_READ | PROT_EXEC)) _exit(101);
        sys_icache_invalidate(page, sizeof answer);
        _exit(run(page));
    }
    int status;
    waitpid(pid, &status, 0);
    (void)flags;
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1000 + WTERMSIG(status);
}

static void put(void *page) {
    pthread_jit_write_protect_np(0);
    memcpy(page, answer, sizeof answer);
    pthread_jit_write_protect_np(1);
    sys_icache_invalidate(page, sizeof answer);
}

int main(void) {
    size_t page = getpagesize();
    char *rwx = mmap(NULL, 8 * page, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    CHECK("mmap RWX MAP_JIT", rwx != MAP_FAILED);
    put(rwx);
    CHECK("write in write mode, run in execute mode", run(rwx) == 42);
    CHECK("mprotect a JIT page RW", mprotect(rwx + page, page, PROT_READ | PROT_WRITE) == 0);
    rwx[page] = 7;
    CHECK("write an RW page in execute mode", rwx[page] == 7);
    CHECK("mprotect a JIT page R", mprotect(rwx + 2 * page, page, PROT_READ) == 0);
    CHECK("mprotect a JIT page NONE", mprotect(rwx + 3 * page, page, PROT_NONE) == 0);
    CHECK("mprotect a NONE JIT page back to RWX", mprotect(rwx + 3 * page, page, PROT_READ | PROT_WRITE | PROT_EXEC) == 0);
    put(rwx + 3 * page);
    CHECK("run code on the restored page", run(rwx + 3 * page) == 42);
    CHECK("mprotect a JIT page RX", mprotect(rwx + 4 * page, page, PROT_READ | PROT_EXEC) == 0);
    CHECK("mprotect an RW JIT page RWX", mprotect(rwx + page, page, PROT_READ | PROT_WRITE | PROT_EXEC) == 0);

    char *none = mmap(NULL, 4 * page, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    CHECK("mmap NONE MAP_JIT", none != MAP_FAILED);
    if (none != MAP_FAILED) {
        CHECK("mprotect NONE MAP_JIT to RWX", mprotect(none, page, PROT_READ | PROT_WRITE | PROT_EXEC) == 0);
        put(none);
        CHECK("run code there", run(none) == 42);
        CHECK("mprotect NONE MAP_JIT to RW", mprotect(none + page, page, PROT_READ | PROT_WRITE) == 0);
        none[page] = 9;
        CHECK("write that RW page in execute mode", none[page] == 9);
    }

    char *plain = mmap(NULL, page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    memcpy(plain, answer, sizeof answer);
    CHECK("mprotect plain RW memory RX (expected to fail when hardened)",
          mprotect(plain, page, PROT_READ | PROT_EXEC) == 0);
    int jit = child(rwx + 5 * page, 0);
    printf("JIT page RW, write, RX, run: %d\n", jit);
    CHECK("JIT page: RW, write, RX, then run", jit == 42);
    int ordinary = child(plain, 0);
    printf("plain page RW, write, RX, run: %d (1009 = SIGKILL)\n", ordinary);
    printf("%d failure(s)\n", failures);
    return 0;
}
