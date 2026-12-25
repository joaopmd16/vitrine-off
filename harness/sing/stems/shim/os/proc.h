// iOS says how much memory the process has left; the Mac has enough.
#include <stddef.h>
static inline size_t os_proc_available_memory(void) { return 4000000000; }
