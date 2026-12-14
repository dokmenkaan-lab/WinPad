#import "WinPadSpiceBridge.h"
#import "WinPad-Swift.h"
#include <stdlib.h>

@interface WinPadSpiceBridge ()

@property (nonatomic) NSURL *socketURL;
@property (nonatomic) BOOL audioEnabled;
@property (nonatomic) BOOL clipboardEnabled;
@property (nonatomic, nullable) CSMain *spiceMain;
@property (nonatomic, nullable) CSConnection *connection;
@property (nonatomic, readwrite, nullable) CSDisplay *primaryDisplay;
@property (nonatomic, readwrite, nullable) CSInput *primaryInput;
@property (nonatomic, readwrite) BOOL dynamicResolutionSupported;
@property (nonatomic, readwrite) BOOL isConnected;
@property (nonatomic, nullable) NSURL *activeSharedURL;

@end

@implementation WinPadSpiceBridge

- (instancetype)initWithSocketURL:(NSURL *)socketURL
                     audioEnabled:(BOOL)audioEnabled
                 clipboardEnabled:(BOOL)clipboardEnabled {
    if (self = [super init]) {
        _socketURL = socketURL;
        _audioEnabled = audioEnabled;
        _clipboardEnabled = clipboardEnabled;
    }
    return self;
}

- (BOOL)prepareClientWithError:(NSError * _Nullable *)error {
    self.spiceMain = [CSMain sharedInstance];
    setenv("SPICE_DISABLE_OPUS", "1", 1);
    if (![self.spiceMain spiceStart]) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.winpad.app.spice"
                                         code:-1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to start local SPICE engine." }];
        }
        return NO;
    }
    NSURL *relativeSocket = [NSURL fileURLWithPath:self.socketURL.lastPathComponent];
    self.connection = [[CSConnection alloc] initWithUnixSocketFile:relativeSocket];
    self.connection.delegate = self;
    self.connection.audioEnabled = self.audioEnabled;
    self.connection.session.shareClipboard = self.clipboardEnabled;
    return YES;
}

- (BOOL)connectWithError:(NSError * _Nullable *)error {
    NSString *sockDir = self.socketURL.URLByDeletingLastPathComponent.path;
    if (!sockDir || ![NSFileManager.defaultManager changeCurrentDirectoryPath:sockDir]) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.winpad.app.spice"
                                         code:-2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to switch into VM socket directory." }];
        }
        return NO;
    }
    if (![self.connection connect]) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.winpad.app.spice"
                                         code:-3
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Could not connect to QEMU SPICE socket." }];
        }
        return NO;
    }
    return YES;
}

- (void)disconnect {
    if (self.activeSharedURL) {
        [self.activeSharedURL stopAccessingSecurityScopedResource];
        self.activeSharedURL = nil;
    }
    [self.connection disconnect];
    self.connection.delegate = nil;
    self.connection = nil;
    self.spiceMain = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.primaryDisplay = nil;
        self.primaryInput = nil;
        self.isConnected = NO;
    });
}

- (void)setSharedDirectoryURL:(nullable NSURL *)directoryURL readOnly:(BOOL)readOnly {
    if (self.activeSharedURL) {
        [self.activeSharedURL stopAccessingSecurityScopedResource];
        self.activeSharedURL = nil;
    }
    if (directoryURL) {
        [directoryURL startAccessingSecurityScopedResource];
        self.activeSharedURL = directoryURL;
        [self.connection.session setSharedDirectory:directoryURL.path readOnly:readOnly];
    }
}

#pragma mark - CSConnectionDelegate

- (void)spiceConnected:(CSConnection *)connection {
    self.isConnected = YES;
}

- (void)spiceDisconnected:(CSConnection *)connection {
    self.isConnected = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.displayDelegate spiceBridgeDidDisconnect];
    });
}

- (void)spiceError:(CSConnection *)connection code:(CSConnectionError)code message:(nullable NSString *)message {
    self.isConnected = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.connectDelegate qemuInterface:self didErrorWithMessage:(message ?: @"SPICE connection error.")];
    });
}

- (void)spiceDisplayCreated:(CSConnection *)connection display:(CSDisplay *)display {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (display.isPrimaryDisplay || self.primaryDisplay == nil) {
            self.primaryDisplay = display;
            [self.displayDelegate spiceBridgeDidCreateDisplay:display];
        }
    });
}

- (void)spiceDisplayUpdated:(CSConnection *)connection display:(CSDisplay *)display {
    // Metal renderer observes framebuffer updates directly.
}

- (void)spiceDisplayDestroyed:(CSConnection *)connection display:(CSDisplay *)display {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.primaryDisplay == display) {
            self.primaryDisplay = nil;
            [self.displayDelegate spiceBridgeDidDestroyDisplay:display];
        }
    });
}

- (void)spiceInputAvailable:(CSConnection *)connection input:(CSInput *)input {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.primaryInput == nil) {
            self.primaryInput = input;
            [self.displayDelegate spiceBridgeDidCreateInput:input];
        }
    });
}

- (void)spiceInputUnavailable:(CSConnection *)connection input:(CSInput *)input {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.primaryInput == input) {
            self.primaryInput = nil;
            [self.displayDelegate spiceBridgeDidDestroyInput:input];
        }
    });
}

- (void)spiceAgentConnected:(CSConnection *)connection supportingFeatures:(CSConnectionAgentFeature)features {
    BOOL dynamic = (features & kCSConnectionAgentFeatureMonitorsConfig) != kCSConnectionAgentFeatureNone;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.dynamicResolutionSupported = dynamic;
        [self.displayDelegate spiceBridgeDidChangeDynamicResolution:dynamic];
    });
}

- (void)spiceAgentDisconnected:(CSConnection *)connection {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.dynamicResolutionSupported = NO;
        [self.displayDelegate spiceBridgeDidChangeDynamicResolution:NO];
    });
}

- (void)spiceForwardedPortOpened:(CSConnection *)connection port:(CSPort *)port {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([port.name isEqualToString:@"org.qemu.monitor.qmp.0"]) {
            WinPadSpicePort *qmpPort = [[WinPadSpicePort alloc] initWithSpicePort:port];
            [self.connectDelegate qemuInterface:self didCreateMonitorPort:qmpPort];
        } else if ([port.name isEqualToString:@"org.qemu.guest_agent.0"]) {
            WinPadSpicePort *gaPort = [[WinPadSpicePort alloc] initWithSpicePort:port];
            [self.connectDelegate qemuInterface:self didCreateGuestAgentPort:gaPort];
        }
    });
}

- (void)spiceForwardedPortClosed:(CSConnection *)connection port:(CSPort *)port {
}

@end
