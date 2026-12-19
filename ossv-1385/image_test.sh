#!/bin/bash
# OSSV-1385: the Fil-C toolchain layer at work in OSS Verify's toolchain image, then the runs and checks 1-3.
#
#   image_test.sh <layer.tar.gz> <work dir> [<dir with the fork's ld.lld>]
#
# 1. Unpacks the layer into <work dir>/layer and runs in_image.sh in the toolchain image (docker run --rm, no
#    network), with <work dir>/layer/opt/filc at /opt/filc read-only. Outputs go to <work dir>/out.
# 2. On the host: llvm-nm of the layer's libpizlo.a (no getenv, no secure_getenv); the 15 cJSON inputs under
#    qemu-riscv64-static (status, output, thread calls in the -strace trace); bug.c payloads 1, 2 and 4 with and
#    without runtime variables in the environment; thr, thr-loud, ioctl-global; abort, assert, out-of-bounds write
#    and early constructors, with the plain twins of the abort and assert programs. C++: cxx-smoke (its output
#    against a host build of cxx_smoke.cpp, and its trace: one thread with no one_thread_mode.o), cxx-bug payloads 0
#    to 4, cxx-throw and cxx-throw-fuzzer (inputs x and y) with their plain twins (the same stderr but for the
#    exception type's name, which the Fil-C libc++abi does not demangle; the same last calls: SIGABRT by tkill),
#    msgpack-c's unpack_pack_fuzzer on the empty input, msgpack-c's seeds and
#    regressions and two malformed inputs (bad_c1, trunc_array), with traces.
# 3. OSS Verify's checks 1-3 (ossv-1337/run_checks.py) on fuzzer and fuzzer-quiet, on abort-fuzzer and
#    abort-fuzzer-quiet, and on the plain abort-fuzzer-plain and abort-fuzzer-quiet-plain; the abort fuzz targets
#    also with check 2 under the abort stance "abort", in which the run's own SIGABRT is a modeled end; and
#    (ossv-1383/run_checks.py) on msgpack-fuzzer and msgpack-fuzzer-quiet, with OSS Verify's inputs of
#    projects/msgpack-c and the extra inputs above.
# FILC_TEST_SOURCES names the folder of the test sources, and OSS_VERIFY a checkout of
# https://github.com/theorem-labs/oss-verify (its infra/base-builder/driver).
# FILC_TEST_SOURCES holds cjson/ (cJSON v1.7.19), msgpack-c/ (at a5250ecbcae1, the pin of OSS Verify's
# projects/msgpack-c), and tests/: bug.c, its payloads in1 to in4, and cjson-inputs/ (the 15 cJSON inputs).
# The checks need Docker, qemu-riscv64-static, and uv in the OSS Verify checkout.
set -euo pipefail
LAYER=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
WORK=$2
LLDDIR=${3:-}
IMG=ghcr.io/theorem-labs/oss-fuzz-theorems-toolchain@sha256:4db3a6787b5e872b5b1238058b92bb13bcc750d3b3a67bbc12fd781f7951586c
W=${FILC_TEST_SOURCES:?set FILC_TEST_SOURCES to the folder of the test sources (see the header)}
OV=${OSS_VERIFY:?set OSS_VERIFY to a checkout of https://github.com/theorem-labs/oss-verify}
S=$(cd "$(dirname "$0")/.." && pwd)
Q=/usr/bin/qemu-riscv64-static
I=$W/tests/cjson-inputs

[ ! -e "$WORK" ] || [ -z "$(ls -A "$WORK")" ] || { echo "image_test.sh: $WORK is not empty" >&2; exit 2; }
mkdir -p "$WORK/layer" "$WORK/out" "$WORK/runs"
WORK=$(cd "$WORK" && pwd)
tar -xzf "$LAYER" -C "$WORK/layer"
echo "layer: $(sha256sum "$LAYER" | cut -c1-64); $(sed -n 2,3p "$WORK/layer/opt/filc/SOURCE" | tr '\n' ' ')"

mounts=(-v "$WORK/layer/opt/filc:/opt/filc:ro" -v "$W/cjson:/src/cjson:ro"
        -v "$OV/infra/base-builder/driver:/src/driver:ro" -v "$W/tests:/src/tests:ro"
        -v "$S/ossv-1336:/src/ossv-1336:ro" -v "$S/ossv-1383:/src/ossv-1383:ro" -v "$S/ossv-1385:/src/ossv-1385:ro"
        -v "$W/msgpack-c:/src/msgpack-c:ro" -v "$WORK/out:/out")
[ -z "$LLDDIR" ] || mounts+=(-v "$(cd "$LLDDIR" && pwd):/filc-bin:ro")
docker run --rm --network none -u "$(id -u):$(id -g)" "${mounts[@]}" "$IMG" bash /src/ossv-1385/in_image.sh /out

O=$WORK/out
R=$WORK/runs
# run <name> <binary> [args...]: runs it under qemu, saves its output, prints its status and output sizes.
run() {
    local name=$1 rc=0
    shift
    "$Q" "$@" > "$R/$name.out" 2> "$R/$name.err" || rc=$?
    echo "$name: status $rc, stdout $(wc -c < "$R/$name.out") B, stderr $(wc -c < "$R/$name.err") B; stdout: $(head -c 60 "$R/$name.out" | tr '\n' '|'); stderr last line: $(tail -1 "$R/$name.err")"
}
# trace <name> <binary> [args...]: runs it under qemu -strace and prints the pids, calls and thread markers.
trace() {
    local name=$1 rc=0
    shift
    "$Q" -strace "$@" > /dev/null 2> "$R/$name.trace" || rc=$?
    local pids calls marks futex
    pids=$({ awk '{print $1}' "$R/$name.trace" | grep -E '^[0-9]+$' || true; } | sort -u | wc -l)
    calls=$(grep -cE '^[0-9]+ ' "$R/$name.trace" || true)
    marks=$(grep -cE ' clone\(| clone3\(|^[0-9]+ 435\(|futex\(.*FUTEX_WAIT| sched_getaffinity\(' "$R/$name.trace" || true)
    futex=$(grep -c ' futex(' "$R/$name.trace" || true)
    echo "$name -strace: status $rc, calls $calls, pids $pids, thread markers $marks, futex $futex"
}

echo "== llvm-nm: references to getenv or secure_getenv in the layer's libpizlo.a (none expected)"
llvm-nm -A "$WORK/layer/opt/filc/pizfix/lib/libpizlo.a" 2>/dev/null \
    | grep -E ' [Uu] (getenv|secure_getenv|__secure_getenv)$' || echo "(none)"
echo "== llvm-nm: getenv symbols in the fuzz target"
llvm-nm "$O/fuzzer" | grep -E ' (getenv|secure_getenv|__wrap_getenv|__real_getenv|pizlonated_getenv)$' || echo "(none)"

echo "== the 15 cJSON inputs"
for f in "$I"/*; do
    n=$(basename "$f")
    run "fuzzer-$n" "$O/fuzzer" "$f"
    trace "fuzzer-$n" "$O/fuzzer" "$f"
done

echo "== bug.c payloads (1 heap overflow, 2 use after free, 4 intra-object overflow), plain and with runtime variables set"
for p in 1 2 4; do
    run "bug$p" "$O/bug" "$W/tests/in$p"
done
for p in 1 2 4; do
    rc=0
    env FILC_QUIET_PANIC=0 FILC_EXIT_ON_PANIC=0 FUGC_THREADS=8 FILC_DUMP_SETUP=1 FILC_LOG_TO_FILE=1 \
        PAS_SIMULATE_PAGE_SIZE=65536 FUGC_VERBOSE=1 \
        "$Q" "$O/bug" "$W/tests/in$p" > "$R/bug$p.env.out" 2> "$R/bug$p.env.err" || rc=$?
    echo "bug$p with the variables: status $rc, stdout $(wc -c < "$R/bug$p.env.out") B, stderr $(wc -c < "$R/bug$p.env.err") B; stdout: $(head -c 40 "$R/bug$p.env.out" | tr '\n' '|')"
done

echo "== thr, thr-loud, ioctl-global, thr-static-pie"
for b in thr thr-loud ioctl-global thr-static-pie; do
    run "$b" "$O/$b"
done

echo "== abort, assert, out-of-bounds write (Fil-C, then the plain twins), early constructors"
for b in abort-main assert-main oob-write abort-main-plain assert-main-plain ctor-malloc; do
    run "$b" "$O/$b"
done
if cmp -s "$R/assert-main.err" "$R/assert-main-plain.err"; then
    echo "assert-main's stderr = assert-main-plain's stderr: $(cat "$R/assert-main.err")"
else
    echo "assert-main's stderr differs from assert-main-plain's"
fi
trace ctor-malloc "$O/ctor-malloc"
trace abort-main "$O/abort-main"
trace abort-main-plain "$O/abort-main-plain"
for b in abort-main abort-main-plain; do
    echo "$b: its last calls: $({ grep -E '^[0-9]+ ' "$R/$b.trace" || true; } | tail -3 | sed -E 's/^[0-9]+ ([a-z_0-9]+)\(([A-Z_]*).*/\1(\2)/' | tr '\n' ' ')"
done

echo "== C++"
# The inputs: the driver's header (6 zero bytes) and the payload.
IN=$WORK/inputs
MPC=$W/msgpack-c/fuzz
mkdir -p "$IN/bug" "$IN/msgpack" "$IN/msgpack-raw" "$IN/throw"
printf '\0\0\0\0\0\0x' > "$IN/throw/x"
printf '\0\0\0\0\0\0y' > "$IN/throw/y"
for p in 0 1 2 3 4; do printf '\0\0\0\0\0\0%s' "$p" > "$IN/bug/in$p"; done
cp -- "$MPC"/unpack_pack_fuzzer_seed_corpus/* "$MPC"/unpack_pack_fuzzer_regressions/* "$IN/msgpack-raw/"
printf '\301' > "$IN/msgpack-raw/bad_c1"
printf '\222\001' > "$IN/msgpack-raw/trunc_array"
printf '\0\0\0\0\0\0' > "$IN/msgpack/empty"
for f in "$IN"/msgpack-raw/*; do
    { printf '\0\0\0\0\0\0'; cat -- "$f"; } > "$IN/msgpack/$(basename "$f")"
done
clang++ -std=c++17 -O1 -o "$R/cxx-smoke-host" "$S/ossv-1383/cxx_smoke.cpp"
"$R/cxx-smoke-host" > "$R/cxx-smoke-host.out"
run cxx-smoke "$O/cxx-smoke"
if cmp -s "$R/cxx-smoke.out" "$R/cxx-smoke-host.out"; then
    echo "cxx-smoke's output = the host build's ($(wc -l < "$R/cxx-smoke.out") lines)"
else
    echo "cxx-smoke's output differs from the host build's"
fi
trace cxx-smoke "$O/cxx-smoke"
for p in 0 1 2 3 4; do
    run "cxx-bug$p" "$O/cxx-bug" "$IN/bug/in$p"
done
# same_but_type <a> <b>: whether two stderr files are equal once the plain one's demangled type name is mangled.
same_but_type() {
    if cmp -s "$R/$1.err" "$R/$2.err"; then
        echo "$1's stderr = $2's"
    elif cmp -s "$R/$1.err" <(sed 's/std::runtime_error/St13runtime_error/' "$R/$2.err"); then
        echo "$1's stderr = $2's but for the type's name (St13runtime_error, std::runtime_error)"
    else
        echo "$1's stderr DIFFERS from $2's"
    fi
}
last_calls() {
    echo "$1: its last calls: $({ grep -E '^[0-9]+ ' "$R/$1.trace" || true; } | tail -3 | sed -E 's/^[0-9]+ ([a-z_0-9]+)\(([A-Z_]*).*/\1(\2)/' | tr '\n' ' ')$(grep -o -- '--- SIG[A-Z]*' "$R/$1.trace" | tail -1)"
}
run cxx-throw "$O/cxx-throw"
run cxx-throw-plain "$O/cxx-throw-plain"
same_but_type cxx-throw cxx-throw-plain
for i in x y; do
    run "cxx-throw-fuzzer-$i" "$O/cxx-throw-fuzzer" "$IN/throw/$i"
    run "cxx-throw-fuzzer-plain-$i" "$O/cxx-throw-fuzzer-plain" "$IN/throw/$i"
    same_but_type "cxx-throw-fuzzer-$i" "cxx-throw-fuzzer-plain-$i"
    if cmp -s "$R/cxx-throw-fuzzer-$i.out" "$R/cxx-throw-fuzzer-plain-$i.out"; then
        echo "cxx-throw-fuzzer-$i's stdout = the plain twin's"
    else
        echo "cxx-throw-fuzzer-$i's stdout DIFFERS from the plain twin's"
    fi
done
for b in cxx-throw cxx-throw-plain; do
    trace "$b" "$O/$b"
    last_calls "$b"
done
for b in cxx-throw-fuzzer cxx-throw-fuzzer-plain; do
    trace "$b-y" "$O/$b" "$IN/throw/y"
    last_calls "$b-y"
done
for f in "$IN"/msgpack/*; do
    n=$(basename "$f")
    run "msgpack-$n" "$O/msgpack-fuzzer" "$f"
    trace "msgpack-$n" "$O/msgpack-fuzzer" "$f"
done

echo "== checks 1-3 (ossv-1337/run_checks.py)"
# checks <name> <binary> <quiet> <stance>: check 2 under the abort stance <stance> ("off" is binary_checks' own).
checks() {
    local name=$1 binary=$2 quiet=$3 stance=$4
    echo "-- $name, abort stance $stance"
    (cd "$OV" && uv run python -I "$S/ossv-1337/run_checks.py" --stance "$stance" --binary "$binary" --quiet "$quiet" \
        --work "$WORK/chk-$name-$stance" --image "$IMG" --out "$WORK/chk-$name-$stance.json") \
        | grep -E '^(model|qemu|check)'
    python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1]))["system_calls"]; print("statuses:", sorted(set(c.get("statuses", {}).values())), "whole runs:", len(c.get("whole", [])))' \
        "$WORK/chk-$name-$stance.json"
}
checks fuzzer "$O/fuzzer" "$O/fuzzer-quiet" off
checks abort-fuzzer "$O/abort-fuzzer" "$O/abort-fuzzer-quiet" off
checks abort-fuzzer-plain "$O/abort-fuzzer-plain" "$O/abort-fuzzer-quiet-plain" off
checks abort-fuzzer "$O/abort-fuzzer" "$O/abort-fuzzer-quiet" abort
checks abort-fuzzer-plain "$O/abort-fuzzer-plain" "$O/abort-fuzzer-quiet-plain" abort
echo "-- msgpack-fuzzer (ossv-1383/run_checks.py, project msgpack-c, target unpack_pack_fuzzer, extra inputs)"
(cd "$OV" && uv run python -I "$S/ossv-1383/run_checks.py" --binary "$O/msgpack-fuzzer" --quiet "$O/msgpack-fuzzer-quiet" \
    --work "$WORK/chk-msgpack" --image "$IMG" --project msgpack-c --target unpack_pack_fuzzer \
    --extra-inputs "$IN/msgpack-raw" --out "$WORK/chk-msgpack.json") | grep -E '^(model|qemu|check)'
python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1]))["system_calls"]; print("statuses:", sorted(set(c.get("statuses", {}).values())), "whole runs:", len(c.get("whole", [])))' \
    "$WORK/chk-msgpack.json"
echo "image_test.sh: done"
