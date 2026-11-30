import Foundation

/// One-line records about why a call ended, written to the always-on short (critical) log so a tester's
/// export names the cause without "Log to File". Ids only: no names, numbers, keys or hashes.
public enum CallDiagnostics {
    public static func log(_ what: @autoclosure () -> String) {
        Logger.shared.shortLog("Call", what())
    }

    /// "drop call <id> in <state> as <reason> from <file>:<line>"
    static func dropLine(callId: Int64?, state: String, reason: String, file: String, line: Int) -> String {
        let id = callId.map { String($0) } ?? "-"
        return "drop call \(id) in \(state) as \(reason) from \(callSite(file: file, line: line))"
    }

    /// "Module/File.swift" and the line, without the build path.
    static func callSite(file: String, line: Int) -> String {
        let name = file.split(separator: "/").last.map(String.init) ?? file
        return "\(name):\(line)"
    }

    /// "call <id> on build <n>"
    static func buildLine(callId: Int64?, build: String?) -> String {
        return "call \(callId.map { String($0) } ?? "-") on build \(build ?? "?")"
    }

    static func currentBuild() -> String? {
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// An RPC error as "CODE_NAME" without the numeric code and any free text after it.
    static func rpcErrorName(code: Int32, description: String) -> String {
        let name = description.split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init) ?? ""
        return name.isEmpty ? "rpc \(code)" : "rpc \(code) \(name)"
    }

    /// How much of the server's custom call parameters `engineLine` keeps.
    public static let customParametersLimit = 400

    /// "call <id> engine <version> outgoing|incoming p2p on|off custom <json>": the engine a call starts with and the
    /// custom parameters the server sent this side (network flags such as `network_signaling_nosctp`, no user data),
    /// on one line and cut at `customParametersLimit`.
    public static func engineLine(callId: Int64, version: String, isOutgoing: Bool, allowsP2P: Bool, customParameters: String?) -> String {
        var custom = "-"
        if let customParameters, !customParameters.isEmpty {
            custom = customParameters.components(separatedBy: .newlines).joined(separator: " ")
            if custom.count > customParametersLimit {
                custom = String(custom.prefix(customParametersLimit)) + "…"
            }
        }
        return "call \(callId) engine \(version) \(isOutgoing ? "outgoing" : "incoming") p2p \(allowsP2P ? "on" : "off") custom \(custom)"
    }

    /// "call <id> versions remote <a,b,...> selected <v|->": what the callee accepted with and the version this
    /// side then confirms.
    public static func versionsLine(callId: Int64, remote: [String], selected: String?) -> String {
        return "call \(callId) versions remote \(remote.isEmpty ? "-" : remote.joined(separator: ",")) selected \(selected ?? "-")"
    }

    /// The first signaling packets of each direction are logged (`signalingPacketLine`).
    public static let signalingPacketsLogged = 4

    public static func logsSignalingPacket(index: Int) -> Bool {
        return index >= 1 && index <= signalingPacketsLogged
    }

    /// "call <id> signaling in|out #<n> len <bytes> head <hex>[ sctp-ports][ checksum-zero]": a signaling packet's
    /// length and its first 12 bytes, the size of an SCTP common header (ports, verification tag, checksum).
    /// `sctp-ports` marks the signaling SCTP ports (5000 to 5000), `checksum-zero` a zero checksum field; a bare
    /// signaling packet starts with ciphertext instead.
    public static func signalingPacketLine(callId: Int64, isOutgoing: Bool, index: Int, data: Data) -> String {
        let head = [UInt8](data.prefix(12))
        var groups: [String] = []
        var start = 0
        while start < head.count {
            let end = min(start + 4, head.count)
            groups.append(head[start ..< end].map { String(format: "%02x", $0) }.joined())
            start = end
        }
        var line = "call \(callId) signaling \(isOutgoing ? "out" : "in") #\(index) len \(data.count) head \(groups.joined(separator: " "))"
        if head.count == 12 {
            if head[0] == 0x13 && head[1] == 0x88 && head[2] == 0x13 && head[3] == 0x88 {
                line += " sctp-ports"
                if head[8] == 0 && head[9] == 0 && head[10] == 0 && head[11] == 0 {
                    line += " checksum-zero"
                }
            }
        }
        return line
    }

    /// "reason hangup, flags 0x4": the discard reason the server gave (nil when it gave none) and the raw flags.
    static func discardDescription(reason: String?, flags: Int32) -> String {
        return "reason \(reason ?? "none"), flags 0x\(String(UInt32(bitPattern: flags), radix: 16))"
    }
}
