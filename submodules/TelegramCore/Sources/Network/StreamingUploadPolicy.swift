import Foundation

/// When a chat video that is still being exported may already be uploaded. Nanogram-only.
///
/// Upstream (13.2) streams a chat video only once the file passes 10 MB, because the server takes a file over 10 MB
/// only as a big file (`inputFileBig`) and one under it only as a small file. A video whose own export settings say it
/// ends up at 8 MB or less is streamed from the first byte: the 25 percent head-room below 10 MB absorbs an encoder that
/// overshoots its average bitrate. If it still passes 10 MB, `MultipartUploadManager` starts over as a big file at once.
public enum StreamingUploadPolicy {
    public static let bigFileLimit: Int64 = 10 * 1024 * 1024
    public static let smallEstimateLimit: Int64 = 8 * 1024 * 1024

    /// The size from which a chat video's growing file is uploaded. `estimatedBytes` is nil when the export's bitrate is
    /// unknown (then the upstream gate applies).
    public static func chatVideoMinimumSize(estimatedBytes: Int64?) -> Int64 {
        if let estimatedBytes, estimatedBytes >= 0, estimatedBytes <= self.smallEstimateLimit {
            return 0
        }
        return self.bigFileLimit
    }

    /// Bytes of an export at these average bitrates (bits per second) over `duration` seconds, or nil if unusable.
    public static func estimatedExportBytes(videoBitsPerSecond: Int?, audioBitsPerSecond: Int?, duration: Double, trim: Range<Double>? = nil, bounce: Bool = false) -> Int64? {
        let source = trim.map { $0.upperBound - $0.lowerBound } ?? duration
        let duration = bounce ? source * 2 : source
        guard let videoBitsPerSecond, videoBitsPerSecond > 0, duration.isFinite, duration > 0 else {
            return nil
        }
        let bits = (Double(videoBitsPerSecond) + Double(max(0, audioBitsPerSecond ?? 0))) * duration
        let bytes = bits / 8.0
        if !bytes.isFinite || bytes > Double(Int64.max / 2) {
            return nil
        }
        return Int64(bytes)
    }
}
