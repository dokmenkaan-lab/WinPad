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

/// Attempts to raise the active/inactive jetsam memory limit where permitted.
bool winpad_try_increase_memlimit(void);

NS_ASSUME_NONNULL_END

#endif /* WinPadEntitlements_h */
