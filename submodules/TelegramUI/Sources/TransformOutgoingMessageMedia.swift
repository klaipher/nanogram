import Foundation
import UIKit
import TelegramCore
import Postbox
import SwiftSignalKit
import Display
import PhotoResources
import ImageCompression

public func transformOutgoingMessageMedia(postbox: Postbox, network: Network, media: AnyMediaReference, opportunistic: Bool) -> Signal<AnyMediaReference?, NoError> {
    if let paidContent = media.media as? TelegramMediaPaidContent {
        var signals: [Signal<AnyMediaReference?, NoError>] = []
        for case let .full(fullMedia) in paidContent.extendedMedia {
            signals.append(transformOutgoingMessageMedia(postbox: postbox, network: network, media: media.withUpdatedMedia(fullMedia), opportunistic: opportunistic))
        }
        return combineLatest(signals)
        |> mapToSignal { results -> Signal<AnyMediaReference?, NoError> in
            let mediaResults = results.compactMap { $0?.media }
            if mediaResults.count == signals.count {
                return .single(media.withUpdatedMedia(TelegramMediaPaidContent(amount: paidContent.amount, extendedMedia: mediaResults.map { .full(media: $0) })))
            } else if opportunistic {
                return .single(nil)
            } else {
                return .complete()
            }
        }
    }
    
    switch media.media {
        case let file as TelegramMediaFile:
            let signal = Signal<MediaResourceData, NoError> { subscriber in
                let fetch = fetchedMediaResource(mediaBox: postbox.mediaBox, userLocation: .other, userContentType: MediaResourceUserContentType(file: file), reference: media.resourceReference(file.resource)).start()
                let data = postbox.mediaBox.resourceData(file.resource, option: .complete(waitUntilFetchStatus: true)).start(next: { next in
                    subscriber.putNext(next)
                    if next.complete {
                        subscriber.putCompletion()
                    }
                })
                
                return ActionDisposable {
                    fetch.dispose()
                    data.dispose()
                }
            }
            
            let result: Signal<MediaResourceData, NoError>
            if opportunistic {
                result = signal |> take(1)
            } else {
                result = signal
            }
            
            return result
            |> mapToSignal { data -> Signal<AnyMediaReference?, NoError> in
                if data.complete {
                    if file.mimeType.hasPrefix("image/") && !file.mimeType.hasSuffix("/webp") {
                        return Signal { subscriber in
                            var updated = file.withUpdatedSize(data.size)
                            if let preview = mediaPhotoPreview(path: data.path), let jpeg = UIImage(cgImage: preview.image).jpegData(compressionQuality: 0.6) {
                                let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max))
                                postbox.mediaBox.storeResourceData(resource.id, data: jpeg)
                                let dimensions = CGSize(width: preview.image.width, height: preview.image.height)
                                var attributes = file.attributes
                                attributes.removeAll { attribute in
                                    if case .ImageSize = attribute { return true }
                                    return false
                                }
                                attributes.append(.ImageSize(size: PixelDimensions(preview.originalSize)))
                                updated = updated.withUpdatedPreviewRepresentations([TelegramMediaImageRepresentation(dimensions: PixelDimensions(dimensions), resource: resource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)]).withUpdatedAttributes(attributes)
                            }
                            subscriber.putNext(media.withUpdatedMedia(updated))
                            subscriber.putCompletion()
                            return EmptyDisposable
                        } |> runOn(Queue.concurrentDefaultQueue())
                    } else if file.mimeType.hasPrefix("video/") && !file.mimeType.hasSuffix("/webm") {
                        return mediaVideoPreview(path: data.path, maximumSize: CGSize(width: 320, height: 320))
                        |> map { frame -> AnyMediaReference? in
                            var updated = file.withUpdatedSize(data.size)
                            if let frame, let jpeg = UIImage(cgImage: frame).jpegData(compressionQuality: 0.6) {
                                let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max))
                                postbox.mediaBox.storeResourceData(resource.id, data: jpeg)
                                let dimensions = CGSize(width: frame.width, height: frame.height)
                                updated = updated.withUpdatedPreviewRepresentations([TelegramMediaImageRepresentation(dimensions: PixelDimensions(dimensions), resource: resource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)])
                            }
                            return media.withUpdatedMedia(updated)
                        }
                    } else {
                        let updatedFile = file.withUpdatedSize(data.size)
                        return .single(media.withUpdatedMedia(updatedFile))
                    }
                } else if opportunistic {
                    return .single(nil)
                } else {
                    return .complete()
                }
            }
        case let image as TelegramMediaImage:
            if let representation = largestImageRepresentation(image.representations) {
                let signal = Signal<MediaResourceData, NoError> { subscriber in
                    let fetch = fetchedMediaResource(mediaBox: postbox.mediaBox, userLocation: .other, userContentType: .image, reference: media.resourceReference(representation.resource)).start()
                    let data = postbox.mediaBox.resourceData(representation.resource, option: .complete(waitUntilFetchStatus: true)).start(next: { next in
                        subscriber.putNext(next)
                        if next.complete {
                            subscriber.putCompletion()
                        }
                    })
                    
                    return ActionDisposable {
                        fetch.dispose()
                        data.dispose()
                    }
                }
                
                let result: Signal<MediaResourceData, NoError>
                if opportunistic {
                    result = signal
                    |> take(1)
                } else {
                    result = signal
                }
                
                return result
                |> deliverOn(Queue(name: "org.nanogram.outgoing-photo-preview"))
                |> mapToSignal { data -> Signal<AnyMediaReference?, NoError> in
                    if data.complete {
                        if let smallest = smallestImageRepresentation(image.representations), smallest.dimensions.width > 100 || smallest.dimensions.height > 100 {
                            let tempFile = TempBox.shared.tempFile(fileName: "file")
                            defer {
                                TempBox.shared.dispose(tempFile)
                            }
                            if let preview = mediaPhotoPreview(path: data.path), let smallestData = compressImageToJPEG(UIImage(cgImage: preview.image), quality: 0.7, tempFilePath: tempFile.path) {
                                let smallestSize = CGSize(width: preview.image.width, height: preview.image.height)
                                var representations = image.representations
                                
                                let thumbnailResource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max))
                                postbox.mediaBox.storeResourceData(thumbnailResource.id, data: smallestData)
                                representations.append(TelegramMediaImageRepresentation(dimensions: PixelDimensions(smallestSize), resource: thumbnailResource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false))
                                let updatedImage = TelegramMediaImage(imageId: image.imageId, representations: representations, immediateThumbnailData: image.immediateThumbnailData, reference: image.reference, partialReference: image.partialReference, flags: [], video: image.video)
                                return .single(media.withUpdatedMedia(updatedImage))
                            }
                        }
                        
                        return .single(nil)
                    } else if opportunistic {
                        return .single(nil)
                    } else {
                        return .complete()
                    }
                }
            } else {
                return .single(nil)
            }
        default:
            return .single(nil)
    }
}
