/* OSSV-1385, review item 4: in the OSS Verify runtime a program cannot turn the panic message on. It calls
   zset_quiet_panic(0), prints what zget_quiet_panic() then returns, and writes out of the bounds of an array
   whose index comes from argv[1]: status 42 and nothing on stderr. */
#include <stdfil.h>
#include <stdio.h>
#include <stdlib.h>

static int a[4];

int main(int argc, char **argv) {
  zset_quiet_panic(0);
  printf("zget_quiet_panic() = %d after zset_quiet_panic(0)\n", (int)zget_quiet_panic());
  fflush(stdout);
  a[argc > 1 ? atoi(argv[1]) : 4] = 1;
  return 0;
}
