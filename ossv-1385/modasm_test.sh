#!/bin/bash
# OSSV-1385: how Fil-C's compiler pass handles module asm (top-level __asm__), with ossv-1385/modasm_cases.c:
#
#   ossv-1385/modasm_test.sh <root> <work dir> [<item>...]
#
# <root> holds llvm/bin/clang and the pizfix (build_riscv64.sh's $FILC_RV64_OUT, or a layer's opt/filc with an
# ld.lld added). <work dir> must not exist or be empty. The items (default: all of them):
#   errors   an unknown directive (case 101, .foo_directive; case 109, .section) stops the compile with an error
#            that names the directive and the source file: status 1, "error: Fil-C cannot compile the module asm
#            of <path>/modasm_cases.c: unknown directive ...", no crash report, no stack dump and no object file;
#            in C at -Os, in C++ at -O0 -g, and with cc1 in its own process (-fno-integrated-cc1). The
#            directives Fil-C knew before (case 4) still compile.
#   nocrash  every case, in C and in C++, either compiles or stops with that error: none crashes.
#   gdb      a .debug_gdb_scripts block (cases 1, 2, 3; case 1 also as C++ and at -O0 -g) compiles with no
#            message, and the object has the same sections and symbols as case 0's (no module asm): the block is
#            dropped. Case 1 links (lld, -static -no-pie) and runs under qemu. A block with anything else (cases
#            102 to 108, 110, 111) stops with the error that names it.
# Each case prints PASS or FAIL, and the script exits 1 if one fails. On a compiler without the fix, the cases of
# its item fail: that is the negative control.
set -euo pipefail

[ $# -ge 2 ] || { echo "usage: ossv-1385/modasm_test.sh <root> <work dir> [<item>...]" >&2; exit 2; }
root=$(cd "$1" && pwd)
work=$2
shift 2
items=${*:-errors nocrash gdb}
here=$(cd "$(dirname "$0")" && pwd)
src=$here/modasm_cases.c
clang=$root/llvm/bin/clang
qemu=${QEMU:-/usr/bin/qemu-riscv64-static}
nm=${NM:-llvm-nm}
[ -x "$clang" ] || { echo "modasm_test.sh: no $clang" >&2; exit 2; }
[ ! -e "$work" ] || [ -z "$(ls -A "$work")" ] || { echo "modasm_test.sh: $work is not empty" >&2; exit 2; }
mkdir -p "$work"
work=$(cd "$work" && pwd)
# A compiler that crashes writes its crash report (the preprocessed source and a script) to $TMPDIR.
mkdir -p "$work/tmp"
export TMPDIR=$work/tmp
target="--target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d"
echo "modasm_test.sh: $("$clang" --version | head -n 1)"

fails=0
verdict() {
    if [ "$1" = PASS ]; then echo "PASS $2"; else echo "FAIL $2"; fails=$((fails + 1)); fi
}
# compile <name> <case> <c|c++> [<flags>]: compiles to <work>/<name>.o, by default at -Os; sets status.
compile() {
    status=0
    # shellcheck disable=SC2086
    "$clang" $target ${4:--Os} -x "$3" -DCASE="$2" -c -o "$work/$1.o" "$src" > "$work/$1.out" 2> "$work/$1.err" ||
        status=$?
}
crashed() {
    grep -qE 'Stack dump|PLEASE submit|PLEASE ATTACH|UNREACHABLE|crash backtrace|Segmentation fault|Aborted|due to signal' \
        "$work/$1.err"
}
# expect_error <name> <case> <c|c++> <regex for what the error names> [<flags>]
expect_error() {
    compile "$1" "$2" "$3" "${5:-}"
    local ok=PASS
    [ "$status" = 1 ] || ok=FAIL
    grep -qE -- "^error: Fil-C cannot compile the module asm of [^ ]*modasm_cases\\.c: $4" "$work/$1.err" || ok=FAIL
    if crashed "$1" || [ -e "$work/$1.o" ] || [ -n "$(ls -A "$work/tmp")" ]; then ok=FAIL; fi
    verdict "$ok" "$1: case $2 ($3 ${5:--Os}) status $status, $(wc -l < "$work/$1.err") stderr lines: $(head -c 300 "$work/$1.err" | tr '\n' '|')"
}

# names <object>: its section names and its symbols (name and type), one per line.
names() {
    readelf -SW "$1" | sed -nE 's/^ *\[ *[0-9]+\] ([^ ]+) .*/section \1/p'
    "$nm" "$1" | awk '{print "symbol", $NF, $(NF-1)}'
}
# expect_dropped <name> <case> <c|c++> [<flags>]: compiles with no message, and has case 0's sections and symbols.
expect_dropped() {
    compile "$1" "$2" "$3" "${4:-}"
    local ok=PASS detail=""
    [ "$status" = 0 ] && [ ! -s "$work/$1.err" ] || ok=FAIL
    if [ -e "$work/$1.o" ]; then
        names "$work/$1.o" > "$work/$1.names"
        cmp -s "$work/$1.names" "$work/base-$3${4:+-O0}.names" || { ok=FAIL; detail="; sections or symbols differ from case 0"; }
        ! grep -q debug_gdb_scripts "$work/$1.names" || { ok=FAIL; detail="$detail; has .debug_gdb_scripts"; }
        detail="$detail; $(grep -c '^section' "$work/$1.names") sections, $(grep -c '^symbol' "$work/$1.names") symbols as in case 0"
    else
        ok=FAIL
    fi
    verdict "$ok" "$1: case $2 ($3 ${4:--Os}) status $status$detail; stderr: $(head -c 200 "$work/$1.err" | tr '\n' '|')"
}

item_errors() {
    expect_error error-unknown 101 c 'unknown directive \.foo_directive \(in the line: \.foo_directive 1\)'
    expect_error error-unknown-cxx-O0 101 c++ 'unknown directive \.foo_directive' '-O0 -g'
    expect_error error-unknown-cc1 101 c 'unknown directive \.foo_directive' '-Os -fno-integrated-cc1'
    expect_error error-section 109 c 'unknown directive \.section'
    local ok=PASS
    compile known 4 c
    [ "$status" = 0 ] && [ ! -s "$work/known.err" ] || ok=FAIL
    local weak=""
    [ ! -e "$work/known.o" ] || weak=$("$nm" "$work/known.o" | grep -E ' [WV] [^ ]*modasm_weak$' || true)
    [ -n "$weak" ] || ok=FAIL
    verdict "$ok" "known: case 4 status $status, weak symbol: '$weak'; stderr: $(head -c 200 "$work/known.err" | tr '\n' '|')"
}

item_nocrash() {
    local c lang ok
    for c in 0 1 2 3 4 101 102 103 104 105 106 107 108 109 110 111; do
        for lang in c c++; do
            compile "nocrash-$c-$lang" "$c" "$lang"
            ok=PASS
            if crashed "nocrash-$c-$lang"; then ok=FAIL; fi
            if [ "$status" != 0 ] && ! grep -q '^error: Fil-C cannot compile the module asm of' "$work/nocrash-$c-$lang.err"; then
                ok=FAIL
            fi
            verdict "$ok" "nocrash-$c-$lang: status $status; $(head -c 160 "$work/nocrash-$c-$lang.err" | tr '\n' '|')"
        done
    done
    [ -z "$(ls -A "$work/tmp")" ] || verdict FAIL "nocrash: crash reports in $work/tmp"
}

item_gdb() {
    local base
    for base in "base-c 0 c" "base-c++ 0 c++" "base-c++-O0 0 c++ -O0 -g"; do
        # shellcheck disable=SC2086
        set -- $base
        compile "$1" "$2" "$3" "${*:4}"
        [ "$status" = 0 ] || { verdict FAIL "$1: case 0 does not compile"; return; }
        names "$work/$1.o" > "$work/$1.names"
    done
    expect_dropped gdb-boost 1 c
    expect_dropped gdb-boost-cxx 1 c++
    expect_dropped gdb-boost-cxx-O0 1 c++ '-O0 -g'
    expect_dropped gdb-bare 2 c
    expect_dropped gdb-at-progbits 3 c
    expect_error gdb-text 102 c 'Fil-C accepts \.pushsection only of \.debug_gdb_scripts, not \.text'
    expect_error gdb-alloc 103 c 'section flags "aMS" of \.debug_gdb_scripts'
    expect_error gdb-label 104 c 'unexpected token in \.debug_gdb_scripts: x'
    expect_error gdb-insn 105 c 'unexpected token in \.debug_gdb_scripts: addi'
    expect_error gdb-no-popsection 106 c '\.pushsection of \.debug_gdb_scripts with no \.popsection \(at the end of the module asm\)'
    expect_error gdb-incbin 107 c 'directive \.incbin in \.debug_gdb_scripts'
    expect_error gdb-nobits 108 c 'section type @nobits of \.debug_gdb_scripts'
    expect_error gdb-open-string 110 c 'cannot parse: "abc \(in the line: \.ascii "abc\)'
    expect_error gdb-byte-256 111 c '\.byte 256: not a byte'
    local status=0 run=""
    # shellcheck disable=SC2086
    "$clang" $target -Os -DCASE=1 -fuse-ld=lld -static -no-pie -o "$work/gdb-boost" "$src" \
        2> "$work/gdb-boost-link.err" || status=$?
    [ "$status" != 0 ] || run=$(cd "$work" && "$qemu" ./gdb-boost 2>&1) || status=$?
    if [ "$status" = 0 ] && [ "$run" = "case 1 4" ] && ! readelf -SW "$work/gdb-boost" | grep -q debug_gdb_scripts; then
        verdict PASS "gdb-boost-run: links, prints '$run', no .debug_gdb_scripts section"
    else
        verdict FAIL "gdb-boost-run: status $status, output '$run'; $(head -c 200 "$work/gdb-boost-link.err" | tr '\n' '|')"
    fi
}

for item in $items; do
    case $item in
        errors) item_errors ;;
        nocrash) item_nocrash ;;
        gdb) item_gdb ;;
        *) echo "modasm_test.sh: no item $item" >&2; exit 2 ;;
    esac
done
echo "modasm_test.sh: $fails case(s) failed"
[ "$fails" = 0 ]
