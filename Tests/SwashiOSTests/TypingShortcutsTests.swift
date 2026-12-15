//
//  TypingShortcutsTests.swift
//  SwashiOSTests
//
//  Formatted-view typing on iOS: block markers stay literal until a space follows them, `-[]`
//  becomes `- [ ] `, the caret can rest on an empty task item, and ``` closes its code block.
//  The macOS editor's checks are in Tests/EditorAudit/InteractionRunner.swift.
//

import SwiftUI
import UIKit
import XCTest
import PixerateMarkdown
@testable import Swash

@MainActor
final class TypingShortcutsTests: XCTestCase {
    private var harnesses: [EditorHarness] = []
    private var savedPartnerMode: Any?

    /// The writing partner is off, as in StyledTextViewTests (GOTCHAS #114)
    override func setUp() async throws {
        try await super.setUp()
        savedPartnerMode = UserDefaults.standard.object(forKey: WritingPartnerDefaults.mode)
        UserDefaults.standard.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
    }

    override func tearDown() async throws {
        for harness in harnesses { harness.tearDown() }
        harnesses.removeAll()
        if let savedPartnerMode {
            UserDefaults.standard.set(savedPartnerMode, forKey: WritingPartnerDefaults.mode)
        } else {
            UserDefaults.standard.removeObject(forKey: WritingPartnerDefaults.mode)
        }
        try await super.tearDown()
    }

    private func editor(_ markdown: String, file: StaticString = #filePath, line: UInt = #line) throws -> EditorHarness {
        let harness = try EditorHarness(markdown, file: file, line: line)
        harnesses.append(harness)
        return harness
    }

    private func typeEach(_ string: String, in e: EditorHarness) {
        for character in string { e.type(String(character)) }
    }

    /// Characters drawn hidden (0.01 pt), and characters carrying a drawn list marker
    private func hiddenAndMarked(_ e: EditorHarness) -> (hidden: Int, marked: Int) {
        var hidden = 0, marked = 0
        for i in 0..<e.storage.length {
            if let font = e.storage.attribute(.font, at: i, effectiveRange: nil) as? UIFont, font.pointSize < 1 { hidden += 1 }
            if e.storage.attribute(.listMarker, at: i, effectiveRange: nil) != nil { marked += 1 }
        }
        return (hidden, marked)
    }

    // MARK: Bare markers

    func testBareBlockMarkersStayLiteralUntilASpace() throws {
        let body = try editor("plain")
        let bodySize = (body.storage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize
        for typed in ["#", "##", ">", "-", "*", "+", "1.", "Foo\n-", "Foo\n=", "#item"] {
            let e = try editor("")
            typeEach(typed, in: e)
            XCTAssertEqual(e.text, typed)
            let state = hiddenAndMarked(e)
            XCTAssertEqual(state.hidden, 0, "\(typed.debugDescription) hides a character")
            XCTAssertEqual(state.marked, 0, "\(typed.debugDescription) draws a marker")
            let size = (e.storage.attribute(.font, at: e.storage.length - 1, effectiveRange: nil) as? UIFont)?.pointSize
            XCTAssertEqual(size, bodySize, "\(typed.debugDescription) isn't body text")
        }
    }

    func testMarkersWithASpaceStillFormat() throws {
        for (typed, hidden, marked) in [("# x", 2, 0), ("- x", 2, 2), ("> x", 2, 0)] {
            let e = try editor("")
            typeEach(typed, in: e)
            let state = hiddenAndMarked(e)
            XCTAssertEqual(state.hidden, hidden, typed)
            XCTAssertEqual(state.marked, marked, typed)
        }
    }

    // MARK: -[] → - [ ]

    func testUnspacedTaskBoxBecomesATaskAsTyped() throws {
        for (typed, expected) in [("-[] task", "- [ ] task"), ("-[x] done", "- [x] done"), ("[] task", "- [ ] task"),
                                  ("*[X] b", "* [x] b"), ("> -[] q", "> - [ ] q"), ("a -[] b", "a -[] b")] {
            let e = try editor("")
            typeEach(typed, in: e)
            XCTAssertEqual(e.text, expected, typed)
        }
    }

    func testUnspacedTaskBoxInCodeIsLeftAlone() throws {
        let e = try editor("```\n\n```")
        e.select(raw: NSRange(location: 4, length: 0))
        typeEach("-[] code", in: e)
        XCTAssertEqual(e.text, "```\n-[] code\n```")
    }

    // MARK: Empty task item

    func testCaretRestsOnAnEmptyTaskItemsLine() throws {
        let markdown = "### Surfaces\n\n- [ ]\nnext"
        let e = try editor(markdown)
        let newline = (markdown as NSString).range(of: "- [ ]").location + 5
        let storageNewline = e.coordinator.storageRange(forRaw: NSRange(location: newline, length: 0), in: e.textView).location
        let font = e.storage.attribute(.font, at: storageNewline, effectiveRange: nil) as? UIFont
        XCTAssertGreaterThan(font?.pointSize ?? 0, 1, "the empty task's line break is hidden")
        // A tap to the right of the checkbox: the closest position is on the task's own line
        let layout = e.textView.layoutManager
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: storageNewline), effectiveRange: nil)
        let inset = e.textView.textContainerInset
        let point = CGPoint(x: line.minX + 250 + inset.left, y: line.midY + inset.top)
        guard let position = e.textView.closestPosition(to: point) else { return XCTFail("no position") }
        let offset = e.textView.offset(from: e.textView.beginningOfDocument, to: position)
        e.textView.selectedRange = NSRange(location: offset, length: 0)
        e.pump()
        XCTAssertEqual(e.rawSelection, NSRange(location: newline, length: 0))
        typeEach("item", in: e)
        XCTAssertEqual(e.text, "### Surfaces\n\n- [ ] item\nnext")
    }

    // MARK: ``` closes its block

    func testTypedFenceClosesItsCodeBlock() throws {
        for (typed, expected) in [("```", "```\n\n```"), ("> ```", "> ```\n> \n> ```"), ("- ```", "- ```\n  \n  ```")] {
            let e = try editor("")
            typeEach(typed, in: e)
            XCTAssertEqual(e.text, expected, typed)
            typeEach("x", in: e)
            XCTAssertEqual(e.text.components(separatedBy: "\n")[1].last, "x", "caret isn't on the middle line for \(typed)")
        }
    }

    func testTypedFenceInsideCodeOrAfterTextIsLeftAlone() throws {
        let inCode = try editor("```\ncode\n")
        inCode.select(raw: NSRange(location: (inCode.text as NSString).length, length: 0))
        typeEach("```", in: inCode)
        XCTAssertEqual(inCode.text, "```\ncode\n```")

        let afterText = try editor("")
        typeEach("a ```", in: afterText)
        XCTAssertEqual(afterText.text, "a ```")
    }
}
