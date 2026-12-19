import Foundation
import ReplayKit
import CoreVideo
import TelegramVoip
import SwiftSignalKit
import BuildConfig
import BroadcastUploadHelpers
import AudioToolbox
import TelegramCore
import CoreMedia
import AVFoundation

private func rootPathForBasePath(_ appGroupPath: String) -> String {
    return appGroupPath + "/telegram-data"
}

private protocol BroadcastUploadImpl: AnyObject {
    func initialize(rootPath: String)
    func processVideoSampleBuffer(sampleBuffer: CMSampleBuffer)
    func processAudioSampleBuffer(data: Data)
}

private final class InProcessBroadcastUploadImpl: BroadcastUploadImpl {
    private weak var extensionContext: RPBroadcastSampleHandler?
    private var screencastBufferClientContext: IpcGroupCallBufferBroadcastContext?
    private var statusDisposable: Disposable?
    
    init(extensionContext: RPBroadcastSampleHandler) {
        self.extensionContext = extensionContext
    }
    
    deinit {
        self.statusDisposable?.dispose()
    }
    
    func initialize(rootPath: String) {
        let screencastBufferClientContext = IpcGroupCallBufferBroadcastContext(basePath: rootPath + "/broadcast-coordination")
        self.screencastBufferClientContext = screencastBufferClientContext

        var wasRunning = false
        self.statusDisposable = (screencastBufferClientContext.status
        |> deliverOnMainQueue).start(next: { [weak self] status in
            guard let self else {
                return
            }
            switch status {
            case .active:
                wasRunning = true
            case let .finished(reason):
                if wasRunning {
                    self.finish(with: .screencastEnded)
                } else {
                    self.finish(with: reason)
                }
            }
        })
    }
    
    private func finish(with reason: IpcGroupCallBufferBroadcastContext.Status.FinishReason) {
        guard let extensionContext = self.extensionContext else {
            return
        }
        var errorString: String?
        switch reason {
            case .callEnded:
                errorString = "You're not in a voice chat"
            case .error:
                errorString = "Finished"
            case .screencastEnded:
                break
        }
        if let errorString = errorString {
            let error = NSError(domain: "BroadcastUploadExtension", code: 1, userInfo: [
                NSLocalizedDescriptionKey: errorString
            ])
            extensionContext.finishBroadcastWithError(error)
        } else {
            finishBroadcastGracefully(extensionContext)
        }
    }
    
    func processVideoSampleBuffer(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        var orientation = CGImagePropertyOrientation.up
        if #available(iOS 11.0, *) {
            if let orientationAttachment = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber {
                orientation = CGImagePropertyOrientation(rawValue: orientationAttachment.uint32Value) ?? .up
            }
        }
        if let data = serializePixelBuffer(buffer: pixelBuffer) {
            self.screencastBufferClientContext?.setCurrentFrame(data: data, orientation: orientation)
        }
    }
    
    func processAudioSampleBuffer(data: Data) {
        self.screencastBufferClientContext?.writeAudioData(data: data)
    }
}

private final class EmbeddedBroadcastUploadImpl: BroadcastUploadImpl {
    private weak var extensionContext: RPBroadcastSampleHandler?
    
    private var clientContext: IpcGroupCallEmbeddedBroadcastContext?
    private var statusDisposable: Disposable?
    
    private var callContextId: UInt32?
    private var callContextDidSetJoinResponse: Bool = false
    private var callContext: OngoingGroupCallContext?
    private let screencastCapturer: OngoingCallVideoCapturer
    
    private var joinPayloadDisposable: Disposable?
    
    private var sampleBuffers: [CMSampleBuffer] = []
    private var lastAcceptedTimestamp: Double?
    /// Output buffers are recycled (IOSurface-backed, so the encoder takes them without a copy); a new one per frame
    /// was ~4.5 MB allocated 30 times a second against the extension's 50 MB limit.
    private var pixelBufferPool: CVPixelBufferPool?
    private var pixelBufferPoolKey: (width: Int, height: Int, format: OSType)?
    
    init(extensionContext: RPBroadcastSampleHandler) {
        self.extensionContext = extensionContext
        
        self.screencastCapturer = OngoingCallVideoCapturer(isCustom: true)
    }
    
    deinit {
        self.joinPayloadDisposable?.dispose()
    }
    
    func initialize(rootPath: String) {
        let clientContext = IpcGroupCallEmbeddedBroadcastContext(basePath: rootPath + "/embedded-broadcast-coordination")
        self.clientContext = clientContext
        
        var wasRunning = false
        self.statusDisposable = (clientContext.status
        |> deliverOnMainQueue).start(next: { [weak self] status in
            guard let self else {
                return
            }
            switch status {
            case let .active(id, joinResponse):
                wasRunning = true
                
                if self.callContextId != id {
                    if let callContext = self.callContext {
                        self.callContext = nil
                        self.callContextId = nil
                        self.callContextDidSetJoinResponse = false
                        self.joinPayloadDisposable?.dispose()
                        self.joinPayloadDisposable = nil
                        callContext.stop(account: nil, reportCallId: nil, debugLog: Promise())
                    }
                }
                
                if let id {
                    if self.callContext == nil {
                        self.callContextId = id
                        let callContext = OngoingGroupCallContext(
                            audioSessionActive: .single(true),
                            video: self.screencastCapturer,
                            requestMediaChannelDescriptions: { _, _ in EmptyDisposable },
                            rejoinNeeded: { },
                            outgoingAudioBitrateKbit: nil,
                            videoContentType: .screencast,
                            enableNoiseSuppression: false,
                            disableAudioInput: true,
                            enableSystemMute: false,
                            useReferenceImpl: false,
                            prioritizeVP8: false,
                            logPath: "",
                            onMutedSpeechActivityDetected: { _ in },
                            isConference: false,
                            audioIsActiveByDefault: true,
                            isStream: false,
                            sharedAudioDevice: nil,
                            encryptionContext: nil
                        )
                        self.callContext = callContext
                        self.joinPayloadDisposable = (callContext.joinPayload
                        |> deliverOnMainQueue).start(next: { [weak self] joinPayload in
                            guard let self else {
                                return
                            }
                            if self.callContextId != id {
                                return
                            }
                            self.clientContext?.joinPayload = IpcGroupCallEmbeddedAppContext.JoinPayload(
                                id: id,
                                data: joinPayload.0,
                                ssrc: joinPayload.1
                            )
                        })
                    }
                    
                    if let callContext = self.callContext {
                        if let joinResponse, !self.callContextDidSetJoinResponse {
                            self.callContextDidSetJoinResponse = true
                            callContext.setConnectionMode(.rtc, keepBroadcastConnectedIfWasEnabled: false)
                            callContext.setJoinResponse(payload: joinResponse.data)
                        }
                    }
                }
            case let .finished(reason):
                if wasRunning {
                    self.finish(with: .screencastEnded)
                } else {
                    self.finish(with: reason)
                }
            }
        })
    }
    
    private func finish(with reason: IpcGroupCallEmbeddedBroadcastContext.Status.FinishReason) {
        guard let extensionContext = self.extensionContext else {
            return
        }
        var errorString: String?
        switch reason {
            case .callEnded:
                errorString = "You're not in a voice chat"
            case .error:
                errorString = "Finished"
            case .screencastEnded:
                break
        }
        if let errorString = errorString {
            let error = NSError(domain: "BroadcastUploadExtension", code: 1, userInfo: [
                NSLocalizedDescriptionKey: errorString
            ])
            extensionContext.finishBroadcastWithError(error)
        } else {
            finishBroadcastGracefully(extensionContext)
        }
    }
    
    func processVideoSampleBuffer(sampleBuffer: CMSampleBuffer) {
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        if let lastAcceptedTimestamp = self.lastAcceptedTimestamp {
            if lastAcceptedTimestamp + 1.0 / 30.0 > timestamp {
                return
            }
        }
        self.lastAcceptedTimestamp = timestamp
        
        guard let sourceImageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let sourcePixelBuffer: CVPixelBuffer = sourceImageBuffer as CVPixelBuffer
        
        let width = CVPixelBufferGetWidth(sourcePixelBuffer)
        let height = CVPixelBufferGetHeight(sourcePixelBuffer)
        let pixelFormat = CVPixelBufferGetPixelFormatType(sourcePixelBuffer)
        
        guard let outputPixelBuffer = self.makeOutputPixelBuffer(width: width, height: height, format: pixelFormat) else {
            return
        }

        func copyRows(source: UnsafeMutableRawPointer?, sourceBytesPerRow: Int, output: UnsafeMutableRawPointer?, outputBytesPerRow: Int, rows: Int) -> Bool {
            guard let source, let output, sourceBytesPerRow > 0, outputBytesPerRow > 0, rows > 0 else {
                return false
            }
            if sourceBytesPerRow == outputBytesPerRow {
                memcpy(output, source, rows * outputBytesPerRow)
            } else {
                let rowBytes = min(sourceBytesPerRow, outputBytesPerRow)
                for y in 0 ..< rows {
                    memcpy(output.advanced(by: y * outputBytesPerRow), source.advanced(by: y * sourceBytesPerRow), rowBytes)
                }
            }
            return true
        }

        do {
            guard CVPixelBufferLockBaseAddress(sourcePixelBuffer, .readOnly) == kCVReturnSuccess else { return }
            defer { CVPixelBufferUnlockBaseAddress(sourcePixelBuffer, .readOnly) }
            guard CVPixelBufferLockBaseAddress(outputPixelBuffer, []) == kCVReturnSuccess else { return }
            defer { CVPixelBufferUnlockBaseAddress(outputPixelBuffer, []) }

            // ReplayKit's YUV planes have independent addresses and strides.
            // A failed copy must not publish stale pixels from the output pool.
            if CVPixelBufferIsPlanar(sourcePixelBuffer) {
                let planeCount = CVPixelBufferGetPlaneCount(sourcePixelBuffer)
                guard planeCount > 0, planeCount == CVPixelBufferGetPlaneCount(outputPixelBuffer) else { return }
                for plane in 0 ..< planeCount {
                    let rows = CVPixelBufferGetHeightOfPlane(sourcePixelBuffer, plane)
                    guard rows == CVPixelBufferGetHeightOfPlane(outputPixelBuffer, plane) else { return }
                    guard copyRows(
                        source: CVPixelBufferGetBaseAddressOfPlane(sourcePixelBuffer, plane),
                        sourceBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(sourcePixelBuffer, plane),
                        output: CVPixelBufferGetBaseAddressOfPlane(outputPixelBuffer, plane),
                        outputBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(outputPixelBuffer, plane),
                        rows: rows
                    ) else { return }
                }
            } else {
                guard !CVPixelBufferIsPlanar(outputPixelBuffer) else { return }
                guard copyRows(
                    source: CVPixelBufferGetBaseAddress(sourcePixelBuffer),
                    sourceBytesPerRow: CVPixelBufferGetBytesPerRow(sourcePixelBuffer),
                    output: CVPixelBufferGetBaseAddress(outputPixelBuffer),
                    outputBytesPerRow: CVPixelBufferGetBytesPerRow(outputPixelBuffer),
                    rows: height
                ) else { return }
            }
        }

        var orientation = CGImagePropertyOrientation.up
        if #available(iOS 11.0, *) {
            if let orientationAttachment = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber {
                orientation = CGImagePropertyOrientation(rawValue: orientationAttachment.uint32Value) ?? .up
            }
        }
        
        // No wait here: nothing signalled the old semaphore, so every frame blocked for 1/30 s. The timestamp gate
        // above already keeps the rate at 30 fps.
        if let outputSampleBuffer = sampleBufferFromPixelBuffer(pixelBuffer: outputPixelBuffer) {
            self.screencastCapturer.injectSampleBuffer(outputSampleBuffer, rotation: orientation, completion: {
            })
        }
    }
    
    private func makeOutputPixelBuffer(width: Int, height: Int, format: OSType) -> CVPixelBuffer? {
        if let key = self.pixelBufferPoolKey, key.width == width, key.height == height, key.format == format {
        } else {
            let pixelBufferAttributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: format,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey as String: 3] as CFDictionary, pixelBufferAttributes as CFDictionary, &pool)
            self.pixelBufferPool = pool
            self.pixelBufferPoolKey = (width, height, format)
        }
        guard let pool = self.pixelBufferPool else {
            return nil
        }
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
        return pixelBuffer
    }
    
    func processAudioSampleBuffer(data: Data) {
        self.callContext?.addExternalAudioData(data: data)
    }
}

@available(iOS 10.0, *)
@objc(BroadcastUploadSampleHandler) class BroadcastUploadSampleHandler: RPBroadcastSampleHandler {
    private var impl: BroadcastUploadImpl?
    private let audioConverter = ScreencastAudioConverter()

    public override func beginRequest(with context: NSExtensionContext) {
        super.beginRequest(with: context)
    }
    
    private func finishWithError() {
        let errorString = "Finished"
        let error = NSError(domain: "BroadcastUploadExtension", code: 1, userInfo: [
            NSLocalizedDescriptionKey: errorString
        ])
        self.finishBroadcastWithError(error)
    }

    override public func broadcastStarted(withSetupInfo setupInfo: [String : NSObject]?) {
        guard let appBundleIdentifier = Bundle.main.bundleIdentifier, let lastDotRange = appBundleIdentifier.range(of: ".", options: [.backwards]) else {
            self.finishWithError()
            return
        }

        let baseAppBundleId = String(appBundleIdentifier[..<lastDotRange.lowerBound])

        let appGroupName = "group.\(baseAppBundleId)"
        let maybeAppGroupUrl = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupName)

        guard let appGroupUrl = maybeAppGroupUrl else {
            self.finishWithError()
            return
        }

        let rootPath = rootPathForBasePath(appGroupUrl.path)
        
        EngineTempBox.initializeShared(basePath: rootPath, processType: "share", launchSpecificId: Int64.random(in: Int64.min ... Int64.max))

        let logsPath = rootPath + "/logs/broadcast-logs"
        let _ = try? FileManager.default.createDirectory(atPath: logsPath, withIntermediateDirectories: true, attributes: nil)

        let embeddedBroadcastImplementationTypePath = rootPath + "/broadcast-coordination-type-v2"
        
        var useIPCContext = false
        if let typeData = try? Data(contentsOf: URL(fileURLWithPath: embeddedBroadcastImplementationTypePath)), let type = String(data: typeData, encoding: .utf8) {
            useIPCContext = type == "ipc"
        }
        
        let impl: BroadcastUploadImpl
        if useIPCContext {
            impl = EmbeddedBroadcastUploadImpl(extensionContext: self)
        } else {
            impl = InProcessBroadcastUploadImpl(extensionContext: self)
        }
        self.impl = impl
        impl.initialize(rootPath: rootPath)
    }

    override public func broadcastPaused() {
    }

    override public func broadcastResumed() {
    }

    override public func broadcastFinished() {
    }

    override public func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case RPSampleBufferType.video:
            processVideoSampleBuffer(sampleBuffer: sampleBuffer)
        case RPSampleBufferType.audioApp:
            processAudioSampleBuffer(sampleBuffer: sampleBuffer)
        case RPSampleBufferType.audioMic:
            break
        @unknown default:
            break
        }
    }

    private func processVideoSampleBuffer(sampleBuffer: CMSampleBuffer) {
        self.impl?.processVideoSampleBuffer(sampleBuffer: sampleBuffer)
    }

    private func processAudioSampleBuffer(sampleBuffer: CMSampleBuffer) {
        if let data = self.audioConverter.convert(sampleBuffer: sampleBuffer), !data.isEmpty {
            self.impl?.processAudioSampleBuffer(data: data)
        }
    }
}

private func sampleBufferFromPixelBuffer(pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
    var maybeFormat: CMVideoFormatDescription?
    let status = CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &maybeFormat)
    if status != noErr {
        return nil
    }
    guard let format = maybeFormat else {
        return nil
    }

    var timingInfo = CMSampleTimingInfo(
        duration: CMTimeMake(value: 1, timescale: 30),
        presentationTimeStamp: CMTimeMake(value: 0, timescale: 30),
        decodeTimeStamp: CMTimeMake(value: 0, timescale: 30)
    )

    var maybeSampleBuffer: CMSampleBuffer?
    let bufferStatus = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: &timingInfo, sampleBufferOut: &maybeSampleBuffer)

    if (bufferStatus != noErr) {
        return nil
    }
    guard let sampleBuffer = maybeSampleBuffer else {
        return nil
    }

    let attachments: NSArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true)! as NSArray
    let dict: NSMutableDictionary = attachments[0] as! NSMutableDictionary
    dict[kCMSampleAttachmentKey_DisplayImmediately as NSString] = true as NSNumber

    return sampleBuffer
}
