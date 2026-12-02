//
//  ReadingWritingSwitchTests.swift
//  SwashiOSTests
//
//  The switch from reading to writing doesn't move the text (docs/READING_AND_WRITING_PLAN.md,
//  section 3 "What can still move at the switch", PR 6). Scrolled to the middle of a long document
//  with Focus and Typewriter on, a tap enters writing; Typewriter's half-screen inset is matched by
//  the scroll offset in the same pass, the caret isn't centred on entry, Focus dimming fades in,
//  and centring starts with the first edit. The Mac's counterpart is in Tests/EditorAudit's
//  InteractionRunner (`reading-writing-switch-*`).
//

import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class ReadingWritingSwitchTests: XCTestCase {
    private var harness: EditorHarness?

    override func tearDown() async throws {
        await MainActor.run {
            _ = harness?.textView.resignFirstResponder()
            harness?.tearDown()
            harness = nil
        }
    }

    private static let longDocument = (1...120).map { "Paragraph \($0) of a long document, with enough words in it to wrap onto a second line on a phone." }
        .joined(separator: "\n\n")

    /// What the document screen hands the editor in each state with Focus (by paragraph) and
    /// Typewriter chosen: `IOSDocumentFeatures.writingOptions(activity:)`.
    private static func options(_ activity: DocumentActivity) -> WritingOptions {
        WritingOptions(activity: activity, focus: .paragraph, typewriter: true, readableColumn: false)
    }

    /// A long document being read, scrolled to the middle, with the reading options in place.
    private func readingInTheMiddle() throws -> (EditorHarness, DocumentActivityModel) {
        let made = try EditorHarness(Self.longDocument)
        harness = made
        let model = DocumentActivityModel(startingIn: .reading)
        made.controller.activity = model
        made.setWritingOptions(Self.options(.reading))
        made.pump()
        let textView = made.textView
        // Full layout first, or UIKit puts back the first offset set on a freshly hosted editor (GOTCHAS #132)
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        textView.layoutIfNeeded()
        textView.contentOffset = CGPoint(x: 0, y: 3000)
        made.pump()
        XCTAssertGreaterThan(textView.contentOffset.y, 2000, "the fixture didn't scroll")
        XCTAssertFalse(textView.isEditable)
        return (made, model)
    }

    /// The lines on screen: each line's first character and its frame in the visible area.
    private func visibleLines(in textView: UITextView) -> [Int: CGRect] {
        let layoutManager = textView.layoutManager
        let inset = textView.textContainerInset
        let visible = CGRect(origin: textView.contentOffset, size: textView.bounds.size)
            .offsetBy(dx: -inset.left, dy: -inset.top)
        var lines: [Int: CGRect] = [:]
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: textView.textContainer)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, lineGlyphs, _ in
            let onScreen = rect.offsetBy(dx: inset.left - textView.contentOffset.x, dy: inset.top - textView.contentOffset.y)
            guard onScreen.maxY > 0, onScreen.minY < textView.bounds.height else { return }
            lines[layoutManager.characterIndexForGlyph(at: lineGlyphs.location)] = onScreen
        }
        return lines
    }

    /// The text at the top of the view: the content offset less the top inset, which moves with the
    /// text when typewriter adds its half screen.
    private func textOffset(_ textView: UITextView) -> CGFloat {
        textView.contentOffset.y - textView.textContainerInset.top
    }

    /// Enters writing with a tap a third of the way down the view, then gives the document screen
    /// its writing options, as SwiftUI does on its next update.
    private func tapToWrite(_ harness: EditorHarness, model: DocumentActivityModel, atFraction fraction: CGFloat = 1.0 / 3) {
        let textView = harness.textView
        let visible = textView.bounds.inset(by: textView.adjustedContentInset)
        textView.handleReadingTap(at: CGPoint(x: visible.midX, y: visible.minY + visible.height * fraction))
        harness.pump()
        harness.setWritingOptions(Self.options(model.activity))
        harness.pump(0.4)
    }

    func testTapToWriteKeepsTheTextWhereItIs() throws {
        let (harness, model) = try readingInTheMiddle()
        let textView = harness.textView
        let before = visibleLines(in: textView)
        let offsetBefore = textOffset(textView)
        let insetBefore = textView.textContainerInset.top

        tapToWrite(harness, model: model)

        XCTAssertTrue(model.isWriting, "the tap didn't enter writing")
        XCTAssertGreaterThan(textView.textContainerInset.top, insetBefore + 100, "typewriter's inset didn't turn on")
        XCTAssertEqual(textOffset(textView), offsetBefore, accuracy: 0.5, "the text moved when writing started")
        let after = visibleLines(in: textView)
        XCTAssertFalse(before.isEmpty)
        for (character, frame) in before {
            guard let moved = after[character] else {
                XCTFail("the line at character \(character) left the screen")
                continue
            }
            XCTAssertEqual(moved.minY, frame.minY, accuracy: 0.5, "the line at character \(character) moved")
            XCTAssertEqual(moved.minX, frame.minX, accuracy: 0.5, "the line at character \(character) moved sideways")
            XCTAssertEqual(moved.height, frame.height, accuracy: 0.5, "the line at character \(character) changed height")
        }
        let layoutManager = try XCTUnwrap(textView.layoutManager as? StyledLayoutManager)
        XCTAssertNotNil(layoutManager.focusedCharacterRange, "Focus dimming didn't turn on")
        XCTAssertTrue(harness.coordinator.isCaretCentringHeld, "the caret was centred on entering writing")
    }

    func testCentringStartsWithTheFirstEditAfterEntering() throws {
        let (harness, model) = try readingInTheMiddle()
        let textView = harness.textView
        tapToWrite(harness, model: model)
        XCTAssertTrue(model.isWriting)

        harness.type("x")
        harness.pump(0.5)
        XCTAssertFalse(harness.coordinator.isCaretCentringHeld)
        let layoutManager = textView.layoutManager
        let glyph = layoutManager.glyphIndexForCharacter(at: max(0, textView.selectedRange.location - 1))
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let insets = textView.adjustedContentInset
        let caretMid = line.midY + textView.textContainerInset.top - textView.contentOffset.y - insets.top
        let visibleHeight = textView.bounds.height - insets.top - insets.bottom
        XCTAssertEqual(caretMid, visibleHeight / 2, accuracy: line.height, "typing after entering didn't centre the caret")
    }

    /// The keyboard coming up after the tap: SwiftUI shrinks the editor, so typewriter's
    /// half-screen inset shrinks with it. The offset follows, so the text stays where it was read
    /// (the 182 pt jump on a closed iPhone Duo).
    private func shrinkLikeTheKeyboard(_ harness: EditorHarness, to height: CGFloat) {
        harness.window.frame.size.height = height
        harness.window.layoutIfNeeded()
        harness.pump(0.4)
    }

    func testTheKeyboardShrinkingTheEditorAfterEnteringDoesNotMoveTheText() throws {
        let (harness, model) = try readingInTheMiddle()
        let textView = harness.textView
        tapToWrite(harness, model: model)
        XCTAssertTrue(model.isWriting)
        let insetBefore = textView.textContainerInset.top
        let before = visibleLines(in: textView)

        shrinkLikeTheKeyboard(harness, to: 520)

        XCTAssertLessThan(textView.textContainerInset.top, insetBefore - 100, "typewriter's inset didn't follow the height")
        let after = visibleLines(in: textView)
        var compared = 0
        for (character, frame) in before where frame.maxY < textView.bounds.height {
            guard let moved = after[character] else { continue }
            XCTAssertEqual(moved.minY, frame.minY, accuracy: 0.5, "the line at character \(character) moved")
            compared += 1
        }
        XCTAssertGreaterThan(compared, 5, "too few lines stayed on screen to compare")
        XCTAssertTrue(harness.coordinator.isCaretCentringHeld, "the caret was centred as the keyboard came up")
    }

    func testTheKeyboardCoveringTheCaretScrollsJustEnoughToShowIt() throws {
        let (harness, model) = try readingInTheMiddle()
        let textView = harness.textView
        tapToWrite(harness, model: model, atFraction: 0.75)
        XCTAssertTrue(model.isWriting)
        let caret = textView.selectedRange.location

        shrinkLikeTheKeyboard(harness, to: 420)

        let layoutManager = textView.layoutManager
        let line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: caret), effectiveRange: nil)
        let insets = textView.adjustedContentInset
        let lineBottom = line.maxY + textView.textContainerInset.top - textView.contentOffset.y
        let visibleBottom = textView.bounds.height - insets.bottom
        XCTAssertLessThanOrEqual(lineBottom, visibleBottom + 0.5, "the caret's line is still covered")
        XCTAssertGreaterThan(lineBottom, visibleBottom - line.height - 1, "the caret was scrolled further than needed to show it")
    }

    /// Typewriter off: the insets don't change, so there is nothing to make up for.
    func testTapToWriteWithoutTypewriterDoesNotMoveTheText() throws {
        let made = try EditorHarness(Self.longDocument)
        harness = made
        let model = DocumentActivityModel(startingIn: .reading)
        made.controller.activity = model
        made.pump()
        let textView = made.textView
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        textView.layoutIfNeeded()
        textView.contentOffset = CGPoint(x: 0, y: 3000)
        made.pump()
        let offset = textView.contentOffset.y
        let visible = textView.bounds.inset(by: textView.adjustedContentInset)
        textView.handleReadingTap(at: CGPoint(x: visible.midX, y: visible.minY + visible.height / 3))
        made.pump()
        made.setWritingOptions(WritingOptions(activity: model.activity, focus: .paragraph, typewriter: false, readableColumn: false))
        made.pump(0.4)
        XCTAssertTrue(model.isWriting)
        XCTAssertEqual(textView.contentOffset.y, offset, accuracy: 0.5)
    }
}
