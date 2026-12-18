import Foundation
import UIKit
import TelegramCore
import SwiftSignalKit
import Display
import Pdf
import AVFoundation
import ImageIO

public struct ICloudFileResourceId {
    public let urlData: String
    public let thumbnail: Bool
    
    public var uniqueId: String {
        if self.thumbnail {
            return "icloud-thumb-\(enginePersistentHash32(self.urlData))"
        } else {
            return "icloud-\(enginePersistentHash32(self.urlData))"
        }
    }
    
    public var hashValue: Int {
        return self.uniqueId.hashValue
    }
}

public class ICloudFileResource: TelegramMediaResource {
    public let urlData: String
    public let thumbnail: Bool
    
    public var size: Int64? {
        return nil
    }
    
    public init(urlData: String, thumbnail: Bool) {
        self.urlData = urlData
        self.thumbnail = thumbnail
    }
    
    public required init(decoder: EnginePostboxDecoder) {
        self.urlData = decoder.decodeStringForKey("url", orElse: "")
        self.thumbnail = decoder.decodeBoolForKey("thumb", orElse: false)
    }
    
    public func encode(_ encoder: EnginePostboxEncoder) {
        encoder.encodeString(self.urlData, forKey: "url")
        encoder.encodeBool(self.thumbnail, forKey: "thumb")
    }
    
    public var id: EngineRawMediaResourceId {
        return EngineRawMediaResourceId(ICloudFileResourceId(urlData: self.urlData, thumbnail: self.thumbnail).uniqueId)
    }

    public func isEqual(to: EngineRawMediaResource) -> Bool {
        if let to = to as? ICloudFileResource {
            if self.urlData != to.urlData || self.thumbnail != to.thumbnail {
                return false
            }
            return true
        } else {
            return false
        }
    }
}

public struct ICloudFileDescription {
    public struct AudioMetadata {
        public let title: String?
        public let performer: String?
        public let duration: Int
        public let hasAudioArtwork: Bool
    }
    
    public let urlData: String
    public let fileName: String
    public let fileSize: Int
    public let audioMetadata: AudioMetadata?
}

private let audioFileExtensions: Set<String> = ["mp3", "m4a", "aac", "flac"]

private func validatedAudioArtworkData(_ data: Data?) -> Data? {
    guard let data, UIImage(data: data) != nil else {
        return nil
    }
    return data
}

func audioArtworkData(from asset: AVURLAsset, common: [AVMetadataItem]) async -> Data? {
    func firstArtwork(in items: [AVMetadataItem]) async -> Data? {
        for item in items where item.commonKey == .commonKeyArtwork {
            guard !Task.isCancelled else { return nil }
            if let data = try? await item.load(.dataValue), let image = validatedAudioArtworkData(data) {
                return image
            }
            if let value = try? await item.load(.value), let data = validatedAudioArtworkData(value as? Data) {
                return data
            }
        }
        return nil
    }
    if let data = await firstArtwork(in: common) { return data }
    for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
        guard !Task.isCancelled else { return nil }
        if let items = try? await asset.loadMetadata(for: format), let data = await firstArtwork(in: items) {
            return data
        }
    }
    return nil
}

func iCloudAudioDuration(_ seconds: Double) -> Int? {
    guard seconds.isFinite, seconds > 0 else { return nil }
    return Int(exactly: seconds.rounded(.towardZero))
}

private func audioMetadata(url: URL, fileExtension: String) async -> ICloudFileDescription.AudioMetadata? {
    guard ["mp3", "m4a", "flac"].contains(fileExtension), !Task.isCancelled else { return nil }
    let asset = AVURLAsset(url: url)
    guard let seconds = try? await asset.load(.duration).seconds, let duration = iCloudAudioDuration(seconds), !Task.isCancelled else {
        return nil
    }
    let common = (try? await asset.load(.commonMetadata)) ?? []
    let items: [AVMetadataItem]
    if fileExtension == "flac" {
        items = (try? await asset.loadMetadata(for: AVMetadataFormat(rawValue: "org.xiph.vorbis-comment"))) ?? []
    } else {
        items = common
    }
    var title: String?
    var performer: String?
    for item in items {
        guard !Task.isCancelled else { return nil }
        if item.commonKey == .commonKeyTitle, title == nil || fileExtension == "flac" {
            title = try? await item.load(.stringValue)
        } else if item.commonKey == .commonKeyArtist, performer == nil || fileExtension == "flac" {
            performer = try? await item.load(.stringValue)
        }
    }
    let artwork = await audioArtworkData(from: asset, common: common)
    return ICloudFileDescription.AudioMetadata(title: title, performer: performer, duration: duration, hasAudioArtwork: artwork != nil)
}

private func descriptionWithUrl(_ url: URL) async -> ICloudFileDescription? {
    if #available(iOSApplicationExtension 9.0, iOS 9.0, *) {
        guard url.startAccessingSecurityScopedResource() else {
            return nil
        }
        // Every way out gives the grant back; each one leaked is a kernel resource until relaunch.
        defer {
            url.stopAccessingSecurityScopedResource()
        }
        
        guard let urlData = try? url.bookmarkData(options: URL.BookmarkCreationOptions.suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil) else {
            return nil
        }
        
        guard let values = try? url.resourceValues(forKeys: Set([.fileSizeKey])), let fileSize = values.fileSize else {
            return nil
        }
        
        guard let fileName = (url.lastPathComponent as NSString).removingPercentEncoding else {
            return nil
        }
        
        let metadata = await audioMetadata(url: url, fileExtension: url.pathExtension.lowercased())
        let result = ICloudFileDescription(
            urlData: urlData.base64EncodedString(),
            fileName: fileName,
            fileSize: fileSize,
            audioMetadata: metadata
        )
        
        return result
    } else {
        return nil
    }
}

public func iCloudFileDescription(_ url: URL) -> Signal<ICloudFileDescription?, NoError> {
    return Signal { subscriber in
        var isRemote = false
        var isCurrent = true
        
        if let values = try? url.resourceValues(forKeys: Set([URLResourceKey.ubiquitousItemDownloadingStatusKey])), let status = values.ubiquitousItemDownloadingStatus {
            isRemote = true
            if status != URLUbiquitousItemDownloadingStatus.current {
                isCurrent = false
            }
        }
        
        let loading = MetaDisposable()
        func startDescription() {
            let task = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return }
                let result = await descriptionWithUrl(url)
                guard !Task.isCancelled else { return }
                subscriber.putNext(result)
                subscriber.putCompletion()
            }
            loading.set(ActionDisposable { task.cancel() })
        }
        if !isRemote || isCurrent {
            startDescription()
            return loading
        } else {
            final class WrappedQuery {
                let query = NSMetadataQuery()
            }
            
            let query = WrappedQuery()
            query.query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope, NSMetadataQueryAccessibleUbiquitousExternalDocumentsScope]
            query.query.predicate = NSPredicate(format: "%K.lastPathComponent == %@", NSMetadataItemFSNameKey, url.lastPathComponent)
            query.query.valueListAttributes = [NSMetadataItemFSSizeKey]
            
            let observer = NotificationCenter.default.addObserver(forName: NSNotification.Name.NSMetadataQueryDidFinishGathering, object: query.query, queue: OperationQueue.main, using: { notification in
                query.query.disableUpdates()
                
                guard let metadataItem = query.query.results.first as? NSMetadataItem else {
                    query.query.stop()
                    subscriber.putNext(nil)
                    subscriber.putCompletion()
                    return
                }
                
                query.query.stop()
                
                guard let fileSize = metadataItem.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber, fileSize != 0 else {
                    subscriber.putNext(nil)
                    subscriber.putCompletion()
                    return
                }
                
                startDescription()
            })
            
            if !query.query.start() {
                subscriber.putNext(nil)
                subscriber.putCompletion()
            }

            return ActionDisposable {
                loading.dispose()
                Queue.mainQueue().async {
                    query.query.stop()
                    NotificationCenter.default.removeObserver(observer)
                }
            }
        }
    }
}

private final class ICloudFileResourceCopyItem: EngineRawMediaResourceDataFetchCopyLocalItem {
    private let url: URL
    
    init(url: URL) {
        self.url = url
    }
    
    deinit {
        self.url.stopAccessingSecurityScopedResource()
    }
    
    func copyTo(url: URL) -> Bool {
        var success = true
        do {
            try FileManager.default.copyItem(at: self.url, to: url)
        } catch {
            success = false
        }
        return success
    }
}

/// Decodes at most `maxPixelSize` on the longer side (ImageIO thumbnail), in display orientation, instead of the
/// whole image: a 48 MP photo was decoded in full for a 256-point thumbnail.
private func downsampledImage(url: URL, maxPixelSize: CGFloat) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
        return nil
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return nil
    }
    return UIImage(cgImage: image)
}

public func fetchICloudFileResource(resource: ICloudFileResource) -> Signal<EngineMediaResourceDataFetchResult, EngineMediaResourceDataFetchError> {
    return Signal { subscriber in
        subscriber.putNext(.reset)
        
        guard let urlData = Data(base64Encoded: resource.urlData) else {
            subscriber.putCompletion()
            return EmptyDisposable
        }
        
        var bookmarkDataIsStale = false
        guard let url = try? URL(resolvingBookmarkData: urlData, bookmarkDataIsStale: &bookmarkDataIsStale) else {
            subscriber.putCompletion()
            return EmptyDisposable
        }
        
        var isRemote = false
        var isCurrent = true
        
        if let values = try? url.resourceValues(forKeys: Set([URLResourceKey.ubiquitousItemDownloadingStatusKey])), let status = values.ubiquitousItemDownloadingStatus {
            isRemote = true
            if status != URLUbiquitousItemDownloadingStatus.current {
                isCurrent = false
            }
        }
        
        guard url.startAccessingSecurityScopedResource() else {
            subscriber.putCompletion()
            return EmptyDisposable
        }
        
        let thumbnail = MetaDisposable()
        let complete = {
            guard resource.thumbnail else {
                subscriber.putNext(.copyLocalItem(ICloudFileResourceCopyItem(url: url)))
                subscriber.putCompletion()
                return
            }
            let task = Task.detached(priority: .userInitiated) {
                defer { url.stopAccessingSecurityScopedResource() }
                guard !Task.isCancelled else { return }
                let image: UIImage?
                if audioFileExtensions.contains(url.pathExtension.lowercased()) {
                    let asset = AVURLAsset(url: url)
                    let common = (try? await asset.load(.commonMetadata)) ?? []
                    if let artwork = await audioArtworkData(from: asset, common: common) {
                        image = UIImage(data: artwork)
                    } else {
                        image = nil
                    }
                } else {
                    image = downsampledImage(url: url, maxPixelSize: 256.0 * 3.0)
                }
                guard !Task.isCancelled else { return }
                let preview: UIImage?
                if let image {
                    preview = generateScaledImage(image: image, size: image.size.fitted(CGSize(width: 256, height: 256)))
                } else if !audioFileExtensions.contains(url.pathExtension.lowercased()) {
                    preview = generatePdfPreviewImage(url: url, size: CGSize(width: 256, height: 256))
                } else {
                    preview = nil
                }
                let data = preview?.jpegData(compressionQuality: 0.5) ?? Data()
                guard !Task.isCancelled else { return }
                let tempFile = EngineTempBox.shared.tempFile(fileName: "thumb.jpg")
                do {
                    try data.write(to: URL(fileURLWithPath: tempFile.path))
                    try Task.checkCancellation()
                    subscriber.putNext(.moveTempFile(file: tempFile))
                } catch {
                    EngineTempBox.shared.dispose(tempFile)
                }
                subscriber.putCompletion()
            }
            thumbnail.set(ActionDisposable { task.cancel() })
        }

        if !isRemote || isCurrent {
            complete()
            return thumbnail
        }

        // A private queue: the thumbnail of a file that was not downloaded yet is decoded here, never on main.
        let coordinationQueue = OperationQueue()
        coordinationQueue.maxConcurrentOperationCount = 1
        let fileCoordinator = NSFileCoordinator(filePresenter: nil)
        let fileAccessIntent = NSFileAccessIntent.readingIntent(with: url, options: [.withoutChanges])
        fileCoordinator.coordinate(with: [fileAccessIntent], queue: coordinationQueue, byAccessor: { error in
            if error == nil {
                complete()
            } else {
                url.stopAccessingSecurityScopedResource()
                subscriber.putCompletion()
            }
        })
        
        return ActionDisposable {
            // A cancelled coordination calls the accessor with an error, which gives the grant back.
            thumbnail.dispose()
            fileCoordinator.cancel()
            withExtendedLifetime(coordinationQueue) {
            }
        }
    }
}
