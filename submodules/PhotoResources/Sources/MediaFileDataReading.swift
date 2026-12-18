import Foundation
import TelegramCore
import ImageIO

public func readMediaFileData(path: String, complete: Bool) -> Data? {
    return EngineMediaResource.readFile(atPath: path, complete: complete)
}

/// ImageIO may retain the provider for deferred decoding. Pin the open reader,
/// so a concurrent cache migration cannot change the bytes between range reads.
func mediaImageSource(_ reader: EngineMediaResource.FileReader?) -> CGImageSource? {
    guard let reader, reader.contentSize > 0 else {
        return nil
    }
    var callbacks = CGDataProviderDirectCallbacks(
        version: 0,
        getBytePointer: nil,
        releaseBytePointer: nil,
        getBytesAtPosition: { info, buffer, offset, requested in
            guard let info, offset >= 0, requested > 0 else {
                return 0
            }
            let reader = Unmanaged<EngineMediaResource.FileReader>.fromOpaque(info).takeUnretainedValue()
            guard offset < reader.contentSize else {
                return 0
            }
            let length = Int(min(Int64(requested), reader.contentSize - offset))
            return max(0, reader.read(buffer, count: length, at: offset))
        },
        releaseInfo: { info in
            if let info {
                Unmanaged<EngineMediaResource.FileReader>.fromOpaque(info).release()
            }
        }
    )
    let ref = Unmanaged.passRetained(reader)
    guard let provider = CGDataProvider(directInfo: ref.toOpaque(), size: reader.contentSize, callbacks: &callbacks) else {
        ref.release()
        return nil
    }
    return CGImageSourceCreateWithDataProvider(provider, nil)
}
