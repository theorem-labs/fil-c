/* Built with the ordinary compiler and added to the link: selects the Fil-C runtime's one-thread mode
   (OSSV-1336) before the runtime starts.

   The priority must come before every constructor of Fil-C code. A Fil-C constructor is deferred, and to defer it
   the runtime allocates, and the first allocation starts the scavenger thread unless the mode was selected first.
   libc++ has Fil-C constructors at priority 100 (std::ios_base::Init in iostream.cpp, and memory_resource.cpp), so
   101 is too late for a C++ program (OSSV-1383). Priorities up to 100 are reserved for the implementation, which this
   file is part of. */
extern void filc_select_one_thread_mode(void);
__attribute__((constructor(1))) static void ov_one_thread_mode(void) { filc_select_one_thread_mode(); }
