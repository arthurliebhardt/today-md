#import "calendar.h"
#import <EventKit/EventKit.h>

static NSCalendar *civilCalendar(void) {
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = NSTimeZone.defaultTimeZone;
    return cal;
}

static NSInteger localMinute(NSDate *date) {
    return (NSInteger)floor((date.timeIntervalSince1970 + [NSTimeZone.defaultTimeZone secondsFromGMTForDate:date]) / 60.0);
}

// A date column always contains 1,440 wall-clock positions. Derive the
// instant from components and refuse nonexistent local times at DST jumps.
static NSDate *instant(NSInteger minute) {
    if (minute < 0 || minute > 85000 * 1440) return nil;
    NSCalendar *utc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    utc.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    NSDate *label = [NSDate dateWithTimeIntervalSince1970:minute * 60.0];
    NSCalendarUnit units = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitHour | NSCalendarUnitMinute;
    NSDate *date = [civilCalendar() dateFromComponents:[utc components:units fromDate:label]];
    return date && localMinute(date) == minute ? date : nil;
}

uint64_t td_valid_time(uint64_t start, uint64_t minutes) {
    @autoreleasepool {
        if (start > 85000 * 1440 || minutes < 15 || minutes > 1440) return 0;
        NSDate *from = instant(start), *to = instant(start + minutes);
        return from && to && [from compare:to] == NSOrderedAscending;
    }
}

static NSString *marker(NSString *owner, NSString *key) {
    if (![[NSUUID alloc] initWithUUIDString:owner] || ![[NSUUID alloc] initWithUUIDString:key]) return nil;
    return [NSString stringWithFormat:@"today-md-blood://block/%@/%@",owner,key];
}

static uint32_t calendarTint(EKCalendar *calendar) {
    if (!calendar.CGColor) return 0x4b87e5ff;
    NSColor *color = [[NSColor colorWithCGColor:calendar.CGColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!color) return 0x4b87e5ff;
    return ((uint32_t)round(color.redComponent*255)<<24) | ((uint32_t)round(color.greenComponent*255)<<16) |
        ((uint32_t)round(color.blueComponent*255)<<8) | 255;
}

static NSString *linkKey(EKEvent *event, NSString *owner) {
    NSString *url = event.URL.absoluteString;
    if (!url.length || ![url hasPrefix:@"today-md-blood://block/"]) return @"";
    NSString *key = event.URL.lastPathComponent;
    return [url isEqualToString:marker(owner,key)] ? key : @"";
}

static BOOL editable(EKEvent *event) {
    return event.calendar.allowsContentModifications && !event.hasAttendees && !event.hasRecurrenceRules &&
        !event.isDetached && !event.isAllDay;
}

// Matches the sections that TodayMdCalendarService writes into event notes.
static NSString *swiftTask(EKEvent *event) {
    NSString *notes = event.hasNotes ? event.notes : nil;
    if (![notes containsString:@"Created from today-md"]) return nil;
    for (NSString *line in [notes componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (![line hasPrefix:@"Task ID: "]) continue;
        NSString *raw = [[line substringFromIndex:9] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        return [[NSUUID alloc] initWithUUIDString:raw].UUIDString.lowercaseString;
    }
    return nil;
}

static NSDictionary *eventInfo(EKEvent *event, NSString *owner) {
    NSInteger start = localMinute(event.startDate), end = localMinute(event.endDate);
    if (start < 0 || end < 0 || event.status == EKEventStatusCanceled) return nil;
    if (event.isAllDay && end % 1440 == 1439) end += 1;
    if (end <= start) end = start + MAX(1, (NSInteger)([event.endDate timeIntervalSinceDate:event.startDate]/60));
    NSString *key = linkKey(event,owner);
    NSString *url = event.URL.absoluteString ?: @"";
    if (![event.URL.scheme.lowercaseString isEqualToString:@"https"] &&
        ![event.URL.scheme.lowercaseString isEqualToString:@"http"]) url = @"";
    return @{@"identifier":event.eventIdentifier ?: @"", @"calendar":event.calendar.calendarIdentifier ?: @"",
        @"key":key, @"title":event.title ?: @"Untitled event", @"start":@(start), @"end":@(end),
        @"location":event.location ?: @"", @"url":url, @"all_day":@(event.isAllDay),
        @"busy":@((BOOL)(event.availability != EKEventAvailabilityFree))};
}

static NSArray<EKEvent *> *fetch(EKEventStore *store, NSInteger day, NSInteger days, NSArray<EKCalendar *> *calendars) {
    NSDate *a = instant(day * 1440);
    NSDate *b = instant((day + days) * 1440);
    if (!a || !b || !calendars.count) return @[];
    return [store eventsMatchingPredicate:[store predicateForEventsWithStartDate:a endDate:b calendars:calendars]];
}

static NSDictionary *snapshot(EKEventStore *store, NSDictionary *request) {
    NSArray *sources = [store calendarsForEntityType:EKEntityTypeEvent];
    NSMutableArray *calendars = [NSMutableArray array];
    NSMutableSet *known = [NSMutableSet set];
    for (EKCalendar *calendar in sources) {
        if (!calendar.calendarIdentifier.length) continue;
        [known addObject:calendar.calendarIdentifier];
        [calendars addObject:@{@"id":calendar.calendarIdentifier, @"title":calendar.title ?: @"Calendar",
            @"account":calendar.source.title ?: @"", @"color":@(calendarTint(calendar)),
            @"writable":@(calendar.allowsContentModifications)}];
    }
    [calendars sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"title" ascending:YES]]];
    NSString *owner = request[@"owner"];
    NSMutableArray *events = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableDictionary *linked = [NSMutableDictionary dictionary];
    void (^include)(EKEvent *) = ^(EKEvent *event) {
        if (!event) return;
        NSString *unique = [NSString stringWithFormat:@"%@/%@/%@",event.calendar.calendarIdentifier,
            event.eventIdentifier ?: event.calendarItemIdentifier, event.startDate];
        if ([seen containsObject:unique]) return;
        [seen addObject:unique];
        NSDictionary *row = eventInfo(event,owner);
        if (row) {
            [events addObject:row];
            if ([row[@"key"] length]) linked[row[@"identifier"]] = row[@"key"];
        }
    };
    NSInteger today = [request[@"today"] integerValue];
    // Include the complete 14-day availability search for dates opened
    // from a future week or typed into the scheduling editor.
    for (EKEvent *event in fetch(store,today,21,sources)) include(event);
    for (NSString *property in @[@"week",@"agenda",@"inspect_day"]) {
        NSInteger first = [request[property] integerValue];
        if (first > 0 && (first < today || first + 14 > today + 21)) {
            for (EKEvent *event in fetch(store,first,14,sources)) include(event);
        }
    }
    NSMutableArray *missing = [NSMutableArray array];
    for (NSDictionary *ref in request[@"links"]) {
        if (![known containsObject:ref[@"calendar"]]) continue;
        if ([linked[ref[@"identifier"]] isEqualToString:ref[@"key"]]) continue;
        EKEvent *event = [store eventWithIdentifier:ref[@"identifier"]];
        if (event && [linkKey(event,owner) isEqualToString:ref[@"key"]]) include(event);
        else [missing addObject:ref[@"key"]];
    }
    [events sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"start" ascending:YES]]];
    return @{@"status":@"ready",@"calendars":calendars,@"events":events,@"missing":missing};
}

static NSData *jsonData(NSDictionary *data) {
    return [NSJSONSerialization dataWithJSONObject:data options:0 error:nil];
}

@interface TDCalendars ()
@property EKEventStore *writer;
@property dispatch_queue_t reader;
@property BOOL stopped;
@property uint64_t generation;
@end

@implementation TDCalendars
- (instancetype)init {
    if ((self = [super init])) {
        _reader = dispatch_queue_create("com.today-md.blood.calendar",DISPATCH_QUEUE_SERIAL);
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(storeChanged:)
            name:EKEventStoreChangedNotification object:nil];
    }
    return self;
}
- (void)storeChanged:(NSNotification *)notification {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.stopped && self.changed) self.changed();
    });
}
- (void)deliver:(NSDictionary *)data request:(uint64_t)number {
    if (_stopped || number != _generation || !_received) return;
    NSString *payload = [[NSString alloc] initWithData:jsonData(data) encoding:NSUTF8StringEncoding];
    _received(number, payload);
}
- (void)read:(NSDictionary *)request {
    uint64_t number = [request[@"request"] unsignedLongLongValue];
    if (self.stopped || number != _generation) return;
    EKAuthorizationStatus access = [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
    if (access != EKAuthorizationStatusFullAccess) {
        NSString *status = access == EKAuthorizationStatusRestricted ? @"restricted" :
            access == EKAuthorizationStatusNotDetermined ? @"unknown" : @"denied";
        [self deliver:@{@"status":status} request:number];
        return;
    }
    dispatch_async(_reader, ^{
        @autoreleasepool {
            // Nothing from this store escapes its queue. Only the displayed
            // fields and opaque identities cross back to the main thread.
            EKEventStore *store = [[EKEventStore alloc] init];
            NSDictionary *result = snapshot(store,request);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self deliver:result request:number];
            });
        }
    });
}
- (void)query:(NSData *)settings {
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:settings options:0 error:nil];
    _generation = [request[@"request"] unsignedLongLongValue];
    EKAuthorizationStatus access = [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
    if ([request[@"permission"] boolValue] &&
        (access == EKAuthorizationStatusNotDetermined || access == EKAuthorizationStatusWriteOnly)) {
        if (!_writer) _writer = [[EKEventStore alloc] init];
        [_writer requestFullAccessToEventsWithCompletion:^(BOOL granted, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self read:request]; });
        }];
    } else {
        [self read:request];
    }
}
- (void)stop {
    _stopped = YES;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    self.changed = nil;
    self.received = nil;
    _writer = nil;
}

static NSData *failure(NSString *reason) {
    return jsonData(@{@"ok":@NO,@"message":reason});
}

static BOOL matches(EKEvent *event, NSDictionary *record) {
    NSDictionary *b = record[@"block"];
    return [event.title isEqualToString:record[@"title"]] &&
        [event.calendar.calendarIdentifier isEqualToString:b[@"calendar"]] &&
        localMinute(event.startDate) == [b[@"start"] integerValue] &&
        localMinute(event.endDate) == [b[@"start"] integerValue]+[b[@"minutes"] integerValue];
}

- (NSData *)swiftBlocksFrom:(uint64_t)today {
    NSMutableArray *rows = [NSMutableArray array];
    if (!_stopped && [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent] == EKAuthorizationStatusFullAccess) {
        if (!_writer) _writer = [[EKEventStore alloc] init];
        for (EKEvent *event in fetch(_writer,(NSInteger)today,366,[_writer calendarsForEntityType:EKEntityTypeEvent])) {
            NSString *task = swiftTask(event);
            if (!task || event.URL || !editable(event) || !event.eventIdentifier.length) continue;
            NSInteger start = localMinute(event.startDate), end = localMinute(event.endDate);
            if (start < 0 || end <= start) continue;
            [rows addObject:@{@"identifier":event.eventIdentifier, @"calendar":event.calendar.calendarIdentifier,
                @"task":task, @"title":event.title ?: @"", @"start":@(start), @"end":@(end)}];
        }
    }
    return jsonData(@{@"events":rows});
}
- (NSData *)applyChange:(NSData *)data {
    if (_stopped || [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent] != EKAuthorizationStatusFullAccess) {
        return failure(@"Allow Calendar access to update this block.");
    }
    if (!_writer) _writer = [[EKEventStore alloc] init];
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSDictionary *old = [request[@"old"] isKindOfClass:NSDictionary.class] ? request[@"old"] : nil;
    NSDictionary *next = [request[@"next"] isKindOfClass:NSDictionary.class] ? request[@"next"] : nil;
    NSDictionary *b = (next ?: old)[@"block"];
    NSString *url = marker(request[@"owner"], b[@"key"]);
    if (!url.length) return failure(@"Could not identify the calendar block.");
    EKEvent *event = nil;
    NSString *adopt = request[@"adopt"];
    if (adopt.length) {
        event = next ? [_writer eventWithIdentifier:next[@"identifier"]] : nil;
        if (!event || event.URL || !editable(event) || ![swiftTask(event) isEqualToString:adopt] || !matches(event,next)) {
            return failure(@"This event changed in Calendar. Refresh before linking.");
        }
        // Only add the link. The Swift app's notes stay in the event.
        event.URL = [NSURL URLWithString:url];
        NSError *problem = nil;
        if (![_writer saveEvent:event span:EKSpanThisEvent commit:YES error:&problem]) {
            [_writer reset];
            return failure(@"Calendar could not link the block.");
        }
        return jsonData(@{@"ok":@YES,@"identifier":event.eventIdentifier});
    }
    if (old) {
        event = [_writer eventWithIdentifier:old[@"identifier"]];
        if (!event || ![event.URL.absoluteString isEqualToString:url] || !editable(event)) {
            return failure(@"Calendar block changed or is read-only. Refresh calendars.");
        }
        if (next && matches(event,next)) return jsonData(@{@"ok":@YES,@"identifier":event.eventIdentifier});
        if (!matches(event,old)) return failure(@"This event changed in Calendar. Refresh before editing.");
    }
    NSError *error = nil;
    if (!next) {
        if (!event || ![_writer removeEvent:event span:EKSpanThisEvent commit:YES error:&error]) {
            return failure(@"Couldn’t remove the time block from Calendar.");
        }
        return jsonData(@{@"ok":@YES});
    }
    EKCalendar *calendar = [_writer calendarWithIdentifier:b[@"calendar"]];
    if (!calendar || !calendar.allowsContentModifications) return failure(@"Choose a writable calendar in Settings.");
    NSInteger start = [b[@"start"] integerValue], length = [b[@"minutes"] integerValue];
    NSDate *from = instant(start), *to = instant(start+length);
    if (!from || !to || [from compare:to] != NSOrderedAscending) {
        return failure(@"That local time doesn’t exist. Choose another time.");
    }
    if (!old) {
        // Recover an interrupted write without creating a duplicate event.
        for (EKEvent *prior in fetch(_writer,start/1440,1,@[calendar])) {
            if (![prior.URL.absoluteString isEqualToString:url]) continue;
            if (matches(prior,next)) return jsonData(@{@"ok":@YES,@"identifier":prior.eventIdentifier});
            return failure(@"A linked event already exists. Refresh calendars.");
        }
        event = [EKEvent eventWithEventStore:_writer];
        event.URL = [NSURL URLWithString:url];
        NSString *notes = request[@"notes"];
        if (notes.length) event.notes = notes;
    }
    event.calendar = calendar;
    event.title = next[@"title"];
    event.startDate = from;
    event.endDate = to;
    if (calendar.supportedEventAvailabilities & EKCalendarEventAvailabilityBusy) event.availability = EKEventAvailabilityBusy;
    if (![_writer saveEvent:event span:EKSpanThisEvent commit:YES error:&error] || !event.eventIdentifier.length) {
        [_writer reset];
        return failure(@"Calendar could not save the block. The time is saved locally.");
    }
    return jsonData(@{@"ok":@YES,@"identifier":event.eventIdentifier});
}
@end
