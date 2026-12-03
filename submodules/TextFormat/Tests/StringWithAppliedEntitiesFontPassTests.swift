import XCTest
import UIKit
import Display
import TelegramCore
@testable import TextFormat

// `stringWithAppliedEntities` decides every character's font from the union of the font entities over it (bold, italic,
// code, quote, button). The font pass runs once, after all entities are read; it used to run at the end of every entity
// (O(entities x length)), where only the last run counted. These tests pin the final fonts: each character's font must be
// the one its combined attributes give, whatever the entity order, and a mention's own font is the span font.
final class StringWithAppliedEntitiesFontPassTests: XCTestCase {
    private let baseFont = Font.regular(17.0)
    private let linkFont = Font.medium(17.0)
    private let boldFont = Font.bold(17.0)
    private let italicFont = Font.italic(17.0)
    private let boldItalicFont = Font.semiboldItalic(17.0)
    private let fixedFont = Font.monospace(17.0)

    private func apply(_ text: String, _ entities: [MessageTextEntity]) -> NSAttributedString {
        return stringWithAppliedEntities(text, entities: entities, baseColor: .black, linkColor: .blue, codeBlockTitleColor: .red, codeBlockAccentColor: .red, codeBlockBackgroundColor: .gray, baseFont: self.baseFont, linkFont: self.linkFont, boldFont: self.boldFont, italicFont: self.italicFont, boldItalicFont: self.boldItalicFont, fixedFont: self.fixedFont, blockQuoteFont: Font.regular(16.0), message: nil, adjustQuoteFontSize: true)
    }

    // The font the pass gives a set of attributes, written out from the rules (no block fonts).
    private func expectedFont(_ attributes: ChatTextFontAttributes) -> UIFont {
        var attributes = attributes
        let isQuote = attributes.contains(.blockQuote)
        attributes.remove(.blockQuote)
        var font: UIFont
        if attributes == [.bold, .italic] {
            font = self.boldItalicFont
        } else if attributes == [.bold] {
            font = self.boldFont
        } else if attributes == [.italic] {
            font = self.italicFont
        } else if attributes == [.monospace] {
            font = self.fixedFont
        } else if attributes == [.smaller] {
            font = self.baseFont.withSize(floor(self.baseFont.pointSize * 0.9))
        } else {
            font = self.baseFont
        }
        if isQuote {
            font = font.withSize(round(font.pointSize * 0.8235294117647058))
        }
        return font
    }

    private func fontAttributes(of type: MessageTextEntityType) -> ChatTextFontAttributes {
        switch type {
        case .Bold:
            return .bold
        case .Italic:
            return .italic
        case .Code:
            return .monospace
        case .Pre:
            return [.monospace, .blockQuote]
        case .BlockQuote:
            return .blockQuote
        default:
            return []
        }
    }

    private func assertFonts(_ text: String, _ entities: [MessageTextEntity], file: StaticString = #filePath, line: UInt = #line) {
        let string = self.apply(text, entities)
        let length = (text as NSString).length
        XCTAssertEqual(string.length, length, file: file, line: line)
        var masks = [ChatTextFontAttributes](repeating: [], count: length)
        for entity in entities {
            let attributes = self.fontAttributes(of: entity.type)
            let lower = max(0, entity.range.lowerBound)
            let upper = min(length, entity.range.upperBound)
            if lower < upper {
                for i in lower ..< upper {
                    masks[i].formUnion(attributes)
                }
            }
        }
        for i in 0 ..< length {
            guard let font = string.attribute(.font, at: i, effectiveRange: nil) as? UIFont else {
                XCTFail("no font at \(i)", file: file, line: line)
                continue
            }
            let expected = self.expectedFont(masks[i])
            XCTAssertEqual(font.fontName, expected.fontName, "font at \(i)", file: file, line: line)
            XCTAssertEqual(font.pointSize, expected.pointSize, "size at \(i)", file: file, line: line)
        }
    }

    func testOverlappingEntitiesCombinePerCharacter() {
        let text = String(repeating: "abcdefghij", count: 4)
        self.assertFonts(text, [
            MessageTextEntity(range: 0 ..< 10, type: .Bold),
            MessageTextEntity(range: 5 ..< 15, type: .Italic),
            MessageTextEntity(range: 12 ..< 20, type: .Code),
            MessageTextEntity(range: 18 ..< 30, type: .BlockQuote(isCollapsed: false)),
            MessageTextEntity(range: 22 ..< 26, type: .Bold),
            MessageTextEntity(range: 25 ..< 28, type: .Mention),
            MessageTextEntity(range: 30 ..< 35, type: .Url)
        ])
    }

    func testEntityOrderDoesNotChangeTheFonts() {
        let text = String(repeating: "0123456789", count: 3)
        let entities = [
            MessageTextEntity(range: 2 ..< 12, type: .Italic),
            MessageTextEntity(range: 0 ..< 8, type: .Bold),
            MessageTextEntity(range: 20 ..< 30, type: .Pre(language: nil)),
            MessageTextEntity(range: 6 ..< 22, type: .BlockQuote(isCollapsed: true))
        ]
        self.assertFonts(text, entities)
        self.assertFonts(text, entities.reversed())
    }

    // A mention's `linkFont` is written before the font pass, which gives every character its span font; so the mention
    // reads as the text around it (the bubble passes the body font as `linkFont` anyway).
    func testAMentionEndsWithItsSpanFont() {
        let string = self.apply("hi @someone there", [MessageTextEntity(range: 3 ..< 11, type: .Mention)])
        let font = string.attribute(.font, at: 5, effectiveRange: nil) as? UIFont
        XCTAssertEqual(font?.fontName, self.baseFont.fontName)
        let boldString = self.apply("hi @someone there", [MessageTextEntity(range: 0 ..< 17, type: .Bold), MessageTextEntity(range: 3 ..< 11, type: .Mention)])
        let boldFont = boldString.attribute(.font, at: 5, effectiveRange: nil) as? UIFont
        XCTAssertEqual(boldFont?.fontName, self.boldFont.fontName)
    }

    // Entities after the last font entity, one that leaves the loop early (a range past the end) and one that sets no font
    // (a TON address), do not change any font.
    func testEntitiesThatLeaveEarlyKeepTheFonts() {
        let text = "bold then plain"
        self.assertFonts(text, [
            MessageTextEntity(range: 0 ..< 4, type: .Bold),
            MessageTextEntity(range: 40 ..< 44, type: .Italic),
            MessageTextEntity(range: 5 ..< 9, type: .TonAddress)
        ])
    }

    // No entity reaches the font pass: the base font stays everywhere.
    func testNoUsableEntityLeavesTheBaseFont() {
        let text = "short"
        self.assertFonts(text, [MessageTextEntity(range: 10 ..< 14, type: .Bold)])
        self.assertFonts(text, [])
    }

    // A deterministic spread of entity sets; every character must get the font of its combined attributes.
    func testGeneratedEntitySets() {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(truncatingIfNeeded: (seed >> 33) % UInt64(truncatingIfNeeded: bound))
        }
        let types: [MessageTextEntityType] = [.Bold, .Italic, .Code, .Pre(language: nil), .BlockQuote(isCollapsed: false), .Mention, .Url, .Strikethrough, .Underline]
        let text = String(repeating: "The quick brown fox. ", count: 6)
        let length = (text as NSString).length
        for _ in 0 ..< 60 {
            var entities: [MessageTextEntity] = []
            for _ in 0 ..< (1 + next(12)) {
                let start = next(length)
                let end = min(length, start + 1 + next(30))
                entities.append(MessageTextEntity(range: start ..< end, type: types[next(types.count)]))
            }
            self.assertFonts(text, entities)
        }
    }
}
