# Fil-C for OSS Verify

This repository is a fork of Fil-C (https://github.com/pizlonator/fil-c). Its branch `ossv-main` adds a riscv64 port of
Fil-C and the toolchain of the `filc` build of OSS Verify (https://github.com/theorem-labs/oss-verify). OSS Verify
builds static riscv64 binaries (RV64G, lp64d, musl, no compressed instructions) and checks them against a model of a
process with one thread. Fil-C 0.687 has no riscv64 port and starts threads, so `ossv-main` changes it. The branch
`deluge` is Fil-C's own; this fork does not change it.

## What `ossv-main` adds

- A riscv64 Linux target: the Fil-C compiler pass, the clang target and ABI, the runtime and its system call table,
  both musl copies, libc++ and libc++abi (static only), and `build_riscv64.sh`.
- A one-thread mode: `main` and the garbage collector run on the program's thread, and an attempt to start a thread
  stops the program. On riscv64 the runtime also moves to a fixed 8 MiB stack with a guard page, and gives its own
  `mmap` calls address hints.
- The OSS Verify runtime (`FILC_OSSV=1`), described below.
- A driver that links `clang -static -no-pie` on riscv64 as ELF EXEC with `crt1.o`.
- A clang that gives the same object on each run, writes no repository URL into a program (its version string is
  `clang version 20.1.8 (Fil-C 0.687 <commit>)`), and stops with an error, not a crash, at module assembly that the
  Fil-C pass cannot compile.
- `ossv/make-toolchain-layer.sh`, which writes the layer of OSS Verify's toolchain image, and the CI that makes it.

## Build the riscv64 toolchain

On an x86-64 Linux host with cmake, make, a system clang and `qemu-riscv64-static`:

    FILC_OSSV=1 ./build_riscv64.sh   # steps: clang compiler_rt os_include yolomusl yolounwind runtime usermusl cxx

clang and lld are linked statically (`FILC_LLVM_STATIC=1`, the default), so they also run in OSS Verify's Alpine (musl)
toolchain image. `FILC_OSSV=1` builds the OSS Verify runtime; without it, the runtime is Fil-C's own.

The output goes to `$FILC_RV64_OUT` (default `./out-riscv64`): `llvm/` (the Fil-C clang and lld) and `pizfix/` (the
riscv64 libraries and headers). The clang finds `pizfix` at `<clang dir>/../../pizfix` through `/proc/self/exe`, so a
copy of the clang must be a hard link or a real file, never a symbolic link. Compile with

    out-riscv64/llvm/bin/clang --target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d ...

and link a fuzz target as OSS Verify does, static at a fixed address (ELF EXEC, with `crt1.o`):

    out-riscv64/llvm/bin/clang --target=riscv64-unknown-linux-musl -march=rv64g -mabi=lp64d -fuse-ld=lld \
        -static -no-pie -Wl,--gc-sections ...

`-static` alone links a static PIE.

The OSS Verify runtime (`FILC_OSSV=1`) runs every program in the one-thread mode from its first instruction, before any
constructor. Each panic of the runtime, a Fil-C safety stop included, ends the program with exit status 42 and writes
nothing. The runtime reads no environment variable: `libpizlo.a` refers to no `getenv` and no `secure_getenv`. The
program's musl ends `abort()` by SIGABRT, as plain musl does: status 134, as for a failed `assert()`. With Fil-C's own
runtime, a program runs in the one-thread mode when its link adds `ossv-1336/one_thread_mode.c`, compiled for riscv64
with the system clang.

## C++

The step `cxx` builds libc++ and libc++abi with the Fil-C clang, static only. It puts the headers in `llvm/include`,
where `clang++` finds them, and `libc++.a`, `libc++abi.a` and `libc++experimental.a` in `pizfix/lib`. Compile C++ with
`out-riscv64/llvm/bin/clang++` (a link named `clang++` to `clang-20` in the same folder) and the flags above, and add
`-lc++ -lc++abi` before `-lc` in the link. Exceptions work; Fil-C unwinds through its own frames, so there is no
libunwind. In the one-thread mode, `std::thread` stops the program with a Fil-C safety error.

## The layer for OSS Verify's toolchain image

    ossv/make-toolchain-layer.sh out-riscv64/llvm out-riscv64/pizfix filc-layer.tar.gz

writes `/opt/filc` as a tar.gz with the same bytes on each run: the clang with `clang` and `clang++` links, its
resource directory, the libc++ headers in `llvm/include`, the pizfix with libc++ and libc++abi, `filc.cfg` with the
riscv64 flags for `clang --config=/opt/filc/filc.cfg`, the license texts `LLVM-LICENSE.txt`, `PAS-LICENSE.txt` and
`MUSL-LICENSE.txt` (as upstream Fil-C names them; from `LLVM-LICENSE.txt`, `libpas/LICENSE.txt` and
`projects/yolomusl/COPYRIGHT`), and `SOURCE`, which names this repository, its commit and the SHA-256 of each file. It
needs all the steps of `build_riscv64.sh`, `cxx` included. It holds no lld: the image's own LLD 20.1.8 links the same
bytes as this fork's lld, except the linker's name in `.comment`.

The workflow `.github/workflows/ossv-toolchain-layer.yaml` makes the layer of one commit on two GitHub runners
(ubuntu-24.04) and fails unless the two are the same bytes; when they differ, it names the entries and files that
differ. It runs for a push of a tag `ossv-layer-*` and for workflow_dispatch with a commit's full SHA, never for a push
of a branch. Each runner runs `ossv/ci-build-layer.sh`: all the steps with `FILC_OSSV=1`, clang alone of LLVM
(`FILC_LLVM_TOOLS=clang`), and GNU ld for clang's static link (`FILC_LLVM_LINKER=bfd`: gold fails on Ubuntu 24.04's
static glibc). For a tag, its job publish pushes the layer as an image of one layer to the public package
`ghcr.io/theorem-labs/fil-c-toolchain-riscv64`, with the tag's name as its tag.

## Tests

The folder `ossv-1385` holds the tests of the toolchain. Each script's header says what it needs.

- `review_test.sh`: the driver's `-no-pie`, the `ioctl` rule, the panics and the quiet setting (programs under
  `qemu-riscv64-static`), and the order of the access checks in the compiler pass.
- `modasm_test.sh`: module assembly that the Fil-C pass compiles, and module assembly that it refuses with an error.
- `determinism.sh`: the same object on each run, with address randomization on.
- `layer_provenance.sh`: `make-toolchain-layer.sh` refuses a clang that another commit built, a runtime that reads the
  environment, and a clang or lld that names a repository URL.
- `image_test.sh`: a layer in OSS Verify's toolchain image, with OSS Verify's binary checks 1 to 3
  (`ossv-1337/run_checks.py` and `ossv-1383/run_checks.py`, run from a checkout of OSS Verify).
- `ci_rehearsal.sh`: the two builds of the CI, each in a new ubuntu:24.04 container, then the comparison.

`determinism.sh` and `image_test.sh` read their test sources from `$FILC_TEST_SOURCES` and OSS Verify from
`$OSS_VERIFY`.
