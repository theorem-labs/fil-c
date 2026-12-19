/* OSSV-1385: thr.c (ossv-1336) with zset_quiet_panic(0) first. The OSS Verify runtime's panic is quiet and exits
   with status 42, and a program cannot change that (review item 4): zset_quiet_panic does nothing there, so this
   run also gives status 42 and no output. (Before, it printed the one-thread mode's panic message.) */
#include <pthread.h>
#include <stdfil.h>
#include <stdio.h>
static void *f(void *a) { return a; }
int main(void) {
  pthread_t t;
  zset_quiet_panic(0);
  int r = pthread_create(&t, NULL, f, (void *)7);
  printf("pthread_create = %d\n", r);
  if (!r) { void *v; pthread_join(t, &v); printf("joined %ld\n", (long)v); }
  return 0;
}
