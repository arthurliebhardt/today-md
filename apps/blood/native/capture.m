#import "capture.h"
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>

@interface QuickPanel : NSPanel
@end

@implementation QuickPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface CaptureController ()
@property(nonatomic, copy) void (^send)(uint64_t);
@property(nonatomic) CaptureBindings bindings;
@property(nonatomic) NSStatusItem *item;
@property(nonatomic) NSPanel *panel;
@property(nonatomic) CaptureKind kind;
@property(nonatomic) EventHotKeyRef key;
@property(nonatomic) EventHandlerRef handler;
@property(nonatomic) BOOL shortcutRequested;
@property(nonatomic) id globalMovement;
@property(nonatomic) id localMovement;
@property(nonatomic) id globalClick;
@property(nonatomic) id localClick;
@property(nonatomic) BOOL hoverPending;
@property(nonatomic) BOOL leavePending;
@property(nonatomic) BOOL waitingForExit;
@property(nonatomic) BOOL interactive;
@end

// Register only the one requested shortcut. No monitor receives general
// keyboard input from outside the application.
static const EventHotKeyID captureKey = { 0x544d4442, 1 }; // TMDB
static OSStatus hotKeyPressed(EventHandlerCallRef handler, EventRef event, void *context) {
    EventHotKeyID key = {0};
    OSStatus result = GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID,
                                        NULL, sizeof(key), NULL, &key);
    if (result != noErr || key.signature != captureKey.signature || key.id != captureKey.id) {
        return eventNotHandledErr;
    }
    CaptureController *controller = (__bridge CaptureController *)context;
    controller.send(controller.bindings.quick);
    return noErr;
}

@implementation CaptureController
- (instancetype)initWithSender:(void (^)(uint64_t))sender {
    if ((self = [super init])) _send = [sender copy];
    return self;
}
- (BOOL)hasStatusItem { return _item != nil; }

- (void)removeShortcut {
    if (_key) { UnregisterEventHotKey(_key); _key = NULL; }
    if (_handler) { RemoveEventHandler(_handler); _handler = NULL; }
}
- (void)registerShortcut {
    EventTypeSpec pressed = { kEventClassKeyboard, kEventHotKeyPressed };
    if (InstallEventHandler(GetApplicationEventTarget(), hotKeyPressed, 1, &pressed,
                            (__bridge void *)self, &_handler) != noErr) return;
    if (RegisterEventHotKey(kVK_ANSI_Minus, cmdKey | shiftKey, captureKey,
                            GetApplicationEventTarget(), kEventHotKeyExclusive, &_key) != noErr) [self removeShortcut];
}
- (void)statusPressed:(id)sender { _send(_bindings.menu); }

- (void)setMenuBar:(BOOL)enabled {
    if (enabled == self.hasStatusItem) return;
    if (!enabled) {
        [NSStatusBar.systemStatusBar removeStatusItem:_item];
        _item = nil;
        return;
    }
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    NSStatusBarButton *button = _item.button;
    NSImage *glyph = [NSImage imageWithSystemSymbolName:@"checkmark.circle.fill" accessibilityDescription:@"Today MD"];
    glyph.template = YES;
    button.image = glyph;
    button.target = self;
    button.action = @selector(statusPressed:);
    button.toolTip = @"Today MD";
    [button setAccessibilityLabel:@"Today MD"];
}

- (NSScreen *)pointerScreen {
    NSPoint location = NSEvent.mouseLocation;
    for (NSScreen *screen in NSScreen.screens) {
        if (NSPointInRect(location, screen.frame)) return screen;
    }
    return NSScreen.mainScreen;
}
- (BOOL)atTopEdge {
    NSRect screen = self.pointerScreen.frame;
    NSPoint p = NSEvent.mouseLocation;
    return fabs(p.x - NSMidX(screen)) < 124 && p.y >= NSMaxY(screen) - 9;
}
- (void)revealPreview {
    _hoverPending = NO;
    if (!_panel.visible && self.atTopEdge && !_waitingForExit) _send(_bindings.peek);
}
- (BOOL)overPreview {
    NSRect area = NSInsetRect(_panel.frame, -5, -8);
    area.size.height += 56;
    return NSPointInRect(NSEvent.mouseLocation, area);
}
- (void)expirePreview {
    _leavePending = NO;
    if (_kind == CapturePreview && !_interactive && !self.overPreview) _send(_bindings.dismiss);
}
- (void)pointerMoved {
    if (_panel.isVisible) {
        if (_kind == CapturePreview && !_interactive && !_leavePending && !self.overPreview) {
            _leavePending = YES;
            [self performSelector:@selector(expirePreview) withObject:nil afterDelay:.25];
        }
        return;
    }
    if (!self.atTopEdge) { _waitingForExit = NO; return; }
    if (_waitingForExit || _hoverPending) return;
    _hoverPending = YES;
    [self performSelector:@selector(revealPreview) withObject:nil afterDelay:.18];
}
- (void)setHover:(BOOL)enabled {
    if (!enabled) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self];
        _hoverPending = NO;
        _leavePending = NO;
        if (_globalMovement) [NSEvent removeMonitor:_globalMovement];
        if (_localMovement) [NSEvent removeMonitor:_localMovement];
        _globalMovement = nil;
        _localMovement = nil;
        return;
    }
    __weak CaptureController *weakSelf = self;
    _globalMovement = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskMouseMoved
        handler:^(NSEvent *event) { [weakSelf pointerMoved]; }];
    _localMovement = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved
        handler:^NSEvent *(NSEvent *event) { [weakSelf pointerMoved]; return event; }];
}
- (BOOL)configure:(CaptureBindings)bindings menuBar:(BOOL)menu enabled:(BOOL)shortcut hover:(BOOL)edge {
    _bindings = bindings;
    [self setMenuBar:menu];
    if (shortcut != _shortcutRequested) {
        _shortcutRequested = shortcut;
        if (shortcut) [self registerShortcut];
        else [self removeShortcut];
    }
    if (edge != (_localMovement != nil)) [self setHover:edge];
    return _key != NULL;
}

- (void)prepare:(NSSize)size appearance:(NSAppearance *)appearance {
    if (!_panel) {
        _panel = [[QuickPanel alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO];
        _panel.delegate = self;
        _panel.floatingPanel = YES;
        _panel.releasedWhenClosed = NO;
        _panel.hidesOnDeactivate = NO;
        _panel.becomesKeyOnlyIfNeeded = NO;
        _panel.level = NSStatusWindowLevel;
        _panel.opaque = NO;
        _panel.backgroundColor = NSColor.clearColor;
        _panel.contentView.wantsLayer = YES;
        _panel.contentView.layer.masksToBounds = YES;
        _panel.contentView.layer.cornerCurve = kCACornerCurveContinuous;
        _panel.hasShadow = YES;
        _panel.animationBehavior = NSWindowAnimationBehaviorNone;
        _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
            NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle |
            NSWindowCollectionBehaviorTransient;
        _panel.acceptsMouseMovedEvents = YES;
    }
    if (!NSEqualSizes(size, _panel.contentView.bounds.size)) [_panel setContentSize:size];
    _panel.appearance = appearance;
}
- (void)watchOutsideClicks {
    if (_localClick) return;
    __weak CaptureController *weakSelf = self;
    NSEventMask clicks = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
    _globalClick = [NSEvent addGlobalMonitorForEventsMatchingMask:clicks handler:^(NSEvent *event) {
        CaptureController *owner = weakSelf;
        if (owner && owner.kind != CaptureHidden && !owner.choosingList) owner.send(owner.bindings.dismiss);
    }];
    _localClick = [NSEvent addLocalMonitorForEventsMatchingMask:clicks handler:^NSEvent *(NSEvent *event) {
        CaptureController *owner = weakSelf;
        if (owner && !owner.choosingList && event.window != owner.panel && event.window != owner.item.button.window) {
            owner.send(owner.bindings.dismiss);
        }
        return event;
    }];
}
- (void)windowDidBecomeKey:(NSNotification *)note { _interactive = YES; }
- (void)windowDidResignKey:(NSNotification *)note {
    if (_kind != CaptureHidden && !_choosingList && _interactive) _send(_bindings.dismiss);
}

- (void)present:(CaptureKind)kind input:(NSView *)input focus:(BOOL)focus {
    BOOL opening = _kind != kind || !_panel.isVisible;
    _kind = kind;
    BOOL menu = kind == CaptureMenu;
    if (opening) {
        _interactive = kind != CapturePreview;
        _panel.title = menu ? @"Today MD Menu" : @"Quick Add";
        _panel.contentView.layer.cornerRadius = menu ? 23 : 25;
        [_item.button highlight:menu];
        [self watchOutsideClicks];
    }
    NSWindow *anchor = menu ? _item.button.window : nil;
    NSScreen *screen = anchor.screen ?: (opening ? self.pointerScreen : _panel.screen);
    if (!screen) screen = NSScreen.mainScreen;
    NSRect room = screen.visibleFrame;
    NSRect frame = _panel.frame;
    CGFloat center = anchor ? NSMidX(anchor.frame) : NSMidX(screen.frame);
    CGFloat x = MAX(NSMinX(room) + 6, MIN(NSMaxX(room) - frame.size.width - 6, center - frame.size.width / 2));
    CGFloat y = NSMaxY(room) - (menu ? 5 : 6) - frame.size.height;
    [_panel setFrameOrigin:NSMakePoint(round(x), round(MAX(NSMinY(room), y)))];
    if (opening) [_panel orderFrontRegardless];
    if (focus || (opening && _interactive)) {
        [_panel makeKeyWindow];
        [_panel makeFirstResponder:input];
    }
    [_panel displayIfNeeded];
    if (opening) [_panel invalidateShadow];
}
- (void)hide {
    if (_kind == CaptureHidden) return;
    _kind = CaptureHidden;
    // Suppress a second preview only when dismissed on the trigger itself.
    // Closing a menu elsewhere must allow the next trip to the top edge.
    _waitingForExit = self.atTopEdge;
    _interactive = NO;
    if (_localClick) [NSEvent removeMonitor:_localClick];
    if (_globalClick) [NSEvent removeMonitor:_globalClick];
    _localClick = nil;
    _globalClick = nil;
    [_item.button highlight:NO];
    [_panel makeFirstResponder:nil];
    [_panel orderOut:nil];
}
- (void)stop {
    [self hide];
    [self setHover:NO];
    [self setMenuBar:NO];
    [self removeShortcut];
    _panel.delegate = nil;
    [_panel close];
    _panel = nil;
}
@end
