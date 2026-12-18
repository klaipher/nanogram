//
//  ASGraphicsContext.mm
//  Texture
//
//  Copyright (c) Pinterest, Inc.  All rights reserved.
//  Licensed under Apache 2.0: http://www.apache.org/licenses/LICENSE-2.0
//

#import <AsyncDisplayKit/ASGraphicsContext.h>
#import <AsyncDisplayKit/ASAssert.h>
#import <AsyncDisplayKit/ASConfigurationInternal.h>
#import <AsyncDisplayKit/ASInternalHelpers.h>
#import <AsyncDisplayKit/ASAvailability.h>


#if AS_AT_LEAST_IOS13
#define ASPerformBlockWithTraitCollection(work, traitCollection) \
    if (@available(iOS 13.0, tvOS 13.0, *)) { \
      UITraitCollection *uiTraitCollection = ASPrimitiveTraitCollectionToUITraitCollection(traitCollection); \
      [uiTraitCollection performAsCurrentTraitCollection:^{ \
        work(); \
      }];\
    } else { \
      work(); \
    }
#else
#define ASPerformBlockWithTraitCollection(work, traitCollection) work();
#endif


// The default .automatic range records every drawing, inspects it and replays it into the
// format it picks. Telegram's colours are sRGB, so ask for the standard range directly.
NS_INLINE void ASConfigureExtendedRange(UIGraphicsImageRendererFormat *format)
{
  format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
}

UIImage *ASGraphicsCreateImageWithOptions(CGSize size, BOOL opaque, CGFloat scale, UIImage *sourceImage,
                                          asdisplaynode_iscancelled_block_t NS_NOESCAPE isCancelled,
                                          void (^NS_NOESCAPE work)())
{
  return ASGraphicsCreateImage(ASPrimitiveTraitCollectionMakeDefault(), size, opaque, scale, sourceImage, isCancelled, work);
}

UIImage *ASGraphicsCreateImage(ASPrimitiveTraitCollection traitCollection, CGSize size, BOOL opaque, CGFloat scale, UIImage * sourceImage, asdisplaynode_iscancelled_block_t NS_NOESCAPE isCancelled, void (NS_NOESCAPE ^work)()) {
  if (!isfinite(size.width) || !isfinite(size.height) || size.width <= 0 || size.height <= 0 || !isfinite(scale) || scale < 0) {
    return nil;
  }
  static UIGraphicsImageRendererFormat *defaultFormat;
  static UIGraphicsImageRendererFormat *opaqueFormat;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    defaultFormat = [UIGraphicsImageRendererFormat preferredFormat];
    opaqueFormat = [UIGraphicsImageRendererFormat preferredFormat];
    opaqueFormat.opaque = YES;
    ASConfigureExtendedRange(defaultFormat);
    ASConfigureExtendedRange(opaqueFormat);
  });

  UIGraphicsImageRendererFormat *format;
  if (sourceImage) {
    format = sourceImage.renderingMode == UIImageRenderingModeAlwaysTemplate ? [UIGraphicsImageRendererFormat preferredFormat] : sourceImage.imageRendererFormat;
    format.opaque = opaque;
    format.scale = scale > 0 ? scale : defaultFormat.scale;
  } else if (scale == 0 || scale == defaultFormat.scale) {
    format = opaque ? opaqueFormat : defaultFormat;
  } else {
    format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = opaque;
    format.scale = scale;
    ASConfigureExtendedRange(format);
  }

  // Avoid using the imageWithActions: method because it does not support cancellation at the
  // last moment i.e. before actually creating the resulting image.
  __block UIImage *image = nil;
  NSError *error = nil;
  [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format]
      runDrawingActions:^(UIGraphicsImageRendererContext *rendererContext) {
        ASDisplayNodeCAssert(UIGraphicsGetCurrentContext(), @"Should have a context!");
        ASPerformBlockWithTraitCollection(work, traitCollection);
      }
      completionActions:^(UIGraphicsImageRendererContext *rendererContext) {
        if (isCancelled == nil || !isCancelled()) {
          image = rendererContext.currentImage;
        }
      }
      error:&error];
  if (error) {
    NSCAssert(NO, @"Error drawing: %@", error);
  }
  return image;
}

UIImage *ASGraphicsCreateGrayscaleImage(ASPrimitiveTraitCollection traitCollection, CGSize size, CGFloat scale, asdisplaynode_iscancelled_block_t NS_NOESCAPE isCancelled, void (NS_NOESCAPE ^work)()) {
  // The colour space the .automatic renderer picked for gray drawing.
  static CGColorSpaceRef grayColorSpace;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    grayColorSpace = CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
  });

  if (scale == 0) {
    scale = ASScreenScale();
  }
  // Same pixel size as UIGraphicsImageRenderer. NaN, infinite or huge sizes fail the checks.
  CGFloat pixelWidth = ceil(size.width * scale);
  CGFloat pixelHeight = ceil(size.height * scale);
  CGContextRef context = NULL;
  if (grayColorSpace != NULL && pixelWidth >= 1.0 && pixelHeight >= 1.0 && pixelWidth <= 16384.0 && pixelHeight <= 16384.0) {
    context = CGBitmapContextCreate(NULL, (size_t)pixelWidth, (size_t)pixelHeight, 8, 0, grayColorSpace, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
  }
  if (context == NULL) {
    return ASGraphicsCreateImage(traitCollection, size, NO, scale, nil, isCancelled, work);
  }

  // UIKit coordinates: origin at the top left, in points.
  CGContextTranslateCTM(context, 0.0, pixelHeight);
  CGContextScaleCTM(context, scale, -scale);

  UIGraphicsPushContext(context);
  ASPerformBlockWithTraitCollection(work, traitCollection)
  UIGraphicsPopContext();

  UIImage *image = nil;
  if (isCancelled == nil || !isCancelled()) {
    CGImageRef cgImage = CGBitmapContextCreateImage(context);
    if (cgImage != NULL) {
      image = [UIImage imageWithCGImage:cgImage scale:scale orientation:UIImageOrientationUp];
      CGImageRelease(cgImage);
    }
  }
  CGContextRelease(context);
  return image;
}

UIImage *ASGraphicsCreateImageWithTraitCollectionAndOptions(ASPrimitiveTraitCollection traitCollection, CGSize size, BOOL opaque, CGFloat scale, UIImage * sourceImage, void (NS_NOESCAPE ^work)()) {
  return ASGraphicsCreateImage(traitCollection, size, opaque, scale, sourceImage, nil, work);
}
