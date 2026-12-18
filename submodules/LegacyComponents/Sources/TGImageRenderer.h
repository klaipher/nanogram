#pragma once

#import <UIKit/UIKit.h>
#import <math.h>

static inline BOOL TGDrawableSize(CGSize size) {
    return isfinite(size.width) && isfinite(size.height) && size.width > 0 && size.height > 0;
}

static inline BOOL TGDrawableCrop(CGRect rect) {
    return TGDrawableSize(rect.size) && isfinite(rect.origin.x) && isfinite(rect.origin.y);
}

static inline UIImage * _Nullable TGRenderImage(CGSize size, BOOL opaque, CGFloat scale, void (NS_NOESCAPE ^ _Nonnull draw)(CGContextRef _Nonnull context)) {
    if (!TGDrawableSize(size) || !isfinite(scale) || scale < 0) {
        return nil;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    if (scale > 0) {
        format.scale = scale;
    }
    CGFloat width = ceil(size.width * format.scale);
    CGFloat height = ceil(size.height * format.scale);
    if (!(width > 0 && height > 0 && width * height < (CGFloat)(NSIntegerMax / 4))) {
        return nil;
    }
    format.opaque = opaque;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *output) {
        draw(output.CGContext);
    }];
}
