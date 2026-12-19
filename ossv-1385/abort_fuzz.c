/* OSSV-1385: a fuzz target whose property fails on every input: it calls abort(), as OSS Verify's fuzz targets
   express their properties. Every run should end by SIGABRT (status 134). */
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
int LLVMFuzzerTestOneInput(const uint8_t *d, size_t n) { (void)d; (void)n; abort(); }
