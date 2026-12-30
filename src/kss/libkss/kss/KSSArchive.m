#import "KSSArchive.h"
#import "kss_zip.h"

// Compile avec ou sans ARC : uniquement des objets autoreleased.
@implementation KSSArchive

static int addName(void *context, const char *name, uint32_t size)
{
    NSString *s = [NSString stringWithUTF8String:name];
    if (s) [(__bridge NSMutableArray *)context addObject:s];
    return 0;
}

+ (BOOL)isArchive:(NSString *)path
{
    return path != nil && KSSZIP_is_archive([path UTF8String]) != 0;
}

+ (NSArray *)filesInArchive:(NSString *)path withExtensions:(NSArray *)extensions
{
    NSMutableArray *names = [NSMutableArray array];
    NSMutableArray *result = [NSMutableArray array];
    
    if (path == nil || KSSZIP_list([path UTF8String], addName, (__bridge void *)names) < 0)
        return result;
    
    [names sortUsingSelector:@selector(localizedStandardCompare:)];
    for (NSString *name in names) {
        if ([extensions containsObject:[[name pathExtension] lowercaseString]])
            [result addObject:[path stringByAppendingPathComponent:name]];
    }
    return result;
}

+ (NSString *)playlistInArchive:(NSString *)path
{
    return [self firstFileInArchive:path extensions:[NSArray arrayWithObjects:@"k3u", @"m3u", nil]];
}

+ (NSString *)fileToOpenInArchive:(NSString *)path
{
    return [self firstFileInArchive:path extensions:[NSArray arrayWithObjects:
            @"k3u", @"m3u", @"kss", @"mgs", @"bgm", @"mbm", @"mpk", @"opx", @"vgm", @"vgz", nil]];
}

// Les extensions sont essayées dans l'ordre.
+ (NSString *)firstFileInArchive:(NSString *)path extensions:(NSArray *)extensions
{
    for (NSString *extension in extensions) {
        NSArray *files = [self filesInArchive:path withExtensions:[NSArray arrayWithObject:extension]];
        if ([files count])
            return [files objectAtIndex:0];
    }
    return nil;
}

+ (NSData *)dataWithContentsOfFile:(NSString *)path
{
    uint32_t size = 0;
    uint8_t *buf = path ? KSSZIP_read_file([path UTF8String], &size, NULL) : NULL;
    return buf ? [NSData dataWithBytesNoCopy:buf length:size freeWhenDone:YES] : nil;
}

+ (NSString *)stringWithContentsOfFile:(NSString *)path
{
    NSData *data = [self dataWithContentsOfFile:path];
    const NSStringEncoding encodings[] = {NSUTF8StringEncoding, NSShiftJISStringEncoding, NSISOLatin1StringEncoding};
    
    for (int i = 0; data && i < 3; i++) {
        CFStringRef s = CFStringCreateWithBytes(NULL, [data bytes], [data length],
                                                CFStringConvertNSStringEncodingToEncoding(encodings[i]), 1);
        if (s) {
            NSString *result = [NSString stringWithString:(__bridge NSString *)s];
            CFRelease(s);
            return result;
        }
    }
    return nil;
}

@end
