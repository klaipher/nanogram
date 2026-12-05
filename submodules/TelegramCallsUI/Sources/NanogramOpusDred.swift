import Foundation

/// Nanogram: Opus DRED with libopus's neural weights compiled in. Upstream 13.5 builds libopus with --enable-dred and
/// USE_WEIGHTS_FILE and downloads the weights (`OpusDredWeightsLoader`, messages.getVoipModels; a group call holds its
/// join up to 4 s for them, a 1:1 call reads them only when cached). Ours compiles the same tables in
/// (shared/opus/opus-options.sh: OPUS_DRED=ON; they write Telegram's blob byte for byte, shared/opus/dnn-blob.py), and the
/// WebRTC fork's `WebRtcOpus_DnnWeightsBuiltIn` tells tgcalls, which then needs no blob. So no call downloads or waits,
/// and the loader's code stays as upstream's but is never called. When DRED is used stays upstream's
/// (`GroupCallDredSettings`, `CallDredSettings`). Test: `NanogramOpusDredTests`.
enum NanogramOpusDred {
    static let weightsBuiltIn = true

    /// Upstream: a group call fetches the weights (and holds its join for them) when it has an engine (not an RTMP
    /// stream) and DRED is on either way.
    static func groupCallFetchesWeights(needsEngine: Bool, needsWeights: Bool, weightsBuiltIn: Bool = NanogramOpusDred.weightsBuiltIn) -> Bool {
        return !weightsBuiltIn && needsEngine && needsWeights
    }

    /// Upstream: a 1:1 call reads the cached weights (and prefetches them when there are none) when it asks for DRED.
    static func privateCallFetchesWeights(requested: Bool, weightsBuiltIn: Bool = NanogramOpusDred.weightsBuiltIn) -> Bool {
        return !weightsBuiltIn && requested
    }

    /// The weights a call starts with, for its log.
    static func weightsDescription(_ weights: Data?, weightsBuiltIn: Bool = NanogramOpusDred.weightsBuiltIn) -> String {
        if weightsBuiltIn {
            return "built in"
        }
        return weights.map { "\($0.count) bytes" } ?? "none"
    }

    /// `CallDredSettings.logLine` with the weights described as built in.
    static func privateCallLogLine(customParameters: String?, debugOverride: Bool?, weightsSize: Int?, weightsBuiltIn: Bool = NanogramOpusDred.weightsBuiltIn) -> String {
        guard weightsBuiltIn else {
            return CallDredSettings.logLine(customParameters: customParameters, debugOverride: debugOverride, weightsSize: weightsSize)
        }
        let line = CallDredSettings.logLine(customParameters: customParameters, debugOverride: debugOverride, weightsSize: nil)
        let noWeights = ", weights none"
        guard line.hasSuffix(noWeights) else {
            return line + " (weights built in)"
        }
        return String(line.dropLast(noWeights.count)) + ", weights built in"
    }
}
