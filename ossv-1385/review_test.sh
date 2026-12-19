#!/bin/bash
# OSSV-1385: the tests of the fixes from a review of the riscv64 toolchain for OSS Verify. They run on the host, the
# programs under qemu-riscv64-static, with a Fil-C toolchain laid out as /opt/filc is (<root>/llvm/bin/clang, which
# finds <root>/pizfix, and ld.lld next to it):
#
#   ossv-1385/review_test.sh <root> <work dir> [<item>...]
#
# <root> is build_riscv64.sh's $FILC_RV64_OUT (FILC_OSSV=1), or the opt/filc of a layer with an ld.lld added.
# <work dir> must not exist or be empty. The items (default: all of them):
#   driver (item 2) the link that clang -### shows for -static with -pie and -no-pie in each order: on riscv64,
#          -static -no-pie (-no-pie last) is a static executable at a fixed address (-static, no -pie, crt1.o), and
#          -static -no-pie -pie a static PIE (-static -pie, rcrt1.o), as -static alone; -static-pie -no-pie is an
#          error. On x86-64 (x86_64-unknown-linux-gnu), -no-pie last with -static is still an error, and
#          -static -no-pie -pie a static PIE. Then two riscv64 links: ELF type EXEC, and DYN with no INTERP that runs.
#   ioctl  (item 1) ioctl_raw.c: &g[-4] and &g[-2] (g's header words) and an integer equal to &g, with no
#          capability, as the argument of FIONREAD, stop with status 42 and no output; FIOCLEX 0 and FIONCLEX 0x8000
#          (no capability, below the image) still work; ioctl_global.c still gets ENOTTY for a pointer to a global.
#   panic  (item 3) oom_start.c under `ulimit -v` with each limit (KiB) of $OOM_LIMITS (default "300000 400000"):
#          the runtime's reservation of its own heap fails as it starts, a PAS_ASSERT, so pas_panic: status 42 and
#          no output. Without a limit it prints "ok". (The limits fit qemu-riscv64-static 10.0 on x86-64; with a
#          smaller limit qemu itself cannot start, with a larger one the program starts.)
#   quiet  (item 4) zset_quiet_panic(0) changes nothing: quiet_fixed.c reads back zget_quiet_panic() = 1, then writes
#          out of bounds: status 42, nothing on stderr. thr_loud.c (zset_quiet_panic(0), then pthread_create):
#          status 42 and no output.
#   order  (item 6) a source check of $FILPIZLONATOR (default: this checkout's FilPizlonator.cpp): no statement
#          calls checkOrderNumber twice (the order of the two calls would be unspecified, and the first call numbers
#          a new pointer first). No compiler at hand orders them differently (g++ 12.2 and clang++ 14 both run the
#          left one first), so the check reads the source; its negative control is the source before the fix.
# Each case prints PASS or FAIL, with the status and the bytes of output, and the script exits 1 if a case fails.
# On a toolchain without a fix, that item's cases fail: that is its negative control.
set -euo pipefail

[ $# -ge 2 ] || { echo "usage: ossv-1385/review_test.sh <root> <work dir> [<item>...]" >&2; exit 2; }
root=$(cd "$1" && pwd)
work=$2
shift 2
items=${*:-driver ioctl panic quiet order}
here=$(cd "$(dirname "$0")" && pwd)
qemu=${QEMU:-/usr/bin/qemu-riscv64-static}
clang=$root/llvm/bin/clang
[ -x "$clang" ] || { echo "review_test.sh: no $clang" >&2; exit 2; }
[ ! -e "$work" ] || [ -z "$(ls -A "$work")" ] || { echo "review_test.sh: $work is not empty" >&2; exit 2; }
mkdir -p "$work"
work=$(cd "$work" && pwd)

target="--target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d"
cflags="$target -Os -g -ffunction-sections -fdata-sections -fno-stack-protector"
lflags="$target -fuse-ld=lld -static -no-pie -Wl,--gc-sections"
echo "review_test.sh: $("$clang" --version | head -n 1); pizfix $root/pizfix"

fails=0
# build <name> <source>: compile and link one program as OSS Verify links a fuzz target.
build() {
    # shellcheck disable=SC2086
    "$clang" $cflags $lflags -o "$work/$1" "$2"
}
# check <case> <status> <stdout> <stderr> <command...>: runs the command in <work dir>. <stdout> is an extended
# regular expression that standard output must match, or "" for no output; <stderr> is "empty" or "any".
check() {
    local name=$1 want_status=$2 want_out=$3 want_err=$4
    shift 4
    local status=0 ok=1
    (cd "$work" && "$@") > "$work/$name.out" 2> "$work/$name.err" || status=$?
    [ "$status" = "$want_status" ] || ok=0
    if [ -z "$want_out" ]; then
        [ ! -s "$work/$name.out" ] || ok=0
    else
        grep -qE -- "$want_out" "$work/$name.out" || ok=0
    fi
    if [ "$want_err" = empty ] && [ -s "$work/$name.err" ]; then ok=0; fi
    local verdict=PASS
    if [ "$ok" = 0 ]; then verdict=FAIL; fails=$((fails + 1)); fi
    echo "$verdict $name: status $status (want $want_status); stdout $(wc -c < "$work/$name.out") B:" \
        "$(head -c 160 "$work/$name.out" | tr '\n' '|'); stderr $(wc -c < "$work/$name.err") B:" \
        "$(tail -c 160 "$work/$name.err" | tr '\n' '|')"
}

# driver_case <case> <target> <exec|static-pie|error> <flags...>: the link line of clang -### for <flags>.
driver_case() {
    local name=$1 target=$2 want=$3 status=0 got link
    shift 3
    "$clang" --target="$target" "$@" -fuse-ld=lld -### -o "$work/$name" "$work/driver.c" > "$work/$name.err" 2>&1 \
        || status=$?
    link=$(grep -E 'ld\.lld"' "$work/$name.err" | tail -n 1 || true)
    if [ "$status" != 0 ]; then
        got="error ($(grep -o "error: [^\"]*" "$work/$name.err" | head -n 1))"
    elif grep -qF '"-static"' <<< "$link" && grep -qF '"-pie"' <<< "$link" && grep -qF '/rcrt1.o"' <<< "$link"; then
        got="static-pie"
    elif grep -qF '"-static"' <<< "$link" && ! grep -qF '"-pie"' <<< "$link" && grep -qF '/crt1.o"' <<< "$link"; then
        got="exec"
    else
        got="other link: $link"
    fi
    local verdict=PASS
    case $got in "$want"*) ;; *) verdict=FAIL; fails=$((fails + 1)) ;; esac
    echo "$verdict $name: $target $*: $got (want $want)"
}

item_driver() {
    printf 'int main(void) { return 0; }\n' > "$work/driver.c"
    local rv=riscv64-unknown-linux-musl x86=x86_64-unknown-linux-gnu
    driver_case driver-rv-static-nopie "$rv" exec -static -no-pie
    driver_case driver-rv-static-nopie-pie "$rv" static-pie -static -no-pie -pie
    driver_case driver-rv-static-pie-nopie "$rv" exec -static -pie -no-pie
    driver_case driver-rv-static "$rv" static-pie -static
    driver_case driver-rv-staticpie-nopie "$rv" error -static-pie -no-pie
    driver_case driver-x86-static-nopie "$x86" error -static -no-pie
    driver_case driver-x86-static-nopie-pie "$x86" static-pie -static -no-pie -pie
    driver_case driver-x86-static-pie-nopie "$x86" error -static -pie -no-pie
    driver_case driver-x86-static "$x86" static-pie -static
    printf '#include <stdio.h>\nint main(void) { printf("ok\\n"); return 0; }\n' > "$work/driver_ok.c"
    # shellcheck disable=SC2086
    "$clang" $cflags $lflags -o "$work/driver-exec" "$work/driver_ok.c"
    # shellcheck disable=SC2086
    "$clang" $cflags $lflags -pie -o "$work/driver-static-pie" "$work/driver_ok.c"
    local b type interp verdict
    for b in driver-exec:EXEC driver-static-pie:DYN; do
        type=$(readelf -hW "$work/${b%%:*}" | sed -nE 's/^ *Type: *([A-Z]+).*/\1/p')
        interp=$(readelf -lW "$work/${b%%:*}" | grep -c INTERP || true)
        verdict=PASS
        [ "$type" = "${b#*:}" ] && [ "$interp" = 0 ] || { verdict=FAIL; fails=$((fails + 1)); }
        echo "$verdict ${b%%:*}-type: ELF type $type (want ${b#*:}), $interp INTERP"
    done
    check driver-static-pie-runs 0 "^ok$" empty "$qemu" ./driver-static-pie
}

item_ioctl() {
    build ioctl-raw "$here/ioctl_raw.c"
    build ioctl-global "$here/ioctl_global.c"
    check ioctl-oob-upper 42 "" empty "$qemu" ./ioctl-raw oob -4
    check ioctl-oob-aux 42 "" empty "$qemu" ./ioctl-raw oob -2
    local addr
    addr=$(cd "$work" && "$qemu" ./ioctl-raw addr)
    echo "review_test.sh: &g = 0x$addr"
    check ioctl-forged 42 "" empty "$qemu" ./ioctl-raw forge "$addr"
    check ioctl-int 0 "^FIOCLEX 0: 0, close-on-exec 1; FIONCLEX 0x8000: 0, close-on-exec 0$" empty \
        "$qemu" ./ioctl-raw int
    check ioctl-global 0 "= -1, errno 25 .*below 4 GiB" empty "$qemu" ./ioctl-global
}

item_panic() {
    build oom-start "$here/oom_start.c"
    check panic-no-limit 0 "^ok$" empty "$qemu" ./oom-start
    local limit
    for limit in ${OOM_LIMITS:-300000 400000}; do
        # shellcheck disable=SC2016
        check "panic-oom-$limit" 42 "" empty bash -c 'ulimit -v "$1" && exec "$2" ./oom-start' _ "$limit" "$qemu"
    done
}

item_quiet() {
    build quiet-fixed "$here/quiet_fixed.c"
    build thr-loud "$here/thr_loud.c"
    check quiet-fixed 42 "^zget_quiet_panic\(\) = 1 after zset_quiet_panic\(0\)$" empty "$qemu" ./quiet-fixed 4
    check quiet-thr-loud 42 "" empty "$qemu" ./thr-loud
}

item_order() {
    local source=${FILPIZLONATOR:-$here/../llvm/lib/Transforms/Instrumentation/FilPizlonator.cpp} statements
    [ -f "$source" ] || {
        echo "review_test.sh: no $source: set FILPIZLONATOR to FilPizlonator.cpp, or run from a checkout" >&2
        exit 2
    }
    # The statements (text up to each ';', '{' or '}') that call checkOrderNumber more than once.
    statements=$(tr '\n' ' ' < "$source" | tr ';{}' '[\n*]' | grep -cE 'checkOrderNumber\(.*checkOrderNumber\(' || true)
    local calls verdict=PASS
    calls=$(grep -c 'checkOrderNumber(' "$source" || true)
    [ "$statements" = 0 ] && [ "$calls" -ge 3 ] || { verdict=FAIL; fails=$((fails + 1)); }
    echo "$verdict order: $statements statement(s) with two checkOrderNumber calls, $calls lines with a call; $source"
}

for item in $items; do
    case $item in
        driver) item_driver ;;
        ioctl) item_ioctl ;;
        panic) item_panic ;;
        quiet) item_quiet ;;
        order) item_order ;;
        *) echo "review_test.sh: no item $item" >&2; exit 2 ;;
    esac
done
echo "review_test.sh: $fails case(s) failed"
[ "$fails" = 0 ]
