/* OSSV-1385: constructors that allocate before main, at priority 100 (before the default 101) and 101. The OSS Verify
   runtime is in the one-thread mode before any constructor runs, so the run has one thread: no clone, no futex. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static char *early, *later;
__attribute__((constructor(100))) static void ctor100(void) { early = malloc(64); strcpy(early, "ctor100"); }
__attribute__((constructor(101))) static void ctor101(void) { later = malloc(1 << 20); strcpy(later, "ctor101"); }
int main(void) {
  for (int i = 0; i < 1000; i++) free(malloc(4096));
  printf("%s %s\n", early, later);
  return 0;
}
