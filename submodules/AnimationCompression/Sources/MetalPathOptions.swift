import Foundation

/// How the Metal sticker renderer outputs and uploads frames. Both default to the original behaviour: set them
/// (once, before the first frame) from the experimental settings.
public enum MetalPathOptions {
    /// The two switches are set from the settings on the main thread and read by renderers made on any thread (and by the
    /// launch report): one lock guards them. A renderer latches what it reads when it is made.
    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var surfaceOutput = false
        private var int16Coefficients = false
        
        var useSurfaceOutput: Bool {
            get {
                self.lock.lock()
                defer {
                    self.lock.unlock()
                }
                return self.surfaceOutput
            }
            set {
                self.lock.lock()
                self.surfaceOutput = newValue
                self.lock.unlock()
            }
        }
        
        var useInt16Coefficients: Bool {
            get {
                self.lock.lock()
                defer {
                    self.lock.unlock()
                }
                return self.int16Coefficients
            }
            set {
                self.lock.lock()
                self.int16Coefficients = newValue
                self.lock.unlock()
            }
        }
    }
    
    private static let storage = Storage()
    
    /// Frames are rendered into IOSurface-backed buffers (a small pool per layer) that are the layer's contents,
    /// encoded off the main thread with every frame of a clock tick in one command buffer, and presented with one
    /// main-thread hop per tick. Off: a drawable backed by CPU-visible bytes wrapped in a CGImage, encoded on and
    /// presented through the main thread, one command buffer per frame.
    public static var useSurfaceOutput: Bool {
        get {
            return self.storage.useSurfaceOutput
        }
        set {
            self.storage.useSurfaceOutput = newValue
        }
    }
    /// The Huffman decoder writes the DCT coefficient planes as Int16 (half the bytes of Float32); the kernel
    /// reads the same whole numbers, so the frame is the same.
    public static var useInt16Coefficients: Bool {
        get {
            return self.storage.useInt16Coefficients
        }
        set {
            self.storage.useInt16Coefficients = newValue
        }
    }
}

/// What the Metal sticker renderer did since launch, for the one line a device report carries and for tests.
public final class MetalPathCounters: @unchecked Sendable {
    public struct Totals: Equatable {
        /// Frames through the legacy (main-thread) path and its command buffers.
        public var legacyFrames = 0
        public var legacyCommandBuffers = 0
        /// Frames through the surface path, the command buffers they shared and the largest of those.
        public var surfaceFrames = 0
        public var surfaceCommandBuffers = 0
        public var maxFramesPerCommandBuffer = 0
        /// Main-thread hops of the surface path: one per command buffer.
        public var surfaceMainHops = 0
        /// Frames dropped because the renderer already had its limit in flight, or no surface was free.
        public var droppedInFlight = 0
        public var droppedNoSurface = 0
        public var failedCommandBuffers = 0
        public var surfacesCreated = 0
        public var surfacePoolFallbacks = 0
        
        public init() {
        }
    }
    
    /// A line is logged this long after the first frame, once per launch.
    public static let reportDelay: Double = 30.0
    public static let shared = MetalPathCounters()
    
    private let lock = NSLock()
    private var totals = Totals()
    private var firstFrameTime: Double?
    private var didReport = false
    
    public init() {
    }
    
    /// The totals so far, as the tests read them (the launch report carries them to the log).
    var snapshot: Totals {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.totals
    }
    
    private func update(now: Double = Date().timeIntervalSince1970, _ change: (inout Totals) -> Void) {
        self.lock.lock()
        change(&self.totals)
        if self.firstFrameTime == nil {
            self.firstFrameTime = now
        }
        let line = self.takeReportLocked(now: now)
        self.lock.unlock()
        if let line {
            GPUTimeCounters.shared.emit(line)
        }
    }
    
    func recordLegacyFrame() {
        self.update { $0.legacyFrames += 1 }
    }
    
    func recordLegacyCommit() {
        self.update { $0.legacyCommandBuffers += 1 }
    }
    
    func recordDroppedInFlight() {
        self.update { $0.droppedInFlight += 1 }
    }
    
    func recordDroppedNoSurface() {
        self.update { $0.droppedNoSurface += 1 }
    }
    
    func recordSurfacePoolFallback() {
        self.update { $0.surfacePoolFallbacks += 1 }
    }
    
    func recordSurfaceCreated() {
        self.update { $0.surfacesCreated += 1 }
    }
    
    func recordSurfaceCommandBuffer(frames: Int, failed: Bool) {
        self.update {
            $0.surfaceFrames += frames
            $0.surfaceCommandBuffers += 1
            $0.surfaceMainHops += 1
            $0.maxFramesPerCommandBuffer = max($0.maxFramesPerCommandBuffer, frames)
            if failed {
                $0.failedCommandBuffers += 1
            }
        }
    }
    
    /// The once-per-launch line, when `reportDelay` passed since the first frame.
    public func takeReport(now: Double) -> String? {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.takeReportLocked(now: now)
    }
    
    private func takeReportLocked(now: Double) -> String? {
        guard !self.didReport, let first = self.firstFrameTime, now - first >= MetalPathCounters.reportDelay else {
            return nil
        }
        self.didReport = true
        let t = self.totals
        let perBuffer = t.surfaceCommandBuffers > 0 ? Double(t.surfaceFrames) / Double(t.surfaceCommandBuffers) : 0.0
        return "Sticker Metal path (first \(Int(MetalPathCounters.reportDelay)) s, once per launch): surfaceOutput=\(MetalPathOptions.useSurfaceOutput) int16=\(MetalPathOptions.useInt16Coefficients); surface frames=\(t.surfaceFrames) cmdBuffers=\(t.surfaceCommandBuffers) framesPerBuffer=\(String(format: "%.2f", perBuffer)) max=\(t.maxFramesPerCommandBuffer) mainHops=\(t.surfaceMainHops) surfacesCreated=\(t.surfacesCreated) poolFallbacks=\(t.surfacePoolFallbacks); legacy frames=\(t.legacyFrames) cmdBuffers=\(t.legacyCommandBuffers); dropped inFlight=\(t.droppedInFlight) noSurface=\(t.droppedNoSurface) failedBuffers=\(t.failedCommandBuffers)"
    }
}
