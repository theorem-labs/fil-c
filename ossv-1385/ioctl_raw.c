/* OSSV-1385, review item 1: which ioctl argument the runtime hands to the kernel as it is (the raw path of
   filc_call_syscall_with_guarded_ptr). A static executable at a fixed address (-static -no-pie) starts at 0x10000:
   its global variables, the runtime's data and the runtime's heap lie above that, below 4 GiB. Only a value with
   no capability below the start of the image may take the raw path. Every other value takes the pointer path, whose
   check stops a pointer out of its bounds and a value with no capability (status 42, no output).

     ioctl_raw oob <i>      ioctl(fd, FIONREAD, &g[i]) on a file of 16 MiB, then g[64] = 7: &g[-4] is g's upper
                            bound word and &g[-2] its aux word (the object header {upper, aux} before the payload)
     ioctl_raw addr         prints the address of g, in hex
     ioctl_raw forge <hex>  ioctl(fd, FIONREAD, p) with p made from the integer <hex>: no capability
     ioctl_raw int          ioctl(fd, FIOCLEX, 0) and ioctl(fd, FIONCLEX, 0x8000): values with no capability below
                            the image, which the kernel does not read as a pointer

   The file is ioctl_raw.data in the working directory; the program removes it. */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int g[4];

static int open_data(void) {
  int fd = open("ioctl_raw.data", O_RDWR | O_CREAT | O_TRUNC, 0600);
  if (fd < 0 || ftruncate(fd, 16 << 20)) {
    perror("ioctl_raw.data");
    exit(1);
  }
  unlink("ioctl_raw.data");
  return fd;
}

int main(int argc, char **argv) {
  if (argc == 2 && !strcmp(argv[1], "addr")) {
    printf("%lx\n", (unsigned long)(uintptr_t)&g[0]);
    return 0;
  }
  if (argc == 3 && !strcmp(argv[1], "oob")) {
    int i = atoi(argv[2]);
    int fd = open_data();
    int r = ioctl(fd, FIONREAD, &g[i]);
    printf("ioctl(fd, FIONREAD, &g[%d]) = %d\n", i, r);
    fflush(stdout);
    g[64] = 7;
    printf("g[64] = %d, written past the end of g\n", g[64]);
    return 0;
  }
  if (argc == 3 && !strcmp(argv[1], "forge")) {
    int *p = (int *)(uintptr_t)strtoull(argv[2], NULL, 16);
    int fd = open_data();
    int r = ioctl(fd, FIONREAD, p);
    printf("ioctl(fd, FIONREAD, %p) = %d, g[0] = %d\n", (void *)p, r, g[0]);
    return 0;
  }
  if (argc == 2 && !strcmp(argv[1], "int")) {
    int fd = open_data();
    int r1 = ioctl(fd, FIOCLEX, (void *)0);
    int c1 = fcntl(fd, F_GETFD) & FD_CLOEXEC;
    int r2 = ioctl(fd, FIONCLEX, (void *)0x8000);
    int c2 = fcntl(fd, F_GETFD) & FD_CLOEXEC;
    printf("FIOCLEX 0: %d, close-on-exec %d; FIONCLEX 0x8000: %d, close-on-exec %d\n", r1, c1 != 0, r2, c2 != 0);
    return 0;
  }
  fprintf(stderr, "usage: ioctl_raw oob <i> | addr | forge <hex> | int\n");
  return 2;
}
