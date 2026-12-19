#!/bin/bash
# OSSV-1385: build the toolchain layer of OSS Verify from this checkout, as each of the two build jobs of
# .github/workflows/ossv-toolchain-layer.yaml does:
#
#   ossv/ci-build-layer.sh <work dir>
#
# <work dir> is an absolute path that does not exist yet. The script:
#   1. fails unless the checkout has no change to a tracked file (FILC_LAYER_ALLOW_DIRTY=1 allows it, as in
#      ossv/make-toolchain-layer.sh), unless the host has each tool that build_riscv64.sh runs, and unless the disk of
#      <work dir> has FILC_LAYER_MIN_FREE_GB free (default 4: the build takes 1.6 GB, and the layer up to 0.5 GB);
#   2. writes <work dir>/host.txt: the runner image (ImageOS and ImageVersion, set on a GitHub runner) and the version
#      of each host tool and package that the layer's bytes depend on;
#   3. runs build_riscv64.sh with FILC_OSSV=1, FILC_LLVM_STATIC=1, FILC_LLVM_TOOLS=clang (the layer holds no lld),
#      FILC_LLVM_LINKER=bfd (gold cannot link clang statically against Ubuntu 24.04's libc.a) and
#      FILC_RV64_OUT=<work dir>/out: first the step clang, then compiler_rt os_include yolomusl yolounwind runtime
#      usermusl cxx;
#   4. runs ossv/make-toolchain-layer.sh (FILC_LAYER_NM=riscv64-linux-gnu-nm) into <work dir>/filc-layer.tar.gz,
#      which fails unless clang-20 was built at a commit with the same sources as HEAD and libpizlo.a and libc.a are
#      FILC_OSSV builds; it writes the layer's SHA-256 into
#      <work dir>/filc-layer.tar.gz.sha256 (sha256sum's format, with the file's name alone).
# It prints the time of each part (real, user and sys seconds) and the free disk before and after.
# build_riscv64.sh runs make with -j <the number of CPUs> (FILC_JOBS overrides it).
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: ossv/ci-build-layer.sh <work dir>" >&2; exit 2; }
work=$1
case $work in /*) ;; *) echo "ci-build-layer.sh: <work dir> must be absolute, not '$work'" >&2; exit 2 ;; esac
[ ! -e "$work" ] || { echo "ci-build-layer.sh: $work exists already" >&2; exit 2; }

fail() { echo "ci-build-layer.sh: $*" >&2; exit 1; }

src=$(cd "$(dirname "$0")/.." && pwd)
commit=$(git -C "$src" rev-parse HEAD)
if [ -n "$(git -C "$src" status --porcelain --untracked-files=no)" ] && [ "${FILC_LAYER_ALLOW_DIRTY:-0}" != 1 ]; then
    fail "$src has changes to tracked files"
fi

missing=
for tool in cmake make python3 cc c++ clang clang++ ruby git readelf tar gzip sha256sum ld.bfd \
            riscv64-linux-gnu-ar riscv64-linux-gnu-ranlib riscv64-linux-gnu-nm; do
    command -v "$tool" > /dev/null || missing="$missing $tool"
done
[ -d /usr/riscv64-linux-gnu/include/asm ] || missing="$missing /usr/riscv64-linux-gnu/include/asm"
[ -z "$missing" ] || fail "the host lacks:$missing"
# compiler-rt's step compiles for riscv64-linux-gnu with the host clang, which finds the riscv64 C library headers
# through a riscv64 cross libgcc (/usr/lib/gcc-cross/riscv64-linux-gnu/<version>).
echo '#include <stdint.h>' | clang --target=riscv64-linux-gnu -march=rv64g -mabi=lp64d -E -x c - > /dev/null ||
    fail "the host clang finds no riscv64 C library headers (Ubuntu: libc6-dev-riscv64-cross and" \
        "libgcc-<version>-dev-riscv64-cross)"

mkdir -p "$work"
min_free=${FILC_LAYER_MIN_FREE_GB:-4}
free=$(df -BG --output=avail "$work" | tail -n 1 | tr -dc 0-9)
echo "ci-build-layer.sh: commit $commit, ${free}G free on the disk of $work, $(nproc) CPUs"
[ "$free" -ge "$min_free" ] || fail "${free}G free on the disk of $work, less than ${min_free}G"

# The versions that the layer's bytes depend on: the compilers and binutils that build clang, compiler-rt, the yolo
# musl and the runtime, the headers that they read (the pizfix copies the kernel's), and tar and gzip.
first() { "$@" 2>&1 | head -n 1; }
{
    echo "runner image: ${ImageOS:-none} ${ImageVersion:-}"
    echo "kernel: $(uname -srm)"
    echo "cc: $(first cc --version)"
    echo "c++: $(first c++ --version)"
    echo "clang: $(first clang --version)"
    echo "cmake: $(first cmake --version)"
    echo "make: $(first make --version)"
    echo "ld.bfd: $(first ld.bfd --version)"
    echo "riscv64-linux-gnu-ar: $(first riscv64-linux-gnu-ar --version)"
    echo "ruby: $(first ruby --version)"
    echo "tar: $(first tar --version)"
    echo "gzip: $(first gzip --version)"
    if command -v dpkg-query > /dev/null; then
        dpkg-query -W -f 'package: ${Package} ${Version}\n' libc6-dev binutils binutils-riscv64-linux-gnu \
            linux-libc-dev-riscv64-cross libc6-dev-riscv64-cross 'libgcc-*-dev-riscv64-cross' 2>&1 || true
    fi
} > "$work/host.txt"
cat "$work/host.txt"

TIMEFORMAT='%R s real, %U s user, %S s sys'
export FILC_OSSV=1 FILC_LLVM_STATIC=1 FILC_LLVM_TOOLS=clang FILC_LLVM_LINKER=bfd FILC_RV64_OUT=$work/out
echo "ci-build-layer.sh: build_riscv64.sh clang"
time "$src/build_riscv64.sh" clang
echo "ci-build-layer.sh: build_riscv64.sh compiler_rt os_include yolomusl yolounwind runtime usermusl cxx"
time "$src/build_riscv64.sh" compiler_rt os_include yolomusl yolounwind runtime usermusl cxx
echo "ci-build-layer.sh: make-toolchain-layer.sh"
time FILC_LAYER_NM=riscv64-linux-gnu-nm \
    "$src/ossv/make-toolchain-layer.sh" "$work/out/llvm" "$work/out/pizfix" "$work/filc-layer.tar.gz"
(cd "$work" && sha256sum filc-layer.tar.gz > filc-layer.tar.gz.sha256)

echo "ci-build-layer.sh: $(cat "$work/filc-layer.tar.gz.sha256")"
echo "ci-build-layer.sh: disk used: $(du -sh "$work/out" | cut -f1) in $work/out, $(du -sh "$src" | cut -f1) in $src;" \
    "$(df -BG --output=avail "$work" | tail -n 1 | tr -dc 0-9)G free"
