#import "WinPadGzip.h"
#import <zlib.h>

@implementation WinPadGzipHelper

+ (nullable NSData *)gzipData:(NSData *)input error:(NSError * _Nullable *)error {
    z_stream stream;
    memset(&stream, 0, sizeof(stream));

    int initStatus = deflateInit2(
        &stream,
        Z_DEFAULT_COMPRESSION,
        Z_DEFLATED,
        MAX_WBITS + 16,
        8,
        Z_DEFAULT_STRATEGY
    );
    if (initStatus != Z_OK) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.winpad.app.gzip"
                                         code:initStatus
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to initialize zlib gzip stream."}];
        }
        return nil;
    }

    stream.next_in = (Bytef *)input.bytes;
    stream.avail_in = (uInt)input.length;

    NSMutableData *compressed = [NSMutableData dataWithLength:MAX((NSUInteger)4096, input.length / 2 + 128)];
    do {
        if (stream.total_out >= compressed.length) {
            [compressed increaseLengthBy:16384];
        }
        stream.next_out = (Bytef *)compressed.mutableBytes + stream.total_out;
        stream.avail_out = (uInt)(compressed.length - stream.total_out);
        int rc = deflate(&stream, Z_FINISH);
        if (rc == Z_STREAM_ERROR) {
            deflateEnd(&stream);
            if (error) {
                *error = [NSError errorWithDomain:@"com.winpad.app.gzip"
                                             code:rc
                                         userInfo:@{NSLocalizedDescriptionKey: @"Failed compressing gzip stream."}];
            }
            return nil;
        }
    } while (stream.avail_out == 0);

    [compressed setLength:(NSUInteger)stream.total_out];
    deflateEnd(&stream);
    return compressed;
}

@end
