import SwiftSignalKit

// Main queue. A pending lookup can first report a cache miss, then the actual image.
final class ProfileGiftSymbolCache<Texture> {
    static var limit: Int { 64 }

    private final class Request {
        let disposable = MetaDisposable()
        var completions: [(Texture?) -> Void] = []

        deinit {
            self.disposable.dispose()
        }
    }

    private var requests: [Int64: Request] = [:]
    private var textures: [Int64: Texture] = [:]
    private var insertionOrder: [Int64] = []

    func get(id: Int64, load: (@escaping (Texture?, Bool) -> Void) -> Disposable, completion: @escaping (Texture?) -> Void) {
        if let texture = self.textures[id] {
            completion(texture)
            return
        }
        if let request = self.requests[id] {
            request.completions.append(completion)
            return
        }
        let request = Request()
        self.requests[id] = request
        request.completions.append(completion)
        request.disposable.set(load { [weak self, weak request] texture, isFinal in
            guard isFinal, let self, let request, self.requests[id] === request else {
                return
            }
            self.requests[id] = nil
            if let texture {
                if self.insertionOrder.count >= Self.limit {
                    self.textures.removeValue(forKey: self.insertionOrder.removeFirst())
                }
                self.textures[id] = texture
                self.insertionOrder.append(id)
            }
            request.disposable.dispose()
            for callback in request.completions {
                callback(texture)
            }
        })
    }
}
