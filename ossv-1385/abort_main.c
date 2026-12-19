/* OSSV-1385: abort() must end the run by SIGABRT (status 134), with nothing written, as in OSS Verify's other builds. */
#include <stdlib.h>
int main(void) { abort(); }
