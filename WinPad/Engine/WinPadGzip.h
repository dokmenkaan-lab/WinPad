#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WinPadGzipHelper : NSObject

/// Compresses arbitrary data into standard RFC 1952 gzip bytes using system zlib.
+ (nullable NSData *)gzipData:(NSData *)input error:(NSError * _Nullable *)error;

@end

NS_ASSUME_NONNULL_END
