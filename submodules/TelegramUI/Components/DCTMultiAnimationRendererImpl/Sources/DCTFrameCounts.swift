// Count each decoded frame once, by its initial storage. A mask or a lazy snapshot
// of that frame does not mean that a second frame was decoded.
struct DCTFrameCounts {
    enum Storage {
        case rgbaSurface, yuva, imageOnly
    }

    private(set) var live = 0
    private(set) var made = 0
    private(set) var rgbaSurfaces = 0
    private(set) var yuva = 0
    private(set) var imageOnly = 0

    mutating func add(_ storage: Storage) {
        self.live += 1
        self.made &+= 1
        switch storage {
        case .rgbaSurface:
            self.rgbaSurfaces &+= 1
        case .yuva:
            self.yuva &+= 1
        case .imageOnly:
            self.imageOnly &+= 1
        }
    }

    mutating func remove() {
        self.live -= 1
    }
}

// ASCGImageBuffer samples one in eight. Log allocation sites earlier on the
// utility queue without triggering the expensive layer walk on the main thread.
public enum DCTBitmapSampleThreshold {
    public static let log: Int64 = 32

    public static func shouldInspectHolders(sampledLive: Int64) -> Bool {
        return sampledLive >= 64
    }
}
