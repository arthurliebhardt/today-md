#import <Foundation/Foundation.h>

// Release builds carry Sparkle.framework. Local builds don't, and report
// updates as unavailable instead of failing to launch.
@interface TDUpdates : NSObject
@property(readonly) BOOL ready;
@property(readonly) BOOL canCheck;
@property BOOL automatic;
- (void)start;
- (void)check;
+ (NSString *)version;
@end
