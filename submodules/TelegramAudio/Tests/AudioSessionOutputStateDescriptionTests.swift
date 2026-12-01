import XCTest
import AVFoundation
import TelegramAudio

/// The output side of the audio session as the app log reports it on every route change, activation and, during a call,
/// hardware volume change (bug #205: voices too loud in a group call on wired headphones at the lowest hardware volume;
/// the log must show whether the call left voiceChat, which output it played to and what the hardware volume was).
/// Nanogram: outputs appear by type and uid tag (`audioPortLogLabel`), never by name, since the line goes to the always-on
/// critical log; the phone's own ports by type alone.
final class AudioSessionOutputStateDescriptionTests: XCTestCase {
    private let wiredHeadphones = AudioSessionRoutePort(portType: .headphones, uid: "Wired Headphones", name: "Headphones")
    private let speaker = AudioSessionRoutePort(portType: .builtInSpeaker, uid: "Speaker", name: "Speaker")

    func testAVoiceChatOnWiredHeadphones() {
        let options: AVAudioSession.CategoryOptions = [.mixWithOthers, .allowBluetoothHFP, .allowBluetoothA2DP]
        XCTAssertEqual(
            audioSessionOutputStateDescription(category: .playAndRecord, mode: .voiceChat, options: options, outputs: [self.wiredHeadphones], outputVolume: 0.0625),
            "category=AVAudioSessionCategoryPlayAndRecord mode=AVAudioSessionModeVoiceChat options=37 route.outputs=[Headphones#0f3b5e] outputVolume=0.062"
        )
    }

    func testSeveralOutputsAndNone() {
        XCTAssertEqual(
            audioSessionOutputStateDescription(category: .playback, mode: .default, options: [], outputs: [self.wiredHeadphones, self.speaker], outputVolume: 1.0),
            "category=AVAudioSessionCategoryPlayback mode=AVAudioSessionModeDefault options=0 route.outputs=[Headphones#0f3b5e, Speaker] outputVolume=1.000"
        )
        XCTAssertEqual(
            audioSessionOutputStateDescription(category: .playAndRecord, mode: .voiceChat, options: [], outputs: [], outputVolume: 0.0),
            "category=AVAudioSessionCategoryPlayAndRecord mode=AVAudioSessionModeVoiceChat options=0 route.outputs=[] outputVolume=0.000"
        )
    }

    func testABluetoothOutputIsNotNamed() {
        let airPods = AudioSessionRoutePort(portType: .bluetoothA2DP, uid: "AA:BB:CC:DD:EE:FF-tacl", name: "Jane's AirPods Pro")
        let description = audioSessionOutputStateDescription(category: .playback, mode: .default, options: [], outputs: [airPods], outputVolume: 0.5)
        XCTAssertFalse(description.contains("AirPods"), description)
        XCTAssertFalse(description.contains("AA:BB"), description)
        XCTAssertTrue(description.contains("route.outputs=[\(audioPortLogLabel(portType: "BluetoothA2DPOutput", uid: "AA:BB:CC:DD:EE:FF-tacl"))]"), description)
    }

    func testRouteChangeReasons() {
        XCTAssertEqual(audioSessionRouteChangeReasonDescription(.newDeviceAvailable), "newDeviceAvailable")
        XCTAssertEqual(audioSessionRouteChangeReasonDescription(.oldDeviceUnavailable), "oldDeviceUnavailable")
        XCTAssertEqual(audioSessionRouteChangeReasonDescription(.categoryChange), "categoryChange")
        XCTAssertEqual(audioSessionRouteChangeReasonDescription(.override), "override")
        XCTAssertEqual(audioSessionRouteChangeReasonDescription(.routeConfigurationChange), "routeConfigurationChange")
        XCTAssertEqual(audioSessionRouteChangeReasonDescription(AVAudioSession.RouteChangeReason(rawValue: 99)!), "99")
    }
}
