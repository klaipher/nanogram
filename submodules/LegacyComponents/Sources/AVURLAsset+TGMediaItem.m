#import <LegacyComponents/AVURLAsset+TGMediaItem.h>
#import <LegacyComponents/TGMediaAssetImageSignals.h>

#import <LegacyComponents/TGPhotoEditorUtils.h>
#import "TGVideoTrackDimensions.h"

@implementation AVURLAsset (TGMediaItem)

- (bool)isVideo
{
    return true;
}

- (NSString *)uniqueIdentifier
{
    return self.URL.absoluteString;
}

- (CGSize)originalSize
{
    return TGVideoOriginalSize(self);
}

- (SSignal *)thumbnailImageSignal
{
    return TGVideoThumbnailForAsset(self, TGPhotoThumbnailSizeForCurrentScreen().width);
}

- (SSignal *)screenImageSignal:(NSTimeInterval)__unused position
{
    return nil;
}

- (SSignal *)originalImageSignal:(NSTimeInterval)__unused position
{
    return nil;
}

@end
