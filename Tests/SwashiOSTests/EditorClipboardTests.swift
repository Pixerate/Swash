//
//  EditorClipboardTests.swift
//  SwashiOSTests
//
//  Copy and paste in the iOS Edit Text editor: copies carry the raw Markdown (Swash's own type and
//  plain text) plus RTF and HTML; pasted HTML and RTF are converted to Markdown. Most cases use a
//  private named pasteboard; the end-to-end paste goes through the general one, as the editor does.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
import PixerateMarkdown
@testable import Swash

@MainActor
final class EditorClipboardTests: XCTestCase {
    private var pasteboard: UIPasteboard!
    private var harnesses: [EditorHarness] = []

    override func setUp() async throws {
        try await super.setUp()
        pasteboard = UIPasteboard(name: UIPasteboard.Name("com.pixerate.SwashiOSTests.\(UUID().uuidString)"), create: true)
    }

    override func tearDown() async throws {
        if let pasteboard { UIPasteboard.remove(withName: pasteboard.name) }
        for harness in harnesses { harness.tearDown() }
        harnesses.removeAll()
        try await super.tearDown()
    }

    private func editor(_ markdown: String) throws -> EditorHarness {
        let harness = try EditorHarness(markdown)
        harnesses.append(harness)
        return harness
    }

    private func string(_ type: String) -> String? {
        pasteboard.data(forPasteboardType: type).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: Copy

    func testCopyWritesRawMarkdownAndRichText() throws {
        let markdown = "Some **bold** and *italic* text with ![img](x.png) inside."
        let e = try editor(markdown)
        EditorClipboard.copy(NSRange(location: 0, length: e.storage.length), from: e.storage, to: pasteboard)

        XCTAssertEqual(string(EditorClipboard.swashMarkdownType), markdown, "Swash's own type is the exact source, image included")
        XCTAssertEqual(pasteboard.string, markdown, "plain-text apps get the Markdown")
        let rtf = try XCTUnwrap(pasteboard.data(forPasteboardType: UTType.rtf.identifier), "RTF for rich-text apps")
        let html = try XCTUnwrap(string(UTType.html.identifier), "HTML for rich-text apps")

        let attributed = try NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertTrue(attributed.string.contains("Some bold and italic text"), "markers are not copied as text: \(attributed.string.debugDescription)")
        XCTAssertFalse(attributed.string.contains("**"))
        var sawBold = false
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            if let font = value as? UIFont, font.fontDescriptor.symbolicTraits.contains(.traitBold),
               (attributed.string as NSString).substring(with: range).contains("bold") { sawBold = true }
        }
        XCTAssertTrue(sawBold, "bold survives in RTF")
        XCTAssertTrue(html.contains("bold"))
        XCTAssertFalse(html.contains("**"))
    }

    func testCopyOfAPartialSelectionAfterAnAttachment() throws {
        let markdown = "![img](x.png)\n\n- first item\n- second"
        let e = try editor(markdown)
        e.caret(before: "first")
        let start = e.textView.selectedRange.location
        e.caret(after: "first item")
        let end = e.textView.selectedRange.location
        EditorClipboard.copy(NSRange(location: start, length: end - start), from: e.storage, to: pasteboard)
        XCTAssertEqual(string(EditorClipboard.swashMarkdownType), "first item")
    }

    func testCopyOfAListKeepsItsMarkersAsText() throws {
        let markdown = "- one\n- two"
        let e = try editor(markdown)
        EditorClipboard.copy(NSRange(location: 0, length: e.storage.length), from: e.storage, to: pasteboard)
        XCTAssertEqual(string(EditorClipboard.swashMarkdownType), markdown)
        let rtf = try XCTUnwrap(pasteboard.data(forPasteboardType: UTType.rtf.identifier))
        let attributed = try NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertFalse(attributed.string.contains("- one"), "the hidden Markdown marker isn't copied")
        XCTAssertTrue(attributed.string.contains("one") && attributed.string.contains("two"))
    }

    func testCopyOfATableWritesItsSourceAndSemanticHTMLAndRTF() throws {
        let markdown = "| A | B |\n|---|---|\n| 1 | 2 |"
        let e = try editor(markdown)
        XCTAssertEqual(e.attachments().count, 1)
        EditorClipboard.copy(NSRange(location: 0, length: e.storage.length), from: e.storage, to: pasteboard)
        XCTAssertEqual(string(EditorClipboard.swashMarkdownType), markdown)
        XCTAssertEqual(pasteboard.string, markdown)
        let html = try XCTUnwrap(string(UTType.html.identifier))
        XCTAssertTrue(html.contains("<table>"))
        XCTAssertTrue(html.contains("<th>A</th>"))
        XCTAssertTrue(html.contains("<th>B</th>"))
        XCTAssertTrue(html.contains("<td>1</td>"))
        XCTAssertTrue(html.contains("<td>2</td>"))
        let rtf = try XCTUnwrap(pasteboard.data(forPasteboardType: UTType.rtf.identifier))
        let attributed = try NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertTrue(attributed.string.contains("A") && attributed.string.contains("B"), attributed.string.debugDescription)
        XCTAssertTrue(attributed.string.contains("1") && attributed.string.contains("2"), attributed.string.debugDescription)
    }

    func testCopyOfToDosBulletsAndTableGeneratesSemanticHTMLAndRTF() throws {
        let markdown = """
        - [ ] unchecked
        - [x] checked
        - bullet item

        | Col 1 | Col 2 |
        |---|---|
        | Val 1 | Val 2 |
        """
        let e = try editor(markdown)
        EditorClipboard.copy(NSRange(location: 0, length: e.storage.length), from: e.storage, to: pasteboard)

        // 1. Lossless Swash-to-Swash
        XCTAssertEqual(string(EditorClipboard.swashMarkdownType), markdown)

        // 2. Plain text is raw Markdown (for Notion/Obsidian blocks)
        XCTAssertEqual(pasteboard.string, markdown)

        // 3. Semantic HTML
        let html = try XCTUnwrap(string(UTType.html.identifier))
        XCTAssertTrue(html.contains("<li class=\"task-list-item\"><input type=\"checkbox\" disabled=\"\" /> unchecked</li>"), "task list unchecked: \(html)")
        XCTAssertTrue(html.contains("<li class=\"task-list-item\"><input type=\"checkbox\" checked=\"\" disabled=\"\" /> checked</li>"), "task list checked: \(html)")
        XCTAssertTrue(html.contains("<li>bullet item</li>"), "bullet item: \(html)")
        XCTAssertTrue(html.contains("<table>"), "table: \(html)")
        XCTAssertTrue(html.contains("<th>Col 1</th>"), "table header: \(html)")
        XCTAssertTrue(html.contains("<td>Val 1</td>"), "table cell: \(html)")

        // 4. RTF data exists and converts cleanly
        let rtf = try XCTUnwrap(pasteboard.data(forPasteboardType: UTType.rtf.identifier))
        let attributed = try NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertTrue(attributed.string.contains("unchecked"))
        XCTAssertTrue(attributed.string.contains("checked"))
        XCTAssertTrue(attributed.string.contains("bullet item"))
        XCTAssertTrue(attributed.string.contains("Col 1"))
        XCTAssertTrue(attributed.string.contains("Val 1"))
    }

    func testCopyOfSelectedListItemExpandsToWholeLine() throws {
        let markdown = "- [ ] first to-do\n- [x] second to-do"
        let e = try editor(markdown)
        EditorClipboard.copy(NSRange(location: 0, length: e.storage.length), from: e.storage, to: pasteboard)
        let html = try XCTUnwrap(string(UTType.html.identifier))
        XCTAssertTrue(html.contains("task-list-item"))
        XCTAssertTrue(html.contains("first to-do"))
        XCTAssertTrue(html.contains("second to-do"))
    }

    func testEmptySelectionCopiesNothing() throws {
        let e = try editor("Hello")
        pasteboard.string = "unchanged"
        EditorClipboard.copy(NSRange(location: 2, length: 0), from: e.storage, to: pasteboard)
        XCTAssertEqual(pasteboard.string, "unchanged")
    }

    // MARK: Paste conversion

    func testSwashMarkdownPastesVerbatim() {
        pasteboard.setItems([[EditorClipboard.swashMarkdownType: Data("**x** ![a](b.png)".utf8), UTType.utf8PlainText.identifier: "x"]])
        XCTAssertEqual(EditorClipboard.markdownForPaste(from: pasteboard), "**x** ![a](b.png)")
    }

    func testHTMLPastesAsMarkdown() throws {
        pasteboard.setItems([[
            UTType.html.identifier: Data("<p>Hello <b>world</b> and <a href=\"https://example.com\">a link</a></p>".utf8),
            UTType.utf8PlainText.identifier: "Hello world and a link",
        ]])
        let markdown = try XCTUnwrap(EditorClipboard.markdownForPaste(from: pasteboard))
        XCTAssertTrue(markdown.contains("**world**"), markdown)
        XCTAssertTrue(markdown.contains("[a link](https://example.com)"), markdown)
    }

    func testHTMLListPastesAsMarkdownList() throws {
        pasteboard.setItems([[UTType.html.identifier: Data("<ul><li>one</li><li>two</li></ul>".utf8)]])
        let markdown = try XCTUnwrap(EditorClipboard.markdownForPaste(from: pasteboard))
        let lines = markdown.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(lines.contains { $0.hasSuffix("one") && ($0.hasPrefix("-") || $0.hasPrefix("*")) }, markdown)
        XCTAssertTrue(lines.contains { $0.hasSuffix("two") && ($0.hasPrefix("-") || $0.hasPrefix("*")) }, markdown)
    }

    func testRTFPastesAsMarkdown() throws {
        // Links survive the RTF → HTML → Markdown route. (Bold and italic don't yet: the HTML that
        // UIKit writes for RTF styles them with CSS classes, which the converter doesn't read.)
        let rich = NSMutableAttributedString(string: "see ", attributes: [.font: UIFont.systemFont(ofSize: 12)])
        rich.append(NSAttributedString(string: "the site", attributes: [.font: UIFont.systemFont(ofSize: 12), .link: URL(string: "https://example.com")!]))
        let rtf = try rich.data(from: NSRange(location: 0, length: rich.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        pasteboard.setItems([[UTType.rtf.identifier: rtf, UTType.utf8PlainText.identifier: "see the site"]])
        let markdown = try XCTUnwrap(EditorClipboard.markdownForPaste(from: pasteboard))
        XCTAssertTrue(markdown.contains("[the site](https://example.com)"), markdown)
    }

    func testPreformattedCodeHTMLPastesAsPlainText() {
        pasteboard.setItems([[
            UTType.html.identifier: Data("<div style=\"white-space: pre;\"><span>let x = 1</span></div>".utf8),
            UTType.utf8PlainText.identifier: "    let x = 1",
        ]])
        XCTAssertNil(EditorClipboard.markdownForPaste(from: pasteboard), "code editors' HTML keeps its plain text")
    }

    func testHTMLWithoutFormattingPastesAsPlainText() {
        pasteboard.setItems([[
            UTType.html.identifier: Data("<p>just *text* here</p>".utf8),
            UTType.utf8PlainText.identifier: "just *text* here",
        ]])
        XCTAssertNil(EditorClipboard.markdownForPaste(from: pasteboard), "no formatting gained: paste the plain text, unescaped")
    }

    func testPlainTextOnlyIsLeftToUIKit() {
        pasteboard.string = "plain"
        XCTAssertNil(EditorClipboard.markdownForPaste(from: pasteboard))
    }

    // MARK: Through the text view (general pasteboard)

    func testCopyThenPasteInTheEditorIsLossless() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }

        let source = try editor("Text with ![img](x.png) and **bold**")
        source.textView.selectedRange = NSRange(location: 0, length: source.storage.length)
        source.textView.copy(nil)
        XCTAssertEqual(general.data(forPasteboardType: EditorClipboard.swashMarkdownType).flatMap { String(data: $0, encoding: .utf8) },
                       "Text with ![img](x.png) and **bold**")

        let target = try editor("Start: ")
        target.caret(after: "Start: ")
        target.textView.paste(nil)
        target.pump()
        XCTAssertEqual(target.text, "Start: Text with ![img](x.png) and **bold**")
        XCTAssertEqual(target.attachments().count, 1, "the pasted image is collapsed")
        XCTAssertEqual(target.rawSelection, NSRange(location: (target.text as NSString).length, length: 0), "the caret follows the paste")
    }

    func testPastingHTMLInTheEditorConvertsIt() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }
        general.setItems([[
            UTType.html.identifier: Data("<p>an <i>emphasised</i> word</p>".utf8),
            UTType.utf8PlainText.identifier: "an emphasised word",
        ]])
        let e = try editor("![img](x.png) ")
        e.caret(after: "![img](x.png) ")
        e.textView.paste(nil)
        e.pump()
        XCTAssertTrue(e.text.hasPrefix("![img](x.png) an "), e.text)
        XCTAssertTrue(e.text.contains("*emphasised*") || e.text.contains("_emphasised_"), e.text)
    }

    func testCutRemovesTheSelectionAndCopiesIt() throws {
        let general = UIPasteboard.general
        let saved = general.items
        defer { general.items = saved }
        let e = try editor("Keep ![img](x.png) drop")
        e.caret(before: "![img]")
        let start = e.textView.selectedRange.location
        e.textView.selectedRange = NSRange(location: start, length: e.storage.length - start)
        e.textView.cut(nil)
        e.pump()
        XCTAssertEqual(e.text, "Keep ")
        XCTAssertEqual(general.data(forPasteboardType: EditorClipboard.swashMarkdownType).flatMap { String(data: $0, encoding: .utf8) }, "![img](x.png) drop")
    }

    // MARK: Partial Table Selection

    private let sampleTable = MarkdownTableData(
        headers: ["Name", "Role", "Score"],
        alignments: [.left, .center, .right],
        rows: [
            ["Alice", "Eng", "10"],
            ["Bob", "Design", "20"]
        ]
    )

    func testPartialTableColumnSelectionToMarkdownAndTSV() throws {
        let col2 = MarkdownTableData.columnCells(2, rowCount: sampleTable.rows.count)
        let md = try XCTUnwrap(sampleTable.markdownSubtable(for: col2))
        XCTAssertEqual(md, "| Score |\n| ----: |\n| 10    |\n| 20    |")
        XCTAssertEqual(sampleTable.tsvString(for: col2), "Score\n10\n20")

        let cols0And2 = MarkdownTableData.columnCells(0, rowCount: sampleTable.rows.count)
            .union(MarkdownTableData.columnCells(2, rowCount: sampleTable.rows.count))
        let md2 = try XCTUnwrap(sampleTable.markdownSubtable(for: cols0And2))
        XCTAssertEqual(md2, "| Name  | Score |\n| :---- | ----: |\n| Alice | 10    |\n| Bob   | 20    |")
        XCTAssertEqual(sampleTable.tsvString(for: cols0And2), "Name\tScore\nAlice\t10\nBob\t20")
    }

    func testPartialTableBodyCellsSelectionToMarkdownAndTSV() throws {
        let bodyRect = MarkdownTableData.rectangularCells(
            from: InteractiveTableView.CellIndex(row: 0, col: 1),
            to: InteractiveTableView.CellIndex(row: 1, col: 2)
        )
        XCTAssertEqual(sampleTable.tsvString(for: bodyRect), "Eng\t10\nDesign\t20")
        let md = try XCTUnwrap(sampleTable.markdownSubtable(for: bodyRect))
        XCTAssertEqual(md, "| Eng    | Score |\n| :----: | ----: |\n| Design | 20    |".replacingOccurrences(of: "Score |", with: "10    |"))
    }

    func testPartialTableTSVEscapingAndClipboardFormats() throws {
        let tricky = MarkdownTableData(
            headers: ["Col A", "Col B"],
            alignments: [.left, .left],
            rows: [["a\tb", "say \"hi\""], ["line1\nline2", "plain"]]
        )
        let all = MarkdownTableData.rectangularCells(
            from: InteractiveTableView.CellIndex(row: -1, col: 0),
            to: InteractiveTableView.CellIndex(row: 1, col: 1)
        )
        XCTAssertEqual(tricky.tsvString(for: all), "Col A\tCol B\n\"a\tb\"\t\"say \"\"hi\"\"\"\n\"line1\nline2\"\tplain")

        let sub = MarkdownTableData.rectangularCells(
            from: InteractiveTableView.CellIndex(row: -1, col: 0),
            to: InteractiveTableView.CellIndex(row: 1, col: 1)
        )
        XCTAssertTrue(TableClipboard.copy(sub, from: sampleTable, to: pasteboard))
        XCTAssertEqual(string(EditorClipboard.swashMarkdownType), "| Name  | Role   |\n| :---- | :----: |\n| Alice | Eng    |\n| Bob   | Design |")
        XCTAssertEqual(pasteboard.string, "| Name  | Role   |\n| :---- | :----: |\n| Alice | Eng    |\n| Bob   | Design |")
        XCTAssertEqual(string(UTType.tabSeparatedText.identifier), "Name\tRole\nAlice\tEng\nBob\tDesign")
        let html = try XCTUnwrap(string(UTType.html.identifier))
        XCTAssertTrue(html.contains("<table>"))

        let single: Set<InteractiveTableView.CellIndex> = [InteractiveTableView.CellIndex(row: 0, col: 1)]
        XCTAssertTrue(TableClipboard.copy(single, from: sampleTable, to: pasteboard))
        XCTAssertEqual(string(UTType.tabSeparatedText.identifier), "Eng")
        XCTAssertEqual(pasteboard.string, "| Eng |\n| :-: |")
    }
}
