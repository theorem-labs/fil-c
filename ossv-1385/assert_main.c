/* OSSV-1385: a failed assert() must end the run by SIGABRT (status 134), as in OSS Verify's other builds; musl
   writes its "Assertion failed" line first. */
#include <assert.h>
int main(int argc, char **argv) { (void)argv; assert(argc == 42); return 0; }
