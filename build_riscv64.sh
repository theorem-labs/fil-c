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
# lp64d), on an x86_64 Linux host, for C and C++ (static libc++ and
# libc++abi; no libunwind).
#
# Usage: ./build_riscv64.sh [step...]
#   steps: clang compiler_rt os_include yolomusl yolounwind runtime usermusl cxx
#   (default: all of them, in that order)
#
# Environment:
#   FILC_RV64_OUT    the output directory (below)
#   FILC_JOBS        make's -j (default: the number of CPUs)
#   FILC_LLVM_STATIC 1 (the default) links clang and lld statically, so that
#                    they run on any x86_64 Linux, the Alpine (musl) image of
#                    OSS Verify included; 0 links them against the host's
#                    shared libraries
#   FILC_LLVM_LINKER the linker of clang and lld (default: gold); with
#                    FILC_LLVM_STATIC=1 on Ubuntu 24.04, use bfd: gold
#                    fails on the .note.stapsdt sections of glibc 2.39's
#                    libc.a ("relocation refers to local symbol ... in a
#                    discarded section")
#   FILC_LLVM_TOOLS  the LLVM tools that the clang step builds: "clang lld"
#                    (the default) or "clang"; no other step needs lld, and
#                    the OSS Verify layer holds none (ossv/ci-build-layer.sh)
#   FILC_OSSV        1 builds the OSS Verify runtime (libpas/Makefile): the
#                    one-thread mode from the start, a quiet panic with exit
#                    status 42, no environment variable read, -Os with one
#                    section per function and data object; and the program's
#                    musl with -DFILC_OSSV=1: abort() ends the process by
#                    SIGABRT (status 134), as plain musl does. The mode holds
#                    before any constructor runs, those of libc++ included, so
#                    a program needs no one_thread_mode.o (ossv-1336)
#
# Everything is written under $FILC_RV64_OUT (default: ./out-riscv64):
#   $OUT/llvm         the Fil-C clang build (X86 and RISCV backends)
#   $OUT/pizfix       the riscv64 pizfix tree; $OUT/llvm/bin/clang finds it
#                     by itself (it looks in <clang dir>/../../pizfix)
#   $OUT/<component>  the object directories of the other steps
#
# Compile a riscv64 Fil-C program with:
#   $OUT/llvm/bin/clang --target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d ...
# (clang++ for C++) and link it static at a fixed address (ELF type EXEC, with
# crt1.o) with
#   $OUT/llvm/bin/clang <the same target flags> -fuse-ld=lld -static -no-pie ...
# (clang++ for C++; -static alone links a static PIE, with rcrt1.o). By hand,
# L=$OUT/pizfix/lib:
#   $OUT/llvm/bin/ld.lld -static -o prog $L/crt1.o $L/crti.o $L/crtbegin.o \
#     -L$L $L/filc_crt.o <objects> [-lc++ -lc++abi] -lc -lpizlo -lyolort \
#     -lyoloc -lyolom -lyolort -lyolounwind $L/crtend.o $L/crtn.o
# The cxx step puts the libc++ headers in $OUT/llvm/include, where clang++
# finds them by itself.
#
# Host requirements: cmake, make, python3, ruby, gcc/g++ (to build clang),
# clang (the host clang compiles the runtime, compiler-rt and the yolo musl
# for riscv64), riscv64-linux-gnu binutils, the riscv64 kernel and C library
# headers in /usr/riscv64-linux-gnu/include, and a riscv64 cross libgcc, by
# which the host clang finds those headers for compiler-rt (Debian, Ubuntu:
# linux-libc-dev-riscv64-cross, libc6-dev-riscv64-cross,
# libgcc-<version>-dev-riscv64-cross). The
# static link of clang and lld needs the static C and C++ libraries (Debian:
# libc6-dev, libstdc++-12-dev).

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

# FILC_OSSV=1 also changes the program's musl: abort() ends the process by
# SIGABRT (src/exit/abort.c).
case ${FILC_OSSV:-} in
    1) USERMUSL_CPPFLAGS=-DFILC_OSSV=1 ;;
    "") USERMUSL_CPPFLAGS= ;;
    *) echo "FILC_OSSV must be 1 or empty" >&2; exit 2 ;;
esac

case ${FILC_LLVM_STATIC:-1} in
    1) LLVM_STATIC=ON ;;
    0) LLVM_STATIC=OFF ;;
    *) echo "FILC_LLVM_STATIC must be 0 or 1" >&2; exit 2 ;;
esac

case ${FILC_LLVM_TOOLS:-clang lld} in
    "clang lld") LLVM_TOOLS="clang lld" ;;
    clang) LLVM_TOOLS=clang ;;
    *) echo "FILC_LLVM_TOOLS must be \"clang lld\" or \"clang\"" >&2; exit 2 ;;
esac

step_clang()
{
    mkdir -p "$LLVMBUILD"
    # lld links the riscv64 programs: clang 20 emits R_RISCV_SET_ULEB128 and
    # R_RISCV_SUB_ULEB128 in .debug_rnglists (DWARF 5 with -g), which GNU ld
    # 2.40 does not know (it crashes on them).
    # Fil-C's SROA.cpp prints the alloca in its verbose mode, which needs the
    # dump members that LLVM keeps only with assertions or LLVM_ENABLE_DUMP.
    # The version that clang writes into every object (.comment and the DWARF
    # producer) and that lld writes into every link names the commit only:
    # "(Fil-C 0.687 <commit>)". By itself LLVM also names the URL of the git
    # remote, a repository that a binary's readers may not be able to open; a
    # forced revision with no forced repository leaves the URL out, in clang,
    # lld and the other LLVM tools alike. make-toolchain-layer.sh reads the
    # commit. CMake keeps it from this configure, so run this step again after
    # a commit (make alone records the old one).
    vc_revision=$(git -C "$FILC_SRC" rev-parse HEAD 2>/dev/null || true)
    cmake -S "$FILC_SRC/llvm" -B "$LLVMBUILD" -G "Unix Makefiles" \
        -DLLVM_FORCE_VC_REVISION="$vc_revision" -DLLVM_FORCE_VC_REPOSITORY= \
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
        -DLLVM_STATIC_LINK_CXX_STDLIB=ON -DCMAKE_EXE_LINKER_FLAGS=-static-libgcc \
        -DLLVM_BUILD_STATIC=$LLVM_STATIC
    make -C "$LLVMBUILD" -j "$JOBS" $LLVM_TOOLS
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
        FILC_OSSV="${FILC_OSSV:-}" \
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
            CPPFLAGS="$USERMUSL_CPPFLAGS" LIBCC=-lyolort && \
        $MAKE -j "$JOBS" && \
        $MAKE install)
}

# libc++ and libc++abi, built with the Fil-C clang (they are pizlonated, as in
# build_cxx.sh). Static only. Mirrors build_cxx.sh and install-cxx-linux.sh,
# with these choices:
# - no libunwind (LIBCXXABI_USE_LLVM_UNWINDER=OFF): Fil-C unwinds by walking
#   its own frames (filc_runtime.c, filc/src/unwind.c);
# - threads ON in both libraries, so that std::mutex, <thread> and
#   __cxa_thread_atexit exist; a program in the one-thread mode stops when it
#   creates a thread;
# - the serial backend for the parallel algorithms, so that they never start
#   a thread;
# - libc++abi's objects also go into libc++.a (LIBCXX_ENABLE_STATIC_ABI_LIBRARY);
# - no hardening mode (Fil-C itself stops memory errors) and no LLVM
#   assertions; -Os with one section per function and per object;
# - the terminate handler prints the mangled name of an uncaught exception's
#   type (LIBCXXABI_NON_DEMANGLING_TERMINATE), so that no program links the
#   demangler only for that message: it is about 620 KB of riscv64 code.
# CMake's test compiles make static libraries: no riscv64 C++ program can be
# linked before this step. The headers go where the clang driver looks for
# them ($LLVMBUILD/include/c++/v1 and $LLVMBUILD/include/$TRIPLE/c++/v1), the
# archives to $PIZFIX/lib. The build folder is removed at the end.
step_cxx()
{
    B=$OUT/cxx
    test -x "$LLVMBUILD/bin/clang++"
    rm -rf "${B:?}"
    mkdir -p "$B" "$PIZFIX/lib"
    CXXRTFLAGS="-march=rv64g -mabi=lp64d -ffunction-sections -fdata-sections"
    cmake -S "$FILC_SRC/runtimes" -B "$B" -G "Unix Makefiles" \
        -DCMAKE_BUILD_TYPE=MinSizeRel \
        -DCMAKE_C_COMPILER="$FILCC" \
        -DCMAKE_CXX_COMPILER="$LLVMBUILD/bin/clang++" \
        -DCMAKE_ASM_COMPILER="$FILCC" \
        -DCMAKE_C_COMPILER_TARGET=$TRIPLE \
        -DCMAKE_CXX_COMPILER_TARGET=$TRIPLE \
        -DCMAKE_ASM_COMPILER_TARGET=$TRIPLE \
        -DCMAKE_C_FLAGS="$CXXRTFLAGS" \
        -DCMAKE_CXX_FLAGS="$CXXRTFLAGS" \
        -DCMAKE_ASM_FLAGS="$CXXRTFLAGS" \
        -DCMAKE_C_COMPILER_WORKS=ON \
        -DCMAKE_CXX_COMPILER_WORKS=ON \
        -DCMAKE_ASM_COMPILER_WORKS=ON \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
        -DCMAKE_AR="$(command -v ${CROSS_PREFIX}ar)" \
        -DCMAKE_RANLIB="$(command -v ${CROSS_PREFIX}ranlib)" \
        -DLLVM_ENABLE_RUNTIMES="libcxx;libcxxabi" \
        -DLLVM_DEFAULT_TARGET_TRIPLE=$TRIPLE \
        -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=ON \
        -DLLVM_ENABLE_ASSERTIONS=OFF \
        -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_DOCS=OFF \
        -DLIBCXX_HAS_MUSL_LIBC=ON \
        -DLIBCXX_HAS_PTHREAD_API=ON -DLIBCXXABI_HAS_PTHREAD_API=ON \
        -DLIBCXX_ENABLE_THREADS=ON -DLIBCXXABI_ENABLE_THREADS=ON \
        -DLIBCXX_ENABLE_EXCEPTIONS=ON -DLIBCXXABI_ENABLE_EXCEPTIONS=ON \
        -DLIBCXXABI_USE_LLVM_UNWINDER=OFF \
        -DLIBCXX_CXX_ABI=libcxxabi \
        -DLIBCXX_ENABLE_SHARED=OFF -DLIBCXXABI_ENABLE_SHARED=OFF \
        -DLIBCXX_ENABLE_STATIC=ON -DLIBCXXABI_ENABLE_STATIC=ON \
        -DLIBCXX_ENABLE_STATIC_ABI_LIBRARY=ON \
        -DLIBCXX_PSTL_BACKEND=serial \
        -DLIBCXX_HARDENING_MODE=none \
        -DLIBCXXABI_NON_DEMANGLING_TERMINATE=ON \
        -DLIBCXX_INSTALL_MODULES=OFF \
        -DLIBCXX_INCLUDE_TESTS=OFF -DLIBCXXABI_INCLUDE_TESTS=OFF \
        -DLIBCXX_INCLUDE_BENCHMARKS=OFF -DLIBCXX_INCLUDE_DOCS=OFF
    # Installed headers from an earlier run would shadow the ones being built
    # (libc++ uses #include_next), as build_cxx.sh says.
    rm -rf "$LLVMBUILD/include/c++" "$LLVMBUILD/include/$TRIPLE/c++"
    $MAKE -C "$B" -j "$JOBS"
    mkdir -p "$LLVMBUILD/include/$TRIPLE"
    cp -R "$B/include/c++" "$LLVMBUILD/include/c++"
    cp -R "$B/include/$TRIPLE/c++" "$LLVMBUILD/include/$TRIPLE/c++"
    for f in libc++.a libc++abi.a libc++experimental.a
    do
        cp -f "$B/lib/$TRIPLE/$f" "$PIZFIX/lib/$f"
    done
    rm -rf "${B:?}"
}

for s in ${*:-clang compiler_rt os_include yolomusl yolounwind runtime usermusl cxx}
do
    step_$s
done

set +x
echo "build_riscv64.sh: done ($*)"
