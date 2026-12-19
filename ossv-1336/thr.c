/* c-select of OSSV-1336: a program that calls pthread_create. */
#include <pthread.h>
#include <stdio.h>
static void *f(void *a) { return a; }
int main(void) {
  pthread_t t;
  int r = pthread_create(&t, NULL, f, (void *)7);
  printf("pthread_create = %d\n", r);
  if (!r) { void *v; pthread_join(t, &v); printf("joined %ld\n", (long)v); }
  return 0;
}
