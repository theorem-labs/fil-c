/* OSSV-1385, review item 3: allocates <n> bytes (default 4096) and prints "ok". ossv-1385/review_test.sh runs it
   under an address-space limit (ulimit -v) so small that the runtime's reservation of its own heap fails as it
   starts: a PAS_ASSERT, so pas_panic, which in the OSS Verify runtime must exit with status 42 and write nothing. */
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
  size_t n = argc > 1 ? strtoull(argv[1], NULL, 0) : 4096;
  char *p = malloc(n);
  if (!p)
    return 1;
  p[n - 1] = 1;
  printf("ok\n");
  return 0;
}
