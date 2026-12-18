import Foundation
import UIKit
import XCTest
import ChatMediaSend
import Display

final class MediaPickerCameraCellTests: XCTestCase {
    func testCellBranchSelection() {
        let table: [(flagOn: Bool, subject: MediaPickerCameraCellSubject, isIpad: Bool, isSimulator: Bool, expected: MediaPickerCameraCellBranch)] = [
            (false, .chatAssets, false, false, .legacyAttachmentCamera),
            (false, .chatAssets, false, true, .legacyAttachmentCamera),
            (false, .chatAssets, true, false, .legacyAttachmentCamera),
            (false, .chatAssets, true, true, .legacyAttachmentCamera),
            (true, .chatAssets, false, false, .chatCamera),
            (true, .chatAssets, false, true, .chatCamera),
            (true, .chatAssets, true, false, .chatCamera),
            (true, .chatAssets, true, true, .chatCamera),
            (false, .sticker, false, false, .editorCamera),
            (false, .sticker, false, true, .none),
            (false, .sticker, true, false, .none),
            (false, .sticker, true, true, .none),
            (true, .sticker, false, false, .editorCamera),
            (true, .sticker, false, true, .none),
            (true, .sticker, true, false, .none),
            (true, .sticker, true, true, .none),
            (false, .avatar, false, false, .editorCamera),
            (false, .avatar, false, true, .none),
            (false, .avatar, true, false, .none),
            (false, .avatar, true, true, .none),
            (true, .avatar, false, false, .editorCamera),
            (true, .avatar, false, true, .none),
            (true, .avatar, true, false, .none),
            (true, .avatar, true, true, .none),
            (false, .other, false, false, .none),
            (false, .other, false, true, .none),
            (false, .other, true, false, .none),
            (false, .other, true, true, .none),
            (true, .other, false, false, .none),
            (true, .other, false, true, .none),
            (true, .other, true, false, .none),
            (true, .other, true, true, .none)
        ]
        XCTAssertEqual(table.count, 32)
        for row in table {
            XCTAssertEqual(
                mediaPickerCameraCellBranch(flagOn: row.flagOn, subject: row.subject, isIpad: row.isIpad, isSimulator: row.isSimulator),
                row.expected,
                "\(row)"
            )
        }
    }

    func testCameralessSubjectHasNoCellAndNeverRequestsAccess() {
        for flagOn in [false, true] {
            for isIpad in [false, true] {
                for isSimulator in [false, true] {
                    XCTAssertEqual(mediaPickerCameraCellBranch(flagOn: flagOn, subject: .noCamera, isIpad: isIpad, isSimulator: isSimulator), .none)
                }
            }
        }
        XCTAssertFalse(mediaPickerRequestsCameraAccess(subject: .noCamera))
        XCTAssertTrue(mediaPickerRequestsCameraAccess(subject: .chatAssets))
        XCTAssertTrue(mediaPickerRequestsCameraAccess(subject: .sticker))
        XCTAssertTrue(mediaPickerRequestsCameraAccess(subject: .avatar))
        XCTAssertTrue(mediaPickerRequestsCameraAccess(subject: .other))
    }

    func testChatCellCaptureAction() {
        let table: [(isActive: Bool, hasLivePreview: Bool, isInvalidated: Bool, isInWindow: Bool, isHandedOff: Bool, expected: MediaPickerCameraCellCaptureAction)] = [
            (true, true, false, true, false, .start),
            (false, true, false, true, false, .stop),
            (true, false, false, true, false, .stop),
            (true, true, true, true, false, .stop),
            (true, true, false, false, false, .stop),
            (true, true, false, true, true, .none),
            (false, true, false, true, true, .none),
            (true, false, false, true, true, .none),
            (true, true, true, false, true, .none),
            (true, true, false, false, true, .none)
        ]
        for row in table {
            XCTAssertEqual(
                mediaPickerChatCameraCellCaptureAction(isActive: row.isActive, hasLivePreview: row.hasLivePreview, isInvalidated: row.isInvalidated, isInWindow: row.isInWindow, isHandedOff: row.isHandedOff),
                row.expected,
                "\(row)"
            )
        }
    }

    // Power Saving (no live preview in the tile) leaves the tile's preview connection disabled; the full-screen camera
    // that takes over the same preview view never enables it, so it showed a frozen picture while the camera ran.
    func testChatCameraHandOffAlwaysEnablesThePreview() {
        XCTAssertTrue(mediaPickerChatCameraHandOff(tileCaptureState: nil).enablesPreview)
        XCTAssertTrue(mediaPickerChatCameraHandOff(tileCaptureState: false).enablesPreview)
        XCTAssertTrue(mediaPickerChatCameraHandOff(tileCaptureState: true).enablesPreview)
    }

    func testChatCameraHandOffStartsTheCameraUnlessTheTileStartedIt() {
        // A tap in the moment between the picker opening and the tile's first start (the tile is not visible yet,
        // so its camera was stopped or never started), and the tile without a live preview (Power Saving).
        XCTAssertTrue(mediaPickerChatCameraHandOff(tileCaptureState: nil).startsCapture)
        XCTAssertTrue(mediaPickerChatCameraHandOff(tileCaptureState: false).startsCapture)
        XCTAssertFalse(mediaPickerChatCameraHandOff(tileCaptureState: true).startsCapture)
    }

    func testChatCameraIsCreatedOnlyWhenTheTileRunsItOrATapNeedsIt() {
        // Opened but never shown: no camera.
        XCTAssertFalse(mediaPickerChatCameraShouldCreateNow(hasCamera: false, isInvalidated: false, hasLivePreview: true, tileActive: false, tapped: false))
        // Power Saving: the tile never runs the camera, even when active.
        XCTAssertFalse(mediaPickerChatCameraShouldCreateNow(hasCamera: false, isInvalidated: false, hasLivePreview: false, tileActive: true, tapped: false))
        // The tile starts it.
        XCTAssertTrue(mediaPickerChatCameraShouldCreateNow(hasCamera: false, isInvalidated: false, hasLivePreview: true, tileActive: true, tapped: false))
        // A tap always needs a camera, with or without live preview, active or not.
        XCTAssertTrue(mediaPickerChatCameraShouldCreateNow(hasCamera: false, isInvalidated: false, hasLivePreview: false, tileActive: false, tapped: true))
        XCTAssertTrue(mediaPickerChatCameraShouldCreateNow(hasCamera: false, isInvalidated: false, hasLivePreview: true, tileActive: false, tapped: true))
        // Never twice, and never after the picker was dismissed.
        XCTAssertFalse(mediaPickerChatCameraShouldCreateNow(hasCamera: true, isInvalidated: false, hasLivePreview: true, tileActive: true, tapped: true))
        XCTAssertFalse(mediaPickerChatCameraShouldCreateNow(hasCamera: false, isInvalidated: true, hasLivePreview: true, tileActive: true, tapped: true))
    }

    func testCellPreviewSizeFollowsFeedAspect() {
        let chat = mediaPickerCameraCellPreviewSize(branch: .chatCamera, layoutWidth: 402.0, screenWidth: 402.0)
        XCTAssertEqual(chat.width, 402.0)
        XCTAssertEqual(chat.height, 536.0)

        let editor = mediaPickerCameraCellPreviewSize(branch: .editorCamera, layoutWidth: 402.0, screenWidth: 402.0)
        XCTAssertEqual(editor.width, 402.0)
        XCTAssertEqual(editor.height, floor(402.0 * 1.77778 * UIScreenScale) / UIScreenScale)

        let landscapeChat = mediaPickerCameraCellPreviewSize(branch: .chatCamera, layoutWidth: 874.0, screenWidth: 402.0)
        XCTAssertEqual(landscapeChat.width, 402.0)
        XCTAssertEqual(landscapeChat.height, 536.0)
    }
}
