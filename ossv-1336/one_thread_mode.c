/* Built with the ordinary compiler and added to the link: selects the Fil-C runtime's one-thread mode
   (OSSV-1336) before the runtime starts. */
extern void filc_select_one_thread_mode(void);
__attribute__((constructor(101))) static void ov_one_thread_mode(void) { filc_select_one_thread_mode(); }
