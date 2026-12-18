import Foundation
import Postbox
import SwiftSignalKit

enum HttpMediaResponse {
    static func url(_ string: String, preserveExactUrl: Bool) -> URL? {
        let parsed: URL?
        if #available(iOS 17, macOS 14, *) {
            parsed = URL(string: string, encodingInvalidCharacters: !preserveExactUrl)
        } else {
            parsed = URL(string: string)
        }
        guard let url = parsed, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    static func accepts(_ response: URLResponse?, bytes: Int64) -> Bool {
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.value(forHTTPHeaderField: "Content-Range") == nil, bytes >= 0 else {
            return false
        }
        // URLSession returns decoded bytes. Content-Length describes the encoded representation.
        if let encoding = response.value(forHTTPHeaderField: "Content-Encoding"), encoding.lowercased() != "identity" {
            return true
        }
        guard let length = response.value(forHTTPHeaderField: "Content-Length") else {
            return true
        }
        return Int64(length) == bytes
    }
}

// Own the download until MediaBox consumes it, including cancellation after dispatch to its data queue.
final class HttpMediaFile: MediaResourceDataFetchCopyLocalItem {
    private let location: URL

    init(download: URL) throws {
        self.location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: download, to: self.location)
    }

    deinit {
        try? FileManager.default.removeItem(at: self.location)
    }

    func copyTo(url: URL) -> Bool {
        do {
            try FileManager.default.moveItem(at: self.location, to: url)
            return true
        } catch {
            return false
        }
    }
}

// URLSession replies and disposal race for a single handoff. Only the winner gets the
// subscriber. Neither callbacks nor final releases run while the lock is held.
final class HttpMediaDelivery: @unchecked Sendable {
    typealias Recipient = Subscriber<MediaResourceDataFetchResult, MediaResourceDataFetchError>
    private let lock = NSLock()
    private var recipient: Recipient?

    init(_ recipient: Recipient) {
        self.recipient = recipient
    }

    func take() -> Recipient? {
        self.lock.lock()
        let value = self.recipient
        self.recipient = nil
        self.lock.unlock()
        return value
    }

    func cancel() {
        _ = self.take()
    }
}

func fetchHttpFileResource(url: String) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> {
    guard let url = HttpMediaResponse.url(url, preserveExactUrl: false) else {
        return .fail(.generic)
    }
    return Signal { subscriber in
        let delivery = HttpMediaDelivery(subscriber)
        let task = URLSession.shared.downloadTask(with: url) { location, response, error in
            guard let subscriber = delivery.take() else { return }
            guard error == nil, let location,
                  let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  HttpMediaResponse.accepts(response, bytes: Int64(size)),
                  let file = try? HttpMediaFile(download: location) else {
                subscriber.putError(.generic)
                return
            }
            subscriber.putNext(.reset)
            subscriber.putNext(.copyLocalItem(file))
            subscriber.putCompletion()
        }
        task.resume()
        return ActionDisposable {
            delivery.cancel()
            task.cancel()
        }
    }
}

// The engine's httpData API promises a single complete Data value.
public func fetchHttpResource(url: String, preserveExactUrl: Bool = false) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> {
    guard let url = HttpMediaResponse.url(url, preserveExactUrl: preserveExactUrl) else {
        return .fail(.generic)
    }
    return Signal { subscriber in
        subscriber.putNext(.reset)
        let delivery = HttpMediaDelivery(subscriber)
        let task = URLSession.shared.dataTask(with: url) { data, response, error in
            guard let subscriber = delivery.take() else { return }
            guard error == nil, let data, HttpMediaResponse.accepts(response, bytes: Int64(data.count)) else {
                subscriber.putError(.generic)
                return
            }
            subscriber.putNext(.dataPart(resourceOffset: 0, data: data, range: 0 ..< Int64(data.count), complete: true))
            subscriber.putCompletion()
        }
        task.resume()
        return ActionDisposable {
            delivery.cancel()
            task.cancel()
        }
    }
}
