#import "update.h"

// The parts of Sparkle 2 used here. Loading the framework by name keeps it out
// of the build, so only a packaged release has to contain it.
@protocol TDSparkleUpdater <NSObject>
- (BOOL)startUpdater:(NSError **)error;
@property(readonly) BOOL canCheckForUpdates;
@property BOOL automaticallyChecksForUpdates;
@end

@protocol TDSparkleController <NSObject>
- (instancetype)initWithStartingUpdater:(BOOL)start updaterDelegate:(id)updater userDriverDelegate:(id)driver;
@property(readonly) id<TDSparkleUpdater> updater;
- (void)checkForUpdates:(id)sender;
@end

@implementation TDUpdates {
    id<TDSparkleController> _controller;
}
+ (NSString *)version {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *version = info[@"CFBundleShortVersionString"], *build = info[@"CFBundleVersion"];
    return version && build ? [NSString stringWithFormat:@"Version %@ (%@)", version, build] : @"Development build";
}
// Sparkle verifies every download against this key. Never start without it.
- (BOOL)configured {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSURL *feed = [NSURL URLWithString:info[@"SUFeedURL"] ?: @""];
    NSData *key = [[NSData alloc] initWithBase64EncodedString:info[@"SUPublicEDKey"] ?: @"" options:0];
    return [feed.scheme isEqualToString:@"https"] && feed.host.length && key.length == 32;
}
- (void)start {
    if (_controller || !self.configured) return;
    NSURL *place = [NSBundle.mainBundle.privateFrameworksURL URLByAppendingPathComponent:@"Sparkle.framework"];
    if (![[NSBundle bundleWithURL:place] load]) return;
    Class type = NSClassFromString(@"SPUStandardUpdaterController");
    id<TDSparkleController> controller = [(id<TDSparkleController>)[type alloc] initWithStartingUpdater:NO
        updaterDelegate:nil userDriverDelegate:nil];
    NSError *error = nil;
    if ([controller.updater startUpdater:&error]) _controller = controller;
    else NSLog(@"Updates could not start: %@", error.localizedDescription);
}
- (BOOL)ready { return _controller != nil; }
- (BOOL)canCheck { return _controller.updater.canCheckForUpdates; }
- (void)check { if (self.canCheck) [_controller checkForUpdates:nil]; }
- (BOOL)automatic { return _controller.updater.automaticallyChecksForUpdates; }
- (void)setAutomatic:(BOOL)enabled { _controller.updater.automaticallyChecksForUpdates = enabled; }
@end
