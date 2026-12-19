#pragma once

#import <AVFoundation/AVFoundation.h>
#import <LegacyComponents/TGMediaAssetImageSignals.h>
#import <LegacyComponents/TGPhotoEditorUtils.h>

// TGMediaEditableItem.originalSize is synchronous. Keep its first-video-track
// contract for layout callers. Thumbnail requests load both keys asynchronously.
static inline CGSize TGVideoOriginalSize(AVAsset *asset) {
    for (AVAssetTrack *track in asset.tracks) {
        if ([track.mediaType isEqualToString:AVMediaTypeVideo]) {
            return TGTransformDimensionsWithTransform(track.naturalSize, track.preferredTransform);
        }
    }
    return CGSizeZero;
}

static inline SSignal *TGVideoThumbnailForAsset(AVAsset *asset, CGFloat side) {
    if (!asset) return [SSignal fail:nil];
    SSignal *dimensions = [[SSignal alloc] initWithGenerator:^id<SDisposable>(SSubscriber *subscriber) {
        [asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
            AVAssetTrack *track = tracks.firstObject;
            if (track == nil) {
                [subscriber putError:error];
                return;
            }
            NSArray<NSString *> *keys = @[@"naturalSize", @"preferredTransform"];
            [track loadValuesAsynchronouslyForKeys:keys completionHandler:^{
                for (NSString *key in keys) {
                    NSError *loadError = nil;
                    if ([track statusOfValueForKey:key error:&loadError] != AVKeyValueStatusLoaded) {
                        [subscriber putError:loadError];
                        return;
                    }
                }
                CGSize size = TGTransformDimensionsWithTransform(track.naturalSize, track.preferredTransform);
                if (!(size.width > 0 && size.height > 0)) {
                    [subscriber putError:nil];
                    return;
                }
                [subscriber putNext:[NSValue valueWithCGSize:size]];
                [subscriber putCompletion];
            }];
        }];
        // Other editor and player clients can still be loading this asset.
        return nil;
    }];
    return [dimensions mapToSignal:^SSignal *(NSValue *value) {
        CGSize size = TGScaleToSize(value.CGSizeValue, CGSizeMake(side, side));
        return [TGMediaAssetImageSignals videoThumbnailForAVAsset:asset size:size timestamp:kCMTimeZero];
    }];
}
