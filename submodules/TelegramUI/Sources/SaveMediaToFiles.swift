import Foundation
import AVFoundation
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import OverlayStatusController
import LegacyMediaPickerUI
import SaveToCameraRoll
import PresentationDataUtils

private func sanitizedFileNameComponent(_ value: String) -> String? {
    let result = (value as NSString).lastPathComponent.replacingOccurrences(of: "/", with: "_")
    if result.isEmpty || result == "." || result == ".." {
        return nil
    }
    return result
}

private func audioFileTags(path: String) async -> (artist: String?, title: String?) {
    let original = URL(fileURLWithPath: path)
    // Keep a private extension-bearing link alive through loading, even for concurrent exports of the same song.
    let link = original.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).appendingPathExtension("mp3")
    let linked = (try? FileManager.default.linkItem(at: original, to: link)) != nil
    defer {
        if linked { try? FileManager.default.removeItem(at: link) }
    }
    let asset = AVURLAsset(url: linked ? link : original)
    var artist: String?
    var title: String?
    for item in (try? await asset.load(.commonMetadata)) ?? [] {
        guard !Task.isCancelled else { break }
        if item.commonKey == .commonKeyArtist {
            artist = try? await item.load(.stringValue)
        } else if item.commonKey == .commonKeyTitle {
            title = try? await item.load(.stringValue)
        }
    }
    return (artist, title)
}

func saveMediaToFiles(context: AccountContext, fileReference: FileMediaReference, present: @escaping (ViewController, Any?) -> Void) -> Disposable {
    var title: String?
    var performer: String?
    for attribute in fileReference.media.attributes {
        if case let .Audio(_, _, titleValue, performerValue, _) = attribute {
            if let titleValue, !titleValue.isEmpty {
                title = titleValue
            }
            if let performerValue, !performerValue.isEmpty {
                performer = performerValue
            }
        }
    }
    
    let signal = fetchMediaData(context: context, userLocation: .other, mediaReference: fileReference.abstract)
    
    var cancelImpl: (() -> Void)?
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let progressSignal = Signal<Never, NoError> { subscriber in
        let controller = OverlayStatusController(theme: presentationData.theme, type: .loading(cancelled: {
            cancelImpl?()
        }))
        present(controller, ViewControllerPresentationArguments(presentationAnimation: .modalSheet))
        return ActionDisposable { [weak controller] in
            Queue.mainQueue().async() {
                controller?.dismiss()
            }
        }
    }
    |> runOn(Queue.mainQueue())
    |> delay(0.15, queue: Queue.mainQueue())
    
    let progressDisposable = progressSignal.startStrict()
    
    let disposable = MetaDisposable()
    let prepared = signal
    |> map { state, _ -> String? in
        guard case let .data(data) = state, data.isComplete else { return nil }
        return data.path
    }
    |> filter { $0 != nil }
    |> take(1)
    |> mapToSignal { path -> Signal<(String, String?, String?), NoError> in
        guard let path else { return .complete() }
        if title != nil { return .single((path, nil, nil)) }
        return Signal { subscriber in
            let task = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return }
                let tags = await audioFileTags(path: path)
                guard !Task.isCancelled else { return }
                subscriber.putNext((path, tags.artist, tags.title))
                subscriber.putCompletion()
            }
            return ActionDisposable { task.cancel() }
        }
    }
    |> deliverOnMainQueue
    |> afterDisposed {
        Queue.mainQueue().async {
            progressDisposable.dispose()
        }
    }
    cancelImpl = { [weak disposable] in
        disposable?.set(nil)
    }
    disposable.set(prepared.startStrict(next: { path, artist, tagTitle in
        var symlinkPath = path + ".mp3"
        try? FileManager.default.removeItem(atPath: symlinkPath)
        let _ = try? FileManager.default.linkItem(atPath: path, toPath: symlinkPath)

        let audioUrl = URL(fileURLWithPath: symlinkPath)

        var fileExtension = "mp3"
        if let filename = fileReference.media.fileName {
            if let value = sanitizedFileNameComponent((filename as NSString).pathExtension) {
                fileExtension = value
            }
        }

        var nameComponents: [String] = []
        if let title {
            if let performer, let value = sanitizedFileNameComponent(performer) {
                nameComponents.append(value)
            }
            if let value = sanitizedFileNameComponent(title) {
                nameComponents.append(value)
            }
        } else {
            if let artist, !artist.isEmpty, let value = sanitizedFileNameComponent(artist) {
                nameComponents.append(value)
            }
            if let tagTitle, !tagTitle.isEmpty, let value = sanitizedFileNameComponent(tagTitle) {
                nameComponents.append(value)
            }
            if nameComponents.isEmpty, let filename = fileReference.media.fileName, let value = sanitizedFileNameComponent((filename as NSString).deletingPathExtension) {
                nameComponents.append(value)
            }
        }
        if !nameComponents.isEmpty {
            let fileName = "\(nameComponents.joined(separator: " – ")).\(fileExtension)"
            let directoryUrl = audioUrl.deletingLastPathComponent().standardizedFileURL
            let targetUrl = directoryUrl.appendingPathComponent(fileName, isDirectory: false).standardizedFileURL
            let directoryPath = directoryUrl.path.hasSuffix("/") ? directoryUrl.path : directoryUrl.path + "/"
            if targetUrl.path.hasPrefix(directoryPath) {
                do {
                    try FileManager.default.linkItem(atPath: path, toPath: targetUrl.path)
                    try? FileManager.default.removeItem(atPath: symlinkPath)
                    symlinkPath = targetUrl.path
                } catch {
                }
            }
        }

        let url = URL(fileURLWithPath: symlinkPath)
        let controller = legacyICloudFilePicker(theme: presentationData.theme, mode: .export, url: url, documentTypes: [], forceDarkTheme: false, dismissed: {}, completion: { _ in

        })
        present(controller, nil)
    }))
    
    return disposable
}
