import Foundation
import XCTest
@testable import TelegramCore

final class CallDiagnosticsTests: XCTestCase {
    func testDropLineNamesCallStateReasonAndSite() {
        let line = CallDiagnostics.dropLine(callId: 42, state: "accepting", reason: "disconnect", file: "TelegramCore/CallSessionManager.swift", line: 998)
        XCTAssertEqual(line, "drop call 42 in accepting as disconnect from CallSessionManager.swift:998")
    }

    func testDropLineWithoutCallId() {
        XCTAssertEqual(CallDiagnostics.dropLine(callId: nil, state: "requesting", reason: "hangUp", file: "A.swift", line: 1), "drop call - in requesting as hangUp from A.swift:1")
    }

    func testBuildLine() {
        XCTAssertEqual(CallDiagnostics.buildLine(callId: 7, build: "202611041250"), "call 7 on build 202611041250")
        XCTAssertEqual(CallDiagnostics.buildLine(callId: nil, build: nil), "call - on build ?")
    }

    func testRpcErrorNameKeepsOnlyTheCode() {
        XCTAssertEqual(CallDiagnostics.rpcErrorName(code: 400, description: "CALL_ALREADY_DECLINED"), "rpc 400 CALL_ALREADY_DECLINED")
        XCTAssertEqual(CallDiagnostics.rpcErrorName(code: 420, description: "FLOOD_WAIT_5 extra text"), "rpc 420 FLOOD_WAIT_5")
        XCTAssertEqual(CallDiagnostics.rpcErrorName(code: 500, description: ""), "rpc 500")
    }

    // Which engine a call started and with what the server sent, so a failed call between two clients that both
    // offered a version shows whether they ran it the same way (signaling over SCTP or bare).
    func testEngineLine() {
        XCTAssertEqual(
            CallDiagnostics.engineLine(callId: 42, version: "14.0.0", isOutgoing: true, allowsP2P: false, customParameters: "{\"network_signaling_nosctp\":true}"),
            "call 42 engine 14.0.0 outgoing p2p off custom {\"network_signaling_nosctp\":true}"
        )
        XCTAssertEqual(
            CallDiagnostics.engineLine(callId: 1, version: "8.0.0", isOutgoing: false, allowsP2P: true, customParameters: nil),
            "call 1 engine 8.0.0 incoming p2p on custom -"
        )
    }

    func testEngineLineKeepsTheCustomParametersShortAndOnOneLine() {
        let long = "{\n\"a\": \"" + String(repeating: "x", count: 1000) + "\"}"
        let line = CallDiagnostics.engineLine(callId: 1, version: "13.0.0", isOutgoing: true, allowsP2P: true, customParameters: long)
        XCTAssertFalse(line.contains("\n"))
        XCTAssertLessThanOrEqual(line.count, 80 + CallDiagnostics.customParametersLimit)
        XCTAssertTrue(line.hasSuffix("…"))
    }

    // The first signaling packets of each direction: their length and the 12 bytes an SCTP common header takes
    // (ports, verification tag, checksum). A packet the peer's SCTP cannot parse then shows whether it was SCTP at
    // all (signaling ports 5000/5000), and with which checksum.
    func testSignalingPacketLineForAnSctpPacket() {
        var bytes: [UInt8] = [0x13, 0x88, 0x13, 0x88, 0xde, 0xad, 0xbe, 0xef, 0x00, 0x00, 0x00, 0x00]
        bytes += [UInt8](repeating: 0x01, count: 190)
        XCTAssertEqual(
            CallDiagnostics.signalingPacketLine(callId: 42, isOutgoing: false, index: 1, data: Data(bytes)),
            "call 42 signaling in #1 len 202 head 13881388 deadbeef 00000000 sctp-ports checksum-zero"
        )
    }

    func testSignalingPacketLineForAShortOrBarePacket() {
        XCTAssertEqual(
            CallDiagnostics.signalingPacketLine(callId: 7, isOutgoing: true, index: 2, data: Data([0xab, 0xcd, 0xef])),
            "call 7 signaling out #2 len 3 head abcdef"
        )
        let bare = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80, 0x90, 0xa0, 0xb0, 0xc0, 0xd0])
        XCTAssertEqual(
            CallDiagnostics.signalingPacketLine(callId: 7, isOutgoing: false, index: 1, data: bare),
            "call 7 signaling in #1 len 13 head 10203040 50607080 90a0b0c0"
        )
    }

    func testVersionsLine() {
        XCTAssertEqual(CallDiagnostics.versionsLine(callId: 5, remote: ["14.0.0", "13.0.0"], selected: "14.0.0"), "call 5 versions remote 14.0.0,13.0.0 selected 14.0.0")
        XCTAssertEqual(CallDiagnostics.versionsLine(callId: 5, remote: [], selected: nil), "call 5 versions remote - selected -")
    }

    func testOnlyTheFirstPacketsOfEachDirectionAreLogged() {
        XCTAssertTrue(CallDiagnostics.logsSignalingPacket(index: 1))
        XCTAssertTrue(CallDiagnostics.logsSignalingPacket(index: CallDiagnostics.signalingPacketsLogged))
        XCTAssertFalse(CallDiagnostics.logsSignalingPacket(index: CallDiagnostics.signalingPacketsLogged + 1))
    }

    func testDiscardDescription() {
        XCTAssertEqual(CallDiagnostics.discardDescription(reason: "hangup", flags: 4), "reason hangup, flags 0x4")
        XCTAssertEqual(CallDiagnostics.discardDescription(reason: nil, flags: 0), "reason none, flags 0x0")
    }
}
