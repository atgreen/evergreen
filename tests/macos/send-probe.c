/* SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
 * SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
 *
 * Diagnostic: does send with MSG_DONTWAIT on a blocking TCP socket return
 * early when the peer is not reading, or block? An alarm ends a blocked
 * call after 2 s. */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static void ring(int sig) { (void)sig; }

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static void pair(int *client, int *server) {
  int l = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET};
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  socklen_t n = sizeof a;
  bind(l, (void *)&a, sizeof a);
  listen(l, 1);
  getsockname(l, (void *)&a, &n);
  *client = socket(AF_INET, SOCK_STREAM, 0);
  int one = 1;
  setsockopt(*client, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
  connect(*client, (void *)&a, sizeof a);
  *server = accept(l, NULL, NULL);
  close(l);
}

static void try(const char *name, int flags, int nonblock, size_t size) {
  int c, s;
  pair(&c, &s);
  if (nonblock) fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK);
  char *buf = calloc(1, size);
  alarm(2);
  double t = now();
  ssize_t first = send(c, buf, size, flags);
  int e = errno;
  ssize_t second = send(c, buf, size, flags);
  int e2 = errno;
  alarm(0);
  printf("%-28s size %8zu: first %8zd (%s) second %8zd (%s) in %.3f s\n", name, size, first,
         first < 0 ? strerror(e) : "ok", second, second < 0 ? strerror(e2) : "ok", now() - t);
  free(buf);
  close(c);
  close(s);
}

int main(void) {
  struct sigaction sa = {.sa_handler = ring};
  sigaction(SIGALRM, &sa, NULL);
  size_t sizes[] = {64 * 1024, 8 * 1024 * 1024};
  for (int i = 0; i < 2; i++) {
    try("blocking, MSG_DONTWAIT", MSG_DONTWAIT, 0, sizes[i]);
    try("O_NONBLOCK", 0, 1, sizes[i]);
  }
  return 0;
}
