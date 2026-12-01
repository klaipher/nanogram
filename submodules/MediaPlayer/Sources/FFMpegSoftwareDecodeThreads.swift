import Foundation
import FFMpegBinding

/// Software AV1 decode threads. macOS only: AV1 of 720p or more gets min(active cores, 8) dav1d threads.
/// iOS keeps FFmpeg's single thread (decision 2026-12-01, see CHANGELOG): software AV1 is the last-resort rendition
/// there (`VideoRenditionCodecPreference`), more threads add synchronisation work and memory, and with two or more
/// threads dav1d holds back output until a second frame is decoded, which costs the single-frame paths (scrub previews,
/// first frames) an extra frame decode each.
enum FFMpegSoftwareDecodeThreads {
    static let minimumPixelCount = 1280 * 720
    static let maximumThreadCount = 8

    static func threadCount(codecId: Int32, width: Int32, height: Int32, processorCount: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int32 {
        guard codecId == FFMpegCodecIdAV1, Int(width) * Int(height) >= minimumPixelCount else {
            return 1
        }
        return Int32(max(1, min(processorCount, maximumThreadCount)))
    }

    static func apply(to codecContext: FFMpegAVCodecContext, codecId: Int32, width: Int32, height: Int32, processorCount: Int = ProcessInfo.processInfo.activeProcessorCount) {
        #if os(macOS)
        let count = threadCount(codecId: codecId, width: width, height: height, processorCount: processorCount)
        if count != codecContext.threadCount() {
            codecContext.setThreadCount(count)
        }
        #endif
    }
}
