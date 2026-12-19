#!/bin/sh
#
# Copyright (c) 2026 Filip Pizlo. All Rights Reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY FILIP PIZLO ``AS IS'' AND ANY
# EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
# PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL FILIP PIZLO OR
# CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
# EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
# PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
# PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
# OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
# (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
# OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

# Cross build of the Fil-C toolchain for riscv64-unknown-linux-musl (RV64G,
# lp64d), on an x86_64 Linux host. C only: no libc++/libc++abi.
#
# Usage: ./build_riscv64.sh [step...]
#   steps: clang compiler_rt os_include yolomusl yolounwind runtime usermusl
#   (default: all of them, in that order)
#
# Everything is written under $FILC_RV64_OUT (default: ./out-riscv64):
#   $OUT/llvm         the Fil-C clang build (X86 and RISCV backends)
#   $OUT/pizfix       the riscv64 pizfix tree; $OUT/llvm/bin/clang finds it
#                     by itself (it looks in <clang dir>/../../pizfix)
#   $OUT/<component>  the object directories of the other steps
#
# Compile a riscv64 Fil-C program with:
#   $OUT/llvm/bin/clang --target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d ...
# and link it static at a fixed address (ELF type EXEC) with L=$OUT/pizfix/lib:
#   $OUT/llvm/bin/ld.lld -static -o prog $L/crt1.o $L/crti.o $L/crtbegin.o \
#     -L$L $L/filc_crt.o <objects> -lc -lpizlo -lyolort -lyoloc -lyolom \
#     -lyolort -lyolounwind $L/crtend.o $L/crtn.o
#
# Host requirements: cmake, make, gcc/g++ (to build clang), clang (the host
# clang compiles the runtime, compiler-rt and the yolo musl for riscv64),
# riscv64-linux-gnu binutils, and the riscv64 kernel headers in
# /usr/riscv64-linux-gnu/include (Debian: linux-libc-dev-riscv64-cross).

set -e
set -x

FILC_SRC=$(cd "$(dirname "$0")" && pwd)
cd "$FILC_SRC"

# Tell libpas/common.sh which architecture we build for.
FILC_TARGET_ARCH=riscv64
export FILC_TARGET_ARCH
. libpas/common.sh

OUT=${FILC_RV64_OUT:-$FILC_SRC/out-riscv64}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
LLVMBUILD=$OUT/llvm
PIZFIX=$OUT/pizfix
JOBS=${FILC_JOBS:-$NCPU}

TRIPLE=riscv64-unknown-linux-musl
TFLAGS="--target=$TRIPLE -march=rv64g -mabi=lp64d"
HOSTCC=${HOST_CLANG:-clang}
CROSS_PREFIX=riscv64-linux-gnu-
CROSS_SYSINC=/usr/riscv64-linux-gnu/include

FILCC="$LLVMBUILD/bin/clang"

step_clang()
{
    mkdir -p "$LLVMBUILD"
    # lld links the riscv64 programs: clang 20 emits R_RISCV_SET_ULEB128 and
    # R_RISCV_SUB_ULEB128 in .debug_rnglists (DWARF 5 with -g), which GNU ld
    # 2.40 does not know (it crashes on them).
    # Fil-C's SROA.cpp prints the alloca in its verbose mode, which needs the
    # dump members that LLVM keeps only with assertions or LLVM_ENABLE_DUMP.
    cmake -S "$FILC_SRC/llvm" -B "$LLVMBUILD" -G "Unix Makefiles" \
        -DLLVM_ENABLE_PROJECTS="clang;lld" \
        -DCMAKE_BUILD_TYPE=Release \
        -DLLVM_ENABLE_ASSERTIONS=OFF \
        -DLLVM_ENABLE_DUMP=ON \
        -DLLVM_TARGETS_TO_BUILD="X86;RISCV" \
        -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF \
        -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_DOCS=OFF \
        -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF \
        -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF \
        -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF \
        -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF \
        -DLLVM_USE_LINKER=${FILC_LLVM_LINKER:-gold} \
        -DLLVM_STATIC_LINK_CXX_STDLIB=ON -DCMAKE_EXE_LINKER_FLAGS=-static-libgcc
    make -C "$LLVMBUILD" -j "$JOBS" clang lld
    (cd "$LLVMBUILD/bin" && ln -fs clang-20 filcc)
}

# compiler-rt's builtins and crtbegin/crtend, built with the host clang. Like
# the host build (build_compiler_rt.sh), it uses the -linux-gnu triple, so that
# the few builtins that include system headers find the riscv64 cross headers
# in /usr/riscv64-linux-gnu/include. atomic.c stays out
# (COMPILER_RT_EXCLUDE_ATOMIC_BUILTIN): the runtime does not use 16-byte
# atomic libcalls on riscv64 (see pas_utils.h).
step_compiler_rt()
{
    B=$OUT/compiler-rt
    rm -rf "$B"
    mkdir -p "$B" "$PIZFIX/lib"
    CRTFLAGS="-march=rv64g -mabi=lp64d"
    cmake -S "$FILC_SRC/compiler-rt" -B "$B" -G "Unix Makefiles" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCOMPILER_RT_BUILD_BUILTINS=ON \
        -DCOMPILER_RT_BUILD_CRT=ON \
        -DCOMPILER_RT_CRT_USE_EH_FRAME_REGISTRY=ON \
        -DCOMPILER_RT_BUILD_SANITIZERS=OFF \
        -DCOMPILER_RT_BUILD_XRAY=OFF \
        -DCOMPILER_RT_BUILD_MEMPROF=OFF \
        -DCOMPILER_RT_BUILD_CTX_PROFILE=OFF \
        -DCOMPILER_RT_BUILD_LIBFUZZER=OFF \
        -DCOMPILER_RT_BUILD_PROFILE=OFF \
        -DCOMPILER_RT_BUILD_ORC=OFF \
        -DCOMPILER_RT_BUILD_GWP_ASAN=OFF \
        -DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON \
        -DCMAKE_C_COMPILER="$(command -v $HOSTCC)" \
        -DCMAKE_CXX_COMPILER="$(command -v ${HOSTCC}++)" \
        -DCMAKE_ASM_COMPILER="$(command -v $HOSTCC)" \
        -DCMAKE_C_COMPILER_TARGET=riscv64-linux-gnu \
        -DCMAKE_CXX_COMPILER_TARGET=riscv64-linux-gnu \
        -DCMAKE_ASM_COMPILER_TARGET=riscv64-linux-gnu \
        -DCMAKE_C_FLAGS="$CRTFLAGS" \
        -DCMAKE_CXX_FLAGS="$CRTFLAGS" \
        -DCMAKE_ASM_FLAGS="$CRTFLAGS" \
        -DCMAKE_C_COMPILER_WORKS=ON \
        -DCMAKE_CXX_COMPILER_WORKS=ON \
        -DCMAKE_ASM_COMPILER_WORKS=ON \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
    make -C "$B" -j "$JOBS"
    cp -f "$B/lib/linux/libclang_rt.builtins-riscv64.a" "$PIZFIX/lib/libyolort.a"
    cp -f "$B/lib/linux/clang_rt.crtbegin-riscv64.o" "$PIZFIX/lib/crtbegin.o"
    cp -f "$B/lib/linux/clang_rt.crtend-riscv64.o" "$PIZFIX/lib/crtend.o"
}

# The kernel headers (linux, asm, asm-generic) of riscv64, from the cross
# toolchain's headers. build_os_include.sh does this for the host.
step_os_include()
{
    rm -rf "$PIZFIX/os-include"
    mkdir -p "$PIZFIX/os-include"
    for d in linux asm asm-generic
    do
        test -d "$CROSS_SYSINC/$d"
        ln -s "$CROSS_SYSINC/$d" "$PIZFIX/os-include/$d"
    done
}

# The yolo musl (the libc under the runtime), built with the host clang, out of
# tree. Static only. Mirrors build_yolomusl.sh.
step_yolomusl()
{
    B=$OUT/yolomusl
    rm -rf "$B" "$PIZFIX/yolo"
    mkdir -p "$B" "$PIZFIX/lib"
    (cd "$B" && \
        "$FILC_SRC/projects/yolomusl/configure" --target=riscv64 \
            --prefix="$PIZFIX/yolo" --syslibdir="$PIZFIX/yolo/lib" \
            --disable-shared \
            CC="$HOSTCC $TFLAGS" CROSS_COMPILE=$CROSS_PREFIX \
            LIBCC="$PIZFIX/lib/libyolort.a" && \
        $MAKE -j "$JOBS" && \
        $MAKE install)
    for f in libyoloc.a crt1.o crti.o crtn.o rcrt1.o Scrt1.o
    do
        mv -f "$PIZFIX/yolo/lib/$f" "$PIZFIX/lib/$f"
    done
    rm -f "$PIZFIX/lib/libyolom.a"
    ar cr "$PIZFIX/lib/libyolom.a"
    rm -rf "$PIZFIX/yolo-include"
    mv "$PIZFIX/yolo/include" "$PIZFIX/yolo-include"
    rm -rf "$PIZFIX/yolo"
}

# The stub unwinder. yolounwind/Makefile with FILCARCH=riscv64 does the same
# compile, but in the source tree.
step_yolounwind()
{
    B=$OUT/yolounwind
    mkdir -p "$B" "$PIZFIX/lib"
    $HOSTCC $TFLAGS -c -O2 -g -o "$B/yolounwind.o" "$FILC_SRC/yolounwind/yolounwind.c"
    rm -f "$PIZFIX/lib/libyolounwind.a"
    ar cr "$PIZFIX/lib/libyolounwind.a" "$B/yolounwind.o"
}

# The runtime: libpizlo.a, filc_crt.o and filc_mincrt.o. libpas/Makefile with
# FILCARCH=riscv64 compiles the pas sources with the host clang and filc/src
# with the Fil-C clang, both with $TFLAGS. Static only.
step_runtime()
{
    mkdir -p "$PIZFIX/include" "$PIZFIX/stdfil-include" "$PIZFIX/lib"
    $MAKE -C libpas -f Makefile-setup FILC_OUTPUT_ROOT="$PIZFIX"
    $MAKE -C libpas -f Makefile -j "$JOBS" FILCARCH=riscv64 \
        FILC_OUTPUT_ROOT="$PIZFIX" FILC_LIB_DIR="$PIZFIX/lib" \
        BUILDDIR="$OUT/libpas" FILC_CLANG="$FILCC" HOST_CLANG="$HOSTCC" \
        "$PIZFIX/lib/libpizlo.a" "$PIZFIX/lib/filc_crt.o" "$PIZFIX/lib/filc_mincrt.o"
}

# The program's musl (pizlonated), built with the Fil-C clang, out of tree.
# Static only. Mirrors build_usermusl.sh.
step_usermusl()
{
    B=$OUT/usermusl
    rm -rf "$B"
    mkdir -p "$B"
    (cd "$B" && \
        "$FILC_SRC/projects/usermusl/configure" --target=riscv64 \
            --prefix="$PIZFIX" --disable-shared \
            CC="$FILCC -yolo-assembler $TFLAGS" CROSS_COMPILE=$CROSS_PREFIX \
            LIBCC=-lyolort && \
        $MAKE -j "$JOBS" && \
        $MAKE install)
}

for s in ${*:-clang compiler_rt os_include yolomusl yolounwind runtime usermusl}
do
    step_$s
done

set +x
echo "build_riscv64.sh: done ($*)"
