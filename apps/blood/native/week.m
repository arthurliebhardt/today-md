#import "week.h"
#import <math.h>

static NSString *clockLabel(NSInteger minute) {
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)minute / 60, (long)minute % 60];
}

static void label(NSString *text, NSRect r, CGFloat size, NSFontWeight weight, NSColor *color, NSTextAlignment align) {
    if (r.size.width < 5 || r.size.height < 6) return;
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = align;
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    [text drawInRect:r withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:size weight:weight],
        NSForegroundColorAttributeName:color, NSParagraphStyleAttributeName:style}];
}

NSPasteboardType const TDDragMinutes = @"com.today-md.blood.minutes";

@interface TDWeekGrid ()
@property GridSpec spec;
@property NSInteger cursor;
@property NSView *ghost;
@property NSTextField *hint;
- (NSInteger)column:(CGFloat)x;
- (NSInteger)minute:(CGFloat)y;
- (void)previewDay:(NSInteger)day minute:(NSInteger)minute length:(NSInteger)length;
- (void)clearPreview;
@end

@interface TDTimeButton : NSButton
@property BlockSpec binding;
@property NSColor *ink;
@property(copy) NSString *eventTitle;
@property(copy) NSString *timeLabel;
@property(weak) TDWeekGrid *grid;
@end

@implementation TDTimeButton
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)rect {
    if ((self = [super initWithFrame:rect])) {
        self.bordered = NO;
        self.title = @"";
        self.target = self;
        self.action = @selector(inspect:);
    }
    return self;
}
- (void)inspect:(id)sender { self.grid.send(_binding.open, 0, nil); }

- (void)drawRect:(NSRect)dirty {
    BOOL dark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:
        @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
    BOOL done = _binding.flags & 1;
    BOOL external = _binding.flags & 2;
    NSRect r = self.bounds;
    CGFloat w = r.size.width, h = r.size.height;
    CGFloat radius = MIN(8, h / 3);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [NSGraphicsContext saveGraphicsState];
    [path addClip];
    [[NSColor.controlBackgroundColor colorWithAlphaComponent:.83] setFill];
    NSRectFill(r);
    NSColor *ink = done ? NSColor.secondaryLabelColor : _ink;
    [[ink colorWithAlphaComponent:done ? .10 : (external ? .14 : (dark ? .34 : .22))] setFill];
    NSRectFill(r);
    [ink setFill];
    NSRectFill(NSMakeRect(0, 0, 3.5, h));
    if (self.isHighlighted) {
        [[NSColor.labelColor colorWithAlphaComponent:.10] setFill];
        NSRectFill(r);
    }
    NSString *title = done ? [@"✓ " stringByAppendingString:_eventTitle] : _eventTitle;
    BOOL shortBlock = h < 36;
    CGFloat top = shortBlock ? MAX(0, floor((h - 14) / 2)) : 5;
    NSColor *foreground = done ? NSColor.secondaryLabelColor : NSColor.labelColor;
    NSFont *font = [NSFont systemFontOfSize:w < 90 ? 11.5 : 12.5 weight:NSFontWeightSemibold];
    CGFloat textHeight = 16;
    if (h >= 55 && w > 46) {
        NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:foreground};
        NSStringDrawingOptions options = NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine;
        CGFloat limit = h >= 76 ? 48 : 32;
        textHeight = MIN(limit,ceil([title boundingRectWithSize:NSMakeSize(w-13,CGFLOAT_MAX)
                                                   options:options attributes:attrs context:nil].size.height));
        [title drawWithRect:NSMakeRect(8,top,w-13,textHeight) options:options attributes:attrs context:nil];
    } else {
        label(title, NSMakeRect(8, top, w-13, MIN(17, h-top)),font.pointSize,
              NSFontWeightSemibold,foreground,NSTextAlignmentLeft);
    }
    if (!shortBlock) {
        NSString *times = w < 96 ? clockLabel(_binding.start % 1440) : _timeLabel;
        label(times, NSMakeRect(8, top+textHeight+1, w - 12, 14), 10.5, NSFontWeightMedium,
              NSColor.secondaryLabelColor, NSTextAlignmentLeft);
    }
    if (_binding.adjust && h >= 48 && w >= 38) {
        [[ink colorWithAlphaComponent:.55] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(floor(w/2)-9,h-5,18,2) xRadius:1 yRadius:1] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}
- (CGFloat)grip { return MIN(6, floor(NSHeight(self.bounds) / 4)); }
- (void)resetCursorRects {
    if (!_binding.adjust) {
        [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor];
        return;
    }
    CGFloat edge = self.grip;
    [self addCursorRect:NSInsetRect(self.bounds,0,edge) cursor:NSCursor.openHandCursor];
    [self addCursorRect:NSMakeRect(0,0,NSWidth(self.bounds),edge) cursor:NSCursor.resizeUpDownCursor];
    [self addCursorRect:NSMakeRect(0,NSHeight(self.bounds)-edge,NSWidth(self.bounds),edge) cursor:NSCursor.resizeUpDownCursor];
}

- (void)mouseDown:(NSEvent *)event {
    if (!_binding.adjust) { [super mouseDown:event]; return; }
    TDWeekGrid *grid = self.grid;
    NSPoint from = [grid convertPoint:event.locationInWindow fromView:nil];
    CGFloat edge = [self convertPoint:event.locationInWindow fromView:nil].y;
    BOOL upper = edge < self.grip;
    BOOL lower = edge >= NSHeight(self.bounds) - self.grip;
    BOOL dragged = NO;
    NSInteger originalDay = (NSInteger)(_binding.start / 1440) - (NSInteger)grid.spec.day;
    NSInteger original = _binding.start % 1440;
    NSInteger span = _binding.minutes;
    NSInteger minute = original, day = originalDay, length = span;
    self.highlighted = YES;
    @try {
        while (true) {
            NSEvent *next = [self.window nextEventMatchingMask:
                NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp | NSEventMaskKeyDown];
            if (!next || (next.type == NSEventTypeKeyDown && next.keyCode == 53)) return;
            if (next.type == NSEventTypeKeyDown) continue;
            NSPoint p = [grid convertPoint:next.locationInWindow fromView:nil];
            if (next.type == NSEventTypeLeftMouseUp) {
                if (!dragged) { [self inspect:self]; return; }
                if (!NSPointInRect(p,grid.bounds)) return;
                uint64_t start = (grid.spec.day + day) * 1440 + minute;
                if (start != _binding.start || length != span) grid.send(_binding.adjust, start, @(length).stringValue);
                return;
            }
            if (!dragged && hypot(p.x-from.x, p.y-from.y) < 4) continue;
            dragged = YES;
            self.alphaValue = .45;
            [grid autoscroll:next];
            NSInteger delta = lround((p.y - from.y) / grid.spec.scale / 15) * 15;
            if (lower) {
                length = MAX(15, MIN(1440-original, span + delta));
            } else if (upper) {
                minute = MAX(0, MIN(original+span-15, original+delta));
                length = original+span-minute;
            } else {
                minute = MAX(0, MIN(1440-span, original+delta));
                day = [grid column:p.x];
            }
            [grid previewDay:day minute:minute length:length];
        }
    } @finally {
        self.highlighted = NO;
        self.alphaValue = 1;
        [grid clearPreview];
    }
}
@end

@implementation TDWeekGrid
- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (CGFloat)dayWidth { return (NSWidth(self.bounds) - _spec.gutter) / 7; }
- (NSInteger)column:(CGFloat)x { return MAX(0, MIN(6, (NSInteger)floor((x-_spec.gutter)/self.dayWidth))); }
- (NSInteger)minute:(CGFloat)y { return [self minute:y length:_spec.duration]; }
- (NSInteger)minute:(CGFloat)y length:(NSInteger)length { return MAX(0, MIN(1440-length, lround(y / _spec.scale / 15) * 15)); }
- (NSInteger)lengthOf:(id<NSDraggingInfo>)drag {
    NSInteger minutes = [drag.draggingPasteboard stringForType:TDDragMinutes].integerValue;
    return minutes > 0 ? MIN(1440, minutes) : (NSInteger)_spec.duration;
}
- (void)prepare:(GridSpec)spec {
    _spec = spec;
    _cursor = 0;
    [self registerForDraggedTypes:@[@"com.today-md.blood.local"]];
    self.needsDisplay = YES;
}
- (void)addBlock:(BlockSpec)spec frame:(NSRect)frame title:(NSString *)title time:(NSString *)time color:(NSColor *)color {
    TDTimeButton *item = _cursor < self.subviews.count ? (TDTimeButton *)self.subviews[_cursor] : nil;
    if (!item) {
        item = [[TDTimeButton alloc] initWithFrame:frame];
        item.grid = self;
        [self addSubview:item];
    }
    ++_cursor;
    item.frame = frame;
    item.binding = spec;
    item.ink = color;
    item.timeLabel = time;
    item.eventTitle = title;
    item.toolTip = [NSString stringWithFormat:@"%@\n%@",title,time];
    [item setAccessibilityLabel:[(spec.flags & 2) ? @"Calendar event " : @"Time block " stringByAppendingString:title]];
    [item setAccessibilityHelp:time];
    item.needsDisplay = YES;
}
- (void)finish {
    while (self.subviews.count > _cursor) [self.subviews.lastObject removeFromSuperview];
}
- (void)drawRect:(NSRect)dirty {
    CGFloat w = NSWidth(self.bounds), h = NSHeight(self.bounds);
    CGFloat g = _spec.gutter, cw = self.dayWidth, scale = _spec.scale;
    NSInteger today = (NSInteger)(_spec.now / 1440) - (NSInteger)_spec.day;
    if (today >= 0 && today < 7) {
        [[NSColor.controlAccentColor colorWithAlphaComponent:.065] setFill];
        NSRectFill(NSMakeRect(g+cw*today,0,cw,h));
    }
    [[NSColor.labelColor colorWithAlphaComponent:.045] setFill];
    NSRectFill(NSMakeRect(g,0,w-g,480*scale));
    NSRectFill(NSMakeRect(g,1200*scale,w-g,h-1200*scale));
    [[NSColor.labelColor colorWithAlphaComponent:.105] setFill];
    for (NSInteger i=0; i<7; ++i) NSRectFill(NSMakeRect(round(g+i*cw),0,1,h));
    for (NSInteger hour=0; hour<24; ++hour) {
        CGFloat y = round(hour * 60 * scale);
        if (y + 60*scale < NSMinY(dirty) || y > NSMaxY(dirty)+15) continue;
        [[NSColor.labelColor colorWithAlphaComponent:.115] setFill];
        NSRectFill(NSMakeRect(g,y,w-g,1));
        [[NSColor.labelColor colorWithAlphaComponent:.042] setFill];
        NSRectFill(NSMakeRect(g,round(y+30*scale),w-g,1));
        CGFloat edge = MAX(1,y-7);
        if (edge >= NSMinY(self.visibleRect) && edge+15 <= NSMaxY(self.visibleRect)) {
            label(clockLabel(hour*60),NSMakeRect(0,edge,g-8,16),11,NSFontWeightMedium,
                  NSColor.secondaryLabelColor,NSTextAlignmentRight);
        }
    }
    if (today >= 0 && today < 7) {
        CGFloat y = round((_spec.now%1440)*scale), x = g + cw*today;
        [NSColor.systemRedColor setFill];
        NSRectFill(NSMakeRect(x,y,cw,1.5));
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-3,y-2.5,6,6)] fill];
    }
}
- (void)previewDay:(NSInteger)day minute:(NSInteger)minute length:(NSInteger)length {
    if (!_ghost) {
        _ghost = [NSView new];
        _ghost.wantsLayer = YES;
        _ghost.layer.cornerRadius = 8;
        _ghost.layer.borderWidth = 1.5;
        _ghost.layer.borderColor = NSColor.controlAccentColor.CGColor;
        _ghost.layer.backgroundColor = [NSColor.controlAccentColor colorWithAlphaComponent:.23].CGColor;
        _hint = [NSTextField labelWithString:@""];
        _hint.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
        _hint.alignment = NSTextAlignmentCenter;
        _hint.textColor = NSColor.labelColor;
        _hint.drawsBackground = YES;
        _hint.backgroundColor = NSColor.controlBackgroundColor;
        [self addSubview:_ghost];
        [self addSubview:_hint];
    }
    CGFloat x = _spec.gutter + day*self.dayWidth;
    CGFloat y = minute*_spec.scale;
    _ghost.frame = NSMakeRect(x+2, y, self.dayWidth-4, length*_spec.scale);
    _hint.stringValue = [NSString stringWithFormat:@"%@ – %@",clockLabel(minute),clockLabel(minute+length)];
    _hint.frame = NSMakeRect(MIN(NSWidth(self.bounds)-106,x+2), MIN(NSHeight(self.bounds)-21,y+2), 104, 18);
}
- (void)clearPreview {
    [_ghost removeFromSuperview]; _ghost = nil;
    [_hint removeFromSuperview]; _hint = nil;
}
- (BOOL)insideDay:(NSPoint)p { return p.x >= _spec.gutter && NSPointInRect(p,self.bounds); }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (event.clickCount == 2 && [self insideDay:p]) {
        _send(_spec.create,(_spec.day+[self column:p.x])*1440+[self minute:p.y],nil);
    }
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender { return [self draggingUpdated:sender]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    NSPoint p = [self convertPoint:sender.draggingLocation fromView:nil];
    if (!sender.draggingSource || ![self insideDay:p]) { [self clearPreview]; return NSDragOperationNone; }
    NSInteger length = [self lengthOf:sender];
    [self previewDay:[self column:p.x] minute:[self minute:p.y length:length] length:length];
    return NSDragOperationMove;
}
- (void)draggingExited:(id<NSDraggingInfo>)sender { [self clearPreview]; }
- (void)concludeDragOperation:(id<NSDraggingInfo>)sender { [self clearPreview]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    [self clearPreview];
    NSPoint p = [self convertPoint:sender.draggingLocation fromView:nil];
    if (!sender.draggingSource || ![self insideDay:p]) return NO;
    uint64_t task = [[sender.draggingPasteboard stringForType:@"com.today-md.blood.local"] longLongValue];
    if (!task) return NO;
    NSInteger minute = [self minute:p.y length:[self lengthOf:sender]];
    _send(_spec.drop, task, @((_spec.day+[self column:p.x])*1440+minute).stringValue);
    return YES;
}
@end
