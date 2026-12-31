#import "folder.h"
#import <CoreServices/CoreServices.h>

@interface TDFolderWatch ()
@property(nonatomic,copy) void (^changed)(void);
@property FSEventStreamRef stream;
@end

// Report only the snapshot and its notes. Cloud clients also write temporary
// files and this app writes Conflict Backups in the same folder.
static void sharedFilesChanged(ConstFSEventStreamRef stream, void *context, size_t count, void *paths,
                               const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
    @autoreleasepool {
        TDFolderWatch *watch = (__bridge TDFolderWatch *)context;
        if (stream != watch.stream || !watch.changed) return;
        NSArray<NSString *> *files = (__bridge NSArray *)paths;
        for (size_t i = 0; i < count; ++i) {
            BOOL rescan = flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged);
            NSString *name = files[i].lastPathComponent;
            NSString *folder = files[i].stringByDeletingLastPathComponent.lastPathComponent;
            BOOL note = [name.pathExtension.lowercaseString isEqualToString:@"md"] && ![name hasPrefix:@"."] &&
                [folder isEqualToString:@"Markdown Archive"];
            if (!rescan && !note && ![name isEqualToString:@"today-md-sync.json"]) continue;
            watch.changed();
            return;
        }
    }
}

@implementation TDFolderWatch
- (instancetype)initWithPath:(NSString *)path changed:(void (^)(void))changed {
    if (!(self = [super init])) return nil;
    _changed = [changed copy];
    FSEventStreamContext context = { .info = (__bridge void *)self };
    _stream = FSEventStreamCreate(NULL, sharedFilesChanged, &context, (__bridge CFArrayRef)@[path],
        kFSEventStreamEventIdSinceNow, .5, kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
        kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagIgnoreSelf);
    if (_stream) {
        FSEventStreamSetDispatchQueue(_stream, dispatch_get_main_queue());
        if (!FSEventStreamStart(_stream)) {
            FSEventStreamInvalidate(_stream);
            FSEventStreamRelease(_stream);
            _stream = NULL;
        }
    }
    return self;
}
- (void)stop {
    if (_stream) {
        FSEventStreamStop(_stream);
        FSEventStreamInvalidate(_stream);
        FSEventStreamRelease(_stream);
        _stream = NULL;
    }
    _changed = nil;
}
- (void)dealloc { [self stop]; }
@end
