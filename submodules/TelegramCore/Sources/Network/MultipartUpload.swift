import Foundation
import Postbox
internal import TelegramApi
import SwiftSignalKit
import MtProtoKit
import CryptoUtils
import ManagedFile

private typealias SignalKitTimer = SwiftSignalKit.Timer


struct UploadPart {
    let fileId: Int64
    let index: Int
    let data: Data
    let bigTotalParts: Int?
    let bigPart: Bool
    /// The part's offset in the file, which is the manager's key for it.
    var offset: Int64 = 0
    /// Called by the retry wrapper with the back-off delay when this part's request is sent again.
    var onRetry: ((Double) -> Void)? = nil
}

/// Carries a part's retry notice from the request signal back to the manager that owns the window. Weakly bound
/// by the manager, so a retry that fires after the upload ended reaches nothing.
final class UploadPartRetrySink {
    /// Offset, the file id the part belongs to, when the notice was raised, and the back-off delay.
    var onRetry: ((Int64, Int64, Double, Double) -> Void)?
}

private func md5(_ data: Data) -> Data {
    return data.withUnsafeBytes { rawBytes -> Data in
        let bytes = rawBytes.baseAddress!
        return CryptoMD5(bytes, Int32(data.count))
    }
}

final class MultipartUploadState {
    let aesKey: Data
    var aesIv: Data
    var effectiveSize: Int64 = 0
    
    init(encryptionKey: SecretFileEncryptionKey?) {
        if let encryptionKey = encryptionKey {
            self.aesKey = encryptionKey.aesKey
            self.aesIv = encryptionKey.aesIv
        } else {
            self.aesKey = Data()
            self.aesIv = Data()
        }
    }
    
    func transformHeader(data: Data) -> Data {
        assert(self.aesKey.isEmpty)
        self.effectiveSize += Int64(data.count)
        return data
    }
    
    func transform(data: Data) -> Data {
        if self.aesKey.count != 0 {
            var encryptedData = data
            var paddingSize = 0
            while (encryptedData.count + paddingSize) % 16 != 0 {
                paddingSize += 1
            }
            if paddingSize != 0 {
                encryptedData.count = encryptedData.count + paddingSize
            }
            let encryptedDataCount = encryptedData.count
            encryptedData.withUnsafeMutableBytes { rawBytes -> Void in
                let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
                if paddingSize != 0 {
                    arc4random_buf(bytes.advanced(by: encryptedDataCount - paddingSize), paddingSize)
                }
                self.aesIv.withUnsafeMutableBytes { rawIv -> Void in
                    let iv = rawIv.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    MTAesEncryptBytesInplaceAndModifyIv(bytes, encryptedDataCount, self.aesKey, iv)
                }
            }
            self.effectiveSize += Int64(encryptedData.count)
            return encryptedData
        } else {
            self.effectiveSize += Int64(data.count)
            return data
        }
    }
    
    func finalize() -> Int64 {
        return self.effectiveSize
    }
}

struct MultipartIntermediateResult {
    let id: Int64
    let partCount: Int32
    let md5Digest: String
    let size: Int64
    let bigTotalParts: Int?
}

enum MultipartUploadData {
    case resourceData(MediaResourceData)
    case data(Data)
    
    var size: Int64 {
        switch self {
        case let .resourceData(data):
            return data.size
        case let .data(data):
            return Int64(data.count)
        }
    }
    var complete: Bool {
        switch self {
        case let .resourceData(data):
            return data.complete
        case .data:
            return true
        }
    }
}

enum HeaderPartState {
    case notStarted
    case uploading
    case ready
}

final class MultipartUploadManager {
    private let increaseParallelParts: Bool
    /// Parts in flight. History import (`increaseParallelParts`) always gets 30. Otherwise `UploadPartWindow` decides:
    /// it starts at six for parts under 512 KB (bound by latency; measured on a 4.6 MB video: 2.9 -> 4.5 MB/s, and
    /// 4.1 -> 2.7 s with 200 ms of added latency) and three for 512 KB parts (three already fill the link), lower on
    /// cellular, and follows how fast parts really finish.
    var parallelParts: Int {
        if self.increaseParallelParts {
            return 30
        } else {
            return self.window.allowedInFlight
        }
    }
    private var window: UploadPartWindow
    private let now: () -> Double
    private let stallTimeout: Double
    private let finishLog: ((String) -> Void)?
    private let networkIsInjected: Bool
    private var lastNetworkDescription: String
    private let startNetworkName: String
    private let retrySink = UploadPartRetrySink()
    /// The process-wide bytes in flight (`UploadByteBudget`). History import (`increaseParallelParts`) is not bound by it.
    private let byteBudget: UploadByteBudget
    private let budgetWaiterId: Int64
    /// Per part in flight: the bytes it holds in the budget.
    private var reservedBytes: [Int64: Int] = [:]
    private var partTimers: [Int64: Disposable] = [:]
    /// True while `startPart` subscribes a request, so an answer that arrives inside it does not recurse.
    private var isStartingPart = false
    /// The upload ended, ok or not; nothing more is sent or reported.
    private var isFinished = false
    /// Per part in flight: when its request was issued. A retry notice raised before that belongs to an attempt
    /// that is gone. The manager never sends a part again itself (the engine retries; the soft stall timer only
    /// shrinks the window), so a part that gets no answer waits for the engine's own error or completion.
    private var issuedAt: [Int64: Double] = [:]
    private var finishLogged = false
    private var startedAt: Double
    var defaultPartSize: Int64
    var bigTotalParts: Int?
    var bigParts: Bool
    private let forceNoBigParts: Bool
    private let useLargerParts: Bool
    
    let queue = Queue()
    private(set) var fileId: Int64
    
    let dataSignal: Signal<MultipartUploadData, NoError>
    
    var committedOffset: Int64
    let uploadPart: (UploadPart) -> Signal<Void, UploadPartError>
    let progress: (Float) -> Void
    let completed: (MultipartIntermediateResult?) -> Void
    
    var uploadingParts: [Int64: (Int64, Disposable)] = [:]
    var uploadedParts: [Int64: Int64] = [:]
    
    let dataDisposable = MetaDisposable()
    var resourceData: MultipartUploadData?
    
    var headerPartState: HeaderPartState
    let headerSize: () -> Int64
    var heldHeaderLength: Int64 = 0
    var pendingHeaderOffsets: [Int64] = []
    private var hasHeaderPart: Bool {
        return self.headerSize() != 0
    }
    
    let state: MultipartUploadState
    
    init(headerSize: @escaping () -> Int64, data: Signal<MultipartUploadData, NoError>, encryptionKey: SecretFileEncryptionKey?, hintFileSize: Int64?, hintFileIsLarge: Bool, forceNoBigParts: Bool, useLargerParts: Bool, increaseParallelParts: Bool, networkClass: UploadPartWindow.NetworkClass? = nil, stallTimeout: Double = 8.0, byteBudget: UploadByteBudget = UploadByteBudget.shared, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, finishLog: ((String) -> Void)? = nil, uploadPart: @escaping (UploadPart) -> Signal<Void, UploadPartError>, progress: @escaping (Float) -> Void, completed: @escaping (MultipartIntermediateResult?) -> Void) {
        self.dataSignal = data
        
        var fileId: Int64 = 0
        arc4random_buf(&fileId, 8)
        self.fileId = fileId
        
        self.increaseParallelParts = increaseParallelParts
        self.byteBudget = byteBudget
        self.budgetWaiterId = byteBudget.newWaiterId()
        
        self.forceNoBigParts = forceNoBigParts
        self.useLargerParts = useLargerParts
        
        self.state = MultipartUploadState(encryptionKey: encryptionKey)
        
        self.committedOffset = 0
        self.uploadPart = uploadPart
        self.progress = progress
        self.completed = completed
        
        self.headerSize = headerSize
        if headerSize() == 0 {
            self.headerPartState = .ready
        } else {
            self.headerPartState = .notStarted
        }
        
        if let hintFileSize = hintFileSize, hintFileSize > 10 * 1024 * 1024, !forceNoBigParts {
            self.defaultPartSize = 512 * 1024
            self.bigTotalParts = Int((hintFileSize / self.defaultPartSize) + (hintFileSize % self.defaultPartSize == 0 ? 0 : 1))
            self.bigParts = true
        } else if hintFileIsLarge, !forceNoBigParts {
            self.defaultPartSize = 512 * 1024
            self.bigTotalParts = nil
            self.bigParts = true
        } else if useLargerParts {
            self.bigParts = false
            self.defaultPartSize = 256 * 1024
            self.bigTotalParts = nil
        } else {
            self.bigParts = false
            self.defaultPartSize = 128 * 1024
            self.bigTotalParts = nil
        }
        
        self.now = now
        self.stallTimeout = stallTimeout
        self.finishLog = finishLog
        self.startedAt = now()
        let startDescription = pendingFailureNetworkDescription()
        let resolvedNetwork = networkClass ?? MultipartUploadManager.networkClass(description: startDescription)
        self.networkIsInjected = networkClass != nil
        self.lastNetworkDescription = startDescription
        self.startNetworkName = networkClass != nil ? resolvedNetwork.rawValue : startDescription
        self.window = UploadPartWindow(UploadPartWindow.Config(partSize: Int(self.defaultPartSize), network: resolvedNetwork))
        self.retrySink.onRetry = { [weak self] offset, fileId, raisedAt, delay in
            guard let self else {
                return
            }
            let at = self.now()
            self.queue.async { [weak self] in
                self?.partRetried(offset: offset, fileId: fileId, raisedAt: raisedAt, at: at, delay: delay)
            }
        }
    }
    
    private static func networkClass(description: String) -> UploadPartWindow.NetworkClass {
        switch description {
        case "wifi":
            return .wifi
        case "cellular":
            return .cellular
        default:
            return .unknown
        }
    }
    
    deinit {
        let uploadingParts = self.uploadingParts
        let partTimers = self.partTimers
        let dataDisposable = self.dataDisposable
        let byteBudget = self.byteBudget
        let reserved = self.reservedBytes.values.reduce(0, +)
        byteBudget.forget(waiterId: self.budgetWaiterId)
        byteBudget.release(bytes: reserved)
        
        self.queue.async {
            for (_, timer) in partTimers {
                timer.dispose()
            }
            for (_, (_, disposable)) in uploadingParts {
                disposable.dispose()
            }
            dataDisposable.dispose()
        }
    }
    
    func start() {
        self.queue.async { [self] in
            self.startedAt = self.now()
            self.dataDisposable.set((self.dataSignal
            |> deliverOn(self.queue)).startStrict(next: { [weak self] data in
                if let strongSelf = self {
                    strongSelf.resourceData = data
                    strongSelf.checkState()
                }
            }))
        }
    }
    
    func cancel() {
        self.queue.async {
            self.isFinished = true
            self.dataDisposable.dispose()
            self.cancelPartTimers()
            for (_, (_, disposable)) in self.uploadingParts {
                disposable.dispose()
            }
            self.releaseAllReservations()
        }
    }
    
    func checkState() {
        if self.isFinished {
            return
        }
        // Do not commit to a large-file hint until the growing file actually crosses the limit.
        if let data = self.resourceData, !data.complete, self.bigParts, data.size <= StreamingUploadPolicy.bigFileLimit {
            return
        }
        if let resourceData = self.resourceData, resourceData.size > StreamingUploadPolicy.bigFileLimit, !self.bigParts, !self.forceNoBigParts, self.committedOffset > (resourceData.complete ? 0 : self.heldHeaderLength) || !self.uploadedParts.isEmpty || !self.uploadingParts.isEmpty {
            // Parts went out while the file was still growing, as a small file; it is over the small-file limit
            // (complete or still growing), which the server accepts only as a big file. Start over under a new id
            // at once, so a file that grew past 10 MB wastes at most the 10 MB already sent.
            self.cancelPartTimers()
            for (_, (_, disposable)) in self.uploadingParts {
                disposable.dispose()
            }
            self.uploadingParts.removeAll()
            self.releaseAllReservations()
            self.uploadedParts.removeAll()
            self.window.restart(partSize: Int(self.defaultPartSize), at: self.now())
            self.committedOffset = 0
            // Only an unencrypted upload sends parts before the data is complete, so the count is all there is to reset.
            self.state.effectiveSize = 0
            self.heldHeaderLength = 0
            self.pendingHeaderOffsets.removeAll()
            self.headerPartState = self.hasHeaderPart ? .notStarted : .ready
            var fileId: Int64 = 0
            arc4random_buf(&fileId, 8)
            self.fileId = fileId
        }
        if let resourceData = self.resourceData, !resourceData.complete, !self.bigParts, !self.forceNoBigParts, resourceData.size > StreamingUploadPolicy.bigFileLimit, self.uploadedParts.isEmpty, self.uploadingParts.isEmpty, self.committedOffset <= self.heldHeaderLength {
            // Nothing beyond the held header went out yet. Any previous small parts were discarded above.
            self.updatePartSize(512 * 1024)
            self.bigTotalParts = nil
            self.bigParts = true
            self.committedOffset = 0
            self.heldHeaderLength = 0
        }
        if let resourceData = self.resourceData, resourceData.complete && resourceData.size != 0 {
            if self.committedOffset == 0 && self.uploadedParts.isEmpty && self.uploadingParts.isEmpty {
                if resourceData.size > StreamingUploadPolicy.bigFileLimit, !self.forceNoBigParts {
                    self.updatePartSize(512 * 1024)
                    self.bigTotalParts = Int(resourceData.size / self.defaultPartSize) + (resourceData.size % self.defaultPartSize == 0 ? 0 : 1)
                    self.bigParts = true
                } else {
                    self.bigParts = false
                    if self.useLargerParts {
                        self.updatePartSize(256 * 1024)
                    } else {
                        // 128 KB, as before the size was known: 16 KB parts cost a round trip per 48 KB
                        // (measured: a 120 KB photo in 1.04 -> 0.48 s with 200 ms of added latency).
                        self.updatePartSize(128 * 1024)
                    }
                    self.bigTotalParts = nil
                }
            }
        }
        
        var updatedCommittedOffset = false
        for offset in self.uploadedParts.keys.sorted() {
            if offset == self.committedOffset {
                let partSize = self.uploadedParts[offset]!
                self.committedOffset += partSize
                updatedCommittedOffset = true
                let _ = self.uploadedParts.removeValue(forKey: offset)
            }
        }
        if updatedCommittedOffset {
            if let resourceData = self.resourceData, resourceData.complete && resourceData.size != 0 {
                self.progress(Float(self.committedOffset) / Float(resourceData.size))
            }
        }
        
        if let resourceData = self.resourceData, resourceData.complete, self.committedOffset >= resourceData.size {
            switch self.headerPartState {
                case .ready:
                    let effectiveSize = self.state.finalize()
                    let effectivePartCount = Int32(effectiveSize / self.defaultPartSize + (effectiveSize % self.defaultPartSize == 0 ? 0 : 1))
                    var currentBigTotalParts = self.bigTotalParts
                    if self.bigParts {
                        currentBigTotalParts = Int(resourceData.size / self.defaultPartSize) + (resourceData.size % self.defaultPartSize == 0 ? 0 : 1)
                    }
                    self.finish(MultipartIntermediateResult(id: self.fileId, partCount: effectivePartCount, md5Digest: "", size: resourceData.size, bigTotalParts: currentBigTotalParts))
                case .notStarted:
                    let headerLength = self.heldHeaderLength > 0 ? self.heldHeaderLength : self.defaultPartSize
                    var offsets = Array(stride(from: Int64(0), to: min(headerLength, resourceData.size), by: Int(self.defaultPartSize)))
                    if offsets.isEmpty {
                        offsets = [0]
                    }
                    self.pendingHeaderOffsets = offsets
                    self.headerPartState = .uploading
                    self.uploadPendingHeaderParts(resourceData: resourceData)
                case .uploading:
                    self.uploadPendingHeaderParts(resourceData: resourceData)
            }
        } else if let resourceData = self.resourceData, self.state.aesKey.isEmpty || resourceData.complete {
            while !self.isFinished && uploadingParts.count < self.parallelParts {
                switch self.headerPartState {
                    case .notStarted:
                        if self.committedOffset == 0, !resourceData.complete, resourceData.size > 0 {
                            let headerSize = max(1, self.headerSize())
                            let headerParts = headerSize / self.defaultPartSize + (headerSize % self.defaultPartSize == 0 ? 0 : 1)
                            self.heldHeaderLength = headerParts * self.defaultPartSize
                            self.committedOffset += self.heldHeaderLength
                        }
                    case .ready, .uploading:
                        break
                }
                
                var nextOffset = self.committedOffset
                for (offset, (size, _)) in self.uploadingParts {
                    nextOffset = max(nextOffset, offset + size)
                }
                for (offset, partSize) in self.uploadedParts {
                    nextOffset = max(nextOffset, offset + partSize)
                }
                
                let partOffset = nextOffset
                let partSize = min(resourceData.size - partOffset, self.defaultPartSize)
                
                if nextOffset < resourceData.size && partSize > 0 && (resourceData.complete || partSize == self.defaultPartSize) {
                    let partIndex = Int(partOffset / self.defaultPartSize)
                    if !self.reserveBytes(offset: partOffset, size: partSize) {
                        break
                    }
                    if let partData = self.readPart(resourceData: resourceData, offset: partOffset, size: partSize) {
                        let partData = self.state.transform(data: partData)
                        var currentBigTotalParts = self.bigTotalParts
                        if self.bigParts && resourceData.complete && partOffset + partSize == resourceData.size {
                            currentBigTotalParts = Int(resourceData.size / self.defaultPartSize) + (resourceData.size % self.defaultPartSize == 0 ? 0 : 1)
                        }
                        let part = self.uploadPart(UploadPart(fileId: self.fileId, index: partIndex, data: partData, bigTotalParts: currentBigTotalParts, bigPart: self.bigParts, offset: partOffset, onRetry: self.retryNotice(offset: partOffset)))
                        |> deliverOn(self.queue)
                        if partIndex == 0 {
                            switch self.headerPartState {
                                case .notStarted:
                                    self.headerPartState = .uploading
                                case .ready, .uploading:
                                    break
                            }
                        }
                        self.partWillStart(offset: partOffset, size: partSize)
                        self.startPart(part, offset: partOffset, size: partSize, partIndex: partIndex, isHeader: false)
                    } else {
                        self.finish(nil)
                        return
                    }
                } else {
                    break
                }
            }
        }
    }
    
    /// Takes the next part's bytes from the process-wide budget. An upload with nothing in flight always gets one part;
    /// a refused upload is woken (and checks its state again) when any upload releases bytes.
    private func reserveBytes(offset: Int64, size: Int64) -> Bool {
        if self.increaseParallelParts {
            return true
        }
        let bytes = Int(size)
        let queue = self.queue
        let granted = self.byteBudget.reserve(bytes: bytes, holdsNothing: self.reservedBytes.isEmpty, waiterId: self.budgetWaiterId, wake: { [weak self] in
            queue.justDispatch { [weak self] in
                self?.checkState()
            }
        })
        if granted {
            self.reservedBytes[offset] = bytes
        }
        return granted
    }

    private func releaseReservation(offset: Int64) {
        if let bytes = self.reservedBytes.removeValue(forKey: offset) {
            self.byteBudget.release(bytes: bytes)
        }
    }

    private func releaseAllReservations() {
        let bytes = self.reservedBytes.values.reduce(0, +)
        self.reservedBytes.removeAll()
        self.byteBudget.forget(waiterId: self.budgetWaiterId)
        self.byteBudget.release(bytes: bytes)
    }

    /// Sets the part size and starts the window over for it. Only legal while nothing is in flight.
    private func updatePartSize(_ size: Int64) {
        self.defaultPartSize = size
        self.window.restart(partSize: Int(size), at: self.now())
    }
    
    private func retryNotice(offset: Int64) -> (Double) -> Void {
        let sink = self.retrySink
        let fileId = self.fileId
        let now = self.now
        return { delay in
            sink.onRetry?(offset, fileId, now(), delay)
        }
    }
    
    /// Records the part as in flight, then starts its request. The entry goes in first: a request may answer, fail or
    /// report a retry while it is being subscribed (on this queue, so synchronously), and it must find the part in flight;
    /// storing the subscription afterwards would leave a finished part in `uploadingParts` and drop the retry notice.
    private func startPart(_ part: Signal<Void, UploadPartError>, offset: Int64, size: Int64, partIndex: Int, isHeader: Bool) {
        let subscription = MetaDisposable()
        self.uploadingParts[offset] = (size, subscription)
        let wasStartingPart = self.isStartingPart
        self.isStartingPart = true
        subscription.set(self.subscribe(part, offset: offset, size: size, partIndex: partIndex, isHeader: isHeader))
        self.isStartingPart = wasStartingPart
    }
    
    /// Starts one part's request signal.
    private func subscribe(_ part: Signal<Void, UploadPartError>, offset: Int64, size: Int64, partIndex: Int, isHeader: Bool) -> Disposable {
        return part.startStrict(error: { [weak self] error in
            pendingMessageFailureLog("upload \(isHeader ? "header part at \(offset)" : "part \(partIndex)") of \(size) bytes failed (\(error)), \(self?.uploadingParts.count ?? 0) in flight")
            self?.partDidFail(offset: offset)
            self?.finish(nil)
        }, completed: { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.partDidFinish(offset: offset)
            strongSelf.uploadingParts.removeValue(forKey: offset)?.1.dispose()
            if isHeader {
                if strongSelf.pendingHeaderOffsets.isEmpty && strongSelf.uploadingParts.isEmpty {
                    strongSelf.headerPartState = .ready
                }
            } else {
                strongSelf.uploadedParts[offset] = size
                if partIndex == 0 {
                    strongSelf.headerPartState = .ready
                }
            }
            if strongSelf.isStartingPart {
                // Answered while it was being started (a synchronous signal): go on in the next turn of the queue,
                // not one level deeper in this stack for every part.
                strongSelf.queue.justDispatch { [weak strongSelf] in
                    strongSelf?.checkState()
                }
            } else {
                strongSelf.checkState()
            }
        })
    }
    
    private func partWillStart(offset: Int64, size: Int64) {
        self.window.partStarted(id: offset, bytes: Int(size), inFlight: self.uploadingParts.count, at: self.now())
        self.issuedAt[offset] = self.now()
        self.armStallTimer(offset: offset, after: self.stallTimeout)
    }
    
    private func partDidFinish(offset: Int64) {
        self.releaseReservation(offset: offset)
        self.partTimers.removeValue(forKey: offset)?.dispose()
        self.issuedAt.removeValue(forKey: offset)
        let at = self.now()
        self.window.partFinished(id: offset, at: at)
        self.checkNetwork(at: at)
    }
    
    private func partDidFail(offset: Int64) {
        self.releaseReservation(offset: offset)
        self.partTimers.removeValue(forKey: offset)?.dispose()
        self.issuedAt.removeValue(forKey: offset)
        self.window.partFailed(id: offset, at: self.now())
    }
    
    private func partRetried(offset: Int64, fileId: Int64, raisedAt: Double, at: Double, delay: Double) {
        // A notice raised before the part's request was issued, or for an attempt of an earlier file id (the upload
        // started over), belongs to a request that is gone.
        guard fileId == self.fileId, self.uploadingParts[offset] != nil, raisedAt >= (self.issuedAt[offset] ?? 0) else {
            return
        }
        self.window.partRetried(id: offset, at: at, resumesAt: at + delay)
        self.armStallTimer(offset: offset, after: delay + self.stallTimeout)
    }
    
    /// No answer for a while: the window shrinks. The part itself is not touched.
    private func armStallTimer(offset: Int64, after delay: Double) {
        self.partTimers.removeValue(forKey: offset)?.dispose()
        let timer = SignalKitTimer(timeout: delay, repeat: false, completion: { [weak self] in
            guard let self, self.uploadingParts[offset] != nil else {
                return
            }
            self.partTimers.removeValue(forKey: offset)
            self.window.partStalled(id: offset, at: self.now())
        }, queue: self.queue)
        self.partTimers[offset] = ActionDisposable {
            timer.invalidate()
        }
        timer.start()
    }
    
    private func cancelPartTimers() {
        for (_, timer) in self.partTimers {
            timer.dispose()
        }
        self.partTimers.removeAll()
        self.issuedAt.removeAll()
    }
    
    private func checkNetwork(at: Double) {
        if self.networkIsInjected {
            return
        }
        let description = pendingFailureNetworkDescription()
        if description != self.lastNetworkDescription {
            self.lastNetworkDescription = description
            self.window.networkChanged(MultipartUploadManager.networkClass(description: description), at: at)
        }
    }
    
    /// The end of the upload, ok or not; logs one line (numbers and fixed tokens only) and reports the result.
    private func finish(_ result: MultipartIntermediateResult?) {
        // Once: a part that fails after another one did, or a check deferred by `startPart`, must not end it again.
        if self.isFinished {
            return
        }
        self.isFinished = true
        self.cancelPartTimers()
        self.releaseAllReservations()
        if !self.finishLogged {
            self.finishLogged = true
            let stats = self.window.stats
            let milliseconds = Int(max(0.0, self.now() - self.startedAt) * 1000.0)
            let endNetwork = self.networkIsInjected ? stats.endNetwork.rawValue : pendingFailureNetworkDescription()
            let line = "upload end ok=\(result != nil ? 1 : 0) parts=\(stats.parts) bytes=\(stats.bytes) ms=\(milliseconds) part=\(self.defaultPartSize) win=\(stats.minWindow)/\(stats.maxWindow)/\(self.window.window) retries=\(stats.retries) stalls=\(stats.stalls) fails=\(stats.failures) dec=\(stats.decreases) net=\(self.startNetworkName)>\(endNetwork)"
            if let finishLog = self.finishLog {
                finishLog(line)
            } else {
                pendingMessageFailureLog(line)
            }
        }
        self.completed(result)
    }
    
    private func readPart(resourceData: MultipartUploadData, offset: Int64, size: Int64) -> Data? {
        switch resourceData {
            case let .resourceData(data):
                guard size > 0, let reader = data.reader() else {
                    return nil
                }
                var partData = Data(count: Int(size))
                let readCount = partData.withUnsafeMutableBytes { bytes -> Int in
                    return reader.read(bytes.baseAddress!, count: Int(size), at: offset)
                }
                return readCount == Int(size) ? partData : nil
            case let .data(data):
                if data.count >= offset + size {
                    return data.subdata(in: Int(offset) ..< Int(offset + size))
                } else {
                    return nil
                }
        }
    }
    
    private func uploadPendingHeaderParts(resourceData: MultipartUploadData) {
        while !self.isFinished && !self.pendingHeaderOffsets.isEmpty && self.uploadingParts.count < self.parallelParts {
            let partOffset = self.pendingHeaderOffsets[0]
            let partSize = min(resourceData.size - partOffset, self.defaultPartSize)
            if !self.reserveBytes(offset: partOffset, size: partSize) {
                break
            }
            self.pendingHeaderOffsets.removeFirst()
            guard let fileData = self.readPart(resourceData: resourceData, offset: partOffset, size: partSize) else {
                self.pendingHeaderOffsets.removeAll()
                self.finish(nil)
                return
            }
            let partData = self.state.transformHeader(data: fileData)
            var currentBigTotalParts: Int? = nil
            if self.bigParts {
                currentBigTotalParts = Int(resourceData.size / self.defaultPartSize) + (resourceData.size % self.defaultPartSize == 0 ? 0 : 1)
            }
            let part = self.uploadPart(UploadPart(fileId: self.fileId, index: Int(partOffset / self.defaultPartSize), data: partData, bigTotalParts: currentBigTotalParts, bigPart: self.bigParts, offset: partOffset, onRetry: self.retryNotice(offset: partOffset)))
            |> deliverOn(self.queue)
            self.partWillStart(offset: partOffset, size: partSize)
            let headerPartIndex = Int(partOffset / self.defaultPartSize)
            self.startPart(part, offset: partOffset, size: partSize, partIndex: headerPartIndex, isHeader: true)
        }
    }
}

enum MultipartUploadResult {
    case progress(Float)
    case inputFile(Api.InputFile)
    case inputSecretFile(Api.InputEncryptedFile, Int64, SecretFileEncryptionKey)
}

public enum MultipartUploadSource {
    case resource(MediaResourceReference)
    case data(Data)
    case custom(Signal<MediaResourceData, NoError>)
    case tempFile(TempBoxFile)
}

enum MultipartUploadError {
    case generic
}

func multipartUpload(network: Network, postbox: Postbox, source: MultipartUploadSource, encrypt: Bool, tag: MediaResourceFetchTag?, hintFileSize: Int64?, hintFileIsLarge: Bool, forceNoBigParts: Bool, useLargerParts: Bool = false, increaseParallelParts: Bool = false, useMultiplexedRequests: Bool = true, useCompression: Bool = false) -> Signal<MultipartUploadResult, MultipartUploadError> {
    enum UploadInterface {
        case download(Download)
        case multiplexed(manager: MultiplexedRequestManager, datacenterId: Int, consumerId: Int64)
    }
    
    let uploadInterface: Signal<UploadInterface, NoError>
    if useMultiplexedRequests {
        uploadInterface = .single(.multiplexed(manager: network.multiplexedRequestManager, datacenterId: network.datacenterId, consumerId: Int64.random(in: Int64.min ... Int64.max)))
    } else {
        uploadInterface = network.upload(tag: tag)
        |> map { download -> UploadInterface in
            return .download(download)
        }
    }
    
    return uploadInterface
    |> mapToSignalPromotingError { uploadInterface -> Signal<MultipartUploadResult, MultipartUploadError> in
        return Signal { [network] subscriber in
            var encryptionKey: SecretFileEncryptionKey?
            if encrypt {
                var aesKey = Data()
                aesKey.count = 32
                var aesIv = Data()
                aesIv.count = 32
                aesKey.withUnsafeMutableBytes { rawBytes -> Void in
                    let bytes = rawBytes.baseAddress!
                    arc4random_buf(bytes, 32)
                }
                aesIv.withUnsafeMutableBytes { rawBytes -> Void in
                    let bytes = rawBytes.baseAddress!
                    arc4random_buf(bytes, 32)
                }
                encryptionKey = SecretFileEncryptionKey(aesKey: aesKey, aesIv: aesIv)
            }
            
            let dataSignal: Signal<MultipartUploadData, NoError>
            let headerSize: () -> Int64
            let fetchedResource: Signal<Void, FetchResourceError>
            switch source {
                case let .resource(resource):
                    let resourceValue = resource.resource
                    headerSize = { Int64(resourceValue.headerSize) }
                    let resourceData = postbox.mediaBox.resourceData(resource.resource, option: .incremental(waitUntilFetchStatus: true))
                    if resourceValue.headerSize > 0 {
                        // A conversion output (video, audio, GIF) grows while it is written and rewrites only its
                        // header, which is uploaded last. The media box reports an unfinished file as empty, so the
                        // written prefix comes from its ranges: the upload runs while the conversion does.
                        dataSignal = combineLatest(resourceData, postbox.mediaBox.resourceRangesStatus(resource.resource))
                        |> map { data, ranges -> MultipartUploadData in
                            if data.complete {
                                return .resourceData(data)
                            }
                            var writtenPrefix: Int64 = 0
                            if let first = ranges.ranges.first, first.lowerBound == 0 {
                                writtenPrefix = first.upperBound
                            }
                            return .resourceData(MediaResourceData(path: data.storagePath, offset: 0, size: writtenPrefix, complete: false))
                        }
                    } else {
                        dataSignal = resourceData |> map { MultipartUploadData.resourceData($0) }
                    }
                    fetchedResource = fetchedMediaResource(mediaBox: postbox.mediaBox, userLocation: .other, userContentType: .other, reference: resource)
                    |> map { _ in }
                case let .tempFile(file):
                    if let size = fileSize(file.path) {
                        dataSignal = .single(.resourceData(MediaResourceData(path: file.path, offset: 0, size: size, complete: true)))
                        headerSize = { 0 }
                        fetchedResource = .complete()
                    } else {
                        subscriber.putError(.generic)
                        return EmptyDisposable
                    }
                case let .data(data):
                    dataSignal = .single(.data(data))
                    headerSize = { 0 }
                    fetchedResource = .complete()
                case let .custom(signal):
                    headerSize = { 1024 }
                    dataSignal = signal
                    |> map { data in
                        print("**data \(data) \(data.complete)")
                        return MultipartUploadData.resourceData(data)
                    }
                    fetchedResource = .complete()
            }
            
            let onFloodWaitError: (String) -> Void = { [weak network] error in
                guard let network else {
                    return
                }
                if error.hasPrefix("FLOOD_PREMIUM_WAIT") {
                    network.addNetworkSpeedLimitedEvent(event: .upload)
                }
            }
            
            let manager = MultipartUploadManager(headerSize: headerSize, data: dataSignal, encryptionKey: encryptionKey, hintFileSize: hintFileSize, hintFileIsLarge: hintFileIsLarge, forceNoBigParts: forceNoBigParts, useLargerParts: useLargerParts, increaseParallelParts: increaseParallelParts, uploadPart: { part in
                switch uploadInterface {
                case let .download(download):
                    return pendingUploadPartRetrying(download.uploadPart(fileId: part.fileId, index: part.index, data: part.data, asBigPart: part.bigPart, bigTotalParts: part.bigTotalParts, useCompression: useCompression, onFloodWaitError: onFloodWaitError), onRetry: part.onRetry.map { notify in { _, delay in notify(delay) } })
                case let .multiplexed(multiplexed, datacenterId, consumerId):
                    return pendingUploadPartRetrying(Download.uploadPart(multiplexedManager: multiplexed, datacenterId: datacenterId, consumerId: consumerId, tag: nil, fileId: part.fileId, index: part.index, data: part.data, asBigPart: part.bigPart, bigTotalParts: part.bigTotalParts, useCompression: useCompression, onFloodWaitError: onFloodWaitError), onRetry: part.onRetry.map { notify in { _, delay in notify(delay) } })
                }
            }, progress: { progress in
                subscriber.putNext(.progress(progress))
            }, completed: { result in
                if let result = result {
                    if let encryptionKey = encryptionKey {
                        let keyDigest = md5(encryptionKey.aesKey + encryptionKey.aesIv)
                        var fingerprint: Int32 = 0
                        keyDigest.withUnsafeBytes { rawBytes -> Void in
                            let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
                            
                            withUnsafeMutableBytes(of: &fingerprint, { ptr -> Void in
                                let uintPtr = ptr.baseAddress!.assumingMemoryBound(to: UInt8.self)
                                uintPtr[0] = bytes[0] ^ bytes[4]
                                uintPtr[1] = bytes[1] ^ bytes[5]
                                uintPtr[2] = bytes[2] ^ bytes[6]
                                uintPtr[3] = bytes[3] ^ bytes[7]
                            })
                        }
                        if let _ = result.bigTotalParts {
                            let inputFile = Api.InputEncryptedFile.inputEncryptedFileBigUploaded(.init(id: result.id, parts: result.partCount, keyFingerprint: fingerprint))
                            subscriber.putNext(.inputSecretFile(inputFile, result.size, encryptionKey))
                        } else {
                            let inputFile = Api.InputEncryptedFile.inputEncryptedFileUploaded(.init(id: result.id, parts: result.partCount, md5Checksum: result.md5Digest, keyFingerprint: fingerprint))
                            subscriber.putNext(.inputSecretFile(inputFile, result.size, encryptionKey))
                        }
                    } else {
                        if let _ = result.bigTotalParts {
                            let inputFile = Api.InputFile.inputFileBig(.init(id: result.id, parts: result.partCount, name: "file.jpg"))
                            subscriber.putNext(.inputFile(inputFile))
                        } else {
                            let inputFile = Api.InputFile.inputFile(.init(id: result.id, parts: result.partCount, name: "file.jpg", md5Checksum: result.md5Digest))
                            subscriber.putNext(.inputFile(inputFile))
                        }
                    }
                    subscriber.putCompletion()
                } else {
                    subscriber.putError(.generic)
                }
            })

            manager.start()
            
            let fetchedResourceDisposable = fetchedResource.start(error: { _ in
                subscriber.putError(.generic)
            })
            
            return ActionDisposable {
                manager.cancel()
                fetchedResourceDisposable.dispose()
            }
        }
    }
}
