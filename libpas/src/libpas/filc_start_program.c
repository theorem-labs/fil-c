/*
 * Copyright (c) 2023-2025 Epic Games, Inc. All Rights Reserved.
 * Copyright (c) 2026 Filip Pizlo. All Rights Reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY FILIP PIZLO ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL FILIP PIZLO OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE. 
 */

#include "pas_config.h"

#if PAS_COSMO
/* Cosmo's sys/auxv.h doesn't define AT_MAX_KEY; musl's elf.h sets it to 51
   (AT_RSEQ_ALIGN, the highest known auxv key). */
#define AT_MAX_KEY 51
#endif /* PAS_COSMO */

#if LIBPAS_ENABLED && PAS_ENABLE_FILC

#include "filc_native.h"
#include "filc_runtime.h"
#include "pas_page_malloc.h"
#include <elf.h>
#include <pthread.h>
#include <stdalign.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/auxv.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <unistd.h>

extern char** environ;

static void really_start_program(
    filc_stack_limit stack_limit,
    int argc, char** argv,
    pizlonated_getter pizlonated___libc_start_main,
    pizlonated_getter pizlonated_main)
{
    static const bool verbose = false;
    
    filc_ptr pizlonated_argv;
    size_t index;
    filc_ptr main_ptr;

    PAS_ASSERT(argc >= 1);

    filc_initialize(stack_limit);
    filc_thread* my_thread = filc_get_my_thread();
    filc_enter(my_thread);

    FILC_DEFINE_CATCHING_FRAME("start_program");
    filc_push_frame(my_thread, frame);

    filc_native_frame native_frame;
    filc_push_native_frame(my_thread, &native_frame);

    pizlonated_argv = filc_ptr_create_with_object(
        my_thread, filc_allocate(my_thread, filc_mul_size(sizeof(void*), (argc + 1))));

    for (index = 0; index < (size_t)argc; ++index) {
        filc_ptr arg;
        size_t size;
        size = strlen(argv[index]) + 1;
        arg = filc_ptr_create_with_object(my_thread, filc_allocate(my_thread, size));
        memcpy(filc_ptr_ptr(arg), argv[index], size);
        filc_store_ptr(my_thread, pizlonated_argv, filc_mul_size(index, sizeof(void*)), arg);
    }

    main_ptr = pizlonated_main(my_thread, NULL);
    if (verbose)
        pas_log("main_ptr.ptr = %p, main_ptr.lower = %p\n", main_ptr.ptr, main_ptr.lower);
    filc_thread_track_object(my_thread, filc_ptr_object(main_ptr));
    
    size_t environ_size;
    filc_ptr environ_ptr;
    filc_ptr __libc_start_main_ptr;
    
    for (environ_size = 0; environ[environ_size]; ++environ_size);
    environ_size++;
    
    environ_ptr = filc_ptr_create_with_object(
        my_thread, filc_allocate(my_thread, filc_mul_size(sizeof(void*), environ_size)));
    
    for (index = 0; index < environ_size; ++index) {
        filc_ptr env_value;
        if (index == environ_size - 1) {
            PAS_ASSERT(!environ[index]);
            env_value = filc_ptr_forge_null();
        } else {
            size_t size;
            filc_ptr env_copy;
            PAS_ASSERT(environ[index]);
            size = strlen(environ[index]) + 1;
            env_copy = filc_ptr_create_with_object(my_thread, filc_allocate(my_thread, size));
            memcpy(filc_ptr_ptr(env_copy), environ[index], size);
            filc_store_ptr(my_thread, environ_ptr, filc_mul_size(index, sizeof(void*)), env_copy);
        }
    }
    
    size_t max_num_keys = AT_MAX_KEY + 1;
    size_t num_entries = (max_num_keys * 2 + 1);
    filc_ptr auxv_ptr = filc_ptr_create_with_object(
        my_thread, filc_allocate(my_thread, num_entries * sizeof(size_t)));
    size_t* auxv = (size_t*)filc_ptr_ptr(auxv_ptr);
    size_t key;
    for (key = 0, index = 0; key <= AT_MAX_KEY; ++key) {
        errno = 0;
        size_t value = getauxval(key);
        PAS_ASSERT(!errno || errno == ENOENT);
        if (errno)
            continue;
        PAS_ASSERT(index < num_entries);
        PAS_ASSERT(index + 1 < num_entries);
        auxv[index] = key;
        auxv[index + 1] = value;
        index += 2;
    }
    PAS_ASSERT(!auxv[num_entries - 1]);

    filc_set_user_environment(my_thread, argc, argv, pizlonated_argv, environ_ptr, auxv_ptr);

    if (pizlonated___libc_start_main) {
        __libc_start_main_ptr = pizlonated___libc_start_main(my_thread, NULL);
        if (verbose) {
            pas_log("__libc_start_main object = %p\n", filc_ptr_object(__libc_start_main_ptr));
            pas_log("__libc_start_main object->lower = %p\n",
                    filc_ptr_lower(__libc_start_main_ptr));
            pas_log("__libc_start_main object->upper = %p\n",
                    filc_ptr_upper(__libc_start_main_ptr));
            pas_log("__libc_start_main ptr = %p\n", filc_ptr_ptr(__libc_start_main_ptr));
        }
        filc_thread_track_object(my_thread, filc_ptr_object(__libc_start_main_ptr));
        filc_check_function_call(__libc_start_main_ptr);
        filc_exception_and_void result = filc_call_user_libc_start_main(
            my_thread, __libc_start_main_ptr, main_ptr, argc, pizlonated_argv, environ_ptr, auxv_ptr);
        if (result.has_exception)
            filc_user_panic(NULL, "unexpected exception thrown from __libc_start_main.");
        else
            filc_user_panic(NULL, "unexpected return from __libc_start_main.");
        PAS_ASSERT(!"Should not be reached");
    }

    filc_run_deferred_global_ctors(my_thread);

    filc_check_function_call(main_ptr);
    filc_exception_and_int exit_status = filc_call_user_main(
        my_thread, main_ptr, argc, pizlonated_argv, environ_ptr);

    if (exit_status.has_exception)
        filc_user_panic(NULL, "unexpected exception thrown from main.");

    if (verbose)
        pas_log("Exiting!\n");

    exit(exit_status.value);

    PAS_ASSERT(!"Should not get here");
}

struct args {
    int argc;
    char** argv;
    pizlonated_getter pizlonated___libc_start_main;
    pizlonated_getter pizlonated_main;
    sigset_t oldset;
};

static void* thread_main(void* arg)
{
    struct args* args = (struct args*)arg;

    int argc = args->argc;
    char** argv = args->argv;
    pizlonated_getter pizlonated___libc_start_main = args->pizlonated___libc_start_main;
    pizlonated_getter pizlonated_main = args->pizlonated_main;

    PAS_ASSERT(!pthread_sigmask(SIG_SETMASK, &args->oldset, NULL));

    bmalloc_deallocate(args);

    really_start_program(
        filc_compute_stack_limit(), argc, argv, pizlonated___libc_start_main, pizlonated_main);
    
    PAS_ASSERT(!"Should not get here");
    return NULL;
}

#if defined(__x86_64__)
/* One-thread mode (OSSV-1336): move this thread onto the stack whose top is stack_top, and call
   function(arg) there. The function never returns. */
PAS_NO_RETURN static void call_on_stack(void* stack_top, void (*function)(void*), void* arg)
{
    PAS_ASSERT(!((uintptr_t)stack_top & 15));
    __asm__ volatile(
        "movq %0, %%rsp\n\t"
        "xorl %%ebp, %%ebp\n\t"
        "callq *%1\n\t"
        "ud2"
        :
        : "r"(stack_top), "r"(function), "D"(arg)
        : "memory");
    __builtin_unreachable();
}
#define FILC_HAVE_CALL_ON_STACK 1
#elif defined(__riscv) && __riscv_xlen == 64
/* One-thread mode on riscv64 (OSSV-1337): set sp to the new stack top, clear s0 (the frame
   pointer), put the argument in a0 and call the function with jalr. The function never returns.
   The operands sit in fixed registers (t0, t1, a0), so that clearing s0 or moving sp cannot
   overwrite one of them before the call. */
PAS_NO_RETURN static void call_on_stack(void* stack_top, void (*function)(void*), void* arg)
{
    PAS_ASSERT(!((uintptr_t)stack_top & 15));
    register void* stack_top_reg __asm__("t0") = stack_top;
    register void (*function_reg)(void*) __asm__("t1") = function;
    register void* arg_reg __asm__("a0") = arg;
    __asm__ volatile(
        "mv sp, %0\n\t"
        "li s0, 0\n\t"
        "jalr ra, 0(%1)\n\t"
        "ebreak"
        :
        : "r"(stack_top_reg), "r"(function_reg), "r"(arg_reg)
        : "memory");
    __builtin_unreachable();
}
#define FILC_HAVE_CALL_ON_STACK 1
#else
#define FILC_HAVE_CALL_ON_STACK 0
#endif

struct one_thread_args {
    int argc;
    char** argv;
    pizlonated_getter pizlonated___libc_start_main;
    pizlonated_getter pizlonated_main;
    filc_stack_limit stack_limit;
};

PAS_NO_RETURN static void one_thread_main(void* arg)
{
    struct one_thread_args* args = (struct one_thread_args*)arg;
    really_start_program(
        args->stack_limit, args->argc, args->argv, args->pizlonated___libc_start_main,
        args->pizlonated_main);
    PAS_ASSERT(!"Should not get here");
    __builtin_unreachable();
}

/* In one-thread mode, instead of starting a thread for main, map a stack of a constant 8 MiB (the
   size the phony main thread gets when RLIMIT_STACK has no bound) and move this thread onto it.
   The runtime does not read RLIMIT_STACK in the mode (OSSV-1337): the model that OSS Verify's
   check 2 reads covers prlimit64 only for RLIMIT_CORE. The stack limit comes from the mapped
   region: filc_compute_stack_limit() would call musl's pthread_getattr_np(), which probes the
   first thread's stack with mremap. */
PAS_NO_RETURN static void start_program_on_first_thread(
    int argc, char** argv,
    pizlonated_getter pizlonated___libc_start_main,
    pizlonated_getter pizlonated_main)
{
    static const size_t stack_slack = 32768;
    static const size_t one_thread_stack_size = (size_t)8 * 1024 * 1024;

    PAS_ASSERT(FILC_HAVE_CALL_ON_STACK);

    size_t stack_size = one_thread_stack_size;
    PAS_ASSERT(stack_size >= (size_t)PTHREAD_STACK_MIN);
    PAS_ASSERT(stack_size > 2 * stack_slack);

    size_t page_size = (size_t)getpagesize();
    stack_size = (stack_size + page_size - 1) & ~(page_size - 1);
    size_t guard_size = page_size;

    /* A guard page below the stack: reserve the whole region with no access, then make the stack
       part read-write in place. */
    char* region = (char*)mmap(pas_page_malloc_take_mmap_hint(guard_size + stack_size),
                               guard_size + stack_size, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    PAS_ASSERT(region != (char*)MAP_FAILED);
    char* stack = region + guard_size;
    PAS_ASSERT(mmap(stack, stack_size, PROT_READ | PROT_WRITE,
                    MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0) == stack);

    struct one_thread_args args;
    args.argc = argc;
    args.argv = argv;
    args.pizlonated___libc_start_main = pizlonated___libc_start_main;
    args.pizlonated_main = pizlonated_main;
    args.stack_limit.stack_limit = stack + stack_slack;
    args.stack_limit.stack_top = stack + stack_size;

    /* args stays valid: this frame is never popped. */
    call_on_stack(stack + stack_size, one_thread_main, &args);
}

void filc_start_program(int argc, char** argv,
                        pizlonated_getter pizlonated___libc_start_main,
                        pizlonated_getter pizlonated_main)
{
    if (filc_one_thread_mode)
        start_program_on_first_thread(argc, argv, pizlonated___libc_start_main, pizlonated_main);

    if (PAS_GLIBC) {
        /* I trust glibc's main thread stack size measurement. But, I know that it won't work during
           system startup. */
        filc_stack_limit stack_limit = filc_try_compute_stack_limit();
        if (filc_stack_limit_did_succeed(stack_limit)) {
            really_start_program(
                stack_limit, argc, argv, pizlonated___libc_start_main, pizlonated_main);
            return;
        }
    }
    
    struct args* args = (struct args*)bmalloc_allocate(sizeof(struct args));
    args->argc = argc;
    args->argv = argv;
    args->pizlonated___libc_start_main = pizlonated___libc_start_main;
    args->pizlonated_main = pizlonated_main;

    /* FIXME: Instead of starting a thread, we could just hop stack. */

    pthread_attr_t attr;
    PAS_ASSERT(!pthread_attr_init(&attr));

    /* This is necessary to make `ulimit -s` work. */
    struct rlimit stack_rlim;
    intptr_t stack_min = PTHREAD_STACK_MIN;
    PAS_ASSERT(stack_min > 0);
    PAS_ASSERT(!getrlimit(RLIMIT_STACK, &stack_rlim));
#if PAS_COSMO
    /* On Windows there are no real rlimits: cosmo's getrlimit() reads the
       PIB's inverted-default rlimit table, which comes back as RLIM_INFINITY
       (i.e. ~0ul, which is -1 when viewed as a signed intptr_t).  The signed
       assertion below therefore used to fire on every Windows boot.  Treat
       any infinite, negative-as-signed, or below-minimum value as "unknown"
       and substitute 8 MiB: the same main-thread stack size that a typical
       Linux `ulimit -s` (RLIMIT_STACK = 8 MiB) hands this code path.  The
       phony main thread spawned below carries the whole program, so this is
       the effective main stack size on such hosts. */
    if (stack_rlim.rlim_cur == (rlim_t)RLIM_INFINITY
        || (intptr_t)stack_rlim.rlim_cur < stack_min)
        stack_rlim.rlim_cur = (rlim_t)8 * 1024 * 1024;
#endif /* PAS_COSMO */
    PAS_ASSERT((intptr_t)stack_rlim.rlim_cur >= stack_min);
    PAS_ASSERT(!pthread_attr_setstacksize(&attr, stack_rlim.rlim_cur));

    /* Make sure the phony main thread receives no signals and stash the true sigset for the main
       thread. */
    sigset_t allset;
    pas_reasonably_fill_sigset(&allset);
    PAS_ASSERT(!pthread_sigmask(SIG_BLOCK, &allset, &args->oldset));

    pthread_t thread;
    PAS_ASSERT(!pthread_create(&thread, &attr, thread_main, args));
    PAS_ASSERT(!pthread_detach(thread));
    PAS_ASSERT(!pthread_attr_destroy(&attr));

    /* We have to keep the main thread alive because otherwise /proc/self stops working. */
    for (;;) pause();
}

#endif /* LIBPAS_ENABLED && PAS_ENABLE_FILC */
