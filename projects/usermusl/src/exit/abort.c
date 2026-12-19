#include <stdlib.h>
#include <signal.h>
#include "syscall.h"
#include "pthread_impl.h"
#include "atomic.h"
#include "lock.h"
#include "ksigaction.h"

#if FILC_OSSV
/* Marks libc.a as OSS Verify's build of usermusl (OSSV-1385): ossv/make-toolchain-layer.sh packs no libc.a
 * without this symbol (pizlonated___filc_ossv_build in the object). */
const char __filc_ossv_build[] = "FILC_OSSV=1";
#endif

_Noreturn void abort(void)
{
    //raise(SIGABRT);
        
#if FILC_OSSV
	/* OSS Verify (OSSV-1385): abort() ends the process by SIGABRT, as plain musl does, with
	 * nothing written: exit status 134, as for abort(), a failed assert() and an uncaught C++
	 * exception in OSS Verify's other builds. zsys_abort() calls the runtime's musl abort(). A
	 * Fil-C safety stop still exits with status 42. */
	zsys_abort();
#else
        zerror("abort() called");
#endif

	/* If there was a SIGABRT handler installed and it returned, or if
	 * SIGABRT was blocked or ignored, take an AS-safe lock to prevent
	 * sigaction from installing a new SIGABRT handler, uninstall any
	 * handler that may be present, and re-raise the signal to generate
	 * the default action of abnormal termination. */
	__block_all_sigs(0);
	LOCK(__abort_lock);
	__syscall(SYS_rt_sigaction, SIGABRT,
		&(struct k_sigaction){.handler = SIG_DFL}, 0, _NSIG/8);
	__syscall(SYS_tkill, __pthread_self()->tid, SIGABRT);
	__syscall(SYS_rt_sigprocmask, SIG_UNBLOCK,
		&(long[_NSIG/(8*sizeof(long))]){1UL<<(SIGABRT-1)}, 0, _NSIG/8);

	/* Beyond this point should be unreachable. */
	a_crash();
	raise(SIGKILL);
	_Exit(127);
}
