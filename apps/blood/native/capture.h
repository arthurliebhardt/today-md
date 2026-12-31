#import <AppKit/AppKit.h>

// Blood binds these commands before drawing the board, keeping asynchronous
// hotkey and window events independent of the number of visible cards.
typedef struct {
    uint64_t menu, quick, peek, dismiss, cancel, hide;
} CaptureBindings;

typedef NS_ENUM(uint64_t, CaptureKind) {
    CaptureHidden, CaptureMenu, CaptureQuick, CapturePreview
};

@interface CaptureController : NSObject <NSWindowDelegate>
@property(nonatomic, readonly) NSPanel *panel;
@property(nonatomic, readonly) BOOL hasStatusItem;
@property(nonatomic, readonly) CaptureBindings bindings;
@property(nonatomic) BOOL choosingList;
- (instancetype)initWithSender:(void (^)(uint64_t token))sender;
- (BOOL)configure:(CaptureBindings)bindings menuBar:(BOOL)menu enabled:(BOOL)shortcut hover:(BOOL)edge;
- (void)prepare:(NSSize)size appearance:(NSAppearance *)appearance;
- (void)present:(CaptureKind)kind input:(NSView *)input focus:(BOOL)focus;
- (void)hide;
- (void)stop;
@end
