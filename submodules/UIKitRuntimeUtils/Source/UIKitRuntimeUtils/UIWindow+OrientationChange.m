#import "UIWindow+OrientationChange.h"

#import <ObjCRuntimeUtils/RuntimeUtils.h>
#import "NotificationCenterUtils.h"

static const void *isRotatingKey = &isRotatingKey;

static NSMutableArray *postDeviceDidChangeOrientationBlocks() {
    static NSMutableArray *array = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        array = [[NSMutableArray alloc] init];
    });
    return array;
}

static bool _isDeviceRotating = false;

@interface UIView (OrientationChangeDeps)

- (void)_updateToInterfaceOrientation:(int)arg1 duration:(double)arg2 force:(BOOL)arg3;

@end

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"

@implementation UIWindow (OrientationChange)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^ {
        [NotificationCenterUtils addNotificationHandler:^bool(NSString *name, id object, NSDictionary *userInfo, void (^passNotification)()) {
            if ([name isEqualToString:@"UIWindowWillRotateNotification"]) {
                [(UIWindow *)object setRotating:true];
                
                passNotification();
                
                return true;
            } else if ([name isEqualToString:@"UIWindowDidRotateNotification"]) {
                [(UIWindow *)object setRotating:false];
            } else if ([name isEqualToString:UIDeviceOrientationDidChangeNotification]) {
                _isDeviceRotating = true;
                
                passNotification();
                
                if (postDeviceDidChangeOrientationBlocks().count != 0) {
                    NSArray *blocks = [postDeviceDidChangeOrientationBlocks() copy];
                    [postDeviceDidChangeOrientationBlocks() removeAllObjects];
                    for (dispatch_block_t block in blocks) {
                        block();
                    }
                }
                
                _isDeviceRotating = false;
                
                return true;
            }
            
            return false;
        }];
    });
}

+ (void)addPostDeviceOrientationDidChangeBlock:(void (^)())block {
    [postDeviceDidChangeOrientationBlocks() addObject:[block copy]];
}

- (void)setRotating:(bool)rotating
{
    [self setAssociatedObject:@(rotating) forKey:isRotatingKey];
}

- (bool)isRotating
{
    return [[self associatedObjectForKey:isRotatingKey] boolValue];
}

+ (bool)isDeviceRotating {
    return _isDeviceRotating;
}

@end

#pragma clang diagnostic pop
