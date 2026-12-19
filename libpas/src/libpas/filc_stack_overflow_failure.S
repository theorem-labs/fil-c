# Copyright (c) 2024 Epic Games, Inc. All Rights Reserved.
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
# THIS SOFTWARE IS PROVIDED BY EPIC GAMES, INC. ``AS IS'' AND ANY
# EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
# PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL EPIC GAMES, INC. OR
# CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
# EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
# PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
# PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
# OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
# (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
# OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE. 

	.text
	.globl filc_stack_overflow_failure
#if defined(__riscv)
	.p2align 4
#else
	.p2align 4, 0x90
#endif
	.type filc_stack_overflow_failure,@function
        
        # This special function is jmped to by the compiler-generated stack height check. Because we
        # might get here with %rsp already pointing out of bounds of available stack memory, we cannot
        # use the stack. So, we have a global failure_stack that we protect with a lock.
filc_stack_overflow_failure:
        
        # Grab the lock that protects the failure_stack. This has to be a spinlock and it can be a
        # spinlock. It has to be a spinlock because we're not on a valid stack right now, so we cannot
        # do anything complicated. Maybe we could do syscalls, but even that's sketchy. It can be a
        # spinlock because the whole point is we'll panic anyway, so perf doesn't matter.
#if defined(__aarch64__)
	mov x1, #1
	adrp x16, lock
	add x16, x16, #:lo12:lock
.Lretry_lock:
#ifdef __ARM_FEATURE_ATOMICS
	mov x0, #0
	casalb w0, w1, [x16]
	cbnz x0, .Lretry_lock
#else
	clrex
	ldaxrb w17, [x16]
	cbnz w17, .Lretry_lock
	stlxrb w17, w1, [x16]
	cbnz w17, .Lretry_lock
#endif
#elif defined(__x86_64__)
	movb $1, %cl
.Lretry_lock:
	xorl %eax, %eax
	lock cmpxchgb %cl, lock(%rip)
	jne .Lretry_lock
#elif defined(__riscv) && __riscv_xlen == 64
	li t1, 1
	lla t0, lock
.Lretry_lock:
	amoswap.w.aq t2, t1, (t0)
	bnez t2, .Lretry_lock
#else
#error "Unsupported architecture"
#endif
        
        # Set up the failure_stack as our stack, just so we can call into the runtime to create a
        # Fil-C panic. Note that the 8192 constant has to match the failure_stack's size, below.
        # Then create the Fil-C panic.
#if defined(__aarch64__)
	adrp x0, failure_stack+8192
	add x0, x0, :lo12:failure_stack+8192
	mov sp, x0
	b filc_stack_overflow_failure_impl
#elif defined(__x86_64__)
	leaq failure_stack+8192(%rip), %rsp
	call filc_stack_overflow_failure_impl@PLT
#elif defined(__riscv) && __riscv_xlen == 64
	lla sp, failure_stack+8192
	tail filc_stack_overflow_failure_impl
#else
#error "Unsupported architecture"
#endif

        # This is the simple spinlock we use to protect the failure_stack.
	.type lock,@object
	.local lock
#if defined(__riscv)
	# RV64G has word and doubleword atomics only.
	.comm lock,4,4
#else
	.comm lock,1,1
#endif

        # We execute the panic using this buffer as our stack. Note that the 8192 size has to match
        # what we add, above.
	.type failure_stack,@object
	.local failure_stack
	.comm failure_stack,8192,16

        .section    .note.GNU-stack,"",@progbits
        
