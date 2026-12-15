#ifndef WinPadQEMURunner_h
#define WinPadQEMURunner_h

#import <Foundation/Foundation.h>
@import QEMUKitInternal;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WinPadBinaryKind) {
    WinPadBinaryKindQemuAarch64,
    WinPadBinaryKindQemuAarch64TCI,
    WinPadBinaryKindSwtpm
};

/// Loads and executes QEMU or swtpm dylib frameworks in-process on a high-priority pthread.
@interface WinPadQEMURunner : NSObject <QEMULauncher>

@property (nonatomic, weak, nullable) id<QEMULauncherDelegate> launcherDelegate;
@property (nonatomic, nullable) QEMULogging *logging;
@property (nonatomic, readonly) BOOL hasExited;
@property (nonatomic, readonly, nullable) NSString *lastErrorLine;

- (instancetype)initWithKind:(WinPadBinaryKind)kind
                   arguments:(NSArray<NSString *> *)arguments
            workingDirectory:(NSURL *)workingDirectory
                 environment:(NSDictionary<NSString *, NSString *> *)environment NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Launches `swtpm` without QEMULauncher/QEMUKit orchestration.
- (void)startStandaloneWithCompletion:(void (^)(NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END

#endif /* WinPadQEMURunner_h */
