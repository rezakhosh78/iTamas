#import "ObjCExceptionGuard.h"

static NSString *gUncaughtExceptionLogPath = nil;
static NSUncaughtExceptionHandler *gPreviousExceptionHandler = NULL;

static void iTamasUncaughtExceptionHandler(NSException *exception) {
    NSString *path = gUncaughtExceptionLogPath;
    if (path.length > 0) {
        @try {
            NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
            NSString *timestamp = [formatter stringFromDate:[NSDate date]] ?: @"unknown";
            NSString *name = exception.name ?: @"NSException";
            NSString *reason = exception.reason ?: @"(no reason)";
            NSString *stack = [exception.callStackSymbols componentsJoinedByString:@"\n"] ?: @"";
            NSString *payload = [NSString stringWithFormat:@"captured_at=%@\nname=%@\nreason=%@\nstack:\n%@\n",
                                 timestamp, name, reason, stack];
            [payload writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        } @catch (NSException *ignored) {
            (void)ignored;
        }
    }
    if (gPreviousExceptionHandler != NULL) {
        gPreviousExceptionHandler(exception);
    }
}

@implementation iTamasObjCGuard

+ (nullable NSError *)execute:(void (^)(void))block {
    if (block == nil) {
        return nil;
    }
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        NSString *name = exception.name ?: @"NSException";
        NSString *reason = exception.reason ?: @"Objective-C exception";
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        info[NSLocalizedDescriptionKey] = [NSString stringWithFormat:@"%@: %@", name, reason];
        info[@"ExceptionName"] = name;
        info[@"ExceptionReason"] = reason;
        return [NSError errorWithDomain:@"com.itamas.objc-exception" code:1 userInfo:info];
    }
}

+ (void)installUncaughtExceptionLoggerAtPath:(NSString *)path {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gUncaughtExceptionLogPath = [path copy];
        gPreviousExceptionHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(&iTamasUncaughtExceptionHandler);
    });
}

@end
