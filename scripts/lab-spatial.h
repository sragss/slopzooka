#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Host-only bridge. The caller has already verified the worktree's simulator lease.
@interface LabSpatialInput : NSObject
- (nullable instancetype)initWithDeveloperDirectory:(NSString *)directory
                                              udid:(NSUUID *)udid
                                              name:(NSString *)name
                                             error:(NSError **)error;
- (BOOL)sendGazeX:(float)x y:(float)y pinching:(BOOL)pinching error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
