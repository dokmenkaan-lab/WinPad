#ifndef WinPadSpiceBridge_h
#define WinPadSpiceBridge_h

#import <Foundation/Foundation.h>
@import QEMUKitInternal;
@import CocoaSpiceNoUsb;

NS_ASSUME_NONNULL_BEGIN

@protocol WinPadSpiceDisplayDelegate <NSObject>
- (void)spiceBridgeDidCreateDisplay:(CSDisplay *)display;
- (void)spiceBridgeDidDestroyDisplay:(CSDisplay *)display;
- (void)spiceBridgeDidCreateInput:(CSInput *)input;
- (void)spiceBridgeDidDestroyInput:(CSInput *)input;
- (void)spiceBridgeDidChangeDynamicResolution:(BOOL)supported;
- (void)spiceBridgeDidDisconnect;
@end

/// Connects to QEMU's local SPICE Unix socket, exposes display/input, and bridges QMP.
@interface WinPadSpiceBridge : NSObject <QEMUInterface, CSConnectionDelegate>

@property (nonatomic, weak, nullable) id<QEMUInterfaceConnectDelegate> connectDelegate;
@property (nonatomic, weak, nullable) id<WinPadSpiceDisplayDelegate> displayDelegate;
@property (nonatomic, readonly, nullable) CSDisplay *primaryDisplay;
@property (nonatomic, readonly, nullable) CSInput *primaryInput;
@property (nonatomic, readonly) BOOL dynamicResolutionSupported;
@property (nonatomic, readonly) BOOL isConnected;

- (instancetype)initWithSocketURL:(NSURL *)socketURL
                     audioEnabled:(BOOL)audioEnabled
                 clipboardEnabled:(BOOL)clipboardEnabled NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (BOOL)prepareClientWithError:(NSError * _Nullable *)error;
- (void)setSharedDirectoryURL:(nullable NSURL *)directoryURL readOnly:(BOOL)readOnly;

@end

NS_ASSUME_NONNULL_END

#endif /* WinPadSpiceBridge_h */
