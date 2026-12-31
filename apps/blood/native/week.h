#import <AppKit/AppKit.h>

typedef struct {
    uint64_t day, now, duration, drop, create;
    double gutter, scale;
} GridSpec;

typedef struct {
    uint64_t open, adjust, start, minutes;
    uint32_t tint, flags;
} BlockSpec;

@interface TDWeekGrid : NSView
@property(nonatomic,copy) void (^send)(uint64_t action, uint64_t source, NSString *value);
- (void)prepare:(GridSpec)spec;
- (void)addBlock:(BlockSpec)spec frame:(NSRect)frame title:(NSString *)title time:(NSString *)time color:(NSColor *)color;
- (void)finish;
@end
