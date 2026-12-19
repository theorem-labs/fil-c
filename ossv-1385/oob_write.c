/* OSSV-1385: a write one byte past a heap object is a Fil-C safety stop: status 42, nothing written. */
#include <stdlib.h>
int main(void) {
  char *volatile p = malloc(16);
  p[16] = 1;
  return 0;
}
