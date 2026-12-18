import Foundation
import UIKit
import XCTest
import TelegramCore
import WidgetItems
import AvatarPlaceholderColors
import AvatarPlaceholderColorsTestSupport
@testable import WidgetExtensionLib

/// The chat widgets draw a peer's placeholder avatar in the app's colour (`AvatarPlaceholderColors`, which `AvatarNode`
/// uses), which the widget computes when it reads the peer (issue #196).
final class WidgetAvatarColorTests: XCTestCase {
    private let noColorOptions = EngineAvailableColorOptions(hash: 0, options: [])

    private func channel(_ id: Int64, isGroup: Bool, nameColor: PeerNameColor?) -> TelegramChannel {
        return TelegramChannel(id: EnginePeer.Id(namespace: Namespaces.Peer.CloudChannel, id: EnginePeer.Id.Id._internalFromInt64Value(id)), accessHash: nil, title: "Alpha Beta", username: nil, photo: [], creationDate: 0, version: 0, participationStatus: .member, info: isGroup ? .group(TelegramChannelGroupInfo(flags: [])) : .broadcast(TelegramChannelBroadcastInfo(flags: [])), flags: [], restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nameColor, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil)
    }

    private func group(_ id: Int64) -> TelegramGroup {
        return TelegramGroup(id: EnginePeer.Id(namespace: Namespaces.Peer.CloudGroup, id: EnginePeer.Id.Id._internalFromInt64Value(id)), title: "Alpha Beta", photo: [], participantCount: 1, role: .member, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 0, version: 0)
    }

    /// What the widget's timeline provider makes of `peer`.
    private func widgetPeer(_ peer: EnginePeer) -> WidgetDataPeer {
        return makeWidgetDataPeer(peer: peer, name: "Alpha", lastName: "Beta", avatarPath: nil, badge: nil, message: nil, isForum: false, availableReplyColors: self.noColorOptions)
    }

    func testAvatarScaleAndTransparency() throws {
        let peer = self.widgetPeer(EnginePeer(self.group(4001)))
        let size = CGSize(width: 50, height: 50)
        for id in [Int64(1), peer.id] {
            let image = avatarImage(accountPeerId: id, peer: peer, size: size, style: .round)
            let bitmap = try XCTUnwrap(image.cgImage)
            XCTAssertEqual(image.scale, UIGraphicsImageRendererFormat.preferred().scale)
            XCTAssertEqual(image.size, size)
            XCTAssertEqual(image.imageOrientation, .up)
            XCTAssertEqual(bitmap.bitsPerComponent, 8)
            let context = try XCTUnwrap(CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 200, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(bitmap, in: CGRect(origin: .zero, size: size))
            let data = try XCTUnwrap(context.data)
            XCTAssertEqual(data.load(fromByteOffset: 3, as: UInt8.self), 0)
            XCTAssertEqual(data.load(fromByteOffset: (25 * 50 + 25) * 4 + 3, as: UInt8.self), 255)
        }
    }

    func testSavedMessagesMaskIsUpright() throws {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 2
        let icon = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20), format: format).image { renderer in
            UIColor.black.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        }
        let size = CGSize(width: 60, height: 60)
        let image = try XCTUnwrap(ExtensionAvatarRenderer.savedMessages(size: size, icon: icon)?.cgImage)
        let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 60, bitsPerComponent: 8, bytesPerRow: 240, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let data = try XCTUnwrap(context.data)
        XCTAssertGreaterThan(data.load(fromByteOffset: (25 * 60 + 30) * 4, as: UInt8.self), 240)
        XCTAssertLessThan(data.load(fromByteOffset: (35 * 60 + 30) * 4, as: UInt8.self), 180)
    }

    func testEmptyAvatarDoesNotAllocateABitmap() {
        XCTAssertNil(avatarImage(accountPeerId: nil, peer: nil, size: .zero, style: .round).cgImage)
    }

    func testThePlaceholderHasTheAppsColor() {
        let peers: [EnginePeer] = [
            EnginePeer(self.group(4001)),
            EnginePeer(self.group(12)),
            EnginePeer(self.channel(10, isGroup: true, nameColor: PeerNameColor(rawValue: 4))),
            EnginePeer(self.channel(1_987_654_321, isGroup: true, nameColor: PeerNameColor(rawValue: 0))),
            EnginePeer(self.channel(1_234_567_895, isGroup: false, nameColor: PeerNameColor(rawValue: 9))),
            EnginePeer(self.channel(1_234_567_896, isGroup: true, nameColor: nil)),
        ]
        for peer in peers {
            let expected = avatarPlaceholderGradientIndex(peer: peer, availableReplyColors: self.noColorOptions)
            let image = avatarImage(accountPeerId: 1, peer: self.widgetPeer(peer), size: CGSize(width: 50.0, height: 50.0), style: .round)
            XCTAssertEqual(renderedAvatarPlaceholderGradientIndex(image), expected, "\(peer.id)")
        }
    }

    /// A peer without a gradient (a peer the app draws gray) is drawn gray.
    func testAPeerWithoutAGradientIsGray() {
        var widgetPeer = self.widgetPeer(EnginePeer(self.group(4001)))
        widgetPeer.placeholderGradientIndex = nil
        let image = avatarImage(accountPeerId: 1, peer: widgetPeer, size: CGSize(width: 50.0, height: 50.0), style: .round)
        XCTAssertNil(renderedAvatarPlaceholderGradientIndex(image))
    }
}
