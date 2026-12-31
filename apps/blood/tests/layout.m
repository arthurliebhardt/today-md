// Appended only to the offscreen test build of appkit.m.
void td_prepare(double width, double height) {
    @autoreleasepool {
        if (!host) {
            host = [Host new];
            host.parents = [NSMutableArray array];
            host.inputs = [NSMutableDictionary dictionary];
            host.root = [Canvas new];
            host.root.wantsLayer = YES;
        }
        host.root.frame = NSMakeRect(0, 0, width, height);
    }
}

// Draw with the material that macOS 14 and 15 use.
void td_plain_glass(uint64_t plain) { plainGlass = plain != 0; }

static NSUInteger inspect(NSView *root) {
    NSUInteger count = 0;
    for (NSView *child in root.subviews) {
        count++;
        NSRect f = child.frame;
        if (!NSContainsRect(NSInsetRect(root.bounds, -2, -2), f) || f.size.width < 0 || f.size.height < 0) {
            fprintf(stderr, "%s overflow: %s inside %s\n", NSStringFromClass(child.class).UTF8String,
                    NSStringFromRect(f).UTF8String, NSStringFromRect(root.bounds).UTF8String);
            return 0;
        }
        NSView *group = nil;
        if ([child isKindOfClass:Canvas.class]) group = (Canvas *)child;
        if ([child isKindOfClass:TDWeekGrid.class]) group = child;
        if ([child isKindOfClass:GlassPane.class]) group = ((GlassPane *)child).contentView;
        if (@available(macOS 26.0, *)) {
            if ([child isKindOfClass:NSGlassEffectView.class]) group = ((NSGlassEffectView *)child).contentView;
        }
        if ([child isKindOfClass:NSScrollView.class]) group = [(NSScrollView *)child documentView];
        if (group.subviews.count) {
            NSUInteger descendants = inspect(group);
            if (!descendants) return 0;
            count += descendants;
        }
    }
    return count;
}

uint64_t td_check(void) {
    @autoreleasepool {
        [host.root layoutSubtreeIfNeeded];
        return inspect(host.root);
    }
}

static void positionDocuments(NSView *view, double fraction) {
    for (NSView *child in view.subviews) {
        if ([child isKindOfClass:NSScrollView.class]) {
            NSScrollView *scroll = (NSScrollView *)child;
            NSView *doc = scroll.documentView;
            CGFloat y = (doc.bounds.size.height - scroll.contentSize.height) * fraction;
            [scroll.contentView scrollToPoint:NSMakePoint(0, y)];
            [scroll reflectScrolledClipView:scroll.contentView];
        } else {
            positionDocuments(child, fraction);
        }
    }
}

uint64_t td_position(double fraction) {
    @autoreleasepool {
        host.dirty = NO;
        positionDocuments(host.root, fraction);
        return host.dirty;
    }
}

// This affects only the test process and never opens a calendar store.
extern uint64_t td_valid_time(uint64_t start, uint64_t minutes);
uint64_t td_time_in_zone(TEXT(region), uint64_t start, uint64_t minutes) {
    @autoreleasepool {
        NSTimeZone *old = NSTimeZone.defaultTimeZone;
        @try {
            NSTimeZone *zone = [NSTimeZone timeZoneWithName:STR(region)];
            if (!zone) return 2;
            [NSTimeZone setDefaultTimeZone:zone];
            return td_valid_time(start,minutes);
        } @finally {
            [NSTimeZone setDefaultTimeZone:old];
        }
    }
}
