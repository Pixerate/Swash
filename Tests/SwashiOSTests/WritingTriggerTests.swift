//
//  WritingTriggerTests.swift
//  SwashiOSTests
//
//  What moves a document from reading to writing on iOS (docs/READING_AND_WRITING_PLAN.md,
//  section 1.2 and PR 5): a tap, a hardware key that edits, paste, a format or insert command, a
//  task checkbox, a table cell and Replace. Each enters writing and then does what it would have
//  done anyway; selecting, arrows and Find don't; a document that can't be written ignores them.
//

import SwiftUI
import UIKit
import XCTest
import PixerateMarkdown
@testable import Swash

@MainActor
final class WritingTriggerTests: XCTestCase {
    private var harness: EditorHarness?

    override func tearDown() async throws {
        await MainActor.run {
            harness?.textView.resignFirstResponder()
            harness?.tearDown()
            harness = nil
        }
    }

    private static let longDocument = (1...80).map { "Paragraph \($0) has enough words in it to wrap onto a second line on a phone." }
        .joined(separator: "\n\n")

    /// The editor with a document being read (or one that can't be written).
    private func reading(_ markdown: String = longDocument, canWrite: Bool = true) throws -> (EditorHarness, DocumentActivityModel) {
        let made = try EditorHarness(markdown)
        harness = made
        let model = DocumentActivityModel(canWrite: canWrite, startingIn: .reading)
        made.controller.activity = model
        made.pump()
        XCTAssertFalse(made.textView.isEditable)
        return (made, model)
    }

    /// Scrolls the hosted editor well into a long document (after full layout, GOTCHAS #132).
    private func scrollToMiddle(_ harness: EditorHarness) -> CGPoint {
        let textView = harness.textView
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        textView.layoutIfNeeded()
        textView.contentOffset = CGPoint(x: 0, y: 1500)
        harness.pump()
        XCTAssertGreaterThan(textView.contentOffset.y, 1000, "the fixture didn't scroll")
        return textView.contentOffset
    }

    /// The view point of the insertion point before storage `offset`.
    private func point(atStorage offset: Int, in textView: UITextView) throws -> CGPoint {
        let position = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: offset))
        let caret = textView.caretRect(for: position)
        return CGPoint(x: caret.midX + 1, y: caret.midY)
    }

    // MARK: Tap

    func testTapEntersWritingWithTheCaretAtTheTap() throws {
        let (harness, model) = try reading("First paragraph to read.\n\nSecond paragraph, tapped in the middle.")
        let textView = harness.textView
        let target = (harness.storage.string as NSString).range(of: "tapped").location
        textView.handleReadingTap(at: try point(atStorage: target, in: textView))

        XCTAssertTrue(model.isWriting, "a tap didn't enter writing")
        XCTAssertTrue(textView.isEditable)
        XCTAssertTrue(textView.isFirstResponder, "the keyboard didn't come up with the caret")
        XCTAssertEqual(textView.selectedRange.length, 0)
        XCTAssertEqual(textView.selectedRange.location, target, accuracy: 1, "the caret isn't at the tap")
    }

    func testTapDoesNotScroll() throws {
        let (harness, model) = try reading()
        let offset = scrollToMiddle(harness)
        let textView = harness.textView
        let visible = textView.bounds.inset(by: textView.adjustedContentInset)
        textView.handleReadingTap(at: CGPoint(x: visible.midX, y: visible.midY))
        harness.pump()
        XCTAssertTrue(model.isWriting)
        XCTAssertEqual(textView.contentOffset.y, offset.y, accuracy: 0.5, "tapping to write scrolled the text")
    }

    /// Long press and the selection handles select, and the document stays in reading. Only a
    /// single tap places a caret, and it waits for a double tap (which selects a word) to fail.
    func testSelectingStaysInReading() throws {
        let (harness, model) = try reading("Some words to select while reading.")
        harness.select(raw: NSRange(location: 5, length: 5))
        harness.pump()
        XCTAssertFalse(model.isWriting, "selecting entered writing")
        XCTAssertFalse(harness.textView.isEditable)

        let tap = try XCTUnwrap(harness.textView.readingTapRecognizer)
        XCTAssertEqual(tap.numberOfTapsRequired, 1)
        XCTAssertEqual(tap.numberOfTouchesRequired, 1)
        XCTAssertFalse(tap.cancelsTouchesInView, "the reading tap would stop link taps and selection")
    }

    func testTapOnACheckboxIsLeftToTheCheckbox() throws {
        let (harness, _) = try reading("- [ ] buy milk")
        let textView = harness.textView
        let marker = try XCTUnwrap(taskMarkers(in: harness).first)
        let layoutManager = textView.layoutManager
        let contentGlyph = layoutManager.glyphIndexForCharacter(at: NSMaxRange(marker))
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: contentGlyph, effectiveRange: nil)
        let contentX = lineRect.minX + layoutManager.location(forGlyphAt: contentGlyph).x
        let inset = textView.textContainerInset
        XCTAssertFalse(textView.readingTapShouldBegin(at: CGPoint(x: contentX - 12 + inset.left, y: lineRect.midY + inset.top)))
        XCTAssertTrue(textView.readingTapShouldBegin(at: CGPoint(x: contentX + 40 + inset.left, y: lineRect.midY + inset.top)))
    }

    // MARK: Hardware keys

    func testKeysThatEditEnterWritingAndOthersDont() {
        typealias View = MarkdownEditingTextView
        XCTAssertEqual(View.readingKeyEdit(characters: "a", modifiers: [], keyCode: .keyboardA), .insert("a"))
        XCTAssertEqual(View.readingKeyEdit(characters: "A", modifiers: .shift, keyCode: .keyboardA), .insert("A"))
        XCTAssertEqual(View.readingKeyEdit(characters: "é", modifiers: .alternate, keyCode: .keyboardE), .insert("é"))
        XCTAssertEqual(View.readingKeyEdit(characters: "\r", modifiers: [], keyCode: .keyboardReturnOrEnter), .insert("\n"))
        XCTAssertEqual(View.readingKeyEdit(characters: "\t", modifiers: [], keyCode: .keyboardTab), .insert("\t"))
        XCTAssertEqual(View.readingKeyEdit(characters: "\u{8}", modifiers: [], keyCode: .keyboardDeleteOrBackspace), .deleteBackward)
        XCTAssertEqual(View.readingKeyEdit(characters: "\u{7F}", modifiers: [], keyCode: .keyboardDeleteForward), .deleteForward)

        XCTAssertNil(View.readingKeyEdit(characters: UIKeyCommand.inputDownArrow, modifiers: [], keyCode: .keyboardDownArrow))
        XCTAssertNil(View.readingKeyEdit(characters: UIKeyCommand.inputPageDown, modifiers: [], keyCode: .keyboardPageDown))
        XCTAssertNil(View.readingKeyEdit(characters: UIKeyCommand.inputEscape, modifiers: [], keyCode: .keyboardEscape))
        XCTAssertNil(View.readingKeyEdit(characters: "c", modifiers: .command, keyCode: .keyboardC), "⌘C entered writing")
        XCTAssertNil(View.readingKeyEdit(characters: "a", modifiers: .control, keyCode: .keyboardA))
        XCTAssertNil(View.readingKeyEdit(characters: "", modifiers: [], keyCode: .keyboardF5))
    }

    /// A key typed after only scrolling goes in at the start of the first fully visible line, so
    /// nothing scrolls.
    func testHardwareKeyInsertsAtTheFirstVisibleLineWithoutScrolling() throws {
        let (harness, model) = try reading()
        let offset = scrollToMiddle(harness)
        let textView = harness.textView
        XCTAssertTrue(textView.becomeFirstResponder(), "a read-only editor can be first responder (GOTCHAS #132)")
        let line = textView.firstFullyVisibleCharacter()
        XCTAssertGreaterThan(line, 0)

        XCTAssertTrue(textView.performReadingKeyEdit(.insert("X")))
        harness.pumpUntilStyled()
        XCTAssertTrue(model.isWriting, "typing didn't enter writing")
        XCTAssertEqual((harness.text as NSString).substring(with: NSRange(location: line, length: 1)), "X", "the key wasn't inserted at the first visible line")
        XCTAssertEqual(textView.contentOffset.y, offset.y, accuracy: 0.5, "typing to write scrolled the text")
        let caretRect = textView.caretRect(for: try XCTUnwrap(textView.selectedTextRange?.end))
        XCTAssertTrue(textView.bounds.inset(by: textView.adjustedContentInset).contains(caretRect.origin), "the caret is out of view")
    }

    func testTypingOverASelectionMadeWhileReadingReplacesIt() throws {
        let (harness, model) = try reading("Some words to replace.")
        harness.select(raw: NSRange(location: 5, length: 5))
        XCTAssertTrue(harness.textView.performReadingKeyEdit(.insert("text")))
        harness.pumpUntilStyled()
        XCTAssertTrue(model.isWriting)
        XCTAssertEqual(harness.text, "Some text to replace.")
    }

    // MARK: Paste

    func testPasteInReadingPastes() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }
        general.string = "pasted"

        // Over a selection made while reading (the edit menu shows over one)
        let (harness, model) = try reading("Start: end")
        let textView = harness.textView
        XCTAssertTrue(textView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil),
                      "Paste isn't offered while reading")
        harness.select(raw: NSRange(location: 7, length: 3))
        textView.paste(nil)
        harness.pump()
        XCTAssertTrue(model.isWriting, "pasting didn't enter writing")
        XCTAssertTrue(textView.isFirstResponder)
        XCTAssertEqual(harness.text, "Start: pasted")
    }

    func testPasteIsNotOfferedWithNothingToPaste() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }
        general.items = []
        let (harness, _) = try reading("Text")
        XCTAssertFalse(harness.textView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
    }

    // MARK: Commands

    func testFormatCommandKeepsTheSelection() throws {
        let (harness, model) = try reading("Some words to format.")
        harness.select(raw: NSRange(location: 5, length: 5))
        XCTAssertTrue(harness.controller.enterWriting(.command, focus: true))
        XCTAssertTrue(model.isWriting)
        XCTAssertTrue(harness.textView.isFirstResponder, "the command didn't focus the editor")
        XCTAssertEqual(harness.rawSelection, NSRange(location: 5, length: 5), "entering writing lost the selection")

        harness.controller.onFormatCommand?(.bold)
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "Some **words** to format.")
    }

    func testCommandWithNoSelectionPutsTheCaretOnTheFirstVisibleLine() throws {
        let (harness, model) = try reading()
        let offset = scrollToMiddle(harness)
        let line = harness.textView.firstFullyVisibleCharacter()
        XCTAssertTrue(harness.controller.enterWriting(.command, focus: true))
        harness.pump()
        XCTAssertTrue(model.isWriting)
        XCTAssertEqual(harness.textView.selectedRange, NSRange(location: line, length: 0))
        XCTAssertEqual(harness.textView.contentOffset.y, offset.y, accuracy: 0.5, "the command scrolled the text")
    }

    // MARK: Checkbox, table cell, Replace

    private func taskMarkers(in harness: EditorHarness) -> [NSRange] {
        var result: [NSRange] = []
        harness.storage.enumerateAttribute(.listMarker, in: NSRange(location: 0, length: harness.storage.length)) { value, range, _ in
            if let info = value as? ListMarkerInfo, info.isTask { result.append(range) }
        }
        return result
    }

    func testTickingACheckboxEntersWritingWithoutTheKeyboard() throws {
        let (harness, model) = try reading("- [ ] buy milk")
        let marker = try XCTUnwrap(taskMarkers(in: harness).first)
        harness.textView.toggleTask(markerRange: marker)
        harness.pump()
        XCTAssertTrue(model.isWriting, "ticking a box didn't enter writing")
        XCTAssertFalse(harness.textView.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard, "ticking a box raised the keyboard")
        XCTAssertEqual(harness.text, "- [x] buy milk")
    }

    func testEditingATableCellEntersWriting() throws {
        let (harness, model) = try reading("Before\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter")
        harness.pump(0.3)
        let host = try XCTUnwrap(tableHost(in: harness))
        XCTAssertFalse(host.rootView.isEditable)
        XCTAssertEqual(host.rootView.onRequestEditing?(), true)
        harness.pump(0.3)
        XCTAssertTrue(model.isWriting, "a table cell didn't enter writing")
        XCTAssertTrue(host.rootView.isEditable, "the table stayed read-only")
        XCTAssertFalse(harness.textView.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard, "the cell's focus went to the editor")
    }

    private func tableHost(in harness: EditorHarness) -> UIHostingController<InteractiveTableView>? {
        var host: UIHostingController<InteractiveTableView>?
        harness.storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: harness.storage.length)) { value, _, stop in
            if let table = value as? TableTextAttachment, let found = table.host {
                host = found
                stop.pointee = true
            }
        }
        return host
    }

    func testReplaceEntersWritingAndFindDoesNot() throws {
        let (harness, model) = try reading("one two one")
        let searcher = try XCTUnwrap(harness.textView.textSearcher)
        XCTAssertTrue(searcher.supportsTextReplacement, "Replace isn't offered while reading")
        XCTAssertEqual(harness.textView.findMatches(of: "one", options: nil).count, 2)
        harness.textView.presentFind(showingReplace: false, query: "one")
        harness.pump()
        XCTAssertFalse(model.isWriting, "Find entered writing")

        searcher.replaceAll(queryString: "one", options: UITextSearchOptions(), withText: "1")
        harness.pumpUntilStyled()
        XCTAssertTrue(model.isWriting, "Replace All didn't enter writing")
        XCTAssertEqual(harness.text, "1 two 1")
    }

    // MARK: A document that can't be written

    func testReadOnlyDocumentIgnoresEveryTrigger() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }
        general.string = "pasted"

        let markdown = "- [ ] task\n\nSome text."
        let (harness, model) = try reading(markdown, canWrite: false)
        let textView = harness.textView

        textView.handleReadingTap(at: try point(atStorage: harness.storage.length - 2, in: textView))
        XCTAssertFalse(textView.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard)
        XCTAssertFalse(textView.performReadingKeyEdit(.insert("x")))
        XCTAssertFalse(textView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        textView.paste(nil)
        XCTAssertFalse(harness.controller.enterWriting(.command, focus: true))
        if let marker = taskMarkers(in: harness).first { textView.toggleTask(markerRange: marker) }
        XCTAssertFalse(textView.textSearcher?.supportsTextReplacement ?? true)
        harness.pump()

        XCTAssertFalse(model.isWriting)
        XCTAssertFalse(textView.isEditable)
        XCTAssertEqual(harness.text, markdown, "a read-only document changed")
    }
}
