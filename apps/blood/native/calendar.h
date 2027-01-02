#import <AppKit/AppKit.h>

@interface TDCalendars : NSObject
@property(nonatomic,copy) void (^changed)(void);
@property(nonatomic,copy) void (^received)(uint64_t request, NSString *snapshot);
- (void)query:(NSData *)settings;
- (NSData *)swiftBlocksFrom:(uint64_t)today;
- (NSData *)applyChange:(NSData *)change;
- (void)stop;
@end
