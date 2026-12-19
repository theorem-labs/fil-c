#!/bin/bash
# OSSV-1385: Boost.JSON, whose gdb printers (boost/json/detail/gdb_printers.hpp) put a .debug_gdb_scripts block in
# module asm, compiles with a Fil-C clang++, with the flags of the project run of OSS Verify's filc build:
#
#   ossv-1385/boost_json_test.sh <llvm bin dir> <sources file> <work dir>
#
# <sources file> is OSS Verify's projects/boost-json/sources: the script fetches (git, depth 1) the Boost superproject
# 4daa5786d7c5 and, at the commits that file pins, the 21 libraries that Boost.JSON's library and harness include.
# It compiles libs/json/src/src.cpp (where the project run stopped), the charconv and container sources it links
# with, and the harness libs/json/fuzzing/fuzz_parse.cpp; links them with a driver that runs LLVMFuzzerTestOneInput
# once on each file named; and runs that on three inputs under qemu. It exits 1 if a step fails. <work dir> must not
# exist or be empty; it holds about 120 MB after the run.
set -euo pipefail

[ $# = 3 ] || { echo "usage: ossv-1385/boost_json_test.sh <llvm bin dir> <sources file> <work dir>" >&2; exit 2; }
bin=$(cd "$1" && pwd)
sources=$2
work=$3
qemu=${QEMU:-/usr/bin/qemu-riscv64-static}
[ ! -e "$work" ] || [ -z "$(ls -A "$work")" ] || { echo "boost_json_test.sh: $work is not empty" >&2; exit 2; }
mkdir -p "$work/src/libs" "$work/obj" "$work/tmp"
work=$(cd "$work" && pwd)
export TMPDIR=$work/tmp
echo "boost_json_test.sh: $("$bin/clang++" --version | head -n 1)"

fetch() {
    git init -q "$1"
    git -C "$1" fetch -q --depth 1 -- "$2" "$3"
    git -C "$1" checkout -q --detach FETCH_HEAD
}
fetch "$work/src/root" https://github.com/boostorg/boost.git 4daa5786d7c5dad39df0429cb078165b3134a06f
libs="json assert config charconv core throw_exception container intrusive move container_hash describe mp11 endian
      system compat variant2 winapi predef static_assert type_traits align"
inc=""
for l in $libs; do
    read -r url commit < <(awk -F'\t' -v p="ext/boost-json/src/libs/$l" '$1 == "git" && $2 == p {print $3, $4}' "$sources")
    [ -n "${commit:-}" ] || { echo "boost_json_test.sh: $sources pins no libs/$l" >&2; exit 2; }
    fetch "$work/src/libs/$l" "$url" "$commit"
    inc="$inc -I$work/src/libs/$l/include"
done

target="--target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d"
flags="$target -ffunction-sections -fdata-sections -Os -g -fno-stack-protector -Wdate-time -fno-builtin-malloc
 -fno-builtin-calloc -fno-builtin-realloc -fno-builtin-reallocarray -fno-builtin-free -fno-builtin-aligned_alloc
 -fno-builtin-posix_memalign -fno-builtin-memalign -fno-builtin-valloc -fno-builtin-strdup -fno-builtin-strndup
 -fno-omit-frame-pointer -Wno-unused-command-line-argument -DFUZZING_BUILD_MODE_UNSAFE_FOR_PRODUCTION -stdlib=libc++
 -DBOOST_CHARCONV_NO_LIB -DBOOST_CHARCONV_STATIC_LINK -DBOOST_CONTAINER_NO_LIB -DBOOST_CONTAINER_STATIC_LINK
 -DBOOST_JSON_NO_LIB=1 -DBOOST_JSON_STATIC_LINK=1"
lib="-O3 -DNDEBUG -fvisibility=hidden -fvisibility-inlines-hidden"
s=$work/src/libs
units="json-src:$s/json/src/src.cpp charconv-from_chars:$s/charconv/src/from_chars.cpp
       charconv-to_chars:$s/charconv/src/to_chars.cpp fuzz_parse:$s/json/fuzzing/fuzz_parse.cpp"
for f in global_resource monotonic_buffer_resource synchronized_pool_resource pool_resource \
         unsynchronized_pool_resource dlmalloc; do
    units="$units container-$f:$s/container/src/$f.cpp"
done
failed=0
for unit in $units; do
    name=${unit%%:*}
    extra=$lib
    [ "$name" != fuzz_parse ] || extra="-x c++"
    status=0
    # shellcheck disable=SC2086
    "$bin/clang++" $flags $inc $extra -c -o "$work/obj/$name.o" "${unit#*:}" > "$work/obj/$name.log" 2>&1 ||
        status=$?
    echo "compile $name: status $status, $(wc -l < "$work/obj/$name.log") message lines$(
        [ "$status" = 0 ] || printf '; %s' "$(head -c 160 "$work/obj/$name.log" | tr '\n' '|')")"
    [ "$status" = 0 ] || failed=1
done
[ "$failed" = 0 ] || { echo "boost_json_test.sh: a compile failed"; exit 1; }
if readelf -SW "$work"/obj/*.o | grep -q debug_gdb_scripts; then
    echo "boost_json_test.sh: an object has .debug_gdb_scripts"
    exit 1
fi

cat > "$work/obj/driver.c" <<'C'
/* Runs LLVMFuzzerTestOneInput once on each file named on the command line. */
#include <stdint.h>
#include <stdio.h>
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);
int main(int argc, char **argv) {
  static uint8_t buf[1 << 16];
  for (int i = 1; i < argc; i++) {
    FILE *f = fopen(argv[i], "rb");
    if (!f)
      return 2;
    size_t n = fread(buf, 1, sizeof buf, f);
    fclose(f);
    LLVMFuzzerTestOneInput(buf, n);
    printf("ran %s (%zu bytes)\n", argv[i], n);
  }
  return 0;
}
C
# shellcheck disable=SC2086
"$bin/clang" $target -Os -c -o "$work/obj/driver.o" "$work/obj/driver.c"
# shellcheck disable=SC2086
"$bin/clang++" $target -stdlib=libc++ -fuse-ld=lld -static -no-pie -Wl,--gc-sections -o "$work/fuzz_parse" \
    "$work/obj/driver.o" "$work/obj/fuzz_parse.o" "$work/obj/json-src.o" "$work"/obj/charconv-*.o "$work"/obj/container-*.o
printf '{"a":[1,2.5e3,"x",null,true],"b":{"c":-7}}' > "$work/in1.json"
printf '[1,' > "$work/in2.json"
printf '123.25' > "$work/in3.json"
out=$(cd "$work" && "$qemu" ./fuzz_parse in1.json in2.json in3.json)
echo "$out"
[ "$(printf '%s\n' "$out" | grep -c '^ran ')" = 3 ] || { echo "boost_json_test.sh: the harness did not run 3 inputs"; exit 1; }
echo "boost_json_test.sh: compiled, linked ($(stat -c %s "$work/fuzz_parse") bytes) and ran 3 inputs"
