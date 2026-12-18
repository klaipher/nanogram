import Foundation
import UIKit
import Metal
import SwiftSignalKit
import TelegramCore
import AccountContext
import MetalEngine
import EmojiTextAttachmentView

/// The gift's symbol for its drop's stars (slice 8a, F §6.5): the `.pattern` file's first frame, as an alpha atlas of 64,
/// 32 and 16 px levels in a row, 2 px apart (118 × 64, the shaders' `liquid::stars`). Recent textures are shared by file.
final class ProfileGiftSymbolAtlas {
    private static let cache = ProfileGiftSymbolCache<MTLTexture>()

    static func texture(context: AccountContext, file: TelegramMediaFile, completion: @escaping (MTLTexture?) -> Void) {
        self.cache.get(id: file.fileId.id, load: { resolve in
            let fetch = animationCacheFetchFile(context: context, userLocation: .other, userContentType: .sticker, resource: .media(media: .standalone(media: file), resource: file.resource), type: AnimationCacheAnimationType(file: file), keyframeOnly: true, customColor: nil)
            return context.animationRenderer.loadFirstFrameAsImage(cache: context.animationCache, itemId: file.resource.id.stringRepresentation, size: CGSize(width: 64.0, height: 64.0), fetch: fetch, completion: { image, isFinal in
                Queue.mainQueue().async {
                    resolve(image.flatMap { ProfileGiftSymbolAtlas.makeAtlas($0) }, isFinal)
                }
            })
        }, completion: completion)
    }

    private static func makeAtlas(_ image: CGImage) -> MTLTexture? {
        let width = 118
        let height = 64
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.interpolationQuality = .high
            // The levels sit at the top of the atlas: in the bitmap's flipped space, at height − level.
            for (x, level) in [(0, 64), (66, 32), (100, 16)] {
                context.draw(image, in: CGRect(x: x, y: height - level, width: level, height: level))
            }
            return true
        }
        guard drawn else {
            return nil
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = MetalEngine.shared.device.makeTexture(descriptor: descriptor) else {
            return nil
        }
        bytes.withUnsafeBytes { buffer in
            if let base = buffer.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: bytesPerRow)
            }
        }
        return texture
    }
}
