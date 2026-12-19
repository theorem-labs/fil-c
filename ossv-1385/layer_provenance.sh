#!/bin/bash
# OSSV-1385, review item 5: ossv/make-toolchain-layer.sh packs only a clang built from this checkout's sources and
# OSS Verify builds of libpizlo.a and libc.a.
#
#   ossv-1385/layer_provenance.sh <llvm dir> <pizfix dir> <stock pizfix dir> <work dir> [<stale llvm dir>]
#
# <llvm dir> and <pizfix dir> are a FILC_OSSV=1 build of this checkout's HEAD (build_riscv64.sh's $FILC_RV64_OUT/llvm
# and pizfix). <stock pizfix dir> is any whole pizfix (with libc++.a and libc++abi.a) whose libpizlo.a and libc.a lack
# the OSS Verify markers: one that build_riscv64.sh built without FILC_OSSV=1, or a FILC_OSSV=1 one built before the
# markers came in. <stale llvm dir>, if given, holds a static clang-20 built before a
# change to clang's sources (any older build of build_riscv64.sh's clang step). <work dir> must not exist or be
# empty, on a disk with 0.2 GB free (a layer, removed at the end). Cases:
#   good          <llvm dir> and <pizfix dir>: status 0; SOURCE names the commit that clang-20 records
#   stock         <stock pizfix dir>: refused, no filc_ossv_build in libpizlo.a
#   stock-libc    <pizfix dir> with the stock libc.a: refused, no pizlonated___filc_ossv_build in libc.a
#   getenv        <pizfix dir> whose libpizlo.a also holds a small riscv64 object that calls secure_getenv (built
#                 with the host's clang, $CLANG or clang): refused, secure_getenv
#   not-ancestor  a stand-in clang-20 (a static program, built with $CC or cc) whose version line names the
#                 commit ffff...f: refused, not an ancestor of HEAD
#   stale         <stale llvm dir>: refused, clang's sources changed since its commit
#   repository    a stand-in clang-20 whose version line names HEAD and a repository (https://example.invalid/...):
#                 refused, the version names a repository
#   repository-lib <pizfix dir> whose libpizlo.a also holds an object with the version string of such a clang:
#                 refused, the pizfix was built by a clang whose version names a repository
# A pizfix that clang names a repository in (any built before build_riscv64.sh named the commit only) fails good.
# It prints PASS or FAIL for each and exits 1 if one fails.
set -euo pipefail

[ $# -eq 4 ] || [ $# -eq 5 ] || {
    echo "usage: ossv-1385/layer_provenance.sh <llvm dir> <pizfix dir> <stock pizfix dir> <work dir> [<stale llvm dir>]" >&2
    exit 2
}
llvm=$(cd "$1" && pwd)
pizfix=$(cd "$2" && pwd)
stock=$(cd "$3" && pwd)
work=$4
stale=${5:+$(cd "$5" && pwd)}
here=$(cd "$(dirname "$0")" && pwd)
make_layer=$here/../ossv/make-toolchain-layer.sh
[ ! -e "$work" ] || [ -z "$(ls -A "$work")" ] || { echo "layer_provenance.sh: $work is not empty" >&2; exit 2; }
mkdir -p "$work"
work=$(cd "$work" && pwd)
ar=${AR:-riscv64-linux-gnu-ar}

fails=0
# expect <case> <status> <stderr regex> <llvm dir> <pizfix dir>
expect() {
    local name=$1 want_status=$2 want_err=$3 status=0 verdict=PASS
    "$make_layer" "$4" "$5" "$work/$name.tar.gz" > "$work/$name.out" 2> "$work/$name.err" || status=$?
    if [ "$status" != "$want_status" ] || ! grep -qE -- "$want_err" "$work/$name.err" "$work/$name.out"; then
        verdict=FAIL
        fails=$((fails + 1))
    fi
    echo "$verdict $name: status $status (want $want_status): $(tail -c 300 "$work/$name.err" | tr '\n' '|')"
    # A layer that a refusal case made by mistake is not kept.
    if [ "$want_status" != 0 ]; then rm -f -- "$work/$name.tar.gz"; fi
}

recorded=$("$llvm/bin/clang-20" --version | head -n 1 | sed -nE 's/.* ([0-9a-f]{40})\)$/\1/p')
echo "layer_provenance.sh: clang-20 records ${recorded:-no commit}; HEAD is $(git -C "$here/.." rev-parse HEAD)"

expect good 0 "clang commit $recorded" "$llvm" "$pizfix"
if [ -f "$work/good.tar.gz" ]; then
    source_line=$(tar -xzOf "$work/good.tar.gz" opt/filc/SOURCE | grep '^clang commit: ' || true)
    if [ "$source_line" = "clang commit: $recorded" ]; then
        echo "PASS good-source: SOURCE has '$source_line'"
    else
        echo "FAIL good-source: SOURCE has '$source_line'"
        fails=$((fails + 1))
    fi
    rm -f -- "$work/good.tar.gz"
fi

expect stock 1 "libpizlo.a is not the OSS Verify runtime" "$llvm" "$stock"

# The same files as <pizfix dir> (hard links), but for libc.a, the stock one.
cp -al "$pizfix" "$work/pizfix-stock-libc"
rm -f -- "$work/pizfix-stock-libc/lib/libc.a"
cp "$stock/lib/libc.a" "$work/pizfix-stock-libc/lib/libc.a"
expect stock-libc 1 "libc.a is not OSS Verify's usermusl" "$llvm" "$work/pizfix-stock-libc"

# libpizlo.a of <pizfix dir> with a riscv64 object that calls secure_getenv added, as the stock runtime's
# filc_runtime.o does.
cp -al "$pizfix" "$work/pizfix-getenv"
rm -f -- "$work/pizfix-getenv/lib/libpizlo.a"
cp "$pizfix/lib/libpizlo.a" "$work/pizfix-getenv/lib/libpizlo.a"
printf '%s\n' 'char *secure_getenv(const char *);' 'char *read_setting(void) { return secure_getenv("FILC_X"); }' \
    > "$work/getenv_ref.c"
"${CLANG:-clang}" --target=riscv64-linux-gnu -march=rv64g -mabi=lp64d -O1 -c -o "$work/getenv_ref.o" \
    "$work/getenv_ref.c"
"$ar" q "$work/pizfix-getenv/lib/libpizlo.a" "$work/getenv_ref.o"
expect getenv 1 "libpizlo.a refers to getenv or secure_getenv" "$llvm" "$work/pizfix-getenv"

# stand_in <name> <version line>: <work>/llvm-<name>, whose clang-20 is a static program that prints that line,
# with <llvm dir>'s lib and include. (A copy of clang-20 cannot be patched: the compiler that built it stores parts of
# the version string as immediates in the code.)
stand_in() {
    mkdir -p "$work/llvm-$1/bin"
    ln -s "$llvm/lib" "$work/llvm-$1/lib"
    ln -s "$llvm/include" "$work/llvm-$1/include"
    printf '%s\n' '#include <stdio.h>' "int main(void) { puts(\"$2\"); return 0; }" > "$work/fake_clang_$1.c"
    "${CC:-cc}" -static -o "$work/llvm-$1/bin/clang-20" "$work/fake_clang_$1.c"
}
stand_in not-ancestor "clang version 20.1.8 (Fil-C 0.687 $(printf 'f%.0s' {1..40}))"
expect not-ancestor 1 "built at f{40}, which is not an ancestor of HEAD" "$work/llvm-not-ancestor" "$pizfix"

head_commit=$(git -C "$here/.." rev-parse HEAD)
stand_in repository "clang version 20.1.8 (Fil-C 0.687 https://example.invalid/fil-c.git $head_commit)"
expect repository 1 "clang-20's version names a repository" "$work/llvm-repository" "$pizfix"

# libpizlo.a of <pizfix dir> with an object that holds the version string of a clang that names a repository.
cp -al "$pizfix" "$work/pizfix-repository"
rm -f -- "$work/pizfix-repository/lib/libpizlo.a"
cp "$pizfix/lib/libpizlo.a" "$work/pizfix-repository/lib/libpizlo.a"
printf '%s\n' "const char named_version[] = \"clang version 20.1.8 (Fil-C 0.687 https://example.invalid/fil-c.git $head_commit)\";" \
    > "$work/named_version.c"
"${CLANG:-clang}" --target=riscv64-linux-gnu -march=rv64g -mabi=lp64d -O1 -c -o "$work/named_version.o" \
    "$work/named_version.c"
"$ar" q "$work/pizfix-repository/lib/libpizlo.a" "$work/named_version.o"
expect repository-lib 1 "the pizfix was built by a clang whose version names a repository" "$llvm" \
    "$work/pizfix-repository"

if [ -n "$stale" ]; then
    echo "layer_provenance.sh: the stale clang-20 records $("$stale/bin/clang-20" --version | head -n 1)"
    expect stale 1 "changed since [0-9a-f]{40}, where clang-20 was built" "$stale" "$pizfix"
fi

echo "layer_provenance.sh: $fails case(s) failed"
[ "$fails" = 0 ]
