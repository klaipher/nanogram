#import <FastBlur/ApplyScreenshotEffect.h>

#import <Accelerate/Accelerate.h>
#import <float.h>

UIImage * _Nullable applyBlurWithRadius(UIImage *image, CGFloat blurRadius, UIColor * tintColor, CGFloat saturationDeltaFactor, UIImage * _Nullable maskImage) {
    if (!image.CGImage || (maskImage && !maskImage.CGImage) || !isfinite(blurRadius) || !isfinite(saturationDeltaFactor) || image.size.width < 1 || image.size.height < 1) {
        return nil;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    CGFloat scale = format.scale;
    CGFloat pixelWidth = ceil(image.size.width * scale);
    CGFloat pixelHeight = ceil(image.size.height * scale);
    if (!(pixelWidth >= 1 && pixelWidth <= 16384 && pixelHeight >= 1 && pixelHeight <= 16384 && pixelWidth * pixelHeight <= 33554432)) {
        return nil;
    }
    CGRect imageRect = { CGPointZero, image.size };
    CGImageRef effectImage = NULL;
    BOOL hasBlur = blurRadius > __FLT_EPSILON__;
    BOOL hasSaturationChange = fabs(saturationDeltaFactor - 1.) > __FLT_EPSILON__;
    if (hasBlur) {
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!space) return nil;
        CGBitmapInfo info = kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst;
        CGContextRef effectInContext = CGBitmapContextCreate(NULL, (size_t)pixelWidth, (size_t)pixelHeight, 8, 0, space, info);
        CGContextRef effectOutContext = CGBitmapContextCreate(NULL, (size_t)pixelWidth, (size_t)pixelHeight, 8, 0, space, info);
        CGColorSpaceRelease(space);
        if (!effectInContext || !effectOutContext) {
            if (effectInContext) CGContextRelease(effectInContext);
            if (effectOutContext) CGContextRelease(effectOutContext);
            return nil;
        }
        CGContextTranslateCTM(effectInContext, 0, pixelHeight - image.size.height * scale);
        CGContextScaleCTM(effectInContext, scale, scale);
        CGContextDrawImage(effectInContext, imageRect, image.CGImage);
        vImage_Buffer effectInBuffer = { CGBitmapContextGetData(effectInContext), (size_t)pixelHeight, (size_t)pixelWidth, CGBitmapContextGetBytesPerRow(effectInContext) };
        vImage_Buffer effectOutBuffer = { CGBitmapContextGetData(effectOutContext), (size_t)pixelHeight, (size_t)pixelWidth, CGBitmapContextGetBytesPerRow(effectOutContext) };
        vImage_Error error = kvImageNoError;
        CGFloat kernel = floor(blurRadius * scale * 3.0 * sqrt(2 * M_PI) / 4 + 0.5);
        if (kernel <= UINT32_MAX) {
            uint32_t radius = (uint32_t)kernel | 1u;
            error = vImageBoxConvolve_ARGB8888(&effectInBuffer, &effectOutBuffer, NULL, 0, 0, radius, radius, NULL, kvImageEdgeExtend);
            if (!error) error = vImageBoxConvolve_ARGB8888(&effectOutBuffer, &effectInBuffer, NULL, 0, 0, radius, radius, NULL, kvImageEdgeExtend);
            if (!error) error = vImageBoxConvolve_ARGB8888(&effectInBuffer, &effectOutBuffer, NULL, 0, 0, radius, radius, NULL, kvImageEdgeExtend);
        } else {
            error = kvImageInvalidKernelSize;
        }
        if (!error && hasSaturationChange) {
            CGFloat s = saturationDeltaFactor;
            CGFloat floatingPointSaturationMatrix[] = {
                0.0722f + 0.9278f * s,  0.0722f - 0.0722f * s,  0.0722f - 0.0722f * s,  0,
                0.7152f - 0.7152f * s,  0.7152f + 0.2848f * s,  0.7152f - 0.7152f * s,  0,
                0.2126f - 0.2126f * s,  0.2126f - 0.2126f * s,  0.2126f + 0.7873f * s,  0,
                0,                    0,                    0,  1,
            };
            const int32_t divisor = 256;
            NSUInteger matrixSize = sizeof(floatingPointSaturationMatrix)/sizeof(floatingPointSaturationMatrix[0]);
            int16_t saturationMatrix[matrixSize];
            for (NSUInteger i = 0; i < matrixSize; ++i) {
                CGFloat value = floor(floatingPointSaturationMatrix[i] * divisor);
                if (!(value >= INT16_MIN && value <= INT16_MAX)) {
                    error = kvImageInvalidParameter;
                    break;
                }
                saturationMatrix[i] = (int16_t)value;
            }
            if (!error) error = vImageMatrixMultiply_ARGB8888(&effectOutBuffer, &effectInBuffer, saturationMatrix, divisor, NULL, NULL, kvImageNoFlags);
        }
        if (!error) effectImage = CGBitmapContextCreateImage(hasSaturationChange ? effectInContext : effectOutContext);
        CGContextRelease(effectInContext);
        CGContextRelease(effectOutContext);
        if (!effectImage) return nil;
    }

    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format];
    UIImage *outputImage = [renderer imageWithActions:^(UIGraphicsImageRendererContext *rendererContext) {
        CGContextRef outputContext = rendererContext.CGContext;
        CGContextScaleCTM(outputContext, 1.0, -1.0);
        CGContextTranslateCTM(outputContext, 0, -image.size.height);

        // Draw base image.
        CGContextDrawImage(outputContext, imageRect, image.CGImage);

        // Draw effect image.
        if (hasBlur) {
            CGContextSaveGState(outputContext);
            if (maskImage) {
                CGContextClipToMask(outputContext, imageRect, maskImage.CGImage);
            }
            CGContextDrawImage(outputContext, imageRect, effectImage);
            CGContextRestoreGState(outputContext);
        }

        // Add in color tint.
        if (tintColor) {
            CGContextSaveGState(outputContext);
            CGContextSetFillColorWithColor(outputContext, tintColor.CGColor);
            CGContextFillRect(outputContext, imageRect);
            CGContextRestoreGState(outputContext);
        }
    }];
    if (effectImage) CGImageRelease(effectImage);
    return outputImage;
}

UIImage * _Nullable applyScreenshotEffectToImage(UIImage * _Nonnull image) {
    return applyBlurWithRadius(image, 10.0f, nil, 1.8f, nil);
}
