#ifndef WinPadJITLauncher_h
#define WinPadJITLauncher_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WinPadJITLauncher : NSObject

+ (void)launchWithPayload:(NSDictionary *_Nullable)payload
                  timeout:(NSTimeInterval)timeout
               completion:(void (^)(pid_t helperPid,
                                    NSArray *_Nullable replyItems,
                                    NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END

#endif /* WinPadJITLauncher_h */
