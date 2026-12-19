#!/bin/bash
# OSSV-1385: is the Fil-C compiler's output the same on every run, with address randomization on?
#
#   determinism.sh <llvm bin dir> <work dir> [<runs>]
#       Compiles each test file <runs> times (default 10) with <llvm bin dir>/clang (or clang++), once
#       with "-Os" and once with "-Os -g", each compile its own process, and prints the number of
#       different SHA-256 values of the objects. Then compiles the cJSON fuzz target (cJSON.c, the fuzzer
#       and OSS Verify's driver) twice, in two folders, links each as OSS Verify's link-fuzz-target
#       does (-static -no-pie -Wl,--gc-sections) and compares the two binaries. <work dir> must be
#       empty or missing.
#
#   determinism.sh --archives <a.a> <b.a>
#       Compares two archives member by member, in order (for libc.a of two pizfix builds).
#
# The clang finds its pizfix next to its own folder (<llvm bin dir>/../../pizfix). The libpcap file
# needs flex and bison: its scanner.h and grammar.h are generated in <work dir>/gen, with a small
# config.h. cxx_smoke.cpp (this repository's ossv-1383) is compiled only when the cxx step of build_riscv64.sh has run
# (libc++'s headers in <llvm bin dir>/../include, libc++.a in the pizfix).
# FILC_TEST_SOURCES names the folder of the test sources, and OSS_VERIFY a checkout of
# https://github.com/theorem-labs/oss-verify (its infra/base-builder/driver).
# FILC_TEST_SOURCES holds cjson/ (cJSON v1.7.19) and proj/bzip2, proj/libpcap and proj/mbedtls, each at the
# commit that OSS Verify's projects/<name> pins.
set -euo pipefail

if [ "${1:-}" = --archives ]; then
    [ $# = 3 ] || { echo "usage: determinism.sh --archives <a.a> <b.a>" >&2; exit 2; }
    python3 -I - "$2" "$3" <<'PY'
import hashlib, sys

def members(path):
    """The members of a System V (GNU) archive, in order: (name, sha256)."""
    data = open(path, "rb").read()
    assert data[:8] == b"!<arch>\n", path
    pos, names, out = 8, b"", []
    while pos < len(data):
        header = data[pos:pos + 60]
        name, size = header[:16].decode().rstrip(), int(header[48:58])
        body = data[pos + 60:pos + 60 + size]
        pos += 60 + size + (size & 1)
        if name == "//":
            names = body
            continue
        if name in ("/", "/SYM64/"):
            out.append(("(symbol table)", hashlib.sha256(body).hexdigest()))
            continue
        if name.startswith("/") and name[1:].isdigit():
            start = int(name[1:])
            name = names[start:names.index(b"/\n", start)].decode()
        out.append((name.rstrip("/"), hashlib.sha256(body).hexdigest()))
    return out

a, b = members(sys.argv[1]), members(sys.argv[2])
print(f"{sys.argv[1]}: {len(a)} members; {sys.argv[2]}: {len(b)} members")
if [n for n, _ in a] != [n for n, _ in b]:
    print("the member lists differ")
    sys.exit(1)
differ = [n for (n, x), (_, y) in zip(a, b) if x != y]
print(f"{len(a) - len(differ)} members the same, {len(differ)} differ" + (": " + " ".join(differ[:20]) if differ else ""))
sys.exit(1 if differ else 0)
PY
    exit
fi

[ $# -ge 2 ] || { echo "usage: determinism.sh <llvm bin dir> <work dir> [<runs>]" >&2; exit 2; }
BIN=$(cd "$1" && pwd)
WORK=$2
N=${3:-10}
W=${FILC_TEST_SOURCES:?set FILC_TEST_SOURCES to the folder of the test sources (see the header)}
OV=${OSS_VERIFY:?set OSS_VERIFY to a checkout of https://github.com/theorem-labs/oss-verify}
REPO=$(cd "$(dirname "$0")/.." && pwd)
DRV=$OV/infra/base-builder/driver
[ ! -e "$WORK" ] || [ -z "$(ls -A "$WORK")" ] || { echo "determinism.sh: $WORK is not empty" >&2; exit 2; }
mkdir -p "$WORK/gen"
WORK=$(cd "$WORK" && pwd)
PIZFIX=$(cd "$BIN/../.." && pwd)/pizfix

echo "clang: $("$BIN/clang" --version | head -1)"
echo "address randomization (/proc/sys/kernel/randomize_va_space): $(cat /proc/sys/kernel/randomize_va_space)"

T="--target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d"
NB="-fno-builtin-malloc -fno-builtin-calloc -fno-builtin-realloc -fno-builtin-reallocarray -fno-builtin-free -fno-builtin-aligned_alloc -fno-builtin-posix_memalign -fno-builtin-memalign -fno-builtin-valloc -fno-builtin-strdup -fno-builtin-strndup"
CF="$T -ffunction-sections -fdata-sections -fno-stack-protector $NB"
CXXF="-x c++ -stdlib=libc++ -std=c++17"

# libpcap's generated headers and a small config.h.
G=$WORK/gen
sed 's/@REENTRANT_PARSER@/%define api.pure/' "$W/proj/libpcap/grammar.y.in" > "$G/grammar.y"
(cd "$G" && bison -p pcap_ -o grammar.c -d grammar.y && \
    flex -P pcap_ --header-file=scanner.h --nounput -o scanner.c "$W/proj/libpcap/scanner.l")
printf '%s\n' '#define SIZEOF_TIME_T 8' '#define HAVE_STRING_H 1' '#define HAVE_STDINT_H 1' \
    '#define HAVE_INTTYPES_H 1' '#define HAVE_SNPRINTF 1' '#define HAVE_VSNPRINTF 1' '#define HAVE_STRLCPY 1' \
    '#define HAVE_STRLCAT 1' '#define HAVE_NETPACKET_PACKET_H 1' '#define HAVE_LINUX_NET_TSTAMP_H 1' \
    '#define HAVE_GETADDRINFO 1' '#define HAVE_FCNTL_H 1' '#define HAVE_UNISTD_H 1' '#define HAVE_LIMITS_H 1' \
    '#define HAVE_STDLIB_H 1' '#define HAVE_STRINGS_H 1' '#define HAVE_SYS_SOCKET_H 1' \
    '#define PACKAGE_VERSION "1.11.0"' > "$G/config.h"

# name, compiler, source, extra flags
files=(
    "bzlib|clang|$W/proj/bzip2/bzlib.c|-I$W/proj/bzip2"
    "cJSON|clang|$W/cjson/cJSON.c|"
    "cjson_read_fuzzer|clang|$W/cjson/fuzzing/cjson_read_fuzzer.c|-I$W/cjson"
    "pkcs7|clang|$W/proj/mbedtls/library/pkcs7.c|-I$W/proj/mbedtls/include -I$W/proj/mbedtls/library"
    "x509_crt|clang|$W/proj/mbedtls/library/x509_crt.c|-I$W/proj/mbedtls/include -I$W/proj/mbedtls/library"
    "gencode|clang|$W/proj/libpcap/gencode.c|-I$G -I$W/proj/libpcap"
    "cxx_smoke|clang++|$REPO/ossv-1383/cxx_smoke.cpp|$CXXF"
)

for entry in "${files[@]}"; do
    IFS='|' read -r name cc src extra <<< "$entry"
    if [ "$cc" = clang++ ] && { [ ! -x "$BIN/clang++" ] || [ ! -d "$BIN/../include/c++/v1" ] \
                                   || [ ! -f "$PIZFIX/lib/libc++.a" ]; }; then
        echo "$name: skipped (no clang++, no libc++ headers in $BIN/../include or no libc++.a in $PIZFIX/lib)"
        continue
    fi
    for opt in "-Os" "-Os -g"; do
        d=$WORK/obj/$name/${opt// /}
        mkdir -p "$d"
        pids=()
        for i in $(seq 1 "$N"); do
            # shellcheck disable=SC2086
            "$BIN/$cc" $CF $opt $extra -c -o "$d/$i.o" "$src" &
            pids+=($!)
        done
        for p in "${pids[@]}"; do wait "$p"; done
        (cd "$d" && sha256sum -- *.o) > "$d/sha256.txt"
        distinct=$(cut -d' ' -f1 "$d/sha256.txt" | sort -u | wc -l)
        echo "$name ($opt): $distinct distinct of $N; $(cut -d' ' -f1 "$d/sha256.txt" | sort | uniq -c | sort -rn | awk '{printf "%s x%s ", substr($2, 1, 12), $1}')"
        # Keep one object of each value.
        awk '{ if (seen[$1]++) print $2 }' "$d/sha256.txt" | while read -r o; do rm -f -- "${d:?}/$o"; done
    done
done

echo "== the cJSON fuzz target, compiled twice and linked twice"
for k in 1 2; do
    d=$WORK/link$k
    mkdir -p "$d"
    # shellcheck disable=SC2086
    {
        "$BIN/clang" $CF -Os -g -I"$DRV" -c -o "$d/cli.o" "$DRV/cli.c"
        "$BIN/clang" $CF -Os -g -I"$DRV" -c -o "$d/adapter.o" "$DRV/adapter.c"
        "$BIN/clang" $CF -Os -g -c -o "$d/cJSON.o" "$W/cjson/cJSON.c"
        "$BIN/clang" $CF -Os -g -I"$W/cjson" -c -o "$d/fuzzer.o" "$W/cjson/fuzzing/cjson_read_fuzzer.c"
        "$BIN/clang" $T -fuse-ld=lld -static -no-pie -Wl,--gc-sections -o "$d/fuzzer" \
            "$d/cli.o" "$d/adapter.o" "$d/cJSON.o" "$d/fuzzer.o"
    }
done
for f in cli.o adapter.o cJSON.o fuzzer.o fuzzer; do
    if cmp -s "$WORK/link1/$f" "$WORK/link2/$f"; then
        echo "$f: the same ($(sha256sum "$WORK/link1/$f" | cut -c1-16))"
    else
        echo "$f: DIFFERENT"
    fi
done
echo "determinism.sh: done"
