#ifndef WinPadEntitlements_h
#define WinPadEntitlements_h

#include <stdbool.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// True when the signed app carries `get-task-allow = true`.
bool winpad_has_get_task_allow(void);

/// True when `P_TRACED` is set on the current process (`sysctl` check matching QEMU).
bool winpad_is_traced(void);

/// True when `CS_DEBUGGED` is set in kernel code-signing flags (persists after detach).
bool winpad_is_cs_debugged(void);

/// True when the signed app carries `com.apple.developer.kernel.increased-memory-limit`.
bool winpad_has_increased_memory_limit(void);

/// True when the signed app carries `com.apple.developer.kernel.extended-virtual-addressing`.
bool winpad_has_extended_virtual_addressing(void);

/// Remaining active Jetsam memory headroom in MiB (`os_proc_available_memory()`), or 0 if unavailable.
uint64_t winpad_available_memory_mb(void);

/// Attempts to raise the active/inactive jetsam memory limit where permitted.
bool winpad_try_increase_memlimit(void);

NS_ASSUME_NONNULL_END

#endif /* WinPadEntitlements_h */
