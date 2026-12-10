#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface iTamasObjCGuard : NSObject
+ (nullable NSError *)execute:(void (^)(void))block NS_SWIFT_NAME(execute(_:));
+ (void)installUncaughtExceptionLoggerAtPath:(NSString *)path;
@end

NS_ASSUME_NONNULL_END
