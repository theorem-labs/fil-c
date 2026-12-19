/* OSSV-1385: an ioctl whose argument points to a global variable. In a static executable at a fixed address
   (-static -no-pie) the global lies below 4 GiB; the runtime must pass it as a pointer (a copy, guarded), not stop
   on it. Standard output is not a terminal in the test, so the call fails with ENOTTY. */
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
static struct winsize ws = {1, 2, 3, 4};
int main(void) {
  int r = ioctl(1, TIOCGWINSZ, &ws);
  int e = r ? errno : 0;
  printf("ioctl(1, TIOCGWINSZ, &ws) = %d, errno %d (%s); &ws %s 4 GiB; ws.ws_row %d\n", r, e, strerror(e),
         (unsigned long)&ws < 0x100000000ul ? "below" : "above", ws.ws_row);
  return 0;
}
