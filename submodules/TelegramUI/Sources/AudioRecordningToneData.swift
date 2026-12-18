import Foundation
import SwiftSignalKit
import TelegramCallsUI

private let cachedRecordingTone = Atomic<Data?>(value: nil)

func audioRecordingToneData() -> Signal<Data?, NoError> {
    if let cached = cachedRecordingTone.with({ $0 }) {
        return .single(cached)
    }
    guard let url = Bundle.main.url(forResource: "begin_record", withExtension: "mp3") else {
        return .single(nil)
    }
    return bundledToneData(url: url, sampleRate: 44100, mono: false)
    |> map { data in
        if let data {
            let _ = cachedRecordingTone.swap(data)
        }
        return data
    }
}
