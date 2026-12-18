#if canImport(UIKit)
import Foundation
import UIKit
import CoreText

/// Avatar rendering for WidgetKit and the Siri chat picker. The picker caches its
/// initials at 2x on whole points. WidgetKit aligns initials to the output pixels.
public enum ExtensionAvatarRenderer {
    public enum InitialsStyle {
        case widget
        case picker
    }

    private static let gradientSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    private static func render(size: CGSize, scale: CGFloat? = nil, forum: Bool = false, draw: (CGContext, CGFloat) -> Void) -> UIImage? {
        let format = UIGraphicsImageRendererFormat.preferred()
        if let scale {
            format.scale = scale
        }
        let width = ceil(size.width * format.scale)
        let height = ceil(size.height * format.scale)
        guard width > 0, height > 0, width * height < CGFloat(Int.max / 4) else {
            return nil
        }
        format.opaque = false
        format.preferredRange = .standard
        let bounds = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            if forum {
                context.addPath(UIBezierPath(roundedRect: bounds, cornerRadius: size.width * 0.25).cgPath)
            } else {
                context.addEllipse(in: bounds)
            }
            context.clip()
            draw(context, format.scale)
        }
    }

    public static func photo(size: CGSize, source: UIImage, forum: Bool) -> UIImage? {
        return self.render(size: size, forum: forum) { _, _ in
            source.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private static func gradientImage(size: CGSize, scale: CGFloat? = nil, gradientIndex: Int?, draw: (CGContext, CGFloat) -> Void) -> UIImage? {
        let colors = avatarPlaceholderColors(gradientIndex: gradientIndex).reversed().map(\.cgColor)
        guard let gradient = CGGradient(colorsSpace: self.gradientSpace, colors: colors as CFArray, locations: [0.0, 1.0]) else {
            return nil
        }
        return self.render(size: size, scale: scale) { context, outputScale in
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            draw(context, outputScale)
        }
    }

    public static func initials(size: CGSize, letters: [String], gradientIndex: Int?, style: InitialsStyle) -> UIImage? {
        return self.gradientImage(size: size, scale: style == .picker ? 2.0 : nil, gradientIndex: gradientIndex) { context, outputScale in
            let text = letters.prefix(2).joined()
            let attributed = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.white])
            let line = CTLineCreateWithAttributedString(attributed)
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let grid = style == .picker ? 1.0 : outputScale
            let x = floor(((size.width - bounds.width) * 0.5 - bounds.minX) * grid) / grid + (text == "B" ? 1.0 : 0.0)
            let y = floor(((size.height - bounds.height) * 0.5 - bounds.minY) * grid) / grid
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: x, y: y)
            CTLineDraw(line, context)
        }
    }

    public static func savedMessages(size: CGSize, icon: UIImage?) -> UIImage? {
        return self.gradientImage(size: size, gradientIndex: 5) { context, _ in
            guard let icon else {
                return
            }
            let factor = size.width / 60.0
            context.translateBy(x: size.width * 0.5, y: size.height * 0.5)
            context.scaleBy(x: factor, y: -factor)
            context.translateBy(x: -size.width * 0.5, y: -size.height * 0.5)
            let origin = CGPoint(x: floor((size.width - icon.size.width) * 0.5), y: floor((size.height - icon.size.height) * 0.5))
            if let mask = icon.cgImage {
                let rect = CGRect(origin: origin, size: icon.size)
                context.clip(to: rect, mask: mask)
                context.setFillColor(UIColor.white.cgColor)
                context.fill(rect)
            }
        }
    }
}
#endif
