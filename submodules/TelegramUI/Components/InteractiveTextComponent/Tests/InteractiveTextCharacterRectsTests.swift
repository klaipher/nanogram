import XCTest
import UIKit
import Display
@testable import InteractiveTextComponent

/// Per-character rects are made only when asked for (the text bubble asks only while a streaming draft is revealed), and
/// a cached layout made without them is not handed to a caller that needs them.
final class InteractiveTextCharacterRectsTests: XCTestCase {
    private let string = NSAttributedString(string: (0 ..< 6).map { "Line \($0) of a message long enough to wrap in the bubble." }.joined(separator: "\n"), attributes: [.font: UIFont.systemFont(ofSize: 17.0), .foregroundColor: UIColor.black])

    private func layout(_ node: InteractiveTextNode, characterRects: Bool) -> InteractiveTextNodeLayout {
        let (layout, apply) = InteractiveTextNode.asyncLayout(node)(InteractiveTextNodeLayoutArguments(
            attributedString: self.string,
            maximumNumberOfLines: 0,
            truncationType: .end,
            constrainedSize: CGSize(width: 260.0, height: 10000.0),
            computeCharacterRects: characterRects
        ))
        let _ = apply(InteractiveTextNode.ApplyArguments(
            animation: .None,
            spoilerTextColor: .black,
            spoilerEffectColor: .black,
            areContentAnimationsEnabled: false,
            spoilerExpandRect: nil
        ))
        return layout
    }

    func testRectsAreMadeOnlyWhenAskedFor() {
        let without = self.layout(InteractiveTextNode(), characterRects: false)
        XCTAssertGreaterThan(without.numberOfLines, 1)
        XCTAssertFalse(without.hasCharacterRects)

        let with = self.layout(InteractiveTextNode(), characterRects: true)
        XCTAssertTrue(with.hasCharacterRects)
        XCTAssertEqual(with.size, without.size, "the rects changed the layout")
    }

    func testALayoutWithoutRectsIsNotReusedForAReveal() {
        let node = InteractiveTextNode()
        let first = self.layout(node, characterRects: false)
        let second = self.layout(node, characterRects: true)
        XCTAssertFalse(first === second)
        XCTAssertTrue(second.hasCharacterRects)
    }

    func testALayoutWithRectsIsReusedWhenNoneAreNeeded() {
        let node = InteractiveTextNode()
        let first = self.layout(node, characterRects: true)
        let second = self.layout(node, characterRects: false)
        XCTAssertTrue(first === second)
    }

    func testAnUnchangedLayoutWithoutRectsIsStillReused() {
        let node = InteractiveTextNode()
        let first = self.layout(node, characterRects: false)
        let second = self.layout(node, characterRects: false)
        XCTAssertTrue(first === second)
    }
}
