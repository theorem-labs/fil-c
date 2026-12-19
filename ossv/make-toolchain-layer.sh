#!/bin/bash
# OSSV-1385: lay out the riscv64 Fil-C toolchain as /opt/filc and write it as a deterministic tar.gz, the layer
# that OSS Verify's Fil-C toolchain image adds to its C/C++ toolchain image.
#
#   ossv/make-toolchain-layer.sh <llvm dir> <pizfix dir> <out.tar.gz>
#
# <llvm dir>    the LLVM build of build_riscv64.sh (its $FILC_RV64_OUT/llvm): bin/clang-20, linked statically
#               (FILC_LLVM_STATIC=1, the default), lib/clang/20 (the resource directory), the libc++ headers of the
#               cxx step (include/c++/v1 and include/riscv64-unknown-linux-musl/c++/v1) and, with
#               FILC_LAYER_LLD=1, bin/lld.
# <pizfix dir>  the riscv64 pizfix of build_riscv64.sh ($FILC_RV64_OUT/pizfix), with the cxx step's libc++.a and
#               libc++abi.a; for OSS Verify, built with FILC_OSSV=1.
#
# The tar holds opt/filc and everything below it, and nothing else:
#   opt/filc/llvm/bin/clang-20       the Fil-C clang; clang and clang++ are symbolic links to it (clang finds the
#                                    pizfix at <its directory>/../../pizfix through /proc/self/exe)
#   opt/filc/llvm/bin/lld, ld.lld    only with FILC_LAYER_LLD=1; without it, clang -fuse-ld=lld runs the image's
#                                    ld.lld from PATH
#   opt/filc/llvm/lib/clang/20/      the resource directory
#   opt/filc/llvm/include/           the libc++ headers, where clang++ looks for them (<its directory>/../include)
#   opt/filc/pizfix/                 the pizfix; the links of pizfix/os-include to the host's kernel headers are
#                                    replaced by copies of those headers
#   opt/filc/filc.cfg                the riscv64 flags: /opt/filc/llvm/bin/clang --config=/opt/filc/filc.cfg ...
#   opt/filc/LLVM-LICENSE.txt        the license texts, named as upstream Fil-C names them (README.md, "License"),
#   opt/filc/PAS-LICENSE.txt         each from the commit packed (HEAD): LLVM-LICENSE.txt (clang, LLVM, libc++,
#   opt/filc/MUSL-LICENSE.txt        libc++abi, libunwind, compiler-rt), libpas/LICENSE.txt as PAS-LICENSE.txt (the
#                                    runtime), and projects/yolomusl/COPYRIGHT as MUSL-LICENSE.txt (musl); the script
#                                    fails unless projects/usermusl/COPYRIGHT is the same text
#   opt/filc/SOURCE                  the repository, the commit of the checkout this script is in, the commit that
#                                    clang was built at, and the SHA-256 of every other file; check with
#                                    sed '1,/^$/d' /opt/filc/SOURCE | (cd /opt/filc && sha256sum -c --quiet)
#
# The tar is the same bytes from the same files: names sorted, every mtime 0, owner and group 0 with no names,
# directories and executable files 0755, other files 0644, POSIX format with no atime or ctime and no PID in the
# extended header names, gzip -n (no name, no time). It needs GNU tar.
#
# The commit must have no change to a tracked file (FILC_LAYER_ALLOW_DIRTY=1 allows it, and SOURCE says so).
# FILC_LAYER_REPOSITORY names the repository (default https://github.com/theorem-labs/fil-c).
#
# The script packs what earlier builds made, and fails unless they come from this checkout's sources:
#   - clang-20 records the commit it was built at (clang --version). That commit must be an ancestor of HEAD, and
#     the folders that make clang ($clang_sources below) must be the same at that commit, at HEAD and in the
#     working tree. (The record does not say whether that build's tree had changes.)
#   - libpizlo.a and libc.a must be OSS Verify builds (FILC_OSSV=1): they define filc_ossv_build and
#     pizlonated___filc_ossv_build, and libpizlo.a refers to no getenv or secure_getenv.
# and fails if a version that goes into the binaries names a repository (as "(Fil-C 0.687 https://... <commit>)"):
# clang-20's and lld's, and the clang versions that the pizfix's objects carry (.comment, DWARF producer), which a
# link copies into every binary. build_riscv64.sh's clang names the commit only; build the pizfix with it.
# FILC_LAYER_NM names the nm that reads the riscv64 archives (default: llvm-nm, else riscv64-linux-gnu-nm).
set -euo pipefail

[ $# -eq 3 ] || { echo "usage: make-toolchain-layer.sh <llvm dir> <pizfix dir> <out.tar.gz>" >&2; exit 2; }
llvm=$(cd "$1" && pwd)
pizfix=$(cd "$2" && pwd)
out=$3
repository=${FILC_LAYER_REPOSITORY:-https://github.com/theorem-labs/fil-c}
with_lld=${FILC_LAYER_LLD:-0}
case $with_lld in 0|1) ;; *) echo "FILC_LAYER_LLD must be 0 or 1" >&2; exit 2 ;; esac

fail() { echo "make-toolchain-layer.sh: $*" >&2; exit 1; }

grep -q 'GNU tar' <<< "$(tar --version 2>/dev/null || true)" || fail "GNU tar is needed (--sort, --mtime, --pax-option)"
[ -f "$llvm/bin/clang-20" ] || fail "$llvm/bin/clang-20 is missing"
[ -d "$llvm/lib/clang/20/include" ] || fail "$llvm/lib/clang/20/include is missing"
[ -f "$pizfix/lib/libpizlo.a" ] || fail "$pizfix/lib/libpizlo.a is missing"
triple=riscv64-unknown-linux-musl
for f in "$pizfix/lib/libc++.a" "$pizfix/lib/libc++abi.a" "$llvm/include/c++/v1/vector" \
         "$llvm/include/$triple/c++/v1/__config_site"; do
    [ -f "$f" ] || fail "$f is missing (run the cxx step of build_riscv64.sh)"
done
# The image is Alpine (musl): clang must need no program interpreter and no shared library.
readelf=${READELF:-readelf}
"$readelf" -lW "$llvm/bin/clang-20" >/dev/null || fail "$readelf cannot read $llvm/bin/clang-20"
if grep -q 'INTERP' <<< "$("$readelf" -lW "$llvm/bin/clang-20")"; then
    fail "$llvm/bin/clang-20 is linked dynamically (build it with FILC_LLVM_STATIC=1)"
fi
if [ "$with_lld" = 1 ]; then
    [ -f "$llvm/bin/lld" ] || fail "$llvm/bin/lld is missing"
    if grep -q 'INTERP' <<< "$("$readelf" -lW "$llvm/bin/lld")"; then
        fail "$llvm/bin/lld is linked dynamically (build it with FILC_LLVM_STATIC=1)"
    fi
fi

src=$(cd "$(dirname "$0")/.." && pwd)
commit=$(git -C "$src" rev-parse HEAD)
if [ -n "$(git -C "$src" status --porcelain --untracked-files=no)" ]; then
    [ "${FILC_LAYER_ALLOW_DIRTY:-0}" = 1 ] || fail "$src has changes to tracked files; commit them first"
    commit="$commit, with changes to tracked files"
fi

# The license texts that go with the binaries: <name in the layer>:<path at HEAD>.
licenses="LLVM-LICENSE.txt:LLVM-LICENSE.txt PAS-LICENSE.txt:libpas/LICENSE.txt"
licenses="$licenses MUSL-LICENSE.txt:projects/yolomusl/COPYRIGHT"
for license in $licenses; do
    git -C "$src" rev-parse --quiet --verify "HEAD:${license#*:}" > /dev/null || fail "HEAD has no ${license#*:}"
done
[ "$(git -C "$src" rev-parse --quiet --verify HEAD:projects/usermusl/COPYRIGHT || true)" = \
  "$(git -C "$src" rev-parse HEAD:projects/yolomusl/COPYRIGHT)" ] \
    || fail "projects/usermusl/COPYRIGHT is not the same text as projects/yolomusl/COPYRIGHT, so MUSL-LICENSE.txt" \
        "would not cover both musl copies"

# clang's sources: what build_riscv64.sh's clang step builds (LLVM with clang and lld) and reads.
clang_sources="llvm clang lld cmake third-party libunwind build_riscv64.sh"
version=$("$llvm/bin/clang-20" --version) || fail "$llvm/bin/clang-20 --version failed"
clang_commit=$(head -n 1 <<< "$version" | sed -nE 's/.* ([0-9a-f]{40})\)$/\1/p')
[ -n "$clang_commit" ] || fail "$llvm/bin/clang-20 records no commit: $(head -n 1 <<< "$version")"
git -C "$src" merge-base --is-ancestor "$clang_commit" HEAD 2>/dev/null \
    || fail "clang-20 was built at $clang_commit, which is not an ancestor of HEAD ($(git -C "$src" rev-parse HEAD))"
# shellcheck disable=SC2086
git -C "$src" diff --quiet "$clang_commit" HEAD -- $clang_sources \
    || fail "clang's sources ($clang_sources) changed since $clang_commit, where clang-20 was built: rebuild it"
# shellcheck disable=SC2086
git -C "$src" diff --quiet HEAD -- $clang_sources \
    || fail "clang's sources ($clang_sources) have changes in the working tree"
case $(head -n 1 <<< "$version") in
    *://*) fail "clang-20's version names a repository, which every object would carry: $(head -n 1 <<< "$version")
(build it with build_riscv64.sh, which names the commit only)" ;;
esac
if [ "$with_lld" = 1 ]; then
    lld_version=$("$llvm/bin/lld" -flavor gnu --version) || fail "$llvm/bin/lld --version failed"
    case $lld_version in
        *://*) fail "lld's version names a repository, which every link would carry: $lld_version" ;;
    esac
fi

outdir=$(cd "$(dirname "$out")" && pwd)
out=$outdir/$(basename "$out")
stage=$(mktemp -d "$outdir/.filc-layer.XXXXXX")
trap 'rm -rf "${stage:?}"' EXIT
trap 'exit 1' INT TERM
root=$stage/opt/filc

nm=${FILC_LAYER_NM:-}
if [ -z "$nm" ]; then
    for tool in llvm-nm riscv64-linux-gnu-nm; do
        if command -v "$tool" > /dev/null; then nm=$tool; break; fi
    done
fi
[ -n "$nm" ] || fail "no llvm-nm and no riscv64-linux-gnu-nm (FILC_LAYER_NM names another)"
"$nm" "$pizfix/lib/libpizlo.a" > "$stage/libpizlo.nm" 2> /dev/null || fail "$nm cannot read $pizfix/lib/libpizlo.a"
"$nm" "$pizfix/lib/libc.a" > "$stage/libc.nm" 2> /dev/null || fail "$nm cannot read $pizfix/lib/libc.a"
grep -qE ' [A-TV-Z] filc_ossv_build$' "$stage/libpizlo.nm" \
    || fail "$pizfix/lib/libpizlo.a is not the OSS Verify runtime (no filc_ossv_build): build it with FILC_OSSV=1"
grep -qE ' [A-TV-Z] pizlonated___filc_ossv_build$' "$stage/libc.nm" \
    || fail "$pizfix/lib/libc.a is not OSS Verify's usermusl (no __filc_ossv_build): build it with FILC_OSSV=1"
named=$(grep -rlaE 'Fil-C [0-9.]+ [a-z][a-z0-9+.-]*://' "$pizfix" || true)
[ -z "$named" ] || fail "the pizfix was built by a clang whose version names a repository, which a link would copy: \
$(tr '\n' ' ' <<< "$named")(build it again with this clang)"
if grep -qE ' (getenv|secure_getenv)$' "$stage/libpizlo.nm"; then
    fail "$pizfix/lib/libpizlo.a refers to getenv or secure_getenv: $(grep -E ' (getenv|secure_getenv)$' \
        "$stage/libpizlo.nm" | sort -u | tr -s ' ' | tr '\n' ';')"
fi

mkdir -p "$root/llvm/bin" "$root/llvm/lib/clang"
cp "${llvm:?}/bin/clang-20" "${root:?}/llvm/bin/clang-20"
ln -s clang-20 "$root/llvm/bin/clang"
ln -s clang-20 "$root/llvm/bin/clang++"
if [ "$with_lld" = 1 ]; then
    cp "${llvm:?}/bin/lld" "${root:?}/llvm/bin/lld"
    ln -s lld "$root/llvm/bin/ld.lld"
fi
cp -RL "${llvm:?}/lib/clang/20" "${root:?}/llvm/lib/clang/20"
cp -RL "${pizfix:?}" "${root:?}/pizfix"
mkdir -p "$root/llvm/include/$triple"
cp -RL "${llvm:?}/include/c++" "${root:?}/llvm/include/c++"
cp -RL "${llvm:?}/include/$triple/c++" "${root:?}/llvm/include/$triple/c++"
[ -z "$(find "$root/pizfix" "$root/llvm/lib" "$root/llvm/include" -type l)" ] \
    || fail "a symbolic link is left in the pizfix, lib or include"

cat > "$root/filc.cfg" <<'CFG'
# The riscv64 Fil-C toolchain of OSS Verify (RV64G, lp64d, musl, static, at a fixed address).
#   /opt/filc/llvm/bin/clang --config=/opt/filc/filc.cfg prog.c -o prog
--target=riscv64-unknown-linux-musl
-march=rv64g -mabi=lp64d -ffunction-sections -fdata-sections
-fuse-ld=lld
-static -no-pie
-Wl,--gc-sections
CFG

for license in $licenses; do
    git -C "$src" cat-file blob "HEAD:${license#*:}" > "$root/${license%%:*}" || fail "cannot read HEAD:${license#*:}"
done

find "$root" -type d -exec chmod 0755 {} +
find "$root" -type f -perm -u+x -exec chmod 0755 {} +
find "$root" -type f ! -perm -u+x -exec chmod 0644 {} +

{
    echo "The riscv64 Fil-C toolchain of OSS Verify, made by ossv/make-toolchain-layer.sh."
    echo "repository: $repository"
    echo "commit: $commit"
    echo "clang commit: $clang_commit"
    (cd "$root" && find . -type l | LC_ALL=C sort | while read -r l; do
        echo "link: ${l#./} -> $(readlink "$l")"
    done)
    echo "The SHA-256 of each other file, its path from /opt/filc after the empty line:"
    echo
    (cd "$root" && find . -type f | LC_ALL=C sort | sed 's|^\./||' | while read -r f; do sha256sum "$f"; done)
} > "$stage/SOURCE"
mv "${stage:?}/SOURCE" "${root:?}/SOURCE"
chmod 0644 "$root/SOURCE"

tar --create --format=posix \
    --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
    --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
    --no-acls --no-selinux --no-xattrs \
    -C "$stage" opt/filc | gzip -n -9 > "$out.tmp"
mv "${out:?}.tmp" "${out:?}"
echo "make-toolchain-layer.sh: $out ($(wc -c < "$out") bytes, sha256 $(sha256sum "$out" | cut -d' ' -f1)), commit $commit," \
    "clang commit $clang_commit"
