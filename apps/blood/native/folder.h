#import <Foundation/Foundation.h>

@interface TDFolderWatch : NSObject
- (instancetype)initWithPath:(NSString *)path changed:(void (^)(void))changed;
- (void)stop;
@end
