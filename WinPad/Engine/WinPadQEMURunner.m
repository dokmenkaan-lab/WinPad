#import "WinPadQEMURunner.h"
#import <dlfcn.h>
#import <pthread.h>
#import <stdlib.h>

extern char **environ;

@interface WinPadQEMURunner ()

@property (nonatomic) WinPadBinaryKind kind;
@property (nonatomic, copy) NSArray<NSString *> *arguments;
@property (nonatomic) NSURL *workingDirectory;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *environment;
@property (nonatomic, readwrite) BOOL hasExited;
@property (nonatomic, readwrite, nullable) NSString *lastErrorLine;
@property (nonatomic, nullable) NSPipe *stdoutPipe;
@property (nonatomic, nullable) NSPipe *stderrPipe;
@property (nonatomic, nullable) dispatch_semaphore_t doneSemaphore;
@property (nonatomic) int exitStatus;
@property (nonatomic) BOOL fatalExit;

@end

@implementation WinPadQEMURunner {
    int (*_qemuInit)(int, const char *[], const char *[]);
    void (*_qemuMainLoop)(void);
    void (*_qemuCleanup)(void);
    int (*_swtpmMain)(int, const char *[], const char *, const char *);
}

- (instancetype)initWithKind:(WinPadBinaryKind)kind
                   arguments:(NSArray<NSString *> *)arguments
            workingDirectory:(NSURL *)workingDirectory
                 environment:(NSDictionary<NSString *, NSString *> *)environment {
    if (self = [super init]) {
        _kind = kind;
        _arguments = [arguments copy];
        _workingDirectory = workingDirectory;
        _environment = [environment copy];
        _doneSemaphore = dispatch_semaphore_create(0);
    }
    return self;
}

- (NSString *)frameworkRelativePath {
    switch (self.kind) {
        case WinPadBinaryKindQemuAarch64:
            return @"qemu-aarch64-softmmu.framework/qemu-aarch64-softmmu";
        case WinPadBinaryKindSwtpm:
            return @"swtpm.0.framework/swtpm.0";
    }
}

- (BOOL)resolveSymbols:(void *)handle error:(NSError * _Nullable *)error {
    if (self.kind == WinPadBinaryKindQemuAarch64) {
        _qemuInit = dlsym(handle, "qemu_init");
        _qemuMainLoop = dlsym(handle, "qemu_main_loop");
        _qemuCleanup = dlsym(handle, "qemu_cleanup");
        if (!_qemuInit || !_qemuMainLoop || !_qemuCleanup) {
            if (error) {
                *error = [NSError errorWithDomain:@"com.winpad.app.qemu"
                                             code:-2
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Missing QEMU entry points in framework." }];
            }
            return NO;
        }
    } else {
        _swtpmMain = dlsym(handle, "swtpm_main");
        if (!_swtpmMain) {
            if (error) {
                *error = [NSError errorWithDomain:@"com.winpad.app.swtpm"
                                             code:-2
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Missing swtpm_main entry point in framework." }];
            }
            return NO;
        }
    }
    return YES;
}

static void *winpad_thread_entry(void *ctx) {
    WinPadQEMURunner *self = (__bridge_transfer WinPadQEMURunner *)ctx;
    NSString *progName = (self.kind == WinPadBinaryKindQemuAarch64) ? @"qemu-aarch64-softmmu" : @"swtpm";
    NSUInteger count = self.arguments.count;
    const char **argv = calloc(count + 2, sizeof(char *));
    argv[0] = progName.UTF8String;
    for (NSUInteger i = 0; i < count; i++) {
        argv[i + 1] = self.arguments[i].UTF8String;
    }
    argv[count + 1] = NULL;

    [self.environment enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *val, BOOL *stop) {
        setenv(key.UTF8String, val.UTF8String, 1);
    }];

    int ret = 0;
    if (self.kind == WinPadBinaryKindQemuAarch64) {
        ret = self->_qemuInit((int)(count + 1), argv, (const char **)environ);
        if (ret == 0) {
            self->_qemuMainLoop();
            self->_qemuCleanup();
        }
    } else {
        ret = self->_swtpmMain((int)(count + 1), argv, "swtpm", "socket");
    }

    free(argv);
    self.exitStatus = ret;
    dispatch_semaphore_signal(self.doneSemaphore);
    return NULL;
}

- (void)setupPipeLogging {
    if (self.logging) {
        NSPipe *outPipe = self.logging.standardOutput;
        NSPipe *errPipe = self.logging.standardError;
        if (outPipe && errPipe) {
            dup2(outPipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO);
            dup2(errPipe.fileHandleForWriting.fileDescriptor, STDERR_FILENO);
        }
    } else {
        self.stdoutPipe = [NSPipe pipe];
        self.stderrPipe = [NSPipe pipe];
        __weak typeof(self) weakSelf = self;
        self.stderrPipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *handle) {
            NSData *data = handle.availableData;
            if (data.length > 0) {
                NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                if (line.length > 0) {
                    weakSelf.lastErrorLine = line;
                }
            }
        };
    }
}

- (void)startBinaryWithCompletion:(void (^)(NSError * _Nullable))completion {
    [NSFileManager.defaultManager changeCurrentDirectoryPath:self.workingDirectory.path];
    [self setupPipeLogging];

    NSURL *frameworksURL = NSBundle.mainBundle.privateFrameworksURL;
    NSString *fullPath = [frameworksURL URLByAppendingPathComponent:[self frameworkRelativePath]].path;
    void *dlctx = dlopen(fullPath.UTF8String, RTLD_LOCAL);
    if (!dlctx) {
        const char *errCStr = dlerror();
        NSString *msg = errCStr ? [NSString stringWithUTF8String:errCStr] : @"Failed to load emulator framework.";
        completion([NSError errorWithDomain:@"com.winpad.app.qemu"
                                       code:-1
                                   userInfo:@{ NSLocalizedDescriptionKey: msg }]);
        return;
    }

    NSError *symErr = nil;
    if (![self resolveSymbols:dlctx error:&symErr]) {
        dlclose(dlctx);
        completion(symErr);
        return;
    }

    __block pthread_t thread;
    __weak typeof(self) weakSelf = self;
    if (atexit_b(^{
        if (pthread_self() == thread) {
            __strong typeof(self) strongSelf = weakSelf;
            if (strongSelf) {
                strongSelf.fatalExit = YES;
                dispatch_semaphore_signal(strongSelf.doneSemaphore);
            }
            pthread_exit(NULL);
        }
    }) != 0) {
        dlclose(dlctx);
        completion([NSError errorWithDomain:@"com.winpad.app.qemu"
                                       code:-3
                                   userInfo:@{ NSLocalizedDescriptionKey: @"Failed to register exit handler." }]);
        return;
    }

    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0);
    int rc = pthread_create(&thread, &attr, winpad_thread_entry, (__bridge_retained void *)self);
    pthread_attr_destroy(&attr);
    if (rc != 0) {
        dlclose(dlctx);
        completion([NSError errorWithDomain:@"com.winpad.app.qemu"
                                       code:rc
                                   userInfo:@{ NSLocalizedDescriptionKey: @"Failed to spawn QEMU worker thread." }]);
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        dispatch_semaphore_wait(self.doneSemaphore, DISPATCH_TIME_FOREVER);
        dlclose(dlctx);
        self.hasExited = YES;
        NSInteger code = (self.fatalExit || self.exitStatus != 0) ? (self.exitStatus != 0 ? self.exitStatus : -1) : 0;
        NSString *msg = (code != 0) ? (self.lastErrorLine ?: @"Emulator exited unexpectedly.") : nil;
        [self.launcherDelegate qemuLauncher:self didExitWithExitCode:code message:msg];
    });

    completion(nil);
}

#pragma mark - QEMULauncher

- (void)startQemuWithCompletion:(void (^)(NSError * _Nullable))completion {
    [self startBinaryWithCompletion:completion];
}

- (void)stopQemu {
    // Graceful termination happens through QMP; fallback nothing needed here.
}

- (void)startStandaloneWithCompletion:(void (^)(NSError * _Nullable))completion {
    [self startBinaryWithCompletion:completion];
}

@end
