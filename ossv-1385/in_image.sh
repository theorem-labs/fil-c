#!/bin/bash
# OSSV-1385, run inside the OSS Verify toolchain image with the Fil-C layer at /opt/filc (read-only):
#
#   in_image.sh <out dir>
#
# Sources (read-only bind mounts): /src/cjson (cJSON v1.7.19), /src/driver (OSS Verify's infra/base-builder/driver),
# /src/tests ($FILC_TEST_SOURCES/tests of image_test.sh), /src/ossv-1336, /src/ossv-1383 and /src/ossv-1385 (this fork), /src/msgpack-c
# (msgpack-c at a5250ecbcae1, the pin of OSS Verify's projects/msgpack-c). /filc-bin, when it is there, holds the
# fork's own lld (ld.lld), for a second link of the fuzz target.
#
# It compiles the cJSON fuzz target, the driver (cli.c, adapter.c and their -DHARNESS_QUIET twins), bug.c, thr.c and
# the ossv-1385 test programs with /opt/filc/llvm/bin/clang and the flags of ossv-1337/build.sh, and links each as
# OSS Verify's link-fuzz-target links a fuzz target:
#     clang -static -no-pie -Wl,--gc-sections <driver> <objects> wrap_getenv.o -Wl,--wrap=getenv
# with wrap_getenv.o compiled by the image's own clang with /opt/asan-static/musl.cfg. No one_thread_mode.o and no
# yolo_getenv1.o: the runtime (FILC_OSSV) is in the one-thread mode and reads no environment variable by itself.
# The abort and assert programs and the abort fuzz target are also built plain (the image's clang and musl.cfg, as
# OSS Verify's plain build), for comparison.
# C++ (clang++ of the layer, libc++ and libc++abi of the cxx step, "-x c++ -stdlib=libc++ -std=c++17" as OSS Verify's
# oft_build_harness compiles a harness): msgpack-c's unpack_pack_fuzzer (as ossv-1383/build.sh, with
# -DMSGPACK_NO_BOOST) and its quiet twin, cxx_smoke and cxx_bug (ossv-1383), cxx_throw and cxx_throw_fuzz (ossv-1385),
# each linked as above; cxx_throw and cxx_throw_fuzz also plain (the image's clang++, musl.cfg, -stdlib=libc++, the
# driver compiled by the image's clang).
set -euo pipefail
O=$1
F=/opt/filc/llvm/bin/clang
FXX=/opt/filc/llvm/bin/clang++
CXXF="-x c++ -stdlib=libc++ -std=c++17"
MP=/src/msgpack-c
T="--target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d"
NB="-fno-builtin-malloc -fno-builtin-calloc -fno-builtin-realloc -fno-builtin-reallocarray -fno-builtin-free -fno-builtin-aligned_alloc -fno-builtin-posix_memalign -fno-builtin-memalign -fno-builtin-valloc -fno-builtin-strdup -fno-builtin-strndup"
CF="$T -Os -g -ffunction-sections -fdata-sections -fno-stack-protector -Wdate-time $NB"
LF="$T -fuse-ld=lld -static -no-pie -Wl,--gc-sections"
SEAL="wrap_getenv.o -Wl,--wrap=getenv"
P="clang --config=/opt/asan-static/musl.cfg"
PCF="-Os -g -fno-stack-protector -Wdate-time $NB"
PLF="-static -no-pie -Wl,--gc-sections"
mkdir -p "$O"
cd "$O"
echo "clang: $($F --version | head -1)"
echo "linker that -fuse-ld=lld runs: $($F $LF -### -o x.out /dev/null 2>&1 | grep -o '"[^"]*ld[^"]*"' | head -1)"
$F $CF -c -o cJSON.o /src/cjson/cJSON.c
$F $CF -I/src/cjson -c -o cjson_read_fuzzer.o /src/cjson/fuzzing/cjson_read_fuzzer.c
$F $CF -I/src/driver -c -o cli.o /src/driver/cli.c
$F $CF -I/src/driver -c -o adapter.o /src/driver/adapter.c
$F $CF -I/src/driver -DHARNESS_QUIET -c -o cli-quiet.o /src/driver/cli.c
$F $CF -I/src/driver -DHARNESS_QUIET -c -o adapter-quiet.o /src/driver/adapter.c
$F $CF -c -o bug.o /src/tests/bug.c
$F $CF -c -o thr.o /src/ossv-1336/thr.c
for p in thr_loud ioctl_global abort_main assert_main oob_write ctor_malloc abort_fuzz; do
    $F $CF -c -o "$p.o" "/src/ossv-1385/$p.c"
done
$FXX $CF $CXXF -c -o cxx_smoke.o /src/ossv-1383/cxx_smoke.cpp
$FXX $CF $CXXF -c -o cxx_bug.o /src/ossv-1383/cxx_bug.cpp
$FXX $CF $CXXF -c -o cxx_throw.o /src/ossv-1385/cxx_throw.cpp
$FXX $CF $CXXF -c -o cxx_throw_fuzz.o /src/ossv-1385/cxx_throw_fuzz.cpp
$FXX $CF $CXXF -I$MP/include -I$MP/fuzz -DMSGPACK_NO_BOOST -c -o unpack_pack_fuzzer.o $MP/fuzz/unpack_pack_fuzzer.cpp
clang --config=/opt/asan-static/musl.cfg -Os -c -o wrap_getenv.o /src/driver/wrap_getenv.c
$F $LF -Wl,-Map=fuzzer.map -o fuzzer cli.o adapter.o cJSON.o cjson_read_fuzzer.o $SEAL
$F $LF -Wl,--strip-all -o fuzzer-quiet cli-quiet.o adapter-quiet.o cJSON.o cjson_read_fuzzer.o $SEAL
$F $LF -Wl,-Map=bug.map -o bug cli.o adapter.o bug.o $SEAL
$F $LF -o thr thr.o
$F $LF -o thr-loud thr_loud.o
$F $LF -o ioctl-global ioctl_global.o
$F $LF -o abort-main abort_main.o
$F $LF -o assert-main assert_main.o
$F $LF -o oob-write oob_write.o
$F $LF -o ctor-malloc ctor_malloc.o
$F $LF -o abort-fuzzer cli.o adapter.o abort_fuzz.o $SEAL
$F $LF -Wl,--strip-all -o abort-fuzzer-quiet cli-quiet.o adapter-quiet.o abort_fuzz.o $SEAL
$FXX $LF -Wl,-Map=msgpack-fuzzer.map -o msgpack-fuzzer cli.o adapter.o unpack_pack_fuzzer.o $SEAL
$FXX $LF -Wl,--strip-all -o msgpack-fuzzer-quiet cli-quiet.o adapter-quiet.o unpack_pack_fuzzer.o $SEAL
$FXX $LF -o cxx-smoke cxx_smoke.o
$FXX $LF -o cxx-bug cli.o adapter.o cxx_bug.o $SEAL
$FXX $LF -o cxx-throw cxx_throw.o
$FXX $LF -o cxx-throw-fuzzer cli.o adapter.o cxx_throw_fuzz.o $SEAL
# -static alone still links a static PIE (rcrt1.o), as before.
$F $T -fuse-ld=lld -static -o thr-static-pie thr.o
# The config file: a compile with -Werror (an unused argument would be an error) and the fuzz target's link.
$F --config=/opt/filc/filc.cfg -Werror -Os -g -c -o cfg-cJSON.o /src/cjson/cJSON.c
$F --config=/opt/filc/filc.cfg -o fuzzer-cfg cli.o adapter.o cJSON.o cjson_read_fuzzer.o $SEAL
if [ -x /filc-bin/ld.lld ]; then
    $F $LF --ld-path=/filc-bin/ld.lld -o fuzzer-filclld cli.o adapter.o cJSON.o cjson_read_fuzzer.o $SEAL
    $F $LF --ld-path=/filc-bin/ld.lld -Wl,--strip-all -o fuzzer-quiet-filclld cli-quiet.o adapter-quiet.o cJSON.o \
        cjson_read_fuzzer.o $SEAL
fi
# Plain twins.
for p in abort_main assert_main abort_fuzz; do
    $P $PCF -c -o "$p-plain.o" "/src/ossv-1385/$p.c"
done
$P $PCF -I/src/driver -c -o cli-plain.o /src/driver/cli.c
$P $PCF -I/src/driver -c -o adapter-plain.o /src/driver/adapter.c
$P $PCF -I/src/driver -DHARNESS_QUIET -c -o cli-quiet-plain.o /src/driver/cli.c
$P $PCF -I/src/driver -DHARNESS_QUIET -c -o adapter-quiet-plain.o /src/driver/adapter.c
$P $PLF -o abort-main-plain abort_main-plain.o
clang++ --config=/opt/asan-static/musl.cfg -stdlib=libc++ -Os -o cxx-throw-plain /src/ossv-1385/cxx_throw.cpp
clang++ --config=/opt/asan-static/musl.cfg -stdlib=libc++ -Os -c -o cxx_throw_fuzz-plain.o \
    /src/ossv-1385/cxx_throw_fuzz.cpp
clang++ --config=/opt/asan-static/musl.cfg -stdlib=libc++ -Wl,--gc-sections -o cxx-throw-fuzzer-plain cli-plain.o \
    adapter-plain.o cxx_throw_fuzz-plain.o $SEAL
$P $PLF -o assert-main-plain assert_main-plain.o
$P $PLF -o abort-fuzzer-plain cli-plain.o adapter-plain.o abort_fuzz-plain.o $SEAL
$P $PLF -Wl,--strip-all -o abort-fuzzer-quiet-plain cli-quiet-plain.o adapter-quiet-plain.o abort_fuzz-plain.o $SEAL
for b in fuzzer fuzzer-quiet bug thr thr-loud ioctl-global abort-main assert-main oob-write ctor-malloc abort-fuzzer \
         abort-fuzzer-quiet msgpack-fuzzer msgpack-fuzzer-quiet cxx-smoke cxx-bug cxx-throw cxx-throw-fuzzer \
         thr-static-pie fuzzer-cfg fuzzer-filclld fuzzer-quiet-filclld abort-main-plain assert-main-plain \
         abort-fuzzer-plain abort-fuzzer-quiet-plain cxx-throw-plain cxx-throw-fuzzer-plain; do
    [ -f "$b" ] || continue
    echo "$b: $(readelf -hW "$b" | sed -n 's/^ *Type: *//p' | cut -d' ' -f1), $(readelf -lW "$b" | grep -c INTERP || true) INTERP, $(wc -c < "$b") bytes, sha256 $(sha256sum "$b" | cut -c1-16)"
done
same() { if cmp -s "$1" "$2"; then echo "$2 = $1 (byte for byte)"; else echo "$2 differs from $1"; fi; }
same fuzzer fuzzer-cfg
if [ -f fuzzer-filclld ]; then
    same fuzzer fuzzer-filclld
    same fuzzer-quiet fuzzer-quiet-filclld
fi
echo "in_image.sh: done"
