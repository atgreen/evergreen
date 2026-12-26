/* SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
 * SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
 *
 * Diagnostic for eg2-vfq3.6: how late a 10 ms timed wait wakes on this
 * host, by wait primitive and by thread QoS class. */
#include <mach/mach_time.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <sys/event.h>
#include <time.h>
#include <unistd.h>

#define ROUNDS 20
#define WAIT_MS 10

static double ms(void) {
  static mach_timebase_info_data_t tb;
  if (!tb.denom) mach_timebase_info(&tb);
  return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}

static void condvar(void) {
  pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
  pthread_cond_t c = PTHREAD_COND_INITIALIZER;
  struct timespec rel = {0, WAIT_MS * 1000000L};
  pthread_mutex_lock(&m);
  pthread_cond_timedwait_relative_np(&c, &m, &rel);
  pthread_mutex_unlock(&m);
}

static void condvar_abs(void) {
  pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
  pthread_cond_t c = PTHREAD_COND_INITIALIZER;
  struct timespec at;
  clock_gettime(CLOCK_REALTIME, &at);
  at.tv_nsec += WAIT_MS * 1000000L;
  if (at.tv_nsec >= 1000000000L) { at.tv_sec++; at.tv_nsec -= 1000000000L; }
  pthread_mutex_lock(&m);
  pthread_cond_timedwait(&c, &m, &at);
  pthread_mutex_unlock(&m);
}

static void sleeper(void) { usleep(WAIT_MS * 1000); }

static int kq = -1;
static void ktimer(unsigned flags) {
  struct kevent ev, out;
  EV_SET(&ev, 1, EVFILT_TIMER, EV_ADD | EV_ONESHOT, flags, WAIT_MS, 0);
  kevent(kq, &ev, 1, &out, 1, NULL);
}
static void ktimer_plain(void) { ktimer(0); }
static void ktimer_critical(void) { ktimer(NOTE_CRITICAL); }
static void kwait(void) {
  struct kevent out;
  struct timespec rel = {0, WAIT_MS * 1000000L};
  kevent(kq, NULL, 0, &out, 1, &rel);
}

static void measure(const char *qos, const char *name, void (*wait)(void)) {
  double worst = 0, total = 0;
  for (int i = 0; i < ROUNDS; i++) {
    double t = ms();
    wait();
    double late = ms() - t - WAIT_MS;
    total += late;
    if (late > worst) worst = late;
  }
  printf("%-16s %-18s mean late %6.2f ms  worst %6.2f ms\n", qos, name, total / ROUNDS, worst);
}

static void run(const char *qos) {
  measure(qos, "cond relative", condvar);
  measure(qos, "cond absolute", condvar_abs);
  measure(qos, "usleep", sleeper);
  measure(qos, "kevent timeout", kwait);
  measure(qos, "EVFILT_TIMER", ktimer_plain);
  measure(qos, "TIMER critical", ktimer_critical);
}

int main(void) {
  kq = kqueue();
  qos_class_t start;
  int rel;
  pthread_get_qos_class_np(pthread_self(), &start, &rel);
  printf("starting QoS class 0x%x (qos_class_self 0x%x)\n", start, qos_class_self());
  run("inherited");
  struct { qos_class_t c; const char *n; } classes[] = {
    {QOS_CLASS_DEFAULT, "default"},
    {QOS_CLASS_USER_INITIATED, "user-initiated"},
    {QOS_CLASS_USER_INTERACTIVE, "user-interactive"},
  };
  for (unsigned i = 0; i < sizeof classes / sizeof *classes; i++) {
    if (pthread_set_qos_class_self_np(classes[i].c, 0))
      printf("%s: pthread_set_qos_class_self_np failed\n", classes[i].n);
    else
      run(classes[i].n);
  }
  return 0;
}
