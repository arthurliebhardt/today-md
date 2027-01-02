#import <AppKit/AppKit.h>
#import <CoreServices/CoreServices.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "capture.h"
#import "week.h"
#import "calendar.h"
#import "folder.h"
#import "swift.h"
#import "update.h"
#import <uuid/uuid.h>

// The main thread stays on the Blood stack. AppKit queues target/action events
// and returns them one at a time, so no Swift or Objective-C model is needed.
typedef struct { uint64_t token, source, length; } Event;
typedef struct { uint64_t start, end; } TDByteRange;
typedef struct { double width, height; uint64_t dark; } Window;
typedef struct { double radius, shadow; uint32_t fill, stroke; double line; } Surface;
typedef struct { double size, weight; uint32_t color, flags; } Ink;
typedef struct { uint64_t start, end; Ink ink; } TextRun;
typedef struct { uint64_t token, alternate, drag; double radius; uint64_t minutes; } Action;
#define TEXT(key) const uint8_t *key, size_t key##Len
#define STR(key) string(key, key##Len)
static NSString *string(const uint8_t *bytes, size_t length) {
    return [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
}

static NSColor *color(uint32_t rgba) {
    return [NSColor colorWithSRGBRed:(rgba >> 24) / 255.0 green:((rgba >> 16) & 255) / 255.0
                                blue:((rgba >> 8) & 255) / 255.0 alpha:(rgba & 255) / 255.0];
}

static NSFont *font(Ink ink) {
    return (ink.flags & 8) ? [NSFont monospacedSystemFontOfSize:ink.size weight:ink.weight]
                           : [NSFont systemFontOfSize:ink.size weight:ink.weight];
}

static NSPasteboardType const dragType = @"com.today-md.blood.local";
static void wake(void);
static void emit(uint64_t token, uint64_t source, NSString *value);

@interface Canvas : NSView
@property NSUInteger cursor;
@property uint64_t documentID;
@property CGFloat lastOffset;
@property uint64_t drop;
@property CAShapeLayer *guide;
@end

// Keep the landscape proportional, including in wide and full-screen windows.
@interface Backdrop : NSView
@property NSImage *image;
@end

static void drawCover(NSImage *image, NSRect bounds) {
    if (!image) return;
    NSSize size = image.size;
    CGFloat scale = MAX(bounds.size.width / size.width, bounds.size.height / size.height);
    CGFloat width = ceil(size.width * scale), height = ceil(size.height * scale);
    [image drawInRect:NSMakeRect((bounds.size.width - width) * .5, (bounds.size.height - height) * .18, width, height)];
}

@implementation Backdrop
- (void)drawRect:(NSRect)dirty { drawCover(_image, self.bounds); }
@end

@interface Host : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate, NSTextViewDelegate, NSMenuItemValidation>
@property NSWindow *window;
@property NSWindow *sheet;
@property CaptureController *capture;
@property Canvas *captureRoot;
@property(weak) TDWeekGrid *weekGrid;
@property NSDate *minuteAt;
@property uint64_t tick;
@property TDCalendars *calendars;
@property NSDate *calendarAt;
@property uint64_t calendarChanged;
@property Canvas *root;
@property Canvas *current;
@property NSMutableArray<Canvas *> *parents;
@property NSMutableArray<NSValue *> *events;
@property NSMutableArray<NSData *> *values;
@property NSData *payload;
@property Backdrop *wallpaper;
@property NSImage *day;
@property NSImage *night;
@property NSMenu *popup;
@property uint64_t selection;
@property NSMutableDictionary<NSString *, NSView *> *inputs;
@property NSScrollView *notes;
@property uint64_t noteTask;
@property BOOL noteSource;
@property NSMutableDictionary<NSString *, NSMenu *> *menus;
@property NSMutableDictionary<NSString *, NSNumber *> *boardKeys;
@property NSMutableDictionary<NSString *, NSNumber *> *noteKeys;
@property NSArray<NSString *> *terms;
@property NSString *scrollKey;
@property BOOL resetScroll;
@property BOOL showingSheet;
@property BOOL needsCommit;
@property NSDate *saveAt;
@property NSDate *scanAt;
@property NSString *archive;
@property FSEventStreamRef watcher;
@property TDFolderWatch *shared;
@property TDUpdates *updates;
@property NSDate *syncAt;
@property BOOL dirty;
@property uint64_t escape;
@property uint64_t submit;
@property uint64_t undo;
@property uint64_t redo;
@end

static Host *host;
// Holds a result while no window exists, as in a command-line test.
static NSData *detached;

static void emit(uint64_t token, uint64_t source, NSString *value) {
    if (!token) return;
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data;
    Event e = { token, source, data.length };
    [host.events addObject:[NSValue valueWithBytes:&e objCType:@encode(Event)]];
    [host.values addObject:data];
    wake();
}

static void wake(void) {
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
        modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
}

@implementation Canvas
- (BOOL)isFlipped { return YES; }
- (void)didScroll:(NSNotification *)notice {
    NSClipView *clip = notice.object;
    // Blood keeps at least 240 points of extra content on each side.
    if (!host.current && !host.dirty && fabs(clip.bounds.origin.y - _lastOffset) >= 120) {
        host.dirty = YES;
        wake();
    }
}
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    if (self == host.root) { host.dirty = YES; wake(); }
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (!sender.draggingSource || !_drop) return NSDragOperationNone;
    return [self draggingUpdated:sender];
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    if (!sender.draggingSource || !_drop) return NSDragOperationNone;
    if (!_guide) {
        _guide = [CAShapeLayer layer];
        _guide.fillColor = NSColor.controlAccentColor.CGColor;
        _guide.cornerRadius = 1.5;
        _guide.zPosition = 100;
        [self.layer addSublayer:_guide];
    }
    _guide.frame = NSMakeRect(5, 0, MAX(1, self.bounds.size.width - 10), 3);
    return NSDragOperationMove;
}
- (void)draggingExited:(id<NSDraggingInfo>)sender { [_guide removeFromSuperlayer]; _guide = nil; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    [self draggingExited:sender];
    if (!sender.draggingSource || !_drop) return NO;
    uint64_t source = [[sender.draggingPasteboard stringForType:dragType] longLongValue];
    if (!source) return NO;
    emit(_drop, source, nil);
    return YES;
}
@end

// Transparent AppKit buttons give composite rows a single accessible action.
// A card can also be the source of a private, in-process drag.
@interface HitButton : NSButton <NSDraggingSource>
@property Action binding;
@property NSTrackingArea *tracking;
@property(nonatomic) BOOL hovered;
@end

@implementation HitButton
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
    self.hovered = NO;
}
- (void)setHovered:(BOOL)value {
    _hovered = value;
    self.needsDisplay = YES;
}
- (void)mouseEntered:(NSEvent *)event { self.hovered = YES; }
- (void)mouseExited:(NSEvent *)event { self.hovered = NO; }
- (void)drawRect:(NSRect)dirty {
    if (!self.isHighlighted && !_hovered) return;
    [[NSColor.labelColor colorWithAlphaComponent:self.isHighlighted ? .11 : .055] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:_binding.radius yRadius:_binding.radius] fill];
}
- (void)rightMouseDown:(NSEvent *)event {
    if (_binding.alternate) emit(_binding.alternate, 0, nil);
    else [super rightMouseDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagControl) { [self rightMouseDown:event]; return; }
    if (!_binding.drag) { [super mouseDown:event]; return; }
    for (;;) {
        NSEvent *next = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        if (!next) return;
        NSPoint p = next.locationInWindow;
        if (next.type == NSEventTypeLeftMouseUp) {
            if (NSPointInRect([self convertPoint:p fromView:nil], self.bounds)) {
                NSEventModifierFlags mods = event.modifierFlags;
                uint64_t selection = (mods & NSEventModifierFlagShift) ? 1 :
                    (mods & NSEventModifierFlagCommand) ? 2 : 0;
                emit(_binding.token, selection, nil);
            }
            return;
        }
        if (hypot(p.x - event.locationInWindow.x, p.y - event.locationInWindow.y) < 4) continue;
        NSPasteboardItem *item = [NSPasteboardItem new];
        [item setString:@(_binding.drag).stringValue forType:dragType];
        if (_binding.minutes) [item setString:@(_binding.minutes).stringValue forType:TDDragMinutes];
        NSDraggingItem *drag = [[NSDraggingItem alloc] initWithPasteboardWriter:item];
        NSView *v = self.superview;
        NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
        [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
        NSImage *image = [[NSImage alloc] initWithSize:v.bounds.size];
        [image addRepresentation:rep];
        [drag setDraggingFrame:[self convertRect:v.bounds fromView:v] contents:image];
        [self beginDraggingSessionWithItems:@[drag] event:next source:self];
        return;
    }
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)s sourceOperationMaskForDraggingContext:(NSDraggingContext)c {
    return c == NSDraggingContextWithinApplication ? NSDragOperationMove : NSDragOperationNone;
}
@end

@interface Input : NSTextField
@property uint64_t token;
@property uint64_t accept;
@property BOOL multiline;
@end
@implementation Input
@end

static NSAttributedStringKey const StepMarker = @"TodayMDStepMarker";

@interface Editor : NSTextView
@property uint64_t token;
@property NSUndoManager *history;
@property BOOL applyingEdit;
@property Ink body;
@property(copy) NSString *painted;
@property NSArray<NSString *> *highlights;
@property NSRange editingLines;
@property BOOL hasSteps;
@end
@implementation Editor
- (NSUndoManager *)undoManager {
    if (!_history) _history = [NSUndoManager new];
    return _history;
}
- (void)revealSyntax:(BOOL)focused {
    if (host.noteSource || self.hasMarkedText) return;
    NSRange selection = self.selectedRange;
    NSRange lines = NSMakeRange(0, 0);
    if (focused && selection.location != NSNotFound && NSMaxRange(selection) <= self.string.length) {
        lines = [self.string lineRangeForRange:selection];
    }
    if (NSEqualRanges(lines, _editingLines)) return;
    _editingLines = lines;
    _painted = nil;
    if (!host.current && !host.dirty && host.window) {
        host.dirty = YES;
        wake();
    }
}
- (BOOL)becomeFirstResponder {
    BOOL accepted = [super becomeFirstResponder];
    if (accepted) [self revealSyntax:YES];
    return accepted;
}
- (BOOL)resignFirstResponder {
    BOOL accepted = [super resignFirstResponder];
    if (accepted) [self revealSyntax:NO];
    return accepted;
}
- (void)stepsInRect:(NSRect)box visit:(void (^)(NSRange marker, NSRect bounds, BOOL checked, BOOL *stop))visit {
    if (!_hasSteps || !self.string.length) return;
    NSPoint origin = self.textContainerOrigin;
    NSLayoutManager *layout = self.layoutManager;
    NSRange glyphs = [layout glyphRangeForBoundingRect:NSOffsetRect(box, -origin.x, -origin.y)
                                       inTextContainer:self.textContainer];
    if (!glyphs.length) return;
    NSRange text = [layout characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
    NSRange lines = [self.string lineRangeForRange:text];
    [self.textStorage enumerateAttribute:StepMarker inRange:lines options:0
        usingBlock:^(NSNumber *value, NSRange marker, BOOL *stop) {
            if (!value || marker.length != 5) return;
            NSRange glyphRange = [layout glyphRangeForCharacterRange:marker actualCharacterRange:NULL];
            NSRect r = [layout boundingRectForGlyphRange:glyphRange inTextContainer:self.textContainer];
            r = NSOffsetRect(r, origin.x, origin.y);
            if (NSIntersectsRect(box, r)) visit(marker, r, value.boolValue, stop);
        }];
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if (host.noteSource) return;
    [self stepsInRect:dirty visit:^(NSRange marker, NSRect r, BOOL checked, BOOL *stop) {
        CGFloat side = round(MIN(17, self.body.size));
        NSRect square = NSMakeRect(round(NSMidX(r) - side/2), round(NSMidY(r) - side/2), side, side);
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(square, .75, .75)
                                                          xRadius:3.5 yRadius:3.5];
        path.lineWidth = 1.4;
        if (checked) {
            [NSColor.controlAccentColor setFill];
            [path fill];
            NSBezierPath *tick = [NSBezierPath bezierPath];
            [tick moveToPoint:NSMakePoint(square.origin.x + side*.24, square.origin.y + side*.51)];
            [tick lineToPoint:NSMakePoint(square.origin.x + side*.44, square.origin.y + side*.70)];
            [tick lineToPoint:NSMakePoint(square.origin.x + side*.77, square.origin.y + side*.31)];
            tick.lineWidth = 1.6;
            tick.lineCapStyle = NSLineCapStyleRound;
            tick.lineJoinStyle = NSLineJoinStyleRound;
            [NSColor.whiteColor setStroke];
            [tick stroke];
        } else {
            [NSColor.secondaryLabelColor setStroke];
            [path stroke];
        }
    }];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self stepsInRect:self.visibleRect visit:^(NSRange marker, NSRect r, BOOL checked, BOOL *stop) {
        [self addCursorRect:r cursor:NSCursor.pointingHandCursor];
    }];
}
- (void)mouseDown:(NSEvent *)event {
    if (!_hasSteps || self.hasMarkedText || event.clickCount != 1 ||
        (event.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand | NSEventModifierFlagOption))) {
        [super mouseDown:event];
        return;
    }
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    __block NSRange mark = NSMakeRange(NSNotFound, 0);
    __block BOOL done = NO;
    [self stepsInRect:NSMakeRect(p.x - 1, p.y - 1, 2, 2) visit:^(NSRange marker, NSRect r, BOOL checked, BOOL *stop) {
        mark = NSMakeRange(marker.location + 3, 1);
        done = checked;
        *stop = YES;
    }];
    if (mark.location == NSNotFound) { [super mouseDown:event]; return; }
    // A native, single-character text edit preserves selection, undo, and the
    // exact source text that Blood uses for the rest of the checklist.
    NSRange selection = self.selectedRange;
    [self.window makeFirstResponder:self];
    [self breakUndoCoalescing];
    [self insertText:done ? @" " : @"x" replacementRange:mark];
    [self breakUndoCoalescing];
    self.selectedRange = selection;
}
@end

@implementation Host
- (void)send:(id)sender { emit([sender tag], 0, nil); }
- (void)choose:(id)sender { _selection = [sender tag]; }
- (void)controlTextDidChange:(NSNotification *)n {
    Input *field = n.object;
    emit(field.token, 0, field.stringValue);
}
- (void)textDidChange:(NSNotification *)n {
    Editor *editor = n.object;
    if (!editor.applyingEdit) emit(editor.token, 0, editor.string);
}
- (void)textViewDidChangeSelection:(NSNotification *)n {
    Editor *editor = n.object;
    if (editor.window.firstResponder == editor) [editor revealSyntax:YES];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)action {
    Input *field = (Input *)control;
    if (action == @selector(insertNewline:) && (field.accept || _submit)) {
        // Shift-Return in the Workspace field adds a task and opens its note.
        BOOL shift = field.multiline && (NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift);
        emit(field.accept ?: _submit, shift, nil);
        return YES;
    }
    if (action == @selector(insertTab:) && field.nextKeyView && field.nextKeyView.window == control.window) {
        return [control.window makeFirstResponder:field.nextKeyView];
    }
    if (action == @selector(cancelOperation:) && _escape) {
        emit(field.window == _capture.panel ? _capture.bindings.cancel : _escape, 0, nil);
        return YES;
    }
    return NO;
}
- (void)cancelOperation:(id)sender {
    emit(_capture.panel.isKeyWindow ? _capture.bindings.cancel : _escape, 0, nil);
}
- (NSUndoManager *)textHistory {
    NSResponder *responder = NSApp.keyWindow.firstResponder;
    return [responder isKindOfClass:NSTextView.class] ? responder.undoManager : nil;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(stepBack:)) return self.textHistory ? self.textHistory.canUndo : _undo != 0;
    if (item.action == @selector(checkForUpdates:)) { item.hidden = !_updates.ready; return _updates.canCheck; }
    if (item.action == @selector(stepForward:)) return self.textHistory ? self.textHistory.canRedo : _redo != 0;
    return YES;
}
- (void)checkForUpdates:(id)sender { [_updates check]; }
- (void)stepBack:(id)sender {
    if (self.textHistory) [self.textHistory undo];
    else emit(_undo, 0, nil);
}
- (void)stepForward:(id)sender {
    if (self.textHistory) [self.textHistory redo];
    else emit(_redo, 0, nil);
}
- (void)windowDidResize:(NSNotification *)n {
    if (n.object == _window) {
        _wallpaper.needsDisplay = YES;
        if (!_dirty) { _dirty = YES; wake(); }
    }
}
- (void)windowDidBecomeKey:(NSNotification *)n { _dirty = YES; wake(); }
- (void)applicationWillResignActive:(NSNotification *)n {
    if (_saveAt) { _saveAt = NSDate.distantPast; wake(); }
}
- (void)applicationDidBecomeActive:(NSNotification *)n {
    if (_shared) { _syncAt = [NSDate dateWithTimeIntervalSinceNow:.5]; wake(); }
    if (_calendars) _calendarAt = [NSDate dateWithTimeIntervalSinceNow:.25];
    if (_archive) {
        _scanAt = [NSDate dateWithTimeIntervalSinceNow:.15];
        wake();
    }
}
- (BOOL)windowShouldClose:(NSWindow *)window {
    if (window == _window && _capture.hasStatusItem) {
        emit(_capture.bindings.hide, 0, nil);
        return NO;
    }
    if (window != _window || !_needsCommit) return YES;
    emit(1, 0, nil);
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (!_capture && !_needsCommit) return NSTerminateNow;
    // Let Blood finish the save outside the AppKit callback. It can keep
    // the window open if a write fails or the title is still blank.
    emit(1, 0, nil);
    return NSTerminateCancel;
}
- (void)windowWillClose:(NSNotification *)n {
    if (n.object == _window) emit(1, 0, nil);
}
- (void)dayChanged:(NSNotification *)n {
    _dirty = YES;
    if (_calendars) _calendarAt = NSDate.distantPast;
    if (_tick) _minuteAt = NSDate.distantPast;
    wake();
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag {
    [_window makeKeyAndOrderFront:nil];
    return YES;
}
@end

static NSMenu *makeMenu(NSString *title) {
    NSMenuItem *item = [NSApp.mainMenu addItemWithTitle:title action:nil keyEquivalent:@""];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    item.submenu = menu;
    host.menus[title] = menu;
    return menu;
}

static void systemMenus(void) {
    NSApp.mainMenu = [NSMenu new];
    NSMenu *app = makeMenu(@"Today MD");
    [app addItemWithTitle:@"About Today MD" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItemWithTitle:@"Check for Updates…" action:@selector(checkForUpdates:) keyEquivalent:@""].target = host;
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Hide Today MD" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Quit Today MD" action:@selector(terminate:) keyEquivalent:@"q"];
    makeMenu(@"File");
    NSMenu *edit = makeMenu(@"Edit");
    [edit addItemWithTitle:@"Undo" action:@selector(stepBack:) keyEquivalent:@"z"].target = host;
    [edit addItemWithTitle:@"Redo" action:@selector(stepForward:) keyEquivalent:@"Z"].target = host;
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    makeMenu(@"View");
    NSMenu *window = makeMenu(@"Window");
    [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    [window addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    NSApp.windowsMenu = window;
}

// Liquid Glass needs macOS 26. Earlier systems get the standard blurred
// material with the same shape, tint and content.
@interface GlassPane : NSVisualEffectView
@property Canvas *contentView;
@end
@implementation GlassPane
@end

static BOOL plainGlass = NO;
static BOOL liquidGlass(void) {
    if (@available(macOS 26.0, *)) return !plainGlass;
    return NO;
}

static Canvas *rootCanvas(NSWindow *window) {
    Canvas *root = [[Canvas alloc] initWithFrame:window.contentView.bounds];
    root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    if (@available(macOS 26.0, *)) if (liquidGlass()) {
        NSGlassEffectContainerView *container = [[NSGlassEffectContainerView alloc] initWithFrame:window.contentView.bounds];
        container.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        container.contentView = root;
        [window.contentView addSubview:container];
        return root;
    }
    [window.contentView addSubview:root];
    return root;
}

uint64_t td_integrations(const CaptureBindings *bindings, uint64_t menu, uint64_t shortcut, uint64_t hover) {
    @autoreleasepool {
        if (!host.window) return 0;
        if (!host.capture) {
            host.capture = [[CaptureController alloc] initWithSender:^(uint64_t token) { emit(token, 0, nil); }];
        }
        return [host.capture configure:*bindings menuBar:menu != 0 enabled:shortcut != 0 hover:hover != 0];
    }
}

void td_stop_capture(void) {
    @autoreleasepool {
        [host.capture stop];
        host.captureRoot = nil;
        host.capture = nil;
    }
}

void td_workspace(uint64_t show) {
    @autoreleasepool {
        if (!host.window) return;
        if (!show) { [host.window orderOut:nil]; return; }
        [host.capture hide];
        [NSApp unhideWithoutActivation];
        if (host.window.isMiniaturized) [host.window deminiaturize:nil];
        [host.window makeKeyAndOrderFront:nil];
        // The user explicitly chose Open. Unlike the passive panels, the
        // workspace must become active even when another app owns focus.
        [NSApp activateIgnoringOtherApps:YES];
    }
}

void td_quit(void) { if (host.window) emit(1, 0, nil); }

void td_open(double width, double height, double minWidth, double minHeight) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        host = [Host new];
        NSApp.delegate = host;
        host.events = [NSMutableArray array];
        host.values = [NSMutableArray array];
        host.parents = [NSMutableArray array];
        host.inputs = [NSMutableDictionary dictionary];
        host.menus = [NSMutableDictionary dictionary];
        host.boardKeys = [NSMutableDictionary dictionary];
        host.noteKeys = [NSMutableDictionary dictionary];
        systemMenus();
        [NSApp finishLaunching];
        [NSWindow setAllowsAutomaticWindowTabbing:NO];
        NSRect screen = NSScreen.mainScreen.visibleFrame;
        NSRect rect = NSMakeRect(0, 0, MIN(width, screen.size.width - 32), MIN(height, screen.size.height - 32));
        NSWindow *w = [[NSWindow alloc] initWithContentRect:rect
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                      NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
            backing:NSBackingStoreBuffered defer:NO];
        host.window = w;
        w.releasedWhenClosed = NO;
        w.title = @"Today MD";
        w.titleVisibility = NSWindowTitleHidden;
        w.toolbar = [[NSToolbar alloc] initWithIdentifier:@"Main"];
        w.toolbarStyle = NSWindowToolbarStyleUnified;
        w.titlebarAppearsTransparent = YES;
        w.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
        w.minSize = NSMakeSize(minWidth, minHeight);
        w.delegate = host;
        [w center];
        host.wallpaper = [[Backdrop alloc] initWithFrame:w.contentView.bounds];
        host.wallpaper.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        host.wallpaper.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
        host.day = [NSBundle.mainBundle imageForResource:@"Daybreak"];
        host.night = [NSBundle.mainBundle imageForResource:@"BlueHour"];
        host.wallpaper.image = host.day;
        [w.contentView addSubview:host.wallpaper];
        host.root = rootCanvas(w);
        [NSNotificationCenter.defaultCenter addObserver:host selector:@selector(dayChanged:)
            name:NSCalendarDayChangedNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:host selector:@selector(dayChanged:)
            name:NSSystemTimeZoneDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:host selector:@selector(dayChanged:)
            name:NSSystemClockDidChangeNotification object:nil];
        [w makeKeyAndOrderFront:nil];
        host.updates = [TDUpdates new];
        [host.updates start];
    }
}

void td_defer_save(void) {
    @autoreleasepool { host.saveAt = [NSDate dateWithTimeIntervalSinceNow:.35]; }
}

// Match shortcuts to the current responder. The field editor for a title,
// list or search query always keeps native text selection and deletion.
static uint64_t shortcut(NSEvent *event) {
    NSResponder *responder = NSApp.keyWindow.firstResponder;
    BOOL note = [responder isKindOfClass:Editor.class];
    if (!note && [responder isKindOfClass:NSTextView.class]) return 0;
    if (note && [(NSTextView *)responder hasMarkedText]) return 0;
    NSEventModifierFlags mods = event.modifierFlags;
    if (mods & (NSEventModifierFlagOption | NSEventModifierFlagControl)) return 0;
    BOOL shift = (mods & NSEventModifierFlagShift) != 0;
    NSString *key = nil;
    if (mods & NSEventModifierFlagCommand) {
        key = shift ? event.charactersIgnoringModifiers.uppercaseString : event.charactersIgnoringModifiers.lowercaseString;
        if (event.keyCode == 36) key = shift ? @"shift-command-return" : @"command-return";
    } else if (event.keyCode == 48) key = shift ? @"backtab" : @"tab";
    else if (!shift && (event.keyCode == 51 || event.keyCode == 117)) key = @"delete";
    else if (!shift && event.keyCode == 36) key = @"return";
    else if (event.keyCode == 125) key = shift ? @"shift-down" : @"down";
    else if (event.keyCode == 126) key = shift ? @"shift-up" : @"up";
    else if (!note && !shift && event.charactersIgnoringModifiers.length == 1) {
        key = [@"key-" stringByAppendingString:event.charactersIgnoringModifiers.lowercaseString];
    }
    return key ? [(note ? host.noteKeys : host.boardKeys)[key] unsignedLongLongValue] : 0;
}

void td_shortcut(TEXT(key), uint64_t token, uint64_t notes) {
    @autoreleasepool {
        NSMutableDictionary *bindings = notes ? host.noteKeys : host.boardKeys;
        bindings[STR(key)] = @(token);
    }
}

// A directory event and an editor's atomic rename can arrive separately.
// Batch them on the main queue and let Blood read the settled documents.
static void archiveChanged(ConstFSEventStreamRef stream, void *unused, size_t count,
                           void *paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
    @autoreleasepool {
        if (stream != host.watcher) return;
        NSArray<NSString *> *files = (__bridge NSArray *)paths;
        for (size_t i = 0; i < count; ++i) {
            NSString *file = files[i];
            BOOL rescan = flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged);
            if (!rescan && (![file.pathExtension.lowercaseString isEqualToString:@"md"] ||
                [file.lastPathComponent hasPrefix:@"."])) continue;
            // FSEvents can spell /var and /tmp with their /private prefix.
            NSString *parent = file.stringByDeletingLastPathComponent;
            if (!rescan && ![parent isEqualToString:host.archive] &&
                ![parent.stringByResolvingSymlinksInPath isEqualToString:host.archive]) continue;
            host.scanAt = [NSDate dateWithTimeIntervalSinceNow:.45];
            wake();
            break;
        }
    }
}

void td_watch_archive(TEXT(path)) {
    @autoreleasepool {
        if (host.watcher) {
            FSEventStreamStop(host.watcher);
            FSEventStreamInvalidate(host.watcher);
            FSEventStreamRelease(host.watcher);
            host.watcher = NULL;
        }
        host.archive = nil;
        host.scanAt = nil;
        if (!pathLen) return;
        host.archive = STR(path).stringByStandardizingPath.stringByResolvingSymlinksInPath;
        FSEventStreamRef stream = FSEventStreamCreate(NULL, archiveChanged, NULL,
            (__bridge CFArrayRef)@[host.archive], kFSEventStreamEventIdSinceNow, .20,
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagIgnoreSelf);
        if (!stream) return;
        FSEventStreamSetDispatchQueue(stream, dispatch_get_main_queue());
        if (FSEventStreamStart(stream)) host.watcher = stream;
        else { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); }
    }
}

void td_sync_after(double seconds) {
    @autoreleasepool {
        host.syncAt = [NSDate dateWithTimeIntervalSinceNow:seconds];
    }
}

void td_watch_sync(TEXT(path)) {
    @autoreleasepool {
        [host.shared stop];
        host.shared = nil;
        host.syncAt = nil;
        if (!host.window || !pathLen) return;
        host.shared = [[TDFolderWatch alloc] initWithPath:STR(path) changed:^{
            host.syncAt = [NSDate dateWithTimeIntervalSinceNow:1];
            wake();
        }];
    }
}

uint64_t td_unix_time(void) {
    return (uint64_t)time(NULL);
}

uint64_t td_civil_minute(uint64_t seconds) {
    @autoreleasepool {
        NSDate *instant = [NSDate dateWithTimeIntervalSince1970:seconds];
        return (uint64_t)floor((seconds + (double)[NSTimeZone.defaultTimeZone secondsFromGMTForDate:instant]) / 60);
    }
}

// 2 is the search field, 1 any other text and 0 the window itself.
uint64_t td_typing(void) {
    @autoreleasepool {
        NSResponder *responder = host.window.firstResponder;
        if (![responder isKindOfClass:NSTextView.class]) return 0;
        NSTextField *search = (NSTextField *)host.inputs[@"search"];
        return search.currentEditor && search.currentEditor == responder ? 2 : 1;
    }
}

uint64_t td_local_minute(void) {
    @autoreleasepool {
        NSDate *instant = NSDate.date;
        return (uint64_t)floor((instant.timeIntervalSince1970 + [NSTimeZone.defaultTimeZone secondsFromGMTForDate:instant]) / 60);
    }
}

void td_uuid(uint8_t *dest, size_t length) {
    uuid_t bytes;
    uuid_string_t text;
    uuid_generate_random(bytes);
    uuid_unparse_upper(bytes, text);
    if (length == 36) memcpy(dest, text, length);
}

void td_meeting_link(TEXT(link)) {
    @autoreleasepool {
        if (!host.window) return;
        NSURL *url = [NSURL URLWithString:STR(link)];
        if (url.host.length && [@[@"https",@"http"] containsObject:url.scheme.lowercaseString]) {
            [NSWorkspace.sharedWorkspace openURL:url];
        }
    }
}

void td_calendar_privacy(void) {
    @autoreleasepool {
        if (host.window) [NSWorkspace.sharedWorkspace openURL:
            [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"]];
    }
}

void td_stop_calendar(void) {
    @autoreleasepool {
        [host.calendars stop];
        host.calendars = nil;
        host.calendarAt = nil;
    }
}

void td_query_calendar(TEXT(request), uint64_t changed, uint64_t feed) {
    @autoreleasepool {
        if (!host.window) return;
        host.calendarChanged = changed;
        if (!host.calendars) {
            host.calendars = [TDCalendars new];
            host.calendars.changed = ^{
                host.calendarAt = [NSDate dateWithTimeIntervalSinceNow:.3];
                wake();
            };
        }
        host.calendars.received = ^(uint64_t number, NSString *data) { emit(feed,number,data); };
        [host.calendars query:[NSData dataWithBytes:request length:requestLen]];
    }
}

uint64_t td_write_calendar(TEXT(change)) {
    @autoreleasepool {
        if (!host.calendars) return 0;
        host.payload = [host.calendars applyChange:[NSData dataWithBytes:change length:changeLen]];
        return host.payload.length;
    }
}

uint64_t td_swift_blocks(uint64_t today) {
    @autoreleasepool {
        if (!host.calendars) return 0;
        host.payload = [host.calendars swiftBlocksFrom:today];
        return host.payload.length;
    }
}

void td_plan_clock(uint64_t tick, uint64_t active) {
    @autoreleasepool {
        if (!host.window) return;
        host.tick = tick;
        if (!active || !host.window.isVisible || host.window.isMiniaturized) host.minuteAt = nil;
        else if (!host.minuteAt) {
            host.minuteAt = [NSDate dateWithTimeIntervalSinceNow:60.05 - fmod(NSDate.date.timeIntervalSince1970,60)];
        }
    }
}

Event td_next(uint64_t idle, uint64_t refresh, uint64_t sync) {
    while (true) {
        @autoreleasepool {
            if (host.events.count) {
                Event e;
                [host.events.firstObject getValue:&e size:sizeof(e)];
                host.payload = host.values.firstObject;
                [host.events removeObjectAtIndex:0];
                [host.values removeObjectAtIndex:0];
                return e;
            }
            if (host.saveAt && host.saveAt.timeIntervalSinceNow <= 0) {
                host.saveAt = nil;
                return (Event){idle, 0, 0};
            }
            if (host.scanAt && host.scanAt.timeIntervalSinceNow <= 0) {
                host.scanAt = nil;
                return (Event){refresh, 0, 0};
            }
            if (host.syncAt && host.syncAt.timeIntervalSinceNow <= 0) {
                host.syncAt = nil;
                return (Event){sync, 0, 0};
            }
            if (host.minuteAt && host.minuteAt.timeIntervalSinceNow <= 0) {
                host.minuteAt = nil;
                return (Event){host.tick, 0, 0};
            }
            if (host.calendarAt && host.calendarAt.timeIntervalSinceNow <= 0) {
                host.calendarAt = nil;
                return (Event){host.calendarChanged, 0, 0};
            }
            if (host.dirty) { host.dirty = NO; return (Event){0}; }
            NSDate *deadline = host.saveAt ?: NSDate.distantFuture;
            if (host.scanAt) deadline = [deadline earlierDate:host.scanAt];
            if (host.syncAt) deadline = [deadline earlierDate:host.syncAt];
            if (host.minuteAt) deadline = [deadline earlierDate:host.minuteAt];
            if (host.calendarAt) deadline = [deadline earlierDate:host.calendarAt];
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:deadline
                                                    inMode:NSDefaultRunLoopMode dequeue:YES];
            BOOL capturing = host.capture.panel.isKeyWindow || (event.window && event.window == host.capture.panel);
            // The updater has windows of its own with their own keys.
            BOOL foreign = event.window && event.window != host.window && event.window != host.sheet && !capturing;
            if (event.type == NSEventTypeKeyDown && foreign) [NSApp sendEvent:event];
            else if (event.type == NSEventTypeKeyDown && capturing) {
                if (event.keyCode == 53) emit(host.capture.bindings.cancel, 0, nil);
                else if (event.keyCode == 36 && (event.modifierFlags & NSEventModifierFlagCommand)) {
                    emit(((Input *)host.inputs[@"capture"]).accept, 0, nil);
                } else [NSApp sendEvent:event];
            } else if (event.type == NSEventTypeKeyDown && event.keyCode == 53 && host.escape) {
                emit(host.escape, 0, nil);
            } else if (event.type == NSEventTypeKeyDown && event.keyCode == 36 && !shortcut(event) &&
                       (event.modifierFlags & NSEventModifierFlagCommand) && host.submit) {
                emit(host.submit, 0, nil);
            } else {
                uint64_t binding = event.type == NSEventTypeKeyDown ? shortcut(event) : 0;
                if (binding) emit(binding, 0, nil);
                else if (event) [NSApp sendEvent:event];
            }
            [NSApp updateWindows];
        }
    }
}

void td_copy(uint8_t *dest, size_t length) {
    NSData *data = host ? host.payload : detached;
    if (length == data.length && length) memcpy(dest, data.bytes, length);
    host.payload = nil;
    detached = nil;
}

// Reconcile siblings in drawing order. Reusing the actual AppKit views keeps
// the field editor, selection, undo manager and scroll position across frames.
static NSView *node(Class type, NSRect frame) {
    Canvas *parent = host.current;
    NSUInteger slot = parent.cursor++;
    NSArray *children = parent.subviews;
    NSView *view = slot < children.count ? children[slot] : nil;
    if (![view isKindOfClass:type] || (type == NSTextField.class && [view isKindOfClass:Input.class])) {
        NSView *fresh = [[type alloc] initWithFrame:frame];
        if (view) [parent replaceSubview:view with:fresh];
        else [parent addSubview:fresh];
        view = fresh;
    } else if (!NSEqualRects(view.frame, frame)) {
        view.frame = frame;
    }
    return view;
}

static void enter(Canvas *v) {
    if (host.current) [host.parents addObject:host.current];
    v.cursor = 0;
    if (v.drop) { [v unregisterDraggedTypes]; v.drop = 0; }
    host.current = v;
}

void td_end(void) {
    @autoreleasepool {
        Canvas *v = host.current;
        NSArray<NSView *> *children = v.subviews;
        for (NSUInteger i = v.cursor; i < children.count; ++i) [children[i] removeFromSuperview];
        host.current = host.parents.lastObject;
        if (host.current) [host.parents removeLastObject];
    }
}

uint64_t td_capture_begin(uint64_t mode, double width, double height) {
    @autoreleasepool {
        if (!mode) { [host.capture hide]; return 0; }
        if (!host.capture) return 0;
        [host.capture prepare:NSMakeSize(width, height) appearance:host.window.appearance];
        if (!host.captureRoot) host.captureRoot = rootCanvas(host.capture.panel);
        NSCAssert(host.current == nil, @"The workspace must finish before drawing Quick Add");
        enter(host.captureRoot);
        return 1;
    }
}

void td_capture_finish(uint64_t mode, uint64_t focus) {
    @autoreleasepool {
        td_end();
        [host.capture present:mode input:host.inputs[@"capture"] focus:focus != 0];
    }
}

Window td_begin(uint64_t appearance, TEXT(scope)) {
    @autoreleasepool {
        NSWindow *w = host.window;
        if (appearance == 1) w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        else if (appearance == 2) w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        else w.appearance = nil;
        NSString *style = [w.effectiveAppearance bestMatchFromAppearancesWithNames:
            @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
        BOOL dark = [style isEqualToString:NSAppearanceNameDarkAqua];
        NSImage *image = dark ? host.night : host.day;
        if (host.wallpaper.image != image) {
            host.wallpaper.image = image;
            host.wallpaper.needsDisplay = YES;
        }
        [host.inputs removeAllObjects];
        [host.menus[@"File"] removeAllItems];
        [host.menus[@"View"] removeAllItems];
        [host.boardKeys removeAllObjects];
        [host.noteKeys removeAllObjects];
        host.showingSheet = NO;
        host.resetScroll = ![host.scrollKey isEqualToString:STR(scope)];
        host.scrollKey = STR(scope);
        enter(host.root);
        return (Window){host.root.bounds.size.width, host.root.bounds.size.height, dark};
    }
}

void td_finish(uint64_t escape, uint64_t submit, uint64_t undo, uint64_t redo, uint64_t pending) {
    @autoreleasepool {
        td_end();
        NSCAssert(host.current == nil, @"unbalanced view stack");
        NSView *title = host.inputs[@"title"];
        if (!host.inputs[@"notes"]) host.notes = nil;
        title.nextKeyView = host.inputs[@"notes"] ?: host.inputs[@"step"];
        host.inputs[@"block-title"].nextKeyView = host.inputs[@"block-date"];
        host.inputs[@"block-date"].nextKeyView = host.inputs[@"block-time"];
        host.inputs[@"block-time"].nextKeyView = host.inputs[@"block-length"];
        host.inputs[@"block-length"].nextKeyView = host.inputs[@"block-title"] ?: host.inputs[@"block-date"];
        host.escape = escape;
        host.submit = submit;
        host.undo = undo;
        host.redo = redo;
        host.needsCommit = pending != 0;
        if (!pending) host.saveAt = nil;
        if (!host.showingSheet && host.sheet) {
            [host.window endSheet:host.sheet];
            host.sheet = nil;
            // Ending a manually dispatched sheet can leave the app without a
            // key window even though the next field accepts first responder.
            if (NSApp.isActive && !NSApp.keyWindow) [host.window makeKeyWindow];
        }
        [host.window displayIfNeeded];
    }
}

// Do not carry the field editor, selection, scroll position or undo history
// from a different task into a structurally identical view tree.
void td_document(uint64_t identity) {
    @autoreleasepool {
        Canvas *canvas = host.current;
        if (canvas.documentID == identity) return;
        canvas.documentID = identity;
        for (NSView *child in canvas.subviews) [child removeFromSuperview];
    }
}

void td_sheet(double width, double height) {
    @autoreleasepool {
        host.showingSheet = YES;
        if (!host.sheet) {
            host.sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,width,height)
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                backing:NSBackingStoreBuffered defer:NO];
            host.sheet.titlebarAppearsTransparent = YES;
            host.sheet.titleVisibility = NSWindowTitleHidden;
            host.sheet.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
            host.sheet.releasedWhenClosed = NO;
            host.sheet.contentView = [[Canvas alloc] initWithFrame:NSMakeRect(0,0,width,height)];
            [host.window beginSheet:host.sheet completionHandler:nil];
        }
        host.sheet.appearance = host.window.appearance;
        [host.sheet setContentSize:NSMakeSize(width,height)];
        enter((Canvas *)host.sheet.contentView);
    }
}

void td_panel(const NSRect *frame, const Surface *surface) {
    @autoreleasepool {
        Canvas *v = (Canvas *)node(Canvas.class, *frame);
        v.wantsLayer = YES;
        v.layer.cornerCurve = kCACornerCurveContinuous;
        v.layer.cornerRadius = surface->radius;
        v.layer.backgroundColor = color(surface->fill).CGColor;
        v.layer.borderColor = color(surface->stroke).CGColor;
        v.layer.borderWidth = surface->stroke ? surface->line : 0;
        v.layer.shadowColor = color(0x0d2151ff).CGColor;
        v.layer.shadowOffset = CGSizeMake(0, -2);
        v.layer.shadowRadius = 6;
        v.layer.shadowOpacity = surface->shadow;
        enter(v);
    }
}

void td_glass(const NSRect *frame, double radius, uint32_t tint, uint64_t interactive) {
    @autoreleasepool {
        if (@available(macOS 26.0, *)) if (liquidGlass()) {
            NSGlassEffectView *v = (NSGlassEffectView *)node(NSGlassEffectView.class, *frame);
            if (!v.contentView) {
                Canvas *content = [[Canvas alloc] initWithFrame:v.bounds];
                content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
                v.contentView = content;
            }
            v.cornerRadius = radius;
            v.tintColor = tint ? color(tint) : nil;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
            if (@available(macOS 27.0, *)) v.effectIsInteractive = interactive != 0;
#endif
            enter((Canvas *)v.contentView);
            return;
        }
        GlassPane *v = (GlassPane *)node(GlassPane.class, *frame);
        if (!v.contentView) {
            Canvas *content = [[Canvas alloc] initWithFrame:v.bounds];
            content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            content.wantsLayer = YES;
            v.contentView = content;
            [v addSubview:content];
            v.material = NSVisualEffectMaterialPopover;
            v.state = NSVisualEffectStateActive;
            v.wantsLayer = YES;
            v.layer.masksToBounds = YES;
            v.layer.cornerCurve = kCACornerCurveContinuous;
        }
        // The Quick Add panel has nothing of its own behind it.
        v.blendingMode = host.captureRoot && host.parents.firstObject == host.captureRoot
            ? NSVisualEffectBlendingModeBehindWindow : NSVisualEffectBlendingModeWithinWindow;
        v.layer.cornerRadius = radius;
        v.contentView.layer.backgroundColor = color(tint).CGColor;
        enter(v.contentView);
    }
}

double td_scroll(const NSRect *frame, double height) {
    @autoreleasepool {
        NSScrollView *v = (NSScrollView *)node(NSScrollView.class, *frame);
        if (![v.documentView isKindOfClass:Canvas.class]) {
            Canvas *doc = [Canvas new];
            v.documentView = doc;
            v.contentView.postsBoundsChangedNotifications = YES;
            [NSNotificationCenter.defaultCenter addObserver:doc selector:@selector(didScroll:)
                name:NSViewBoundsDidChangeNotification object:v.contentView];
            v.drawsBackground = NO;
            v.autohidesScrollers = NO;
            v.borderType = NSNoBorder;
            v.automaticallyAdjustsContentInsets = NO;
        }
        v.hasVerticalScroller = height > frame->size.height;
        v.verticalScroller.controlSize = NSControlSizeSmall;
        [v tile];
        enter(v.documentView);
        return v.contentSize.width;
    }
}

double td_scroll_height(double height) {
    @autoreleasepool {
        Canvas *doc = host.current;
        NSScrollView *scroll = doc.enclosingScrollView;
        NSSize size = scroll.contentSize;
        [doc setFrameSize:NSMakeSize(size.width, MAX(height, size.height))];
        if (host.resetScroll) [doc scrollPoint:NSZeroPoint];
        doc.lastOffset = scroll.contentView.bounds.origin.y;
        return doc.lastOffset;
    }
}

void td_scroll_top(void) {
    @autoreleasepool { [host.current scrollPoint:NSZeroPoint]; }
}

void td_week_grid(const NSRect *frame, const GridSpec *spec, uint64_t scrollTo) {
    @autoreleasepool {
        TDWeekGrid *grid = (TDWeekGrid *)node(TDWeekGrid.class, *frame);
        host.weekGrid = grid;
        if (!grid.send) {
            grid.send = ^(uint64_t token, uint64_t source, NSString *value) { emit(token,source,value); };
            if (scrollTo >= 1440) scrollTo = 409;
        }
        [grid prepare:*spec];
        if (scrollTo < 1440) {
            NSScrollView *scroll = host.current.enclosingScrollView;
            CGFloat y = MIN(MAX(0, NSHeight(*frame)-scroll.contentSize.height), scrollTo * spec->scale);
            [host.current scrollPoint:NSMakePoint(0,y)];
            host.current.lastOffset = y;
        }
    }
}

void td_week_block(const NSRect *frame, const BlockSpec *spec, TEXT(title), TEXT(time)) {
    @autoreleasepool {
        [host.weekGrid addBlock:*spec frame:*frame title:STR(title) time:STR(time) color:color(spec->tint)];
    }
}

void td_week_end(void) { @autoreleasepool { [host.weekGrid finish]; } }

@interface RailTitle : NSView
@property(copy) NSString *title;
@property Ink ink;
@end

@implementation RailTitle
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSDictionary *attrs = @{NSFontAttributeName:font(_ink), NSForegroundColorAttributeName:color(_ink.color)};
    NSSize size = [_title sizeWithAttributes:attrs];
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *rotation = [NSAffineTransform transform];
    [rotation translateXBy:round(NSMidX(self.bounds) + size.height / 2) yBy:0];
    [rotation rotateByDegrees:90];
    [rotation concat];
    [_title drawAtPoint:NSZeroPoint withAttributes:attrs];
    [NSGraphicsContext restoreGraphicsState];
}
@end

void td_rail_title(const NSRect *frame, TEXT(value), const Ink *style) {
    @autoreleasepool {
        RailTitle *label = (RailTitle *)node(RailTitle.class, *frame);
        label.ink = *style;
        label.title = STR(value);
        label.needsDisplay = YES;
    }
}

void td_drop(uint64_t token) {
    @autoreleasepool {
        host.current.wantsLayer = YES;
        host.current.drop = token;
        [host.current registerForDraggedTypes:@[dragType]];
    }
}

static const NSStringCompareOptions searchOptions = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;

// AppKit indexes text in UTF-16. Blood stores offsets into the original UTF-8.
static TDByteRange byteRange(NSString *text, NSRange range) {
    if (range.location == NSNotFound) return (TDByteRange){0};
    uint64_t start = [[text substringToIndex:range.location] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    return (TDByteRange){start, start + [[text substringWithRange:range] lengthOfBytesUsingEncoding:NSUTF8StringEncoding]};
}

TDByteRange td_find_text(TEXT(value), TEXT(word)) {
    @autoreleasepool {
        NSString *s = STR(value);
        return byteRange(s, [s rangeOfString:STR(word) options:searchOptions]);
    }
}

void td_highlight(TEXT(query)) {
    @autoreleasepool {
        host.terms = queryLen ? [STR(query) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
    }
}

static void highlightTerms(NSMutableAttributedString *value) {
    NSColor *highlight = [NSColor.systemYellowColor colorWithAlphaComponent:.36];
    for (NSString *term in host.terms) {
        if (!term.length) continue;
        NSUInteger start = 0;
        while (start < value.length) {
            NSRange match = [value.string rangeOfString:term options:searchOptions
                range:NSMakeRange(start, value.length - start)];
            if (match.location == NSNotFound || !match.length) break;
            [value addAttribute:NSBackgroundColorAttributeName value:highlight range:match];
            start = NSMaxRange(match);
        }
    }
}

void td_text(const NSRect *frame, TEXT(value), const Ink *style) {
    @autoreleasepool {
        NSTextField *v = (NSTextField *)node(NSTextField.class, *frame);
        v.bezeled = NO;
        v.editable = NO;
        v.selectable = NO;
        v.drawsBackground = NO;
        v.font = font(*style);
        v.textColor = color(style->color);
        v.alignment = (style->flags & 1) ? NSTextAlignmentCenter :
            (style->flags & 2) ? NSTextAlignmentRight : NSTextAlignmentLeft;
        BOOL wrap = (style->flags & 16) != 0;
        v.usesSingleLineMode = !wrap;
        v.cell.scrollable = NO;
        v.cell.wraps = wrap;
        v.maximumNumberOfLines = wrap ? 2 : 1;
        v.lineBreakMode = wrap ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
        v.cell.truncatesLastVisibleLine = YES;
        v.stringValue = STR(value);
        if (style->flags & (4 | 32)) {
            NSMutableAttributedString *s = [v.attributedStringValue mutableCopy];
            if (style->flags & 4) [s addAttribute:NSStrikethroughStyleAttributeName value:@1 range:NSMakeRange(0, s.length)];
            if (style->flags & 32) highlightTerms(s);
            v.attributedStringValue = s;
        }
    }
}

double td_measure(TEXT(value), const Ink *style) {
    @autoreleasepool {
        return ceil([STR(value) sizeWithAttributes:@{ NSFontAttributeName:font(*style) }].width);
    }
}

void td_icon(const NSRect *frame, TEXT(value), const Ink *style) {
    @autoreleasepool {
        NSImageView *v = (NSImageView *)node(NSImageView.class, *frame);
        NSImageSymbolConfiguration *config = [NSImageSymbolConfiguration
            configurationWithPointSize:style->size weight:style->weight];
        NSImage *icon = [NSImage imageWithSystemSymbolName:STR(value) accessibilityDescription:nil];
        v.image = [icon imageWithSymbolConfiguration:config];
        v.contentTintColor = color(style->color);
        v.imageScaling = NSImageScaleProportionallyDown;
        [v setAccessibilityElement:NO];
    }
}

// A small view of the app's backgrounds. 0 is day, 1 night and 2 half of each.
@interface Scene : NSView
@property(nonatomic) uint64_t time;
@property(nonatomic) CGFloat radius;
@end

@implementation Scene
- (void)drawRect:(NSRect)dirty {
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:_radius yRadius:_radius] addClip];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    if (_time != 1) drawCover(host.day, self.bounds);
    if (_time == 0) return;
    if (_time == 2) NSRectClip(NSMakeRect(NSMidX(self.bounds), 0, self.bounds.size.width * .5, self.bounds.size.height));
    drawCover(host.night, self.bounds);
}
@end

void td_scene(const NSRect *frame, double radius, uint64_t time) {
    @autoreleasepool {
        Scene *v = (Scene *)node(Scene.class, *frame);
        v.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
        if (v.time != time || v.radius != radius) v.needsDisplay = YES;
        v.time = time;
        v.radius = radius;
    }
}

void td_hit(const NSRect *frame, TEXT(label), const Action *action) {
    @autoreleasepool {
        HitButton *b = (HitButton *)node(HitButton.class, *frame);
        b.bordered = NO;
        b.title = @"";
        b.target = host;
        b.action = @selector(send:);
        b.tag = action->token;
        b.binding = *action;
        b.toolTip = STR(label);
        [b setAccessibilityLabel:STR(label)];
    }
}

// 0 is unavailable, 1 ready and 2 ready with automatic checks.
uint64_t td_updates(void) {
    @autoreleasepool { return !host.updates.ready ? 0 : host.updates.automatic ? 2 : 1; }
}

void td_change_updates(uint64_t action) {
    @autoreleasepool {
        if (action == 1) [host.updates check];
        else host.updates.automatic = !host.updates.automatic;
    }
}

uint64_t td_version(void) {
    @autoreleasepool {
        NSData *data = [TDUpdates.version dataUsingEncoding:NSUTF8StringEncoding];
        if (host) host.payload = data;
        else detached = data;
        return data.length;
    }
}

void td_switch(const NSRect *frame, TEXT(label), uint64_t checked, uint64_t token) {
    @autoreleasepool {
        NSSwitch *toggle = (NSSwitch *)node(NSSwitch.class, *frame);
        toggle.target = host;
        toggle.action = @selector(send:);
        toggle.tag = token;
        toggle.state = checked ? NSControlStateValueOn : NSControlStateValueOff;
        [toggle setAccessibilityLabel:STR(label)];
    }
}

@interface SplitGrip : NSView
@property CGFloat width;
@property CGFloat low;
@property CGFloat high;
@property CGFloat anchor;
@property BOOL dragged;
@property uint64_t resizeToken;
@property uint64_t finishToken;
@end

@implementation SplitGrip
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.resizeLeftRightCursor]; }
- (void)drawRect:(NSRect)dirty {
    NSRect bar = NSMakeRect(NSMidX(self.bounds) - 1.5, NSMidY(self.bounds) - 18, 3, 36);
    [[NSColor.labelColor colorWithAlphaComponent:.28] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:1.5 yRadius:1.5] fill];
}
- (void)sendWidth:(CGFloat)points token:(uint64_t)token {
    emit(token, (uint64_t)round(MIN(_high, MAX(_low, points))), nil);
}
- (void)mouseDown:(NSEvent *)event {
    _dragged = NO;
    _anchor = event.locationInWindow.x + _width;
}
- (void)mouseDragged:(NSEvent *)event {
    _dragged = YES;
    [self sendWidth:_anchor - event.locationInWindow.x token:_resizeToken];
}
- (void)mouseUp:(NSEvent *)event {
    if (event.clickCount == 2) emit(_finishToken, 0, nil);
    else if (_dragged) [self sendWidth:_anchor - event.locationInWindow.x token:_finishToken];
}
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilitySplitterRole; }
- (NSString *)accessibilityLabel { return @"Task details width"; }
- (id)accessibilityValue { return @(_width); }
- (id)accessibilityMinValue { return @(_low); }
- (id)accessibilityMaxValue { return @(_high); }
- (BOOL)accessibilityPerformIncrement { [self sendWidth:_width + 20 token:_finishToken]; return YES; }
- (BOOL)accessibilityPerformDecrement { [self sendWidth:_width - 20 token:_finishToken]; return YES; }
@end

void td_divider(const NSRect *frame, double width, double low, double high, uint64_t resize, uint64_t finish) {
    @autoreleasepool {
        SplitGrip *grip = (SplitGrip *)node(SplitGrip.class, *frame);
        grip.width = width;
        grip.low = low;
        grip.high = high;
        grip.resizeToken = resize;
        grip.finishToken = finish;
        grip.toolTip = @"Drag to resize. Double-click to reset.";
    }
}

@interface Ring : NSView
@property double fraction;
@property double stroke;
@property NSColor *tint;
@end

@implementation Ring
- (void)drawRect:(NSRect)dirty {
    NSRect rect = NSInsetRect(self.bounds, _stroke/2, _stroke/2);
    NSBezierPath *path = [NSBezierPath bezierPathWithOvalInRect:rect];
    path.lineWidth = _stroke;
    [[_tint colorWithAlphaComponent:.2] setStroke];
    [path stroke];
    if (_fraction <= 0) return;
    path = [NSBezierPath bezierPath];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMidX(rect), NSMidY(rect))
        radius:rect.size.width/2 startAngle:90 endAngle:90 - _fraction*360 clockwise:YES];
    path.lineWidth = _stroke;
    path.lineCapStyle = NSLineCapStyleRound;
    [_tint setStroke];
    [path stroke];
}
@end

void td_ring(const NSRect *frame, double fraction, double stroke, uint32_t tint) {
    @autoreleasepool {
        Ring *v = (Ring *)node(Ring.class, *frame);
        v.fraction = fraction;
        v.stroke = stroke;
        v.tint = color(tint);
        v.needsDisplay = YES;
    }
}


void td_input(const NSRect *frame, TEXT(key), TEXT(value), TEXT(placeholder), const Ink *style, uint64_t token, uint64_t accept) {
    @autoreleasepool {
        Input *field = (Input *)node(Input.class, *frame);
        field.bezeled = NO;
        field.drawsBackground = NO;
        field.focusRingType = NSFocusRingTypeNone;
        field.font = font(*style);
        field.textColor = color(style->color);
        field.placeholderString = STR(placeholder);
        field.delegate = host;
        field.token = token;
        field.accept = accept;
        // A pasted list of tasks keeps its line breaks until it is added.
        field.multiline = (style->flags & 16) != 0;
        field.usesSingleLineMode = !field.multiline;
        field.cell.wraps = field.multiline;
        field.cell.scrollable = !field.multiline;
        field.lineBreakMode = field.multiline ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
        if (![field.stringValue isEqualToString:STR(value)]) field.stringValue = STR(value);
        [field setAccessibilityLabel:STR(placeholder)];
        host.inputs[STR(key)] = field;
    }
}

uint64_t td_editor(const NSRect *frame, TEXT(key), TEXT(value), const Ink *style, uint64_t token, uint64_t task) {
    @autoreleasepool {
        NSScrollView *scroll = (NSScrollView *)node(NSScrollView.class, *frame);
        // Expanding a note moves it between windows. Move the actual text
        // view with its caret and undo history, but only for the same document.
        BOOL source = (style->flags & 8) != 0;
        if (host.notes && host.notes != scroll && host.noteTask == task && host.noteSource == source) {
            [host.notes removeFromSuperview];
            [host.current replaceSubview:scroll with:host.notes];
            scroll = host.notes;
            scroll.frame = *frame;
        }
        host.notes = scroll;
        host.noteTask = task;
        host.noteSource = source;
        if (![scroll.documentView isKindOfClass:Editor.class]) {
            scroll.drawsBackground = NO;
            scroll.hasVerticalScroller = YES;
            scroll.autohidesScrollers = YES;
            scroll.borderType = NSNoBorder;
            Editor *editor = [[Editor alloc] initWithFrame:scroll.contentView.bounds];
            editor.minSize = NSMakeSize(0,0);
            editor.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
            editor.verticallyResizable = YES;
            editor.horizontallyResizable = NO;
            editor.autoresizingMask = NSViewWidthSizable;
            editor.textContainer.containerSize = NSMakeSize(scroll.contentSize.width, CGFLOAT_MAX);
            editor.textContainer.widthTracksTextView = YES;
            editor.textContainerInset = NSMakeSize(6,9);
            editor.richText = NO;
            editor.allowsUndo = YES;
            editor.drawsBackground = NO;
            editor.automaticQuoteSubstitutionEnabled = NO;
            editor.automaticDashSubstitutionEnabled = NO;
            editor.automaticTextReplacementEnabled = NO;
            editor.automaticSpellingCorrectionEnabled = NO;
            editor.delegate = host;
            [editor setAccessibilityLabel:@"Markdown notes"];
            scroll.documentView = editor;
        }
        Editor *editor = scroll.documentView;
        editor.token = token;
        NSString *body = STR(value);
        if (![editor.string isEqualToString:body]) {
            editor.string = body;
            [editor.undoManager removeAllActions];
            editor.painted = nil;
        }
        host.inputs[STR(key)] = editor;
        if (editor.hasMarkedText) return 0;
        if (editor.body.size == style->size && editor.body.color == style->color &&
            [editor.painted isEqualToString:body] &&
            (host.terms == editor.highlights || [host.terms isEqualToArray:editor.highlights])) return 0;
        editor.body = *style;
        editor.painted = body;
        editor.highlights = host.terms;
        return 1;
    }
}

// Convert the sorted, disjoint spans in a single pass. Do not copy the full
// prefix of a long note for each span.
static NSUInteger utf16Units(const uint8_t *bytes, size_t start, size_t end) {
    NSUInteger units = 0;
    for (size_t i = start; i < end; i++) {
        if ((bytes[i] & 0xc0) != 0x80) units += bytes[i] >= 0xf0 ? 2 : 1;
    }
    return units;
}

void td_decorate(TEXT(value), const TextRun *runs, size_t count) {
    @autoreleasepool {
        Editor *editor = (Editor *)host.inputs[@"notes"];
        NSTextStorage *storage = editor.textStorage;
        NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
        paragraph.lineSpacing = host.noteSource ? 2 : 3;
        NSDictionary *base = @{NSFontAttributeName:font(editor.body), NSForegroundColorAttributeName:color(editor.body.color),
                               NSParagraphStyleAttributeName:paragraph};
        [storage beginEditing];
        [storage setAttributes:base range:NSMakeRange(0, storage.length)];
        BOOL hadSteps = editor.hasSteps;
        editor.hasSteps = NO;
        NSUInteger location = 0, byte = 0;
        for (size_t i = 0; i < count; i++) {
            TextRun run = runs[i];
            if (run.start < byte || run.start >= run.end || run.end > valueLen) continue;
            location += utf16Units(value, byte, run.start);
            NSRange range = NSMakeRange(location, utf16Units(value, run.start, run.end));
            if (NSMaxRange(range) > storage.length) break;
            if ((run.ink.flags & 512) && range.length == 5) {
                editor.hasSteps = YES;
                [storage addAttribute:StepMarker value:@(value[run.start + 3] != ' ') range:range];
                NSFont *face = host.noteSource ? font(editor.body) :
                    [NSFont monospacedSystemFontOfSize:editor.body.size * .42 weight:NSFontWeightRegular];
                [storage addAttributes:@{NSFontAttributeName:face,
                    NSForegroundColorAttributeName:host.noteSource ? color(run.ink.color) : NSColor.clearColor} range:range];
                location = NSMaxRange(range);
                byte = run.end;
                continue;
            }
            // Hide only the punctuation outside the current line. Attribute
            // edits leave the stored text and the user's undo stack intact.
            BOOL marker = (run.ink.flags & 256) && !NSIntersectionRange(range, editor.editingLines).length;
            NSFont *face = marker ? [NSFont systemFontOfSize:0.1] : font(run.ink);
            if (run.ink.flags & 64) {
                NSFontDescriptor *italic = [face.fontDescriptor fontDescriptorWithSymbolicTraits:NSFontDescriptorTraitItalic];
                face = [NSFont fontWithDescriptor:italic size:face.pointSize] ?: face;
            }
            [storage addAttributes:@{NSFontAttributeName:face,
                NSForegroundColorAttributeName:marker ? NSColor.clearColor : color(run.ink.color)} range:range];
            if (run.ink.flags & 4) [storage addAttribute:NSStrikethroughStyleAttributeName value:@1 range:range];
            if (run.ink.flags & 8) [storage addAttribute:NSBackgroundColorAttributeName
                value:[NSColor.labelColor colorWithAlphaComponent:.07] range:range];
            if (run.ink.flags & 128) [storage addAttribute:NSUnderlineStyleAttributeName value:@1 range:range];
            location = NSMaxRange(range);
            byte = run.end;
        }
        highlightTerms(storage);
        [storage endEditing];
        editor.typingAttributes = base;
        if (hadSteps || editor.hasSteps) {
            editor.needsDisplay = YES;
            [editor.window invalidateCursorRectsForView:editor];
        }
    }
}

void td_focus(TEXT(key)) {
    @autoreleasepool {
        NSView *field = host.inputs[STR(key)];
        [(host.sheet ?: host.window) makeFirstResponder:field];
    }
}

TDByteRange td_selection(void) {
    @autoreleasepool {
        Editor *editor = (Editor *)host.inputs[@"notes"];
        return byteRange(editor.string, editor.selectedRange);
    }
}

static NSRange nativeRange(NSData *bytes, TDByteRange span) {
    if (span.end < span.start || span.end > bytes.length) return NSMakeRange(NSNotFound, 0);
    return NSMakeRange(utf16Units(bytes.bytes, 0, span.start), utf16Units(bytes.bytes, span.start, span.end));
}

// Keep native undo grouping and selection, then return the edited document
// in this command. A queued second text change could target a later frame.
uint64_t td_replace_text(const TDByteRange *span, TEXT(replacement), const TDByteRange *selection) {
    @autoreleasepool {
        Editor *editor = (Editor *)host.inputs[@"notes"];
        if (!editor || editor.hasMarkedText) return 0;
        NSString *text = STR(replacement);
        NSRange range = nativeRange([editor.string dataUsingEncoding:NSUTF8StringEncoding], *span);
        NSRange highlight = nativeRange([text dataUsingEncoding:NSUTF8StringEncoding], *selection);
        if (range.location == NSNotFound || highlight.location == NSNotFound) return 0;
        [editor.window makeFirstResponder:editor];
        editor.applyingEdit = YES;
        @try {
            [editor breakUndoCoalescing];
            [editor insertText:text replacementRange:range];
            [editor breakUndoCoalescing];
            highlight.location += range.location;
            editor.selectedRange = highlight;
            [editor scrollRangeToVisible:highlight];
        } @finally {
            editor.applyingEdit = NO;
        }
        host.payload = [editor.string dataUsingEncoding:NSUTF8StringEncoding];
        return host.payload.length + 1;
    }
}

void td_menu(TEXT(menu), TEXT(title), TEXT(key), uint64_t token, uint64_t selected) {
    @autoreleasepool {
        if (!menuLen && !host.popup) host.popup = [NSMenu new];
        NSMenu *target = menuLen ? host.menus[STR(menu)] : host.popup;
        if (!titleLen) { [target addItem:NSMenuItem.separatorItem]; return; }
        NSMenuItem *item = [target addItemWithTitle:STR(title) action:(menuLen ? @selector(send:) : @selector(choose:)) keyEquivalent:STR(key)];
        item.tag = token;
        item.target = host;
        item.state = selected ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

uint64_t td_popup(void) {
    @autoreleasepool {
        BOOL capturing = host.capture.panel.isVisible;
        NSWindow *w = capturing ? host.capture.panel : (host.sheet ?: host.window);
        NSPoint p = [w.contentView convertPoint:w.mouseLocationOutsideOfEventStream fromView:nil];
        if (capturing) {
            host.capture.choosingList = YES;
            p = [host.inputs[@"capture"] convertPoint:NSMakePoint(0, NSMinY(host.inputs[@"capture"].bounds)) toView:w.contentView];
        }
        host.selection = 0;
        [host.popup popUpMenuPositioningItem:nil atLocation:p inView:w.contentView];
        host.popup = nil;
        host.capture.choosingList = NO;
        return host.selection;
    }
}

uint64_t td_alert(TEXT(title), TEXT(message), TEXT(confirm)) {
    @autoreleasepool {
        NSAlert *alert = [NSAlert new];
        alert.messageText = STR(title);
        alert.informativeText = STR(message);
        [alert addButtonWithTitle:confirmLen ? STR(confirm) : @"OK"];
        if (confirmLen) [alert addButtonWithTitle:@"Cancel"];
        return [alert runModal] == NSAlertFirstButtonReturn;
    }
}

uint64_t td_choose(TEXT(title), TEXT(message), TEXT(first), TEXT(second)) {
    @autoreleasepool {
        if (!host.window) return 0;
        NSAlert *alert = [NSAlert new];
        alert.messageText = STR(title);
        alert.informativeText = STR(message);
        [alert addButtonWithTitle:STR(first)];
        [alert addButtonWithTitle:STR(second)];
        [alert addButtonWithTitle:@"Cancel"];
        NSModalResponse answer = [alert runModal];
        return answer == NSAlertFirstButtonReturn ? 1 : answer == NSAlertSecondButtonReturn ? 2 : 0;
    }
}

uint64_t td_folder(TEXT(message), TEXT(prompt)) {
    @autoreleasepool {
        NSOpenPanel *panel = NSOpenPanel.openPanel;
        panel.canChooseDirectories = YES;
        panel.canChooseFiles = NO;
        panel.canCreateDirectories = YES;
        panel.message = STR(message);
        panel.prompt = STR(prompt);
        if ([panel runModal] != NSModalResponseOK) return 0;
        host.payload = [panel.URL.path dataUsingEncoding:NSUTF8StringEncoding];
        return host.payload.length;
    }
}

// An empty path looks in the places where the Swift app keeps its database.
uint64_t td_swift_archive(TEXT(path)) {
    @autoreleasepool {
        NSData *data = TDSwiftArchive(pathLen ? STR(path) : nil);
        if (host) host.payload = data;
        else detached = data;
        return data.length;
    }
}

uint64_t td_file(TEXT(name), TEXT(extension)) {
    @autoreleasepool {
        NSSavePanel *panel = nameLen ? NSSavePanel.savePanel : NSOpenPanel.openPanel;
        panel.allowedContentTypes = @[[UTType typeWithFilenameExtension:STR(extension)] ?: UTTypePlainText];
        if (nameLen) panel.nameFieldStringValue = STR(name);
        if ([panel runModal] != NSModalResponseOK) return 0;
        host.payload = [panel.URL.path dataUsingEncoding:NSUTF8StringEncoding];
        return host.payload.length;
    }
}

void td_reveal(TEXT(path)) {
    @autoreleasepool {
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:STR(path)]]];
    }
}

void td_clipboard(TEXT(value)) {
    @autoreleasepool {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:STR(value) forType:NSPasteboardTypeString];
    }
}

void td_open_folder(TEXT(path)) {
    @autoreleasepool {
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:STR(path) isDirectory:YES]];
    }
}

uint64_t td_obsidian(TEXT(path)) {
    @autoreleasepool {
        NSString *name = STR(path).stringByStandardizingPath;
        NSString *encoded = [name stringByAddingPercentEncodingWithAllowedCharacters:
                             NSCharacterSet.alphanumericCharacterSet];
        NSURL *url = [NSURL URLWithString:[@"obsidian://open?path=" stringByAppendingString:encoded]];
        if (!url || ![NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:url]) return 0;
        return [NSWorkspace.sharedWorkspace openURL:url];
    }
}
