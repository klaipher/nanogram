#import "TGMediaPickerShadow.h"
#import "TGImageRenderer.h"

UIImage *TGMediaPickerShadowImage(void) {
    static dispatch_once_t onceToken;
    static UIImage *image;
    dispatch_once(&onceToken, ^{
        image = TGRenderImage(CGSizeMake(1.0f, 20.0f), NO, 0.0f, ^(CGContextRef context) {
            const CGFloat components[] = {0, 0, 0, 0, 0, 0, 0, 0.8f};
            const CGFloat locations[] = {0, 1};
            CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
            CGGradientRef gradient = CGGradientCreateWithColorComponents(colorSpace, components, locations, 2);
            CGColorSpaceRelease(colorSpace);
            if (gradient != NULL) {
                CGContextDrawLinearGradient(context, gradient, CGPointZero, CGPointMake(0, 20.0f), 0);
                CGGradientRelease(gradient);
            }
        });
    });
    return image;
}
