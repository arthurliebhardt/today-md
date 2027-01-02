#import "swift.h"
#import <sqlite3.h>

// Read the Swift app's database into its own backup format. The database is
// opened read-only and nothing is ever written next to it.
static NSString *column(sqlite3_stmt *row, int i) {
    const unsigned char *text = sqlite3_column_text(row, i);
    return text ? [NSString stringWithUTF8String:(const char *)text] : nil;
}

static NSString *date(double seconds) {
    static NSISO8601DateFormatter *format;
    if (!format) format = [NSISO8601DateFormatter new];
    return [format stringFromDate:[NSDate dateWithTimeIntervalSince1970:floor(seconds)]];
}

static BOOL each(sqlite3 *db, NSString *sql, void (^visit)(sqlite3_stmt *row)) {
    sqlite3_stmt *query = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &query, NULL) != SQLITE_OK) return NO;
    int step;
    while ((step = sqlite3_step(query)) == SQLITE_ROW) visit(query);
    sqlite3_finalize(query);
    return step == SQLITE_DONE;
}

// Plans are stored with dates in seconds since 2001.
static NSDictionary *plan(NSString *json) {
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *result = [value mutableCopy];
    if ([value[@"completedAt"] isKindOfClass:NSNumber.class]) {
        result[@"completedAt"] = date([value[@"completedAt"] doubleValue] + NSTimeIntervalSince1970);
    }
    return result.count ? result : nil;
}

static NSData *readArchive(NSString *path) {
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(path.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return nil;
    }
    sqlite3_busy_timeout(db, 3000);
    NSMutableArray *lists = [NSMutableArray array], *inbox = [NSMutableArray array];
    NSMutableDictionary *groups = [NSMutableDictionary dictionary], *tasks = [NSMutableDictionary dictionary];
    __block BOOL schedules = NO, plans = NO;
    // One transaction, so an edit in the Swift app can't split the snapshot.
    BOOL ok = sqlite3_exec(db, "BEGIN", NULL, NULL, NULL) == SQLITE_OK;
    ok = ok && each(db, @"PRAGMA table_info(tasks)", ^(sqlite3_stmt *row) {
        NSString *name = column(row, 1);
        if ([name isEqualToString:@"scheduling_state_raw"]) schedules = YES;
        if ([name isEqualToString:@"plan_json"]) plans = YES;
    });
    ok = ok && each(db, @"SELECT id, name, icon, color_name, sort_order FROM task_lists ORDER BY sort_order, id", ^(sqlite3_stmt *row) {
        NSString *key = column(row, 0);
        if (!key) return;
        groups[key] = [NSMutableArray array];
        [lists addObject:[@{@"id":key, @"name":column(row, 1) ?: @"", @"icon":column(row, 2) ?: @"", @"colorName":column(row, 3) ?: @"",
            @"sortOrder":@(sqlite3_column_int64(row, 4)), @"tasks":groups[key]} mutableCopy]];
    });
    NSString *sql = [NSString stringWithFormat:@"SELECT id, list_id, title, is_done, block_raw, sort_order, creation_date, %@, %@ "
        "FROM tasks ORDER BY sort_order, id", schedules ? @"scheduling_state_raw" : @"'unscheduled'", plans ? @"plan_json" : @"NULL"];
    ok = ok && each(db, sql, ^(sqlite3_stmt *row) {
        NSString *key = column(row, 0), *list = column(row, 1);
        if (!key) return;
        NSMutableDictionary *task = [@{@"id":key, @"title":column(row, 2) ?: @"", @"isDone":@((BOOL)(sqlite3_column_int(row, 3) != 0)),
            @"blockRaw":column(row, 4) ?: @"backlog", @"sortOrder":@(sqlite3_column_int64(row, 5)),
            @"creationDate":date(sqlite3_column_double(row, 6)), @"schedulingStateRaw":column(row, 7) ?: @"unscheduled",
            @"subtasks":[NSMutableArray array]} mutableCopy];
        NSDictionary *details = plan(column(row, 8));
        if (details) task[@"plan"] = details;
        tasks[key] = task;
        [(list ? groups[list] : nil) ?: inbox addObject:task];
    });
    ok = ok && each(db, @"SELECT task_id, content, last_modified FROM task_notes", ^(sqlite3_stmt *row) {
        NSString *key = column(row, 0);
        if (key) tasks[key][@"note"] = @{@"content":column(row, 1) ?: @"", @"lastModified":date(sqlite3_column_double(row, 2))};
    });
    ok = ok && each(db, @"SELECT id, task_id, title, is_completed, sort_order FROM subtasks ORDER BY sort_order, id", ^(sqlite3_stmt *row) {
        NSString *key = column(row, 1);
        if (key) [tasks[key][@"subtasks"] addObject:@{@"id":column(row, 0) ?: @"", @"title":column(row, 2) ?: @"",
            @"isCompleted":@((BOOL)(sqlite3_column_int(row, 3) != 0)), @"sortOrder":@(sqlite3_column_int64(row, 4))}];
    });
    sqlite3_exec(db, "COMMIT", NULL, NULL, NULL);
    sqlite3_close(db);
    if (!ok) return nil;
    return [NSJSONSerialization dataWithJSONObject:@{@"version":@1, @"exportedAt":date(NSDate.date.timeIntervalSince1970),
        @"lists":lists, @"unassignedTasks":inbox} options:0 error:nil];
}

NSData *TDSwiftArchive(NSString *path) {
    if (path) return readArchive(path);
    // The released app is sandboxed. A build from source isn't. If both
    // exist, the one used last is the one with the current tasks.
    NSString *home = NSHomeDirectory(), *newest = nil;
    NSDate *latest = NSDate.distantPast;
    for (NSString *base in @[@"Library/Containers/com.today-md.app/Data/Library/Application Support", @"Library/Application Support"]) {
        NSString *file = [[home stringByAppendingPathComponent:base] stringByAppendingPathComponent:@"today-md/today-md.sqlite"];
        NSDate *used = [NSFileManager.defaultManager attributesOfItemAtPath:file error:nil].fileModificationDate;
        if (used && [used compare:latest] == NSOrderedDescending) { latest = used; newest = file; }
    }
    return newest ? readArchive(newest) : nil;
}
