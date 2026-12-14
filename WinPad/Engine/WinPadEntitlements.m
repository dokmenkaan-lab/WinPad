#import "WinPadEntitlements.h"
#import <Security/Security.h>
#include <sys/sysctl.h>
#include <unistd.h>
#if __has_include(<os/proc.h>)
#include <os/proc.h>
#endif

#define CS_OPS_STATUS 0
#define CS_DEBUGGED 0x10000000

extern CFTypeRef _Nullable SecTaskCreateFromSelf(CFAllocatorRef _Nullable allocator);
extern CFTypeRef _Nullable SecTaskCopyValueForEntitlement(CFTypeRef task,
                                                          CFStringRef entitlement,
                                                          CFErrorRef _Nullable * _Nullable error);
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);

#define MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES 7
typedef struct {
    int32_t memlimit_active;
    uint32_t memlimit_active_attr;
    int32_t memlimit_inactive;
    uint32_t memlimit_inactive_attr;
} winpad_memlimit_properties_t;
extern int memorystatus_control(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t buffersize);

static bool winpad_has_bool_entitlement(CFStringRef key) {
#if TARGET_OS_SIMULATOR
    return true;
#else
    CFTypeRef task = SecTaskCreateFromSelf(NULL);
    if (task == NULL) {
        return false;
    }
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, key, NULL);
    bool allowed = (value == kCFBooleanTrue);
    if (value != NULL) {
        CFRelease(value);
    }
    CFRelease(task);
    return allowed;
#endif
}

bool winpad_has_get_task_allow(void) {
    return winpad_has_bool_entitlement(CFSTR("get-task-allow"));
}

bool winpad_has_increased_memory_limit(void) {
    return winpad_has_bool_entitlement(CFSTR("com.apple.developer.kernel.increased-memory-limit"));
}

bool winpad_has_extended_virtual_addressing(void) {
    return winpad_has_bool_entitlement(CFSTR("com.apple.developer.kernel.extended-virtual-addressing"));
}

uint64_t winpad_available_memory_mb(void) {
#if !TARGET_OS_SIMULATOR && __has_include(<os/proc.h>)
    size_t avail = os_proc_available_memory();
    return (uint64_t)(avail / (1024ULL * 1024ULL));
#else
    return 0;
#endif
}

bool winpad_is_traced(void) {
    struct kinfo_proc info;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    size_t size = sizeof(info);
    info.kp_proc.p_flag = 0;
    if (sysctl(mib, 4, &info, &size, NULL, 0) == -1) {
        return false;
    }
    return (info.kp_proc.p_flag & P_TRACED) != 0;
}

bool winpad_is_cs_debugged(void) {
    uint32_t flags = 0;
    if (csops(getpid(), CS_OPS_STATUS, &flags, sizeof(flags)) != 0) {
        return false;
    }
    return (flags & CS_DEBUGGED) != 0;
}

bool winpad_try_increase_memlimit(void) {
    winpad_memlimit_properties_t prop = {0};
    prop.memlimit_active = -1;
    prop.memlimit_inactive = -1;
    return memorystatus_control(MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES,
                                getpid(), 0, &prop, sizeof(prop)) == 0;
}
