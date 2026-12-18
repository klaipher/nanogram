import Foundation
import UIKit
import Photos
import AVFoundation
import SwiftSignalKit
import TelegramCore
import LegacyComponents

public struct ChatMediaSendConvertedGif: Equatable {
    public var path: String
    public var dimensions: PixelDimensions
    public var duration: Double

    public init(path: String, dimensions: PixelDimensions, duration: Double) {
        self.path = path
        self.dimensions = dimensions
        self.duration = duration
    }
}

public protocol ChatMediaSendGifConverting {
    func convertGif(identifier: String) -> Signal<ChatMediaSendConvertedGif?, NoError>
}

public let chatMediaSendGifUniformTypeIdentifier = "com.compuserve.gif"

public func chatMediaSendAssetIsGif(_ asset: PHAsset) -> Bool {
    return asset.value(forKey: "uniformTypeIdentifier") as? String == chatMediaSendGifUniformTypeIdentifier
}

func chatMediaSendDataIsGif(_ data: Data) -> Bool {
    guard data.count >= 5 else {
        return false
    }
    let header = data.prefix(5)
    return header == Data("GIF87".utf8) || header == Data("GIF89".utf8)
}

public func chatMediaSendConvertedGifPath(identifier: String) -> String {
    let provider: LegacyComponentsGlobalsProvider? = LegacyComponentsGlobals.provider()
    let basePath = provider?.dataStoragePath() ?? NSTemporaryDirectory()
    let directory = (basePath as NSString).appendingPathComponent("convertedGifs")
    let _ = try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: nil)
    let name = TGStringUtils.md5(identifier) ?? "\(identifier.hashValue)"
    return (directory as NSString).appendingPathComponent("\(name).mp4")
}

private func chatMediaSendVideoInfo(path: String) async -> ChatMediaSendConvertedGif? {
    guard !Task.isCancelled, FileManager.default.fileExists(atPath: path) else {
        return nil
    }
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    do {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            return nil
        }
        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        let size = naturalSize.applying(transform)
        let duration = try await asset.load(.duration).seconds
        guard let width = Int32(exactly: abs(size.width).rounded()),
              let height = Int32(exactly: abs(size.height).rounded()),
              width > 0, height > 0, duration.isFinite, duration > 0 else {
            return nil
        }
        return ChatMediaSendConvertedGif(path: path, dimensions: PixelDimensions(width: width, height: height), duration: duration)
    } catch {
        return nil
    }
}

public func chatMediaSendConvertedGifFromFile(path: String) -> Signal<ChatMediaSendConvertedGif?, NoError> {
    return Signal { subscriber in
        let task = Task {
            let info = await chatMediaSendVideoInfo(path: path)
            if !Task.isCancelled {
                subscriber.putNext(info)
                subscriber.putCompletion()
            }
        }
        return ActionDisposable { task.cancel() }
    }
}

func chatMediaSendMoveConvertedGif(from path: String, to outputPath: String) -> Bool {
    if rename(path, outputPath) == 0 {
        return true
    }
    let fileManager = FileManager.default
    if errno == EXDEV, (try? fileManager.moveItem(atPath: path, toPath: outputPath)) != nil {
        return true
    }
    try? fileManager.removeItem(atPath: path)
    return false
}

public func chatMediaSendConvertGifData(_ data: Data, outputPath: String) -> Signal<ChatMediaSendConvertedGif?, NoError> {
    guard chatMediaSendDataIsGif(data) else {
        return .single(nil)
    }
    return Signal { subscriber in
        let delivered = Atomic<Bool>(value: false)
        let deliver: (ChatMediaSendConvertedGif?) -> Void = { result in
            if !delivered.swap(true) {
                subscriber.putNext(result)
                subscriber.putCompletion()
            }
        }
        let disposable = TGGifConverter.convertGif(toMp4: data).start(next: { next in
            guard let result = next as? NSDictionary, let path = result["path"] as? String else {
                deliver(nil)
                return
            }
            guard let size = (result["dimensions"] as? NSValue)?.cgSizeValue,
                  let width = Int32(exactly: size.width), let height = Int32(exactly: size.height),
                  width > 0, height > 0, let duration = result["duration"] as? Double, duration.isFinite, duration > 0 else {
                if path != outputPath {
                    try? FileManager.default.removeItem(atPath: path)
                }
                deliver(nil)
                return
            }
            guard path == outputPath || chatMediaSendMoveConvertedGif(from: path, to: outputPath) else {
                deliver(nil)
                return
            }
            deliver(ChatMediaSendConvertedGif(path: outputPath, dimensions: PixelDimensions(width: width, height: height), duration: duration))
        }, error: { _ in
            deliver(nil)
        }, completed: {
            deliver(nil)
        })
        return ActionDisposable {
            disposable?.dispose()
        }
    }
}

private func chatMediaSendAssetImageData(identifier: String) -> Signal<Data?, NoError> {
    return Signal { subscriber in
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        let requestId = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options, resultHandler: { data, _, _, _ in
            subscriber.putNext(data)
            subscriber.putCompletion()
        })
        return ActionDisposable {
            PHImageManager.default().cancelImageRequest(requestId)
        }
    }
}

public final class ChatMediaSendGifConverter: ChatMediaSendGifConverting {
    public static let shared = ChatMediaSendGifConverter()

    private let results = Atomic<[String: ChatMediaSendConvertedGif]>(value: [:])
    private let pending = Atomic<[String: Promise<ChatMediaSendConvertedGif?>]>(value: [:])
    private let conversion: (String) -> Signal<ChatMediaSendConvertedGif?, NoError>

    public convenience init() {
        self.init(conversion: chatMediaSendDefaultGifConversion)
    }

    init(conversion: @escaping (String) -> Signal<ChatMediaSendConvertedGif?, NoError>) {
        self.conversion = conversion
    }

    public func cachedGif(identifier: String) -> ChatMediaSendConvertedGif? {
        if let result = self.results.with({ $0[identifier] }) {
            if FileManager.default.fileExists(atPath: result.path) {
                chatMediaSendMarkConvertedMediaUsed(path: result.path)
                return result
            }
            let _ = self.results.modify { current in
                var current = current
                current.removeValue(forKey: identifier)
                return current
            }
        }
        return nil
    }

    public func convertGif(identifier: String) -> Signal<ChatMediaSendConvertedGif?, NoError> {
        if let cached = self.cachedGif(identifier: identifier) {
            return .single(cached)
        }
        var created: Promise<ChatMediaSendConvertedGif?>?
        let promise = self.pending.modify { current -> [String: Promise<ChatMediaSendConvertedGif?>] in
            if current[identifier] != nil {
                return current
            }
            var current = current
            let promise = Promise<ChatMediaSendConvertedGif?>()
            created = promise
            current[identifier] = promise
            return current
        }[identifier] ?? Promise<ChatMediaSendConvertedGif?>()
        if let created {
            let results = self.results
            let pending = self.pending
            let conversion: Signal<ChatMediaSendConvertedGif?, NoError> = (self.conversion(identifier)
            |> then(.single(nil))
            |> take(1))
            |> runOn(Queue.concurrentDefaultQueue())
            |> map { result -> ChatMediaSendConvertedGif? in
                if let result {
                    let _ = results.modify { current in
                        var current = current
                        current[identifier] = result
                        return current
                    }
                }
                let _ = pending.modify { current in
                    var current = current
                    current.removeValue(forKey: identifier)
                    return current
                }
                return result
            }
            created.set(conversion)
        }
        return promise.get()
        |> take(1)
    }
}

private func chatMediaSendDefaultGifConversion(identifier: String) -> Signal<ChatMediaSendConvertedGif?, NoError> {
    let outputPath = chatMediaSendConvertedGifPath(identifier: identifier)
    return chatMediaSendConvertedGifFromFile(path: outputPath)
    |> mapToSignal { existing -> Signal<ChatMediaSendConvertedGif?, NoError> in
        if let existing {
            chatMediaSendMarkConvertedMediaUsed(path: outputPath)
            return .single(existing)
        }
        return chatMediaSendAssetImageData(identifier: identifier)
        |> chatMediaSendDeliverOnBackground
        |> mapToSignal { data -> Signal<ChatMediaSendConvertedGif?, NoError> in
            guard let data else {
                return .single(nil)
            }
            return chatMediaSendConvertGifData(data, outputPath: outputPath)
        }
    }
}
