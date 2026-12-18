import Foundation
#if !os(macOS)
import UIKit
#else
import AppKit
import TGUIKit
#endif
import SwiftSignalKit
import Postbox
import TelegramCore
import FFMpegBinding
import CoreMedia
import ManagedFile

private func readPacketCallback(userData: UnsafeMutableRawPointer?, buffer: UnsafeMutablePointer<UInt8>?, bufferSize: Int32) -> Int32 {
    let context = Unmanaged<UniversalSoftwareVideoSourceImpl>.fromOpaque(userData!).takeUnretainedValue()
    
    let data: Signal<(Data, Bool), NoError>
    
    guard let buffer, bufferSize > 0, context.readingOffset < context.size else {
        return FFMPEG_CONSTANT_AVERROR_EOF
    }
    let readCount = min(256 * 1024, Int64(bufferSize), context.size - context.readingOffset)
    context.currentNumberOfReads += 1
    context.currentReadBytes += readCount
    
    if let completeFileReader = context.completeFileReaderIfAvailable() {
        let count = completeFileReader.read(into: buffer, offset: context.readingOffset, maxCount: Int(readCount))
        if count <= 0 {
            return FFMPEG_CONSTANT_AVERROR_EOF
        }
        context.readingOffset += Int64(count)
        return Int32(count)
    }
    
    let requestRange: Range<Int64> = context.readingOffset ..< (context.readingOffset + readCount)
    
    let semaphore = DispatchSemaphore(value: 0)
    
    data = context.mediaBox.resourceData(context.source.resource, size: context.size, in: requestRange, mode: .partial)
    
    let requiredDataIsNotLocallyAvailable = context.requiredDataIsNotLocallyAvailable
    var fetchedData: Data?
    let fetchDisposable = MetaDisposable()
    let isInitialized = context.videoStream != nil || context.automaticallyFetchHeader
    let mediaBox = context.mediaBox
    
    let source = context.source
    
    let disposable = data.start(next: { result in
        let (data, isComplete) = result
        if data.count == readCount || isComplete {
            fetchedData = data
            semaphore.signal()
        } else {
            if isInitialized {
                switch source {
                case let .file(userLocation, userContentType, fileReference):
                    fetchDisposable.set(fetchedMediaResource(mediaBox: mediaBox, userLocation: userLocation, userContentType: userContentType, reference: fileReference.resourceReference(fileReference.media.resource), ranges: [(requestRange, .maximum)]).start())
                case .direct:
                    break
                }
            }
            requiredDataIsNotLocallyAvailable?()
        }
    })
    let cancelDisposable = context.cancelRead.start(next: { value in
        if value {
            semaphore.signal()
        }
    })
    semaphore.wait()
    
    disposable.dispose()
    cancelDisposable.dispose()
    fetchDisposable.dispose()
    
    guard let fetchedData, !fetchedData.isEmpty, fetchedData.count <= readCount else {
        return FFMPEG_CONSTANT_AVERROR_EOF
    }
    fetchedData.copyBytes(to: buffer, count: fetchedData.count)
    context.readingOffset += Int64(fetchedData.count)
    return Int32(fetchedData.count)
}

private func seekCallback(userData: UnsafeMutableRawPointer?, offset: Int64, whence: Int32) -> Int64 {
    let context = Unmanaged<UniversalSoftwareVideoSourceImpl>.fromOpaque(userData!).takeUnretainedValue()
    if (whence & FFMPEG_AVSEEK_SIZE) != 0 {
        return Int64(context.size)
    }
    guard let target = ffmpegIOSeekTarget(offset: offset, whence: whence, position: context.readingOffset, size: context.size) else {
        return -Int64(EINVAL)
    }
    context.readingOffset = target
    return target
}

private final class SoftwareVideoStream {
    let index: Int
    let fps: CMTime
    let timebase: CMTime
    let duration: CMTime
    let decoder: FFMpegMediaVideoFrameDecoder
    let rotationAngle: Double
    let aspect: Double
    
    init(index: Int, fps: CMTime, timebase: CMTime, duration: CMTime, decoder: FFMpegMediaVideoFrameDecoder, rotationAngle: Double, aspect: Double) {
        self.index = index
        self.fps = fps
        self.timebase = timebase
        self.duration = duration
        self.decoder = decoder
        self.rotationAngle = rotationAngle
        self.aspect = aspect
    }
}

private final class UniversalSoftwareVideoSourceImpl {
    fileprivate let mediaBox: MediaBox
    fileprivate let source: UniversalSoftwareVideoSource.Source
    fileprivate let size: Int64
    fileprivate let automaticallyFetchHeader: Bool
    
    fileprivate let state: ValuePromise<UniversalSoftwareVideoSourceState>
    
    fileprivate var avIoContext: FFMpegAVIOContext!
    fileprivate var avFormatContext: FFMpegAVFormatContext!
    fileprivate var videoStream: SoftwareVideoStream!
    
    fileprivate var readingOffset: Int64 = 0
    
    private var completeFileReader: CompleteResourceFileReader?
    private var didTryOpeningCompleteFile = false
    
    fileprivate var cancelRead: Signal<Bool, NoError>
    fileprivate var requiredDataIsNotLocallyAvailable: (() -> Void)?
    fileprivate var currentNumberOfReads: Int = 0
    fileprivate var currentReadBytes: Int64 = 0
    
    init?(
        mediaBox: MediaBox,
        source: UniversalSoftwareVideoSource.Source,
        state: ValuePromise<UniversalSoftwareVideoSourceState>,
        cancelInitialization: Signal<Bool, NoError>,
        automaticallyFetchHeader: Bool,
        hintVP9: Bool = false,
        hardwareDecode: Bool = false
    ) {
        switch source {
        case let .file(_, _, fileReference):
            guard let size = fileReference.media.size else {
                return nil
            }
            self.size = size
        case let .direct(_, sizeValue):
            self.size = sizeValue
        }
        
        self.mediaBox = mediaBox
        self.source = source
        self.automaticallyFetchHeader = automaticallyFetchHeader
        
        self.state = state
        state.set(.initializing)
        
        self.cancelRead = cancelInitialization
        
        // The start gate waits for this many first bytes before the thread runs.
        let ioBufferSize = UniversalSoftwareVideoSourceStartGate<UniversalSoftwareVideoSourceTakeFrameParams>.firstReadLength
        
        let isSeekable: Bool
        switch source {
        case .file:
            isSeekable = true
        case .direct:
            isSeekable = false
        }
        
        guard let avIoContext = FFMpegAVIOContext(bufferSize: Int32(ioBufferSize), opaqueContext: Unmanaged.passUnretained(self).toOpaque(), readPacket: readPacketCallback, writePacket: nil, seek: seekCallback, isSeekable: isSeekable) else {
            return nil
        }
        self.avIoContext = avIoContext
        
        let avFormatContext = FFMpegAVFormatContext()
        if hintVP9 {
            avFormatContext.forceVideoCodecId(FFMpegCodecIdVP9)
        }
        avFormatContext.setIO(avIoContext)
        
        if !avFormatContext.openInput(withDirectFilePath: nil) {
            return nil
        }
        
        if !avFormatContext.findStreamInfo() {
            return nil
        }
        
        self.currentReadBytes = 0
        
        self.avFormatContext = avFormatContext
        
        var videoStream: SoftwareVideoStream?
        
        for streamIndexNumber in avFormatContext.streamIndices(for: FFMpegAVFormatStreamTypeVideo) {
            let streamIndex = streamIndexNumber.int32Value
            if avFormatContext.isAttachedPic(atStreamIndex: streamIndex) {
                continue
            }
            
            let codecId = avFormatContext.codecId(atStreamIndex: streamIndex)
            
            let fpsAndTimebase = avFormatContext.fpsAndTimebase(forStreamIndex: streamIndex, defaultTimeBase: CMTimeMake(value: 1, timescale: 40000))
            let (fps, timebase) = (fpsAndTimebase.fps, fpsAndTimebase.timebase)
            
            let duration = CMTimeMake(value: avFormatContext.duration(atStreamIndex: streamIndex), timescale: timebase.timescale)
            
            let metrics = avFormatContext.metricsForStream(at: streamIndex)
            
            let rotationAngle: Double = metrics.rotationAngle
            let aspect = Double(metrics.width) / Double(metrics.height)
            
            if UniversalSoftwareVideoSource.shouldUseHardwareDecode(enabled: hardwareDecode, codecId: codecId, width: metrics.width, height: metrics.height), let codec = FFMpegAVCodec.find(forId: codecId, preferHardwareAccelerationCapable: true) {
                let codecContext = FFMpegAVCodecContext(codec: codec)
                if avFormatContext.codecParams(atStreamIndex: streamIndex, to: codecContext) {
                    codecContext.setupHardwareAccelerationIfPossible()
                    if codecContext.open() {
                        videoStream = SoftwareVideoStream(index: Int(streamIndex), fps: fps, timebase: timebase, duration: duration, decoder: FFMpegMediaVideoFrameDecoder(codecContext: codecContext), rotationAngle: rotationAngle, aspect: aspect)
                        break
                    }
                }
            }
            
            if let codec = FFMpegAVCodec.find(forId: codecId, preferHardwareAccelerationCapable: false) {
                let codecContext = FFMpegAVCodecContext(codec: codec)
                if avFormatContext.codecParams(atStreamIndex: streamIndex, to: codecContext) {
                    FFMpegSoftwareDecodeThreads.apply(to: codecContext, codecId: codecId, width: metrics.width, height: metrics.height)
                    if codecContext.open() {
                        videoStream = SoftwareVideoStream(index: Int(streamIndex), fps: fps, timebase: timebase, duration: duration, decoder: FFMpegMediaVideoFrameDecoder(codecContext: codecContext), rotationAngle: rotationAngle, aspect: aspect)
                        break
                    }
                }
            }
        }
        
        if let videoStream = videoStream {
            self.videoStream = videoStream
        } else {
            return nil
        }
        
        state.set(.ready)
    }
    
    /// Reads of a fully downloaded resource go through one open handle straight into FFmpeg's buffer. The lookup runs
    /// once per frame request (see `readImage`), not once per read.
    fileprivate func completeFileReaderIfAvailable() -> CompleteResourceFileReader? {
        if let completeFileReader = self.completeFileReader {
            return completeFileReader
        }
        if self.didTryOpeningCompleteFile {
            return nil
        }
        self.didTryOpeningCompleteFile = true
        // Through MediaBox's content reader: it decrypts a file MediaBox stores encrypted (upstream 13.5).
        guard let path = self.mediaBox.completedResourceStoragePath(self.source.resource), case let .reader(reader) = self.mediaBox.contentReader(path: path), reader.contentSize > 0 else {
            return nil
        }
        let completeFileReader = CompleteResourceFileReader(size: reader.contentSize, readAt: { buffer, count, offset in
            return reader.read(buffer, count: count, at: offset)
        })
        self.completeFileReader = completeFileReader
        return completeFileReader
    }
    
    private func readPacketInternal() -> FFMpegPacket? {
        guard let avFormatContext = self.avFormatContext else {
            return nil
        }
        
        let packet = FFMpegPacket()
        if avFormatContext.readFrame(into: packet) {
            return packet
        } else {
            return nil
        }
    }
    
    func readDecodableFrame() -> (MediaTrackDecodableFrame?, Bool) {
        var frames: [MediaTrackDecodableFrame] = []
        var endOfStream = false
        
        while frames.isEmpty {
            if let packet = self.readPacketInternal() {
                if let videoStream = videoStream, Int(packet.streamIndex) == videoStream.index {
                    let packetPts = packet.pts
                    
                    let pts = CMTimeMake(value: packetPts, timescale: videoStream.timebase.timescale)
                    let dts = CMTimeMake(value: packet.dts, timescale: videoStream.timebase.timescale)
                    
                    let duration = ffmpegPacketDuration(packet.duration, timebase: videoStream.timebase)
                        ?? videoStream.fps
                    
                    let frame = MediaTrackDecodableFrame(type: .video, packet: packet, pts: pts, dts: dts, duration: duration)
                    frames.append(frame)
                }
            } else {
                endOfStream = true
                break
            }
        }
        
        if endOfStream {
            if let videoStream = self.videoStream {
                videoStream.decoder.reset()
            }
        }
        
        return (frames.first, endOfStream)
    }
    
    private func seek(timestamp: Double) {
        if let stream = self.videoStream, let avFormatContext = self.avFormatContext {
            let pts = CMTimeMakeWithSeconds(timestamp, preferredTimescale: stream.timebase.timescale)
            avFormatContext.seekFrame(forStreamIndex: Int32(stream.index), pts: pts.value, positionOnKeyframe: true)
            stream.decoder.reset()
        }
    }
    
    func readImage(at timestamp: Double) -> (UIImage?, CGFloat, CGFloat, Bool) {
        guard let videoStream = self.videoStream, let _ = self.avFormatContext else {
            return (nil, 0.0, 1.0, false)
        }
        
        self.didTryOpeningCompleteFile = false
        self.seek(timestamp: timestamp)
    
        self.currentNumberOfReads = 0
        self.currentReadBytes = 0
        for i in 0 ..< 10 {
            let _ = i
            let (decodableFrame, loop) = self.readDecodableFrame()
            if let decodableFrame = decodableFrame {
                if let renderedFrame = videoStream.decoder.render(frame: decodableFrame) {
                    return (renderedFrame, CGFloat(videoStream.rotationAngle), CGFloat(videoStream.aspect), loop)
                }
            }
        }
        return (nil, CGFloat(videoStream.rotationAngle), CGFloat(videoStream.aspect), true)
    }
}

private enum UniversalSoftwareVideoSourceState {
    case initializing
    case failed
    case ready
    case generatingFrame
}

private final class UniversalSoftwareVideoSourceThreadParams: NSObject {
    let mediaBox: MediaBox
    let source: UniversalSoftwareVideoSource.Source
    let state: ValuePromise<UniversalSoftwareVideoSourceState>
    let cancelInitialization: Signal<Bool, NoError>
    let automaticallyFetchHeader: Bool
    let hintVP9: Bool
    let hardwareDecode: Bool
    
    init(
        mediaBox: MediaBox,
        source: UniversalSoftwareVideoSource.Source,
        state: ValuePromise<UniversalSoftwareVideoSourceState>,
        cancelInitialization: Signal<Bool, NoError>,
        automaticallyFetchHeader: Bool,
        hintVP9: Bool,
        hardwareDecode: Bool
    ) {
        self.hardwareDecode = hardwareDecode
        self.mediaBox = mediaBox
        self.source = source
        self.state = state
        self.cancelInitialization = cancelInitialization
        self.automaticallyFetchHeader = automaticallyFetchHeader
        self.hintVP9 = hintVP9
    }
}

private final class UniversalSoftwareVideoSourceTakeFrameParams: NSObject {
    let timestamp: Double
    let completion: (UIImage?) -> Void
    let cancel: Signal<Bool, NoError>
    let requiredDataIsNotLocallyAvailable: () -> Void
    
    init(timestamp: Double, completion: @escaping (UIImage?) -> Void, cancel: Signal<Bool, NoError>, requiredDataIsNotLocallyAvailable: @escaping () -> Void) {
        self.timestamp = timestamp
        self.completion = completion
        self.cancel = cancel
        self.requiredDataIsNotLocallyAvailable = requiredDataIsNotLocallyAvailable
    }
}

private final class UniversalSoftwareVideoSourceThread: NSObject {
    @objc static func entryPoint(_ params: UniversalSoftwareVideoSourceThreadParams) {
        let runLoop = RunLoop.current
        
        let timer = Timer(fireAt: .distantFuture, interval: 0.0, target: UniversalSoftwareVideoSourceThread.self, selector: #selector(UniversalSoftwareVideoSourceThread.none), userInfo: nil, repeats: false)
        runLoop.add(timer, forMode: .common)
        
        let source = UniversalSoftwareVideoSourceImpl(mediaBox: params.mediaBox, source: params.source, state: params.state, cancelInitialization: params.cancelInitialization, automaticallyFetchHeader: params.automaticallyFetchHeader, hardwareDecode: params.hardwareDecode)
        Thread.current.threadDictionary["source"] = source
        
        while true {
            runLoop.run(mode: .default, before: .distantFuture)
            if Thread.current.threadDictionary["UniversalSoftwareVideoSourceThread_stop"] != nil {
                break
            }
        }
        
        Thread.current.threadDictionary.removeObject(forKey: "source")
    }
    
    @objc static func none() {
    }
    
    @objc static func stop() {
        Thread.current.threadDictionary["UniversalSoftwareVideoSourceThread_stop"] = "true"
    }
    
    @objc static func takeFrame(_ params: UniversalSoftwareVideoSourceTakeFrameParams) {
        guard let source = Thread.current.threadDictionary["source"] as? UniversalSoftwareVideoSourceImpl else {
            params.completion(nil)
            return
        }
        source.cancelRead = params.cancel
        source.requiredDataIsNotLocallyAvailable = params.requiredDataIsNotLocallyAvailable
        source.state.set(.generatingFrame)
        let image = source.readImage(at: params.timestamp).0
        source.cancelRead = .single(false)
        source.requiredDataIsNotLocallyAvailable = nil
        source.state.set(.ready)
        params.completion(image)
    }
}

public enum UniversalSoftwareVideoSourceTakeFrameResult {
    case waitingForData
    case image(UIImage?)
}

public enum UniversalSoftwareVideoSourceFirstFrame {
    case pending
    case jpeg(Data)
    case failed
}

#if !os(macOS)
public extension UniversalSoftwareVideoSourceTakeFrameResult {
    /// What a first-frame consumer should do with this result: keep waiting, store the JPEG, or give up.
    /// A nil image or a failed JPEG encode is `failed`, so the request completes instead of holding the source.
    func firstFrame(compressionQuality: CGFloat) -> UniversalSoftwareVideoSourceFirstFrame {
        switch self {
        case .waitingForData:
            return .pending
        case let .image(image):
            guard let image, let data = image.jpegData(compressionQuality: compressionQuality) else {
                return .failed
            }
            return .jpeg(data)
        }
    }
}
#endif

public final class UniversalSoftwareVideoSource {
    #if !os(macOS)
    public static func cachedFirstFrame(mediaBox: MediaBox, resource: MediaResource) -> Signal<CachedMediaResourceRepresentationResult, NoError> {
        guard let size = resource.size, size > 0 else {
            return .complete()
        }
        return Signal { subscriber in
            let source = UniversalSoftwareVideoSource(mediaBox: mediaBox, source: .direct(resource: resource, size: size))
            subscriber.keepAlive(source)
            return source.takeFrame(at: 0.0).start(next: { value in
                switch value.firstFrame(compressionQuality: 0.6) {
                case let .jpeg(imageData):
                    subscriber.putNext(.data(imageData))
                    subscriber.putNext(.done)
                    subscriber.putCompletion()
                case .failed:
                    subscriber.putCompletion()
                case .pending:
                    break
                }
            })
        }
    }
    #endif

    public enum Source {
        case file(
            userLocation: MediaResourceUserLocation,
            userContentType: MediaResourceUserContentType,
            fileReference: FileMediaReference
        )
        case direct(
            resource: MediaResource,
            size: Int64
        )
        
        var resource: MediaResource {
            switch self {
            case let .file(_, _, fileReference):
                return fileReference.media.resource
            case let .direct(resource, _):
                return resource
            }
        }
    }
    
    private let thread: Thread
    private let stateValue: ValuePromise<UniversalSoftwareVideoSourceState> = ValuePromise(.initializing, ignoreRepeated: true)
    private let cancelInitialization: ValuePromise<Bool> = ValuePromise(false)
    private let startGate = UniversalSoftwareVideoSourceStartGate<UniversalSoftwareVideoSourceTakeFrameParams>()
    private let firstBytesDisposable = MetaDisposable()
    
    /// Whether the decoding thread runs: it starts once the first bytes of the file are on disk.
    var hasStartedThread: Bool {
        return self.startGate.hasStarted
    }
    
    public var ready: Signal<Bool, NoError> {
        return self.stateValue.get()
        |> map { value -> Bool in
            switch value {
            case .ready:
                return true
            default:
                return false
            }
        }
    }
    
    static let hardwareDecodeMinimumLongSide = 1920
    
    /// Scrub previews only (`MediaPlayerFramePreview` asks for it): H.264 and HEVC of at least 1080p on the long side.
    /// Smaller clips and single first-frame decodes cost less in software than a VideoToolbox session. A failed
    /// VideoToolbox open, or a failed hwaccel setup at the first frame (FFmpeg asks `get_format` again), decodes in software.
    static func shouldUseHardwareDecode(enabled: Bool, codecId: Int32, width: Int32, height: Int32) -> Bool {
        guard enabled, codecId == FFMpegCodecIdH264 || codecId == FFMpegCodecIdHEVC else {
            return false
        }
        return Int(max(width, height)) >= hardwareDecodeMinimumLongSide
    }
    
    public init(mediaBox: MediaBox, source: Source, automaticallyFetchHeader: Bool = false, hintVP9: Bool = false, hardwareDecode: Bool = false) {
        self.thread = Thread(target: UniversalSoftwareVideoSourceThread.self, selector: #selector(UniversalSoftwareVideoSourceThread.entryPoint(_:)), object: UniversalSoftwareVideoSourceThreadParams(mediaBox: mediaBox, source: source, state: self.stateValue, cancelInitialization: self.cancelInitialization.get(), automaticallyFetchHeader: automaticallyFetchHeader, hintVP9: hintVP9, hardwareDecode: hardwareDecode))
        self.thread.name = "UniversalSoftwareVideoSource"
        
        let thread = self.thread
        let startGate = self.startGate
        let startThread: () -> Void = {
            startGate.open(start: {
                thread.start()
            }, perform: { params in
                UniversalSoftwareVideoSource.perform(params, on: thread)
            })
        }
        
        // Without a header fetch of its own the thread's first read waits for bytes someone else downloads, which may
        // never happen (a chat video that is not downloaded, the gallery item next to the playing one). Wait for them
        // here, on a MediaBox subscription, instead of on a parked thread with FFmpeg contexts. A file without a known
        // size starts at once and fails as before.
        let size: Int64?
        switch source {
        case let .file(_, _, fileReference):
            size = fileReference.media.size
        case let .direct(_, sizeValue):
            size = sizeValue
        }
        if automaticallyFetchHeader {
            startThread()
        } else if let size, let firstRange = UniversalSoftwareVideoSourceStartGate<UniversalSoftwareVideoSourceTakeFrameParams>.firstRange(size: size) {
            self.firstBytesDisposable.set((mediaBox.resourceData(source.resource, size: size, in: firstRange, mode: .partial)
            |> filter { result in
                return result.1
            }
            |> take(1)).start(next: { _ in
                startThread()
            }))
        } else {
            startThread()
        }
    }
    
    deinit {
        self.firstBytesDisposable.dispose()
        let closed = self.startGate.close()
        if closed.wasStarted {
            UniversalSoftwareVideoSourceThread.self.perform(#selector(UniversalSoftwareVideoSourceThread.stop), on: self.thread, with: nil, waitUntilDone: false)
        }
        self.cancelInitialization.set(true)
        // Requests that never reached a thread answer as a failed decode, as the thread does for a source it could not open.
        for params in closed.dropped {
            params.completion(nil)
        }
    }
    
    private static func perform(_ params: UniversalSoftwareVideoSourceTakeFrameParams, on thread: Thread) {
        UniversalSoftwareVideoSourceThread.self.perform(#selector(UniversalSoftwareVideoSourceThread.takeFrame(_:)), on: thread, with: params, waitUntilDone: false)
    }
    
    public func takeFrame(at timestamp: Double) -> Signal<UniversalSoftwareVideoSourceTakeFrameResult, NoError> {
        return Signal { subscriber in
            let cancel = ValuePromise<Bool>(false)
            let thread = self.thread
            self.startGate.submit(UniversalSoftwareVideoSourceTakeFrameParams(timestamp: timestamp, completion: { image in
                subscriber.putNext(.image(image))
                subscriber.putCompletion()
            }, cancel: cancel.get(), requiredDataIsNotLocallyAvailable: {
                subscriber.putNext(.waitingForData)
            }), perform: { params in
                UniversalSoftwareVideoSource.perform(params, on: thread)
            })
            
            return ActionDisposable {
                cancel.set(true)
            }
        }
    }
}
