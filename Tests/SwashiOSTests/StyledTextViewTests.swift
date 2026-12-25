//
//  StyledTextViewTests.swift
//  SwashiOSTests
//
//  The iOS Edit Text editor hosted in a window: incremental vs full restyling (GOTCHAS #20),
//  raw ↔ storage offsets with collapsed tables and images (GOTCHAS #9), structural editing through
//  the text view, and block decorations (GOTCHAS #53).
//

import SwiftUI
import UIKit
import XCTest
import PixerateMarkdown
@testable import Swash

@MainActor
final class StyledTextViewTests: XCTestCase {
    private var harnesses: [EditorHarness] = []
    private var savedPartnerMode: Any?

    /// The writing partner is off: these tests check the editor's own editing and styling, and the
    /// partner's fixes would land or not depending on how long a test pumps (GOTCHAS #114)
    override func setUp() async throws {
        try await super.setUp()
        savedPartnerMode = UserDefaults.standard.object(forKey: WritingPartnerDefaults.mode)
        UserDefaults.standard.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
    }

    private func editor(_ markdown: String, file: StaticString = #filePath, line: UInt = #line) throws -> EditorHarness {
        let harness = try EditorHarness(markdown, file: file, line: line)
        harnesses.append(harness)
        return harness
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

    static let mixed = "# Title\n\nIntro with **bold** and ![img](x.png) here.\n\n- one\n- two\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n> quote\n\n```swift\nlet x = 1\n```\n\nLast paragraph."

    // MARK: - Hosting

    func testHostsAndStylesTheDocument() throws {
        let e = try editor(Self.mixed)
        XCTAssertGreaterThanOrEqual(e.coordinator.fullPassCount, 1, "the first pass is a full one")
        XCTAssertEqual(swashRawMarkdown(from: e.storage), Self.mixed, "the storage stands for the raw Markdown")
        XCTAssertEqual(e.text, Self.mixed, "styling doesn't change the document")
        let kinds = e.attachments().map { $0.attachment is TableTextAttachment ? "table" : "image" }
        XCTAssertEqual(kinds, ["image", "table"])
        XCTAssertLessThan(e.storage.length, (Self.mixed as NSString).length, "tables and images are collapsed")
    }

    // MARK: - Incremental restyling (GOTCHAS #20)

    func testIncrementalRestyleMatchesFullRestyle() throws {
        let scenarios: [(name: String, anchor: String, insertion: String, incremental: Bool)] = [
            ("type in paragraph", "Intro with", " more", true),
            ("make bold", "Last", "**", true),
            ("open a fence", "Intro", "\n```\n", true),
            ("type in list", "- one", " item", true),
            ("type in quote", "> quote", " text", true),
            ("before table", "- two", " and", true),
            ("after image", "here", " now", true),
            ("in code", "let x", "y", true),
            ("open string in code", "let x =", " \"", true),
            ("at start", "# Title", "!", true),
            ("at end", "Last paragraph.", " End", true),
            ("setext underline", "Last paragraph.", "\n---", true),
            ("add reference definition", "Last paragraph.", "\n\n[r]: https://r.com", false),
        ]
        for scenario in scenarios {
            let e = try editor(Self.mixed)
            e.caret(after: scenario.anchor)
            let incrementalBefore = e.coordinator.incrementalPassCount
            let fullBefore = e.coordinator.fullPassCount
            e.type(scenario.insertion)
            let expectedText = (Self.mixed as NSString).replacingCharacters(
                in: NSRange(location: NSMaxRange((Self.mixed as NSString).range(of: scenario.anchor)), length: 0), with: scenario.insertion)
            XCTAssertEqual(e.text, expectedText, "\(scenario.name): document text")
            XCTAssertEqual(swashRawMarkdown(from: e.storage), expectedText, "\(scenario.name): storage")
            if scenario.incremental {
                XCTAssertGreaterThan(e.coordinator.incrementalPassCount, incrementalBefore, "\(scenario.name): restyled incrementally")
                XCTAssertEqual(e.coordinator.fullPassCount, fullBefore, "\(scenario.name): no full pass")
            } else {
                XCTAssertGreaterThan(e.coordinator.fullPassCount, fullBefore, "\(scenario.name): restyled fully")
            }
            let incremental = e.fingerprint()
            e.forceFullRestyle()
            let full = e.fingerprint()
            XCTAssertEqual(incremental, full, "\(scenario.name): incremental result differs from a full restyle: \(firstDifference(incremental, full))")
        }
    }

    func testTableCellEditKeepsNextKeystrokeConsistent() throws {
        let e = try editor(Self.mixed)
        guard let table = e.attachments().compactMap({ $0.attachment as? TableTextAttachment }).first else {
            return XCTFail("no table attachment")
        }
        var data = table.tableData
        data.rows[0][0] = "longer cell"
        table.onUpdate?(data)
        e.pump()
        XCTAssertTrue(e.text.contains("| longer cell |"), "the cell edit reaches the document: \(e.text)")
        e.caret(after: "Last paragraph.")
        e.type("!")
        XCTAssertTrue(e.text.hasSuffix("Last paragraph.!"))
        XCTAssertTrue(e.text.contains("| longer cell |"))
        let afterTyping = e.fingerprint()
        e.forceFullRestyle()
        XCTAssertEqual(afterTyping, e.fingerprint(), firstDifference(afterTyping, e.fingerprint()))
    }

    func testExternalTextChangeRestylesFully() throws {
        let e = try editor("First")
        let fullBefore = e.coordinator.fullPassCount
        e.box.text = "# Replaced\n\n![img](y.png)"
        e.host.rootView = StyledTextView(text: Binding(get: { e.box.text }, set: { e.box.text = $0 }),
                                         controller: e.controller, flavor: .github, baseURL: nil)
        e.pump()
        XCTAssertGreaterThan(e.coordinator.fullPassCount, fullBefore)
        XCTAssertEqual(swashRawMarkdown(from: e.storage), "# Replaced\n\n![img](y.png)")
        XCTAssertEqual(e.attachments().count, 1)
    }

    // MARK: - Raw ↔ storage offsets (GOTCHAS #9)

    func testOffsetMappingAroundAttachments() throws {
        let e = try editor(Self.mixed)
        let raw = Self.mixed as NSString
        let image = raw.range(of: "![img](x.png)")
        let table = raw.range(of: "| A | B |\n|---|---|\n| 1 | 2 |")
        let attachments = e.attachments()
        XCTAssertEqual(attachments.count, 2)
        guard attachments.count == 2 else { return }
        let imageStorage = attachments[0].location
        let tableStorage = attachments[1].location

        // Before the first attachment, offsets agree
        XCTAssertEqual(imageStorage, image.location)
        XCTAssertEqual(e.coordinator.rawRange(forStorage: NSRange(location: 3, length: 2), in: e.textView), NSRange(location: 3, length: 2))
        // An attachment character stands for its whole source
        XCTAssertEqual(e.coordinator.rawRange(forStorage: NSRange(location: imageStorage, length: 1), in: e.textView), image)
        XCTAssertEqual(e.coordinator.rawRange(forStorage: NSRange(location: tableStorage, length: 1), in: e.textView), table)
        XCTAssertEqual(e.coordinator.storageRange(forRaw: image, in: e.textView), NSRange(location: imageStorage, length: 1))
        XCTAssertEqual(e.coordinator.storageRange(forRaw: table, in: e.textView), NSRange(location: tableStorage, length: 1))
        // A raw location inside an attachment's source snaps to the attachment
        XCTAssertEqual(e.coordinator.storageRange(forRaw: NSRange(location: image.location + 3, length: 0), in: e.textView).location, imageStorage)
        // After both attachments, the shift is both sources minus their attachment characters
        let last = raw.range(of: "Last paragraph.")
        let shift = (image.length - 1) + (table.length - 1)
        XCTAssertEqual(e.coordinator.storageRange(forRaw: last, in: e.textView), NSRange(location: last.location - shift, length: last.length))
        XCTAssertEqual((e.storage.string as NSString).substring(with: NSRange(location: last.location - shift, length: last.length)), "Last paragraph.")
        // Round trips everywhere outside attachments
        for location in stride(from: 0, through: e.storage.length, by: 1) {
            let rawRange = e.coordinator.rawRange(forStorage: NSRange(location: location, length: 0), in: e.textView)
            XCTAssertEqual(e.coordinator.storageRange(forRaw: rawRange, in: e.textView).location, location, "storage \(location)")
        }
    }

    func testSelectionIsPublishedInRawOffsets() throws {
        let e = try editor(Self.mixed)
        e.caret(after: "Last")
        let expected = NSRange(location: NSMaxRange((Self.mixed as NSString).range(of: "Last")), length: 0)
        XCTAssertEqual(e.rawSelection, expected)
        XCTAssertEqual(e.controller.selection, expected)
        XCTAssertLessThan(e.textView.selectedRange.location, expected.location, "the storage caret is shifted by the attachments")
    }

    func testTypingNextToAttachments() throws {
        let e = try editor("Before ![img](x.png) after\n\n| A |\n|---|\n| 1 |\n\nEnd")
        // Right after the image
        e.caret(after: "![img](x.png)")
        e.type("X")
        XCTAssertEqual(e.text, "Before ![img](x.png)X after\n\n| A |\n|---|\n| 1 |\n\nEnd")
        // Right before the image
        e.caret(before: "![img]")
        e.type("Y")
        XCTAssertEqual(e.text, "Before Y![img](x.png)X after\n\n| A |\n|---|\n| 1 |\n\nEnd")
        // After the table
        e.caret(after: "End")
        e.type("!")
        XCTAssertEqual(e.text, "Before Y![img](x.png)X after\n\n| A |\n|---|\n| 1 |\n\nEnd!")
        XCTAssertEqual(e.attachments().count, 2, "attachments survive edits next to them")
        XCTAssertEqual(e.rawSelection, NSRange(location: (e.text as NSString).length, length: 0))
    }

    func testControllerEditsUseRawOffsets() throws {
        let e = try editor(Self.mixed)
        let raw = Self.mixed as NSString
        let last = raw.range(of: "Last")
        let updated = raw.replacingCharacters(in: last, with: "Final")
        e.controller.apply(MarkdownEdit(text: updated, selection: NSRange(location: last.location, length: 5)), actionName: "Test")
        e.pump()
        XCTAssertEqual(e.text, updated)
        XCTAssertEqual(swashRawMarkdown(from: e.storage), updated)
        XCTAssertEqual(e.rawSelection, NSRange(location: last.location, length: 5))
        XCTAssertEqual(e.attachments().count, 2)
    }

    func testDeletingAnAttachmentRemovesItsSource() throws {
        let e = try editor("A ![img](x.png) B")
        e.caret(after: "![img](x.png)")
        e.backspace()
        XCTAssertEqual(e.text, "A  B")
        XCTAssertEqual(e.attachments().count, 0)
    }

    /// Display maths shows only its rendering, like a Mermaid diagram: one attachment that stands for
    /// its whole source, so the Markdown and the raw offsets after it are unchanged.
    func testDisplayMathCollapsesIntoItsRendering() throws {
        let markdown = "Intro\n\n$$\n\\sum_{i=1}^n i\n$$\n\n```math\nx^2\n```\n\nAfter"
        let e = try editor(markdown)
        let formulas = e.attachments().compactMap { $0.attachment as? ImageTextAttachment }.filter { $0.alt == "Math" }
        XCTAssertEqual(formulas.map(\.rawMarkdown), ["$$\n\\sum_{i=1}^n i\n$$", "```math\nx^2\n```"])
        XCTAssertFalse(e.storage.string.contains("\\sum"), "the LaTeX source isn't shown")
        XCTAssertEqual(swashRawMarkdown(from: e.storage), markdown)
        XCTAssertEqual(e.text, markdown)
        e.caret(after: "After")
        e.type("!")
        XCTAssertEqual(e.text, markdown + "!", "typing after the formulas lands at the right raw offset")
    }

    /// A display-maths block shows its source while the caret is in it, so a formula can be typed into
    /// what Insert › Math adds, and collapses into its rendering once the caret leaves.
    func testDisplayMathShowsItsSourceWhileTheCaretIsInIt() throws {
        let e = try editor("Intro\n\n$$\n\n$$\n\nAfter")
        XCTAssertTrue(e.attachments().isEmpty, "an empty block stays a code box")
        _ = e.textView.becomeFirstResponder()
        e.select(raw: NSRange(location: "Intro\n\n$$\n".utf16.count, length: 0))
        e.type("x^2")
        XCTAssertEqual(e.text, "Intro\n\n$$\nx^2\n$$\n\nAfter")
        XCTAssertTrue(e.storage.string.contains("x^2"), "the source shows while the caret is in the block")
        XCTAssertTrue(e.attachments().isEmpty)
        e.caret(after: "After")
        e.pump(0.3)
        let formulas = e.attachments().compactMap { $0.attachment as? ImageTextAttachment }.filter { $0.alt == "Math" }
        XCTAssertEqual(formulas.map(\.rawMarkdown), ["$$\nx^2\n$$"], "leaving the block collapses it")
        XCTAssertFalse(e.storage.string.contains("x^2"))
        XCTAssertEqual(e.text, "Intro\n\n$$\nx^2\n$$\n\nAfter")
        e.type("!")
        XCTAssertEqual(e.text, "Intro\n\n$$\nx^2\n$$\n\nAfter!")
    }

    /// A Mermaid block shows its source while the caret is in it, like display maths: tapping the
    /// diagram opens it with the caret on its first line, and it collapses again once the caret leaves.
    func testMermaidShowsItsSourceWhileTheCaretIsInIt() throws {
        let markdown = "Intro\n\n```mermaid\ngraph LR\n  A --> B\n```\n\nAfter"
        let e = try editor(markdown)
        func diagrams() -> [ImageTextAttachment] {
            e.attachments().compactMap { $0.attachment as? ImageTextAttachment }.filter { $0.alt == "Mermaid Diagram" }
        }
        XCTAssertEqual(diagrams().map(\.rawMarkdown), ["```mermaid\ngraph LR\n  A --> B\n```"])
        _ = e.textView.becomeFirstResponder()
        let location = try XCTUnwrap(e.attachments().first?.location)
        let layout = e.textView.layoutManager
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
        let frame = layout.boundingRect(forGlyphRange: glyphs, in: e.textView.textContainer)
        let center = CGPoint(x: frame.midX + e.textView.textContainerInset.left, y: frame.midY + e.textView.textContainerInset.top)
        XCTAssertEqual(e.textView.richBlockLocation(at: center), location, "the diagram can be tapped")
        XCTAssertTrue(e.coordinator.revealRichBlock(atStorage: location, in: e.textView))
        e.pump(0.1)
        XCTAssertTrue(diagrams().isEmpty, "the diagram shows its source")
        XCTAssertTrue(e.storage.string.contains("A --> B"))
        XCTAssertEqual(e.rawSelection, NSRange(location: "Intro\n\n```mermaid\n".utf16.count, length: 0), "the caret is on its first line")
        e.caret(after: "A --> B")
        e.type("\n  B --> C")
        XCTAssertEqual(e.text, "Intro\n\n```mermaid\ngraph LR\n  A --> B\n  B --> C\n```\n\nAfter")
        XCTAssertTrue(diagrams().isEmpty, "typing keeps it open")
        e.caret(after: "After")
        e.pump(0.3)
        XCTAssertEqual(diagrams().map(\.rawMarkdown), ["```mermaid\ngraph LR\n  A --> B\n  B --> C\n```"], "leaving the block collapses it")
        XCTAssertFalse(e.storage.string.contains("A --> B"))
        e.type("!")
        XCTAssertEqual(e.text, "Intro\n\n```mermaid\ngraph LR\n  A --> B\n  B --> C\n```\n\nAfter!")
    }

    /// A Mermaid block typed fence first shows its source throughout: after Return the caret sits on
    /// the line break after the unclosed fence, which the block's own range stops short of.
    func testTypingANewMermaidBlockShowsItsSource() throws {
        let e = try editor("Intro\n\n")
        _ = e.textView.becomeFirstResponder()
        e.select(raw: NSRange(location: 7, length: 0))
        e.type("```mermaid")
        e.pressReturn()
        e.pump(0.2)
        XCTAssertEqual(e.text, "Intro\n\n```mermaid\n")
        XCTAssertTrue(e.attachments().isEmpty, "the new block stays a code box after Return")
        e.type("graph LR")
        e.pump(0.2)
        XCTAssertEqual(e.text, "Intro\n\n```mermaid\ngraph LR")
        XCTAssertTrue(e.storage.string.contains("graph LR"))

        // Its rendering, below the document's last line, has room: TextKit drops paragraph spacing there
        e.type("\nA --> B")
        // Up to 30 s: Mermaid renders in a web view, which a busy CI runner has taken over 10 s to start
        var info: RichPreviewInfo?
        for _ in 0..<300 where info?.size.height ?? 0 == 0 {
            e.pump(0.1)
            info = e.storage.attribute(.richPreview, at: e.storage.length - 1, effectiveRange: nil) as? RichPreviewInfo
        }
        let preview = try XCTUnwrap(info, "the open block at the end of the document shows its rendering")
        XCTAssertGreaterThan(preview.size.height, 0)
        let layoutManager = e.textView.layoutManager
        layoutManager.ensureLayout(for: e.textView.textContainer)
        let lastLine = layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil)
        XCTAssertGreaterThanOrEqual(layoutManager.usedRect(for: e.textView.textContainer).maxY, lastLine.maxY + preview.reservedHeight - 0.5,
                                    "the space for the rendering is laid out below the last line; fragment \(layoutManager.lineFragmentRect(forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil)) used \(lastLine) content \(e.textView.contentSize)")
        e.textView.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(e.textView.contentSize.height, e.textView.textContainerInset.top + lastLine.maxY + preview.reservedHeight - 0.5,
                                    "the editor scrolls far enough to show the rendering")
    }

    // MARK: - Structural editing through the text view

    func testKeyboardBarCharacterIsAnUndoableKeystroke() throws {
        let e = try editor("Title")
        e.caret(before: "Title")
        e.textView.typeFromBar("#")
        e.pump()
        XCTAssertEqual(e.text, "#Title")
        let undoManager = try XCTUnwrap(e.textView.undoManager)
        XCTAssertTrue(undoManager.canUndo, "a character from the keyboard bar is undoable")
        undoManager.undo()
        e.pump()
        XCTAssertEqual(e.text, "Title")
    }

    func testKeyboardBarPairsBracketsAndParentheses() throws {
        let e = try editor("A ![img](x.png) hello")
        // Caret insertion after an attachment verifies raw-offset mapping
        e.caret(after: "hello")
        e.textView.typeFromBar("(")
        e.pump()
        XCTAssertEqual(e.text, "A ![img](x.png) hello()")
        XCTAssertEqual(e.rawSelection, NSRange(location: 22, length: 0))

        let undoManager = try XCTUnwrap(e.textView.undoManager)
        undoManager.undo()
        e.pump()
        XCTAssertEqual(e.text, "A ![img](x.png) hello")

        // Wrapping a selection keeps the wrapped text selected inside the pair
        e.select(raw: NSRange(location: 16, length: 5))
        e.textView.typeFromBar("[")
        e.pump()
        XCTAssertEqual(e.text, "A ![img](x.png) [hello]")
        XCTAssertEqual(e.rawSelection, NSRange(location: 17, length: 5))

        undoManager.undo()
        e.pump()
        XCTAssertEqual(e.text, "A ![img](x.png) hello")
    }

    func testReturnContinuesAList() throws {
        let e = try editor("- one")
        e.caret(after: "one")
        e.pressReturn()
        XCTAssertEqual(e.text, "- one\n- ")
        XCTAssertEqual(e.rawSelection, NSRange(location: 8, length: 0))
        e.type("two")
        XCTAssertEqual(e.text, "- one\n- two")
    }

    func testReturnContinuesNumberedAndTaskLists() throws {
        let numbered = try editor("1. one")
        numbered.caret(after: "one")
        numbered.pressReturn()
        XCTAssertEqual(numbered.text, "1. one\n2. ")

        let tasks = try editor("- [x] done")
        tasks.caret(after: "done")
        tasks.pressReturn()
        XCTAssertEqual(tasks.text, "- [x] done\n- [ ] ")
    }

    func testReturnOnAnEmptyItemEndsTheList() throws {
        let e = try editor("- one\n- ")
        e.select(raw: NSRange(location: 8, length: 0))
        e.pressReturn()
        XCTAssertFalse(e.text.hasSuffix("- "), "the empty item is unformatted: \(e.text.debugDescription)")
        XCTAssertTrue(e.text.hasPrefix("- one\n"))
    }

    func testReturnInAParagraphInsertsANewline() throws {
        let e = try editor("Hello world")
        e.caret(after: "Hello")
        e.pressReturn()
        XCTAssertEqual(e.text, "Hello\n world")
    }

    /// Return at the visual start of a line that opens with hidden `**` moves the whole line down,
    /// instead of leaving the marker behind (the caret is snapped past the hidden marker).
    func testReturnBeforeHiddenBoldMovesTheWholeLine() throws {
        let e = try editor("first\n**bold** rest")
        e.caret(before: "**bold")
        e.pressReturn()
        XCTAssertEqual(e.text, "first\n\n**bold** rest")
    }

    func testReturnBeforeHiddenBoldInAHeadingMovesTheWholeLine() throws {
        let e = try editor("first\n## **Bold** title")
        e.caret(before: "## ")
        e.pressReturn()
        XCTAssertEqual(e.text, "first\n\n## **Bold** title")
    }

    func testBackspaceAtItemStartUnformats() throws {
        let e = try editor("- item")
        e.caret(before: "item")
        e.backspace()
        XCTAssertEqual(e.text, "item")
        XCTAssertEqual(e.rawSelection, NSRange(location: 0, length: 0))
    }

    func testBackspaceAtHeadingStartUnformats() throws {
        let e = try editor("Intro\n\n## Heading")
        e.caret(before: "Heading")
        e.backspace()
        XCTAssertEqual(e.text, "Intro\n\nHeading")
    }

    func testBackspaceInTextDeletesACharacter() throws {
        let e = try editor("Hello")
        e.caret(after: "Hello")
        e.backspace()
        XCTAssertEqual(e.text, "Hell")
    }

    func testTabAndShiftTabIndentListItems() throws {
        let e = try editor("- one\n- two")
        e.caret(after: "two")
        e.keyCommand("\t")
        XCTAssertEqual(e.text, "- one\n  - two")
        e.keyCommand("\t", modifiers: .shift)
        XCTAssertEqual(e.text, "- one\n- two")
    }

    func testTabOutsideAListInsertsATab() throws {
        let e = try editor("Hello")
        e.caret(after: "Hello")
        e.keyCommand("\t")
        XCTAssertEqual(e.text, "Hello\t")
    }

    // MARK: Edit menu and format panel (#72)

    func testEditMenuOffersInlineFormatsDirectlyAndBlocksInFormat() throws {
        let e = try editor("Some bold text")
        e.select(raw: NSRange(location: 5, length: 4))
        let menu = try XCTUnwrap(e.textView.editMenu(for: e.textView.selectedRange, suggestedActions: []))
        let palette = try XCTUnwrap(menu.children.compactMap { $0 as? UIMenu }.first { $0.options.contains(.displayAsPalette) },
                                    "inline formats are a palette of the menu itself, not a submenu")
        let titles = palette.children.compactMap { ($0 as? UIAction)?.title }
        XCTAssertTrue(titles.contains("Bold") && titles.contains("Italic"), "palette has the inline formats: \(titles)")
        XCTAssertTrue(menu.children.contains { ($0 as? UIMenu)?.title == "Format" }, "block commands stay in Format")
    }

    func testFormatPanelReplacesTheKeyboardUntilEditingEnds() throws {
        let e = try editor("Hello")
        e.caret(after: "Hello")
        XCTAssertFalse(e.textView.isShowingFormatPanel)
        e.textView.toggleFormatPanel()
        XCTAssertTrue(e.textView.isShowingFormatPanel, "Aa shows the panel in place of the keyboard")
        e.textView.toggleFormatPanel()
        XCTAssertFalse(e.textView.isShowingFormatPanel, "Aa again brings the keyboard back")
        e.textView.toggleFormatPanel()
        _ = e.textView.resignFirstResponder()
        XCTAssertFalse(e.textView.isShowingFormatPanel, "the keyboard comes back the next time editing starts")
    }

    func testRecentFormatCommandsStoreIsStableCappedAndPersisted() throws {
        let suiteName = "SwashRecentFormatTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RecentFormatCommands(defaults: defaults)
        let seed: [FormatCommand] = [.bold, .italic, .link, .bulletList, .heading(1)]
        XCTAssertEqual(store.commands, seed, "seeds with sensible defaults when UserDefaults is empty")

        // Using a command already on the bar keeps its place
        store.record(.link)
        store.record(.link)
        XCTAssertEqual(store.commands, seed)
        XCTAssertEqual(store.uses(of: .link), 2)

        // A new command is added once, at the end
        store.record(.heading(2))
        store.record(.heading(2))
        XCTAssertEqual(store.commands, seed + [.heading(2)])

        // Fill the bar to the cap
        for command in [FormatCommand.quote, .taskList, .numberedList, .strikethrough] { store.record(command) }
        let full = seed + [.heading(2), .quote, .taskList, .numberedList, .strikethrough]
        XCTAssertEqual(store.commands, full)
        XCTAssertEqual(store.commands.count, RecentFormatCommands.maxCount)

        // Past the cap, the least-used item goes (the newest of those tied); the rest don't move
        store.record(.bold)
        store.record(.italic)
        store.record(.bulletList)
        store.record(.heading(1))
        store.record(.taskList)
        store.record(.numberedList)
        store.record(.quote)
        store.record(.code)
        XCTAssertEqual(store.commands, seed + [.heading(2), .quote, .taskList, .numberedList, .code],
                       "Strikethrough (used once, added last) made way for Code")
        XCTAssertEqual(store.commands.count, RecentFormatCommands.maxCount)

        // Unavailable commands on iOS are ignored
        store.record(.table)
        store.record(.footnote)
        XCTAssertEqual(store.commands.count, RecentFormatCommands.maxCount)
        XCTAssertFalse(store.commands.contains(.table))

        // Removing takes an item off without moving the others; using it again appends it
        store.remove(.link)
        XCTAssertEqual(store.commands, [.bold, .italic, .bulletList, .heading(1), .heading(2), .quote, .taskList, .numberedList, .code])
        store.record(.link)
        XCTAssertEqual(store.commands.last, .link)

        // An emptied bar stays empty
        for command in store.commands { store.remove(command) }
        XCTAssertEqual(store.commands, [])

        // Persists across store instances (simulating app relaunch)
        store.record(.quote)
        let relaunched = RecentFormatCommands(defaults: defaults)
        XCTAssertEqual(relaunched.commands, [.quote])

        // Reset restores the default seed and forgets the counts
        relaunched.reset()
        XCTAssertEqual(relaunched.commands, RecentFormatCommands.defaultCommands)
        XCTAssertEqual(relaunched.uses(of: .quote), 0)
    }

    func testRecentFormatCommandsKeepsAnOldMostRecentlyUsedListAsTheBar() throws {
        let suiteName = "SwashRecentFormatMigration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        // What 1.79 saved: most recent first, six at most
        let saved: [FormatCommand] = [.quote, .heading(2), .link, .bold, .italic, .bulletList]
        defaults.set(saved.map(\.rawValue), forKey: RecentFormatCommands.defaultsKey)
        let store = RecentFormatCommands(defaults: defaults)
        let before = store.commands
        XCTAssertEqual(before, saved, "the saved list is the bar, in the order it was last shown")
        store.record(before[3])
        XCTAssertEqual(store.commands, before, "using an item no longer moves it to the front")
        store.record(.code)
        XCTAssertEqual(store.commands, before + [.code], "room for more than six")
    }

    func testKeyboardBarShowsRecentFormatsAndSelectedState() throws {
        let suiteName = "SwashKeyboardBarTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let e = try editor("Plain\n\n**bold** and [site](https://example.com)\n\n## Subheading\n\n1. first")
        e.textView.recentFormats = RecentFormatCommands(defaults: defaults)

        XCTAssertEqual(
            e.textView.recentFormatButtons.map { $0.accessibilityLabel },
            ["Bold", "Italic", "Link", "Bullet List", "Heading 1"],
            "initial bar shows the seeded commands"
        )

        // Using Heading 2 adds that variant at the end of the bar and applies it to "Plain"
        e.caret(after: "Plain")
        e.textView.invokeFormatCommand(.heading(2))
        e.pump()
        XCTAssertEqual(
            e.textView.recentFormatButtons.map { $0.accessibilityLabel },
            ["Bold", "Italic", "Link", "Bullet List", "Heading 1", "Heading 2"]
        )
        XCTAssertEqual(e.textView.recentButton(for: .heading(2))?.isSelected, true, "Heading 2 button shows selected on the heading line")

        // Another new format goes at the end too; the first items stay put
        e.textView.invokeFormatCommand(.numberedList)
        e.pump()
        XCTAssertEqual(e.textView.recentFormatButtons.first?.accessibilityLabel, "Bold")
        XCTAssertEqual(e.textView.recentFormatButtons.last?.accessibilityLabel, "Numbered List")
        XCTAssertEqual(e.textView.recentButton(for: .numberedList)?.isSelected, true)

        // Every bar item offers Remove from Bar on a long press
        let boldButton = try XCTUnwrap(e.textView.recentButton(for: .bold))
        XCTAssertFalse(boldButton.showsMenuAsPrimaryAction, "a tap still applies the format")
        let remove = try XCTUnwrap(Self.menuActions(boldButton.menu).first { $0.title == "Remove from Bar" })
        XCTAssertTrue(remove.attributes.contains(.destructive))
        let headingButton = try XCTUnwrap(e.textView.recentButton(for: .heading(1)))
        XCTAssertTrue(Self.menuActions(headingButton.menu).contains { $0.title == "Remove from Bar" }, "alongside the heading levels")
        XCTAssertTrue(Self.menuActions(headingButton.menu).contains { $0.title == "Heading 3" })
        e.textView.recentFormats.remove(.italic)
        e.pump()
        XCTAssertNil(e.textView.recentButton(for: .italic), "removing takes the button off the bar")

        // Caret inside **bold** selects the Bold button and clears Numbered List
        e.caret(after: "**bo")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertEqual(e.textView.recentButton(for: .bold)?.isSelected, true)
        XCTAssertEqual(e.textView.recentButton(for: .numberedList)?.isSelected, false)
        XCTAssertEqual(e.textView.recentButton(for: .heading(2))?.isSelected, false)

        // Caret inside link selects the Link button
        e.caret(after: "[si")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertEqual(e.textView.recentButton(for: .link)?.isSelected, true)
        XCTAssertEqual(e.textView.recentButton(for: .bold)?.isSelected, false)
    }

    private static func menuActions(_ menu: UIMenu?) -> [UIAction] {
        (menu?.children ?? []).flatMap { element -> [UIAction] in
            if let action = element as? UIAction { return [action] }
            return menuActions(element as? UIMenu)
        }
    }

    func testFormatPanelOffersEveryAvailableIOSFormatGroupedByManifestGroup() throws {
        let panelEntries = FormatManifestLayout.formatPanelEntries
        let expectedMenuEntries = FormatManifest.entries(for: .menu).filter(\.command.isAvailableOnIOS)
        XCTAssertEqual(panelEntries.map(\.command), expectedMenuEntries.map(\.command))
        XCTAssertTrue(panelEntries.allSatisfy(\.command.isAvailableOnIOS))

        let allAvailableCommands: [FormatCommand] = [
            .bold, .italic, .strikethrough, .code, .link,
            .heading(1), .heading(2), .heading(3), .paragraph,
            .bulletList, .numberedList, .taskList, .quote, .codeBlock,
        ]
        for command in allAvailableCommands {
            XCTAssertTrue(panelEntries.contains { $0.command == command }, "panel includes \(command)")
        }

        let panel = FormatPanel(entries: panelEntries, activeFormats: [.bold, .heading(2)], apply: { _ in }, close: {})
        XCTAssertEqual(panel.textStyles.map(\.command), [.heading(1), .heading(2), .heading(3), .paragraph])
        XCTAssertEqual(panel.groups.count, 2)
        XCTAssertEqual(panel.groups.first?.map(\.command), [.bold, .italic, .strikethrough, .code, .link])
        XCTAssertEqual(panel.groups.last?.map(\.command), [.bulletList, .numberedList, .taskList, .quote, .codeBlock])
    }

    func testListIndentationStateEvaluate() {
        func state(in text: String, after anchor: String) -> ListIndentationState {
            let ns = text as NSString
            let range = ns.range(of: anchor)
            precondition(range.location != NSNotFound, "missing anchor: \(anchor)")
            return ListIndentationState.evaluate(text: text, selection: NSRange(location: NSMaxRange(range), length: 0))
        }

        XCTAssertEqual(state(in: "Plain paragraph", after: "Plain"), .none, "plain paragraph")
        XCTAssertEqual(state(in: "# Heading", after: "Heading"), .none, "heading")
        XCTAssertEqual(state(in: "```\n- item\n```", after: "- it"), .none, "fenced code block")
        XCTAssertEqual(
            state(in: "- First", after: "- First"),
            ListIndentationState(isInListItem: true, canIndent: false, canOutdent: false),
            "first top-level item"
        )
        XCTAssertEqual(
            state(in: "- First\n- Second", after: "- Second"),
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false),
            "sibling bullet item"
        )
        XCTAssertEqual(
            state(in: "- First\n  - Nested", after: "- Nested"),
            ListIndentationState(isInListItem: true, canIndent: false, canOutdent: true),
            "nested bullet item"
        )
        XCTAssertEqual(
            state(in: "- First\n  - Child\n  - Sibling", after: "- Sibling"),
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: true),
            "nested sibling bullet item"
        )
        XCTAssertEqual(
            state(in: "- First\n- ", after: "\n- "),
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false),
            "empty bullet item"
        )
        XCTAssertEqual(
            state(in: "1. First\n2. ", after: "2. "),
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false),
            "empty numbered item"
        )
        XCTAssertEqual(
            state(in: "- [ ] First\n- [ ] ", after: "\n- [ ] "),
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false),
            "empty task item"
        )
        XCTAssertEqual(
            state(in: "> - First\n> - Second", after: "> - Second"),
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false),
            "quoted list item"
        )
    }

    func testFormatPanelListIndentationInStyledTextView() throws {
        let suiteName = "SwashFormatPanelIndentStyledTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = "| A | B |\n|---|---|\n| 1 | 2 |\n\nParagraph\n\n1. First\n2. Second"
        let e = try editor(initial)
        e.textView.recentFormats = RecentFormatCommands(defaults: defaults)
        let initialRecents = e.textView.recentFormats.commands

        // Open FormatPanel on a plain paragraph
        e.caret(after: "Paragraph")
        e.textView.toggleFormatPanel()
        let panel = try XCTUnwrap(e.textView.inputView as? FormatPanelInputView)
        XCTAssertEqual(panel.rootView.listIndentation, .none)

        // Move caret into the second numbered list item (after the collapsed table attachment)
        e.caret(after: "2. Second")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertEqual(
            panel.rootView.listIndentation,
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false)
        )

        // Indent via FormatPanel keeps panel open, renumbers nested item, and registers "Indent" undo
        panel.rootView.indent()
        e.pumpUntilStyled()
        XCTAssertTrue(e.textView.isShowingFormatPanel)
        XCTAssertTrue(e.text.contains("1. First\n   1. Second"))
        XCTAssertEqual(
            panel.rootView.listIndentation,
            ListIndentationState(isInListItem: true, canIndent: false, canOutdent: true)
        )
        XCTAssertEqual(e.textView.recentFormats.commands, initialRecents, "indenting does not pollute RecentFormatCommands")

        let undoManager = try XCTUnwrap(e.textView.undoManager)
        XCTAssertEqual(undoManager.undoActionName, "Indent")

        // Outdent via FormatPanel restores sibling item and registers "Outdent" undo
        panel.rootView.outdent()
        e.pumpUntilStyled()
        XCTAssertTrue(e.textView.isShowingFormatPanel)
        XCTAssertEqual(e.text, initial)
        XCTAssertEqual(
            panel.rootView.listIndentation,
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false)
        )
        XCTAssertEqual(undoManager.undoActionName, "Outdent")

        undoManager.undo()
        e.pumpUntilStyled()
        XCTAssertTrue(e.text.contains("1. First\n   1. Second"))
        undoManager.undo()
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, initial)

        // Toggling a paragraph into a Bullet List from FormatPanel enables list indentation row immediately
        e.caret(after: "Paragraph")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertEqual(panel.rootView.listIndentation, .none)
        panel.rootView.apply(.bulletList)
        e.pumpUntilStyled()
        XCTAssertTrue(panel.rootView.listIndentation.isInListItem)
    }

    func testFormatPanelListIndentationInSourceTextView() throws {
        let initial = "- First\n- Second"
        let box = EditorHarness.TextBox(initial)
        let controller = IOSEditorController()
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: SourceTextView(text: binding, controller: controller))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let sourceTextView = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view))
        _ = sourceTextView.becomeFirstResponder()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // Caret on first item: indent/outdent disabled; hardware Tab does not push an empty undo group
        let firstEnd = (initial as NSString).range(of: "- First")
        sourceTextView.selectedRange = NSRange(location: NSMaxRange(firstEnd), length: 0)
        sourceTextView.toggleFormatPanel()
        let panel = try XCTUnwrap(sourceTextView.inputView as? FormatPanelInputView)
        XCTAssertEqual(
            panel.rootView.listIndentation,
            ListIndentationState(isInListItem: true, canIndent: false, canOutdent: false)
        )

        let undoManager = try XCTUnwrap(sourceTextView.undoManager)
        XCTAssertFalse(undoManager.canUndo)
        sourceTextView.perform(NSSelectorFromString("indentLine"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(undoManager.canUndo, "Tab on un-indentable first item must not push a no-op undo group")

        // Move caret to second item: live update enables Indent
        let secondEnd = (initial as NSString).range(of: "- Second")
        sourceTextView.selectedRange = NSRange(location: NSMaxRange(secondEnd), length: 0)
        sourceTextView.delegate?.textViewDidChangeSelection?(sourceTextView)
        XCTAssertEqual(
            panel.rootView.listIndentation,
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false)
        )

        panel.rootView.indent()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(sourceTextView.isShowingFormatPanel)
        XCTAssertEqual(box.text, "- First\n  - Second")
        XCTAssertEqual(
            panel.rootView.listIndentation,
            ListIndentationState(isInListItem: true, canIndent: false, canOutdent: true)
        )
        XCTAssertEqual(undoManager.undoActionName, "Indent")

        panel.rootView.outdent()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(sourceTextView.isShowingFormatPanel)
        XCTAssertEqual(box.text, initial)
        XCTAssertEqual(
            panel.rootView.listIndentation,
            ListIndentationState(isInListItem: true, canIndent: true, canOutdent: false)
        )
        XCTAssertEqual(undoManager.undoActionName, "Outdent")

        undoManager.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(box.text, "- First\n  - Second")
    }

    // MARK: "/" block menu

    private func blockMenuButtons(in e: EditorHarness) -> [String: UIButton] {
        guard let bar = e.textView.inputAccessoryView, String(describing: type(of: bar)).contains("BlockMenuBar") else { return [:] }
        var buttons: [String: UIButton] = [:]
        func collect(_ view: UIView) {
            if let button = view as? UIButton, let title = button.configuration?.title { buttons[title] = button }
            view.subviews.forEach(collect)
        }
        collect(bar)
        return buttons
    }

    func testSlashOnAnEmptyLineOffersBlocksAndInsertsTheChoice() throws {
        let e = try editor("Intro\n\n")
        e.select(raw: NSRange(location: 7, length: 0))
        e.type("/")
        let buttons = blockMenuButtons(in: e)
        XCTAssertEqual(Set(buttons.keys), Set(MarkdownEditingCommands.BlockInsert.allCases.map(\.title)), "the menu offers every block type")
        let kind = MarkdownEditingCommands.BlockInsert.bulletList
        let expected = try XCTUnwrap(MarkdownEditingCommands.insertBlock(kind, text: "Intro\n\n/", slashLocation: 7))
        buttons[kind.title]?.sendActions(for: .primaryActionTriggered)
        e.pump()
        XCTAssertEqual(e.text, expected.text, "the \"/\" is replaced by the block")
        XCTAssertEqual(e.rawSelection, expected.selection)
        XCTAssertTrue(blockMenuButtons(in: e).isEmpty, "choosing closes the menu")
    }

    func testSlashMenuInsertsACodeBlock() throws {
        let e = try editor("")
        e.type("/")
        let kind = MarkdownEditingCommands.BlockInsert.codeBlock
        let expected = try XCTUnwrap(MarkdownEditingCommands.insertBlock(kind, text: "/", slashLocation: 0))
        let button = try XCTUnwrap(blockMenuButtons(in: e)[kind.title])
        button.sendActions(for: .primaryActionTriggered)
        e.pump()
        XCTAssertEqual(e.text, expected.text)
        XCTAssertTrue(e.text.contains("```"))
        let afterInsert = e.fingerprint()
        e.forceFullRestyle()
        XCTAssertEqual(afterInsert, e.fingerprint(), firstDifference(afterInsert, e.fingerprint()))
    }

    func testSlashMenuInsertsATableAsAnAttachment() throws {
        let e = try editor("Intro\n\n")
        e.select(raw: NSRange(location: 7, length: 0))
        e.type("/")
        let expected = try XCTUnwrap(MarkdownEditingCommands.insertBlock(.table, text: "Intro\n\n/", slashLocation: 7))
        let button = try XCTUnwrap(blockMenuButtons(in: e)[MarkdownEditingCommands.BlockInsert.table.title])
        button.sendActions(for: .primaryActionTriggered)
        e.pump()
        XCTAssertEqual(e.text, expected.text)
        XCTAssertEqual(e.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1, "the inserted table is collapsed")
        XCTAssertEqual(swashRawMarkdown(from: e.storage), expected.text)
    }

    func testSlashMidSentenceDoesNotOpenTheMenu() throws {
        let e = try editor("and")
        e.caret(after: "and")
        e.type("/")
        XCTAssertEqual(e.text, "and/")
        XCTAssertTrue(blockMenuButtons(in: e).isEmpty)
    }

    func testTypingAfterSlashClosesTheMenuAndKeepsTheSlash() throws {
        let e = try editor("")
        e.type("/")
        XCTAssertFalse(blockMenuButtons(in: e).isEmpty)
        e.textView.dismissBlockMenu()
        e.pump()
        XCTAssertTrue(blockMenuButtons(in: e).isEmpty)
        XCTAssertEqual(e.text, "/")
    }

    // MARK: Tasks

    private func taskMarkers(in e: EditorHarness) -> [(range: NSRange, info: ListMarkerInfo)] {
        var result: [(NSRange, ListMarkerInfo)] = []
        e.storage.enumerateAttribute(.listMarker, in: NSRange(location: 0, length: e.storage.length), options: []) { value, range, _ in
            if let info = value as? ListMarkerInfo, info.isTask { result.append((range, info)) }
        }
        return result
    }

    func testTaskCheckboxHitTestingAndToggling() throws {
        let e = try editor("- [ ] buy milk\n- [x] done")
        var markers = taskMarkers(in: e)
        XCTAssertEqual(markers.map(\.info.isChecked), [false, true])
        guard let first = markers.first else { return }

        // The tap target: just left of the item's text, on its line
        let layoutManager = e.textView.layoutManager
        let contentGlyph = layoutManager.glyphIndexForCharacter(at: NSMaxRange(first.range))
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: contentGlyph, effectiveRange: nil)
        let contentX = lineRect.minX + layoutManager.location(forGlyphAt: contentGlyph).x
        let inset = e.textView.textContainerInset
        let onBox = CGPoint(x: contentX - 12 + inset.left, y: lineRect.midY + inset.top)
        XCTAssertEqual(e.textView.taskMarkerRange(at: onBox), first.range)
        let onText = CGPoint(x: contentX + 40 + inset.left, y: lineRect.midY + inset.top)
        XCTAssertNil(e.textView.taskMarkerRange(at: onText), "taps on the item's text don't toggle it")

        e.coordinator.toggleTask(markerRange: first.range, in: e.textView)
        e.pump()
        XCTAssertEqual(e.text, "- [x] buy milk\n- [x] done")
        markers = taskMarkers(in: e)
        XCTAssertEqual(markers.map(\.info.isChecked), [true, true])
        e.coordinator.toggleTask(markerRange: markers[1].range, in: e.textView)
        e.pump()
        XCTAssertEqual(e.text, "- [x] buy milk\n- [ ] done")
    }

    func testTaskToggleAfterAnAttachment() throws {
        let e = try editor("![img](x.png)\n\n- [ ] item")
        guard let marker = taskMarkers(in: e).first else { return XCTFail("no task marker") }
        e.coordinator.toggleTask(markerRange: marker.range, in: e.textView)
        e.pump()
        XCTAssertEqual(e.text, "![img](x.png)\n\n- [x] item")
    }

    func testListMarkerBulletKindClassification() {
        XCTAssertEqual(ListMarkerInfo(text: "•", indent: 0).bulletKind, .disc)
        XCTAssertEqual(ListMarkerInfo(text: "◦", indent: 0).bulletKind, .ring)
        XCTAssertEqual(ListMarkerInfo(text: "▪", indent: 0).bulletKind, .square)
        XCTAssertNil(ListMarkerInfo(text: "1.", indent: 0).bulletKind)
        XCTAssertNil(ListMarkerInfo(text: "☐", indent: 0).bulletKind)
        XCTAssertNil(ListMarkerInfo(text: "☑", indent: 0).bulletKind)

        let unchecked = ListMarkerInfo(text: "☐", indent: 0)
        XCTAssertTrue(unchecked.isTask)
        XCTAssertFalse(unchecked.isChecked)

        let checked = ListMarkerInfo(text: "☑", indent: 0)
        XCTAssertTrue(checked.isTask)
        XCTAssertTrue(checked.isChecked)
    }

    /// Markers are SF Symbols (#184): Reminders-style circles for tasks, the system's bullets by level.
    func testListMarkerSymbolChoice() {
        XCTAssertEqual(ListMarkerRenderer.symbolName(for: ListMarkerInfo(text: "☐", indent: 0)), "circle")
        XCTAssertEqual(ListMarkerRenderer.symbolName(for: ListMarkerInfo(text: "☑", indent: 0)), "checkmark.circle.fill")
        XCTAssertEqual(ListMarkerRenderer.symbolName(for: ListMarkerInfo(text: "•", indent: 0)), "circle.fill")
        XCTAssertEqual(ListMarkerRenderer.symbolName(for: ListMarkerInfo(text: "◦", indent: 0)), "circle")
        XCTAssertEqual(ListMarkerRenderer.symbolName(for: ListMarkerInfo(text: "▪", indent: 0)), "square.fill")
        XCTAssertNil(ListMarkerRenderer.symbolName(for: ListMarkerInfo(text: "1.", indent: 0)))
        XCTAssertNil(ListMarkerRenderer.symbolImage(for: ListMarkerInfo(text: "1.", indent: 0), font: .systemFont(ofSize: 17)))

        let font = UIFont.systemFont(ofSize: 17)
        for glyph in ["☐", "☑", "•", "◦", "▪"] {
            let image = ListMarkerRenderer.symbolImage(for: ListMarkerInfo(text: glyph, indent: 0), font: font)
            XCTAssertNotNil(image, "no SF Symbol for \(glyph)")
            XCTAssertTrue(image?.isSymbolImage == true, "\(glyph) isn't drawn with an SF Symbol")
        }

        // A checkbox is a circle about as tall as the text; a bullet is small, as in the system's lists
        let checkbox = ListMarkerRenderer.checkboxMetrics(for: font).size
        XCTAssertEqual(checkbox.width, checkbox.height, accuracy: 1.5)
        XCTAssertGreaterThan(checkbox.height, font.capHeight)
        XCTAssertLessThan(checkbox.height, font.lineHeight * 1.3)
        let disc = ListMarkerRenderer.symbolSize(for: ListMarkerInfo(text: "•", indent: 0), font: font)
        XCTAssertGreaterThan(disc.height, font.pointSize * 0.25)
        XCTAssertLessThan(disc.height, font.pointSize * 0.6)

        // Unticked markers use secondaryLabel, or label under Increase Contrast
        XCTAssertEqual(ListMarkerRenderer.neutralColor(for: UITraitCollection(accessibilityContrast: .normal)), .secondaryLabel)
        XCTAssertEqual(ListMarkerRenderer.neutralColor(for: UITraitCollection(accessibilityContrast: .high)), .label)
    }

    /// Each marker is drawn at its symbol's own size, and the checkbox tap target is centred on the circle.
    func testMarkerRectsMatchTheirSymbols() throws {
        let e = try editor("- [ ] task\n- [x] done\n- one\n  - two\n    - three\n1. first")
        let markers = markerRects(in: e)
        XCTAssertEqual(markers.count, 6)
        let bodyFont = try XCTUnwrap(e.storage.attribute(.font, at: (e.storage.string as NSString).range(of: "task").location, effectiveRange: nil) as? UIFont)
        for marker in markers where marker.info.isTask || marker.info.bulletKind != nil {
            let size = ListMarkerRenderer.symbolSize(for: marker.info, font: bodyFont)
            XCTAssertEqual(marker.rect.width, size.width, accuracy: 0.5, marker.info.text)
            XCTAssertEqual(marker.rect.height, size.height, accuracy: 0.5, marker.info.text)
            XCTAssertGreaterThan(marker.rect.midY, marker.lineRect.minY, marker.info.text)
            XCTAssertLessThan(marker.rect.midY, marker.lineRect.maxY, marker.info.text)
        }
        let inset = e.textView.textContainerInset
        for marker in markers where marker.info.isTask {
            let centre = CGPoint(x: marker.rect.midX + inset.left, y: marker.rect.midY + inset.top)
            XCTAssertEqual(e.textView.taskMarkerRange(at: centre), marker.range)
        }
    }

    func testCheckboxAndBulletAlignmentWithHeadings() throws {
        // Checkbox and bullet symbols scale with the line's font size
        let bodyFont = UIFont.systemFont(ofSize: 16)
        let h2Font = UIFont.systemFont(ofSize: 22, weight: .bold)
        let h1Font = UIFont.systemFont(ofSize: 28, weight: .bold)

        let bodyMetrics = ListMarkerRenderer.checkboxMetrics(for: bodyFont)
        let h2Metrics = ListMarkerRenderer.checkboxMetrics(for: h2Font)
        let h1Metrics = ListMarkerRenderer.checkboxMetrics(for: h1Font)

        XCTAssertGreaterThan(h1Metrics.size.height, h2Metrics.size.height)
        XCTAssertGreaterThan(h2Metrics.size.height, bodyMetrics.size.height)

        let bullet = ListMarkerInfo(text: "•", indent: 0)
        XCTAssertGreaterThan(ListMarkerRenderer.symbolSize(for: bullet, font: h1Font).height,
                             ListMarkerRenderer.symbolSize(for: bullet, font: bodyFont).height)

        // Verify vertical alignment calculations anchor visual center to capHeight
        let e = try editor("- [ ] Body item 1\n- [ ] Body item 2")
        let markers = taskMarkers(in: e)
        XCTAssertEqual(markers.count, 2)

        for item in markerRects(in: e) {
            XCTAssertGreaterThan(item.rect.midY, item.lineRect.minY)
            XCTAssertLessThan(item.rect.midY, item.lineRect.maxY)
        }
    }

    /// Every list marker with the rect it's drawn in and its line fragment, in text-container coordinates.
    private func markerRects(in e: EditorHarness) -> [(range: NSRange, info: ListMarkerInfo, rect: CGRect, lineRect: CGRect)] {
        guard let layout = e.textView.layoutManager as? StyledLayoutManager else {
            XCTFail("The editor doesn't use StyledLayoutManager")
            return []
        }
        var result: [(NSRange, ListMarkerInfo, CGRect, CGRect)] = []
        e.storage.enumerateAttribute(.listMarker, in: NSRange(location: 0, length: e.storage.length), options: []) { value, range, _ in
            guard let info = value as? ListMarkerInfo else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard let geometry = layout.listMarkerGeometry(forMarkerGlyphs: glyphs, indent: info.indent) else { return }
            result.append((range, info, ListMarkerRenderer.markerRect(for: info, geometry: geometry), geometry.lineRect))
        }
        return result
    }

    /// An empty item at the end of the document has no visible text to measure, so its marker must
    /// still be centred in its own line rather than drawn on the line above (#190).
    private func assertEmptyLastItemMarkerInsideItsLine(_ markdown: String, isTask: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let e = try editor(markdown)
        let markers = markerRects(in: e)
        XCTAssertEqual(markers.count, 2, file: file, line: line)
        guard let first = markers.first, let last = markers.last else { return }
        XCTAssertEqual(last.info.isTask, isTask, file: file, line: line)
        XCTAssertEqual(ListMarkerRenderer.symbolName(for: last.info), isTask ? "circle" : "circle.fill", file: file, line: line)
        XCTAssertGreaterThan(last.lineRect.minY, first.lineRect.minY, "the empty item should be on its own line", file: file, line: line)
        XCTAssertGreaterThanOrEqual(last.rect.minY, last.lineRect.minY - 0.5, file: file, line: line)
        XCTAssertLessThanOrEqual(last.rect.maxY, last.lineRect.maxY + 0.5, file: file, line: line)
        XCTAssertGreaterThan(last.rect.minY, first.rect.maxY, "the empty item's marker overlaps the item above", file: file, line: line)
        // Same size and column as a marker with text, since the body font stands in for the missing text
        XCTAssertEqual(last.rect.height, first.rect.height, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(last.rect.minX, first.rect.minX, accuracy: 1, file: file, line: line)
    }

    func testEmptyTaskItemAtDocumentEndDrawsCheckboxInsideItsLine() throws {
        try assertEmptyLastItemMarkerInsideItsLine("- [ ] first\n- [ ] ", isTask: true)
    }

    func testEmptyBulletItemAtDocumentEndDrawsBulletInsideItsLine() throws {
        try assertEmptyLastItemMarkerInsideItsLine("- first\n- ", isTask: false)
    }

    func testEmptyTaskItemCheckboxIsTappable() throws {
        let e = try editor("- [ ] first\n- [ ] ")
        guard let last = markerRects(in: e).last else { return XCTFail("no marker") }
        let inset = e.textView.textContainerInset
        let tap = CGPoint(x: last.rect.midX + inset.left, y: last.rect.midY + inset.top)
        XCTAssertEqual(e.textView.taskMarkerRange(at: tap), last.range)
    }

    func testCheckboxAndBulletAlignmentOnWrappedItems() throws {
        // Set a narrow frame so the line wraps
        let longText = "- [ ] This is a very long task item description that wraps onto multiple line fragments inside the text view container"
        let e = try editor(longText)
        let markers = taskMarkers(in: e)
        guard let first = markers.first else { return XCTFail("no task marker found") }

        let layout = e.textView.layoutManager
        let markerGlyphs = layout.glyphRange(forCharacterRange: first.range, actualCharacterRange: nil)
        let firstLineRect = layout.lineFragmentRect(forGlyphAt: markerGlyphs.location, effectiveRange: nil)

        // Find subsequent line fragment
        let lastChar = e.storage.length - 1
        let lastGlyph = layout.glyphIndexForCharacter(at: lastChar)
        let lastLineRect = layout.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)

        // Must wrap across multiple line fragments
        XCTAssertGreaterThan(lastLineRect.minY, firstLineRect.minY)

        // First line fragment should contain the marker
        let inset = e.textView.textContainerInset
        let contentGlyph = layout.glyphIndexForCharacter(at: NSMaxRange(first.range))
        let contentX = firstLineRect.minX + layout.location(forGlyphAt: contentGlyph).x

        // Tap on first line near checkbox should hit
        let onFirstLine = CGPoint(x: contentX - 12 + inset.left, y: firstLineRect.midY + inset.top)
        XCTAssertEqual(e.textView.taskMarkerRange(at: onFirstLine), first.range)

        // Tap on second line at marker's x column should NOT hit the first line's task marker
        let onSecondLine = CGPoint(x: contentX - 12 + inset.left, y: lastLineRect.midY + inset.top)
        XCTAssertNil(e.textView.taskMarkerRange(at: onSecondLine))
    }

    func testListMarkerContrastCompliance() {
        let lightTraits = UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: .light),
            UITraitCollection(accessibilityContrast: .normal)
        ])
        let darkTraits = UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: .dark),
            UITraitCollection(accessibilityContrast: .normal)
        ])
        let highContrastLightTraits = UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: .light),
            UITraitCollection(accessibilityContrast: .high)
        ])
        let highContrastDarkTraits = UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: .dark),
            UITraitCollection(accessibilityContrast: .high)
        ])

        let whiteBg = UIColor.white
        let darkBg = UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
        let paperBg = UIColor(red: 0.98, green: 0.97, blue: 0.95, alpha: 1.0)

        // Low contrast foreground color on white background (e.g. very pale blue)
        let paleColor = UIColor(red: 0.85, green: 0.90, blue: 0.98, alpha: 1.0)
        let adjustedOnWhite = ListMarkerRenderer.accessibleColor(for: paleColor, on: whiteBg, traits: lightTraits, minContrast: 3.0)

        let (bgR, bgG, bgB, _) = ListMarkerRenderer.rgbaComponents(for: whiteBg, traits: lightTraits)
        let (fgR, fgG, fgB, _) = ListMarkerRenderer.rgbaComponents(for: adjustedOnWhite, traits: lightTraits)
        let bgLum = ListMarkerRenderer.relativeLuminance(r: bgR, g: bgG, b: bgB)
        let fgLum = ListMarkerRenderer.relativeLuminance(r: fgR, g: fgG, b: fgB)
        let contrastOnWhite = ListMarkerRenderer.contrastRatio(bgLum, fgLum)
        XCTAssertGreaterThanOrEqual(contrastOnWhite, 3.0)

        // Low contrast foreground color on dark background (e.g. very dark navy)
        let darkNavy = UIColor(red: 0.08, green: 0.10, blue: 0.18, alpha: 1.0)
        let adjustedOnDark = ListMarkerRenderer.accessibleColor(for: darkNavy, on: darkBg, traits: darkTraits, minContrast: 3.0)

        let (bgDarkR, bgDarkG, bgDarkB, _) = ListMarkerRenderer.rgbaComponents(for: darkBg, traits: darkTraits)
        let (fgDarkR, fgDarkG, fgDarkB, _) = ListMarkerRenderer.rgbaComponents(for: adjustedOnDark, traits: darkTraits)
        let bgDarkLum = ListMarkerRenderer.relativeLuminance(r: bgDarkR, g: bgDarkG, b: bgDarkB)
        let fgDarkLum = ListMarkerRenderer.relativeLuminance(r: fgDarkR, g: fgDarkG, b: fgDarkB)
        let contrastOnDark = ListMarkerRenderer.contrastRatio(bgDarkLum, fgDarkLum)
        XCTAssertGreaterThanOrEqual(contrastOnDark, 3.0)

        // High contrast mode verification
        let highContrastColor = ListMarkerRenderer.accessibleColor(for: UIColor.secondaryLabel, on: whiteBg, traits: highContrastLightTraits, minContrast: 3.0)
        let (hcFgR, hcFgG, hcFgB, _) = ListMarkerRenderer.rgbaComponents(for: highContrastColor, traits: highContrastLightTraits)
        let hcFgLum = ListMarkerRenderer.relativeLuminance(r: hcFgR, g: hcFgG, b: hcFgB)
        XCTAssertGreaterThanOrEqual(ListMarkerRenderer.contrastRatio(bgLum, hcFgLum), 3.0)

        // Paper theme verification
        let adjustedOnPaper = ListMarkerRenderer.accessibleColor(for: paleColor, on: paperBg, traits: lightTraits, minContrast: 3.0)
        let (paperR, paperG, paperB, _) = ListMarkerRenderer.rgbaComponents(for: paperBg, traits: lightTraits)
        let (paperFgR, paperFgG, paperFgB, _) = ListMarkerRenderer.rgbaComponents(for: adjustedOnPaper, traits: lightTraits)
        let paperBgLum = ListMarkerRenderer.relativeLuminance(r: paperR, g: paperG, b: paperB)
        let paperFgLum = ListMarkerRenderer.relativeLuminance(r: paperFgR, g: paperFgG, b: paperFgB)
        XCTAssertGreaterThanOrEqual(ListMarkerRenderer.contrastRatio(paperBgLum, paperFgLum), 3.0)
    }

    func testDynamicTypeScaling() {
        let sizes: [CGFloat] = [12, 14, 16, 20, 24, 32, 40]
        var previousBoxSize: CGFloat = 0
        var previousBulletSize: CGFloat = 0

        for size in sizes {
            let font = UIFont.systemFont(ofSize: size)
            let checkbox = ListMarkerRenderer.checkboxMetrics(for: font)
            let bullet = ListMarkerRenderer.symbolSize(for: ListMarkerInfo(text: "•", indent: 0), font: font).height

            // Monotonically non-decreasing
            XCTAssertGreaterThanOrEqual(checkbox.size.height, previousBoxSize)
            XCTAssertGreaterThanOrEqual(bullet, previousBulletSize)

            // At least the HIG's 44 pt tap target
            XCTAssertGreaterThanOrEqual(checkbox.hitTarget, 44.0)

            previousBoxSize = checkbox.size.height
            previousBulletSize = bullet
        }
    }

    func testStructuralEditsAreUndoable() throws {
        let e = try editor("- one")
        e.caret(after: "one")
        e.pressReturn()
        XCTAssertEqual(e.text, "- one\n- ")
        let undoManager = try XCTUnwrap(e.textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        e.pump()
        XCTAssertEqual(e.text, "- one")
    }

    // MARK: - Block decorations (GOTCHAS #53)

    /// Raw ranges (as storage paragraphs) carrying `.blockDecorations`, merged.
    private func decoratedParagraphs(in e: EditorHarness) -> [(range: NSRange, decorations: [BlockDecoration])] {
        var result: [(NSRange, [BlockDecoration])] = []
        let ns = e.storage.string as NSString
        var location = 0
        while location < ns.length {
            let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
            let decorations = e.storage.attribute(.blockDecorations, at: paragraph.location, effectiveRange: nil) as? [BlockDecoration] ?? []
            result.append((paragraph, decorations))
            location = NSMaxRange(paragraph)
        }
        return result
    }

    func testBlockDecorationsCoverTheirParagraphs() throws {
        let markdown = "Intro\n\n> quote one\n> quote two\n\nMiddle\n\n```swift\nlet x = 1\nlet y = 2\n```\n\n---\n\nEnd"
        let e = try editor(markdown)
        let ns = e.storage.string as NSString
        let paragraphs = decoratedParagraphs(in: e)
        func decorations(of text: String) -> [BlockDecoration] {
            paragraphs.first { ns.substring(with: $0.range).contains(text) }?.decorations ?? []
        }
        XCTAssertTrue(decorations(of: "Intro").isEmpty)
        XCTAssertTrue(decorations(of: "Middle").isEmpty)
        XCTAssertTrue(decorations(of: "End").isEmpty)
        let quoteOne = decorations(of: "quote one"), quoteTwo = decorations(of: "quote two")
        XCTAssertEqual(quoteOne.map(\.kind), [.box])
        XCTAssertTrue(quoteOne.first === quoteTwo.first, "one box over the whole quote")
        let code = decorations(of: "let x"), code2 = decorations(of: "let y")
        XCTAssertEqual(code.map(\.kind), [.box])
        XCTAssertTrue(code.first === code2.first)
        XCTAssertFalse(code.first === quoteOne.first)
        XCTAssertEqual(decorations(of: "---").map(\.kind), [.rule])

        // Text inside a box is inset past its left edge (border and padding)
        let quoteIndex = ns.range(of: "quote one").location
        let quoteStyle = try XCTUnwrap(e.storage.attribute(.paragraphStyle, at: quoteIndex, effectiveRange: nil) as? NSParagraphStyle)
        let box = try XCTUnwrap(quoteOne.first)
        XCTAssertGreaterThanOrEqual(quoteStyle.headIndent, box.left + box.leftBorderWidth)
        XCTAssertLessThan(quoteStyle.tailIndent, 0, "the box's right inset")
    }

    func testBoxPaddingBecomesParagraphSpacing() throws {
        let markdown = "Intro\n\n> one\n> two\n> three\n\nEnd"
        let e = try editor(markdown)
        let ns = e.storage.string as NSString
        func style(of text: String) throws -> NSParagraphStyle {
            let location = ns.range(of: text).location
            XCTAssertNotEqual(location, NSNotFound)
            return try XCTUnwrap(e.storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)
        }
        let box = try XCTUnwrap((e.storage.attribute(.blockDecorations, at: ns.range(of: "one").location, effectiveRange: nil) as? [BlockDecoration])?.first)
        XCTAssertGreaterThan(box.padding, 0)
        let first = try style(of: "one"), middle = try style(of: "two"), last = try style(of: "three")
        XCTAssertGreaterThanOrEqual(first.paragraphSpacingBefore, box.padding, "top padding before the first paragraph")
        XCTAssertGreaterThanOrEqual(last.paragraphSpacing, box.padding, "bottom padding after the last paragraph")
        XCTAssertLessThan(middle.paragraphSpacingBefore, box.padding, "no padding between a box's paragraphs")
        XCTAssertLessThan(middle.paragraphSpacing, box.padding)
    }

    func testNestedBoxesAreOutermostFirst() throws {
        let e = try editor("> outer\n>\n> ```\n> code\n> ```")
        let ns = e.storage.string as NSString
        let outer = e.storage.attribute(.blockDecorations, at: ns.range(of: "outer").location, effectiveRange: nil) as? [BlockDecoration] ?? []
        let inner = e.storage.attribute(.blockDecorations, at: ns.range(of: "code").location, effectiveRange: nil) as? [BlockDecoration] ?? []
        XCTAssertEqual(outer.count, 1)
        XCTAssertEqual(inner.count, 2)
        XCTAssertTrue(inner.first === outer.first, "the quote's box comes first")
        if inner.count == 2 { XCTAssertGreaterThan(inner[1].left, inner[0].left, "the inner box sits inside the outer one") }
    }

    func testDecorationsAfterIncrementalEditMatchFullRestyle() throws {
        let e = try editor("> quote\n\nText\n\n```\ncode\n```")
        e.caret(after: "quote")
        e.type(" more")
        e.caret(after: "code")
        e.type("\nline")
        let incremental = e.fingerprint()
        e.forceFullRestyle()
        XCTAssertEqual(incremental, e.fingerprint(), firstDifference(incremental, e.fingerprint()))
    }

    // MARK: - Pointer and keyboard navigation for code badges and block menu

    func testCodeBadgeButtonsHavePointerInteractionAndMenu() throws {
        let e = try editor("```swift\nlet x = 1\n```")
        e.textView.layoutSubviews()
        e.pump()
        XCTAssertEqual(e.textView.codeBadgeButtons.count, 1)
        let button = e.textView.codeBadgeButtons[0]
        XCTAssertFalse(button.isHidden)
        XCTAssertTrue(button.isPointerInteractionEnabled)
        XCTAssertNotNil(button.menu)
        XCTAssertTrue(button.accessibilityLabel?.contains("Swift") == true)
        XCTAssertEqual(button.accessibilityHint, "Double-tap or click to choose code language")
    }

    func testEditMenuOffersCodeLanguageForFencedCodeBlock() throws {
        let e = try editor("```swift\nlet x = 1\n```")
        e.caret(after: "let x")
        let textRange = try XCTUnwrap(e.textView.selectedTextRange)
        let menu = e.textView.editMenu(for: textRange, suggestedActions: [])
        let langMenu = menu?.children.compactMap { $0 as? UIMenu }.first(where: { $0.title == "Code Language" })
        XCTAssertNotNil(langMenu, "editMenu should include a 'Code Language' submenu when caret is inside a code block")

        let allActions: [UIAction] = (langMenu?.children ?? []).flatMap { item -> [UIAction] in
            if let action = item as? UIAction { return [action] }
            if let sub = item as? UIMenu { return sub.children.compactMap { $0 as? UIAction } }
            return []
        }
        let pythonAction = allActions.first(where: { $0.title == "Python" })
        XCTAssertNotNil(pythonAction)

        e.textView.coordinator?.setCodeLanguage("python", atStorageLocation: 0, in: e.textView)
        e.pump()
        XCTAssertTrue(e.text.hasPrefix("```python\n"))
    }

    func testBlockMenuViewControllerKeyboardNavigation() throws {
        var chosenKind: MarkdownEditingCommands.BlockInsert?
        let menu = BlockMenuViewController { kind in
            chosenKind = kind
        }
        XCTAssertEqual(menu.selectedIndex, 0)

        menu.beginAppearanceTransition(true, animated: false)
        menu.endAppearanceTransition()
        XCTAssertEqual(menu.selectedIndex, 0)

        // Down arrow advances selection
        menu.selectNext()
        XCTAssertEqual(menu.selectedIndex, 1)

        // Up arrow moves back
        menu.selectPrevious()
        XCTAssertEqual(menu.selectedIndex, 0)

        // Up arrow wraps to end
        menu.selectPrevious()
        XCTAssertEqual(menu.selectedIndex, menu.kinds.count - 1)

        // Down arrow wraps to start
        menu.selectNext()
        XCTAssertEqual(menu.selectedIndex, 0)

        // Return triggers selection
        menu.chooseSelected()
        XCTAssertEqual(chosenKind, menu.kinds[0])

        // Table cell has hoverStyle configured
        let cell = menu.tableView(menu.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertNotNil(cell.hoverStyle)
    }

    func testStyledUITextViewKeyCommandsInBlockMenu() throws {
        let e = try editor("Text\n\n")
        e.host.traitOverrides.horizontalSizeClass = .regular
        e.window.layoutIfNeeded()

        var chosenKind: MarkdownEditingCommands.BlockInsert?
        e.textView.presentBlockMenu { kind in
            chosenKind = kind
        }

        let keyCommands = try XCTUnwrap(e.textView.keyCommands)
        let inputs = keyCommands.map(\.input)
        XCTAssertTrue(inputs.contains(UIKeyCommand.inputDownArrow))
        XCTAssertTrue(inputs.contains(UIKeyCommand.inputUpArrow))
        XCTAssertTrue(inputs.contains("\r"))
        XCTAssertTrue(inputs.contains(UIKeyCommand.inputEscape))

        if let menu = e.textView.blockMenuPopover as? BlockMenuViewController {
            XCTAssertEqual(menu.selectedIndex, 0)
            e.textView.handleBlockMenuDown(UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(StyledUITextView.handleBlockMenuDown(_:))))
            XCTAssertEqual(menu.selectedIndex, 1)

            e.textView.handleBlockMenuUp(UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(StyledUITextView.handleBlockMenuUp(_:))))
            XCTAssertEqual(menu.selectedIndex, 0)

            e.textView.handleBlockMenuReturn(UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(StyledUITextView.handleBlockMenuReturn(_:))))
            XCTAssertEqual(chosenKind, menu.kinds[0])
        }

        // Dismiss closes popover
        e.textView.presentBlockMenu { _ in }
        XCTAssertNotNil(e.textView.blockMenuPopover)
        e.textView.handleBlockMenuEscape(UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(StyledUITextView.handleBlockMenuEscape(_:))))
        XCTAssertNil(e.textView.blockMenuPopover)
    }

    // MARK: - Focus mode, typewriter scrolling, distraction-free & note links (#57)

    func testFocusModeDimsOutsideCurrentParagraphOrSentence() throws {
        let markdown = "First paragraph here.\n\nSecond paragraph. Another sentence here.\n\nThird paragraph."
        let e = try editor(markdown)
        let layoutManager = try XCTUnwrap(e.textView.layoutManager as? StyledLayoutManager)
        XCTAssertNil(layoutManager.focusedCharacterRange)

        // Paragraph focus on the second paragraph
        e.caret(after: "Second")
        e.setWritingOptions(WritingOptions(focus: .paragraph))
        let ns = e.storage.string as NSString
        let secondPara = ns.paragraphRange(for: ns.range(of: "Second paragraph"))
        XCTAssertEqual(layoutManager.focusedCharacterRange, secondPara)
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "First").location), StyledLayoutManager.unfocusedAlpha)
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "Second").location), 1)
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "Another sentence").location), 1)
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "Third").location), StyledLayoutManager.unfocusedAlpha)

        // Sentence focus narrows to the current sentence within the second paragraph
        e.setWritingOptions(WritingOptions(focus: .sentence))
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "Second").location), 1)
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "Another sentence").location), StyledLayoutManager.unfocusedAlpha)

        // Moving the selection updates the focused sentence
        e.caret(after: "Another")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "Second").location), StyledLayoutManager.unfocusedAlpha)
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "Another").location), 1)

        // Turning Focus Mode off clears the focused range
        e.setWritingOptions(WritingOptions(focus: nil))
        XCTAssertNil(layoutManager.focusedCharacterRange)
        XCTAssertEqual(layoutManager.focusAlpha(for: ns.range(of: "First").location), 1)
    }

    func testTypewriterScrollingAndDistractionFreeFormattingBar() throws {
        let lines = (1...40).map { "Line \($0) of the document." }.joined(separator: "\n\n")
        let e = try editor(lines)
        XCTAssertNotNil(e.textView.inputAccessoryView, "formatting bar is installed by default")
        XCTAssertEqual(e.textView.textContainerInset.top, 20)

        // Distraction-free + typewriter scrolling
        e.setWritingOptions(WritingOptions(typewriter: true, readableColumn: true, columnWidth: 200), formattingEnabled: false)
        XCTAssertNil(e.textView.inputAccessoryView, "distraction-free mode hides the formatting bar")
        XCTAssertEqual(e.textView.textContainerInset.top, (e.textView.bounds.height / 2).rounded(), "typewriter scrolling adds vertical margin")
        XCTAssertGreaterThan(e.textView.textContainerInset.left, 14, "readable column insets the sides when wider than the column")

        // The harness leaves the caret at the end of the text, so start from the top explicitly
        e.select(raw: NSRange(location: 0, length: 0))
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        let offsetNearTop = e.textView.contentOffset.y
        e.caret(after: "Line 25")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertGreaterThan(e.textView.contentOffset.y, offsetNearTop + 100, "typewriter scrolling scrolls to keep the caret centred")
        let caret = e.textView.caretRect(for: try XCTUnwrap(e.textView.selectedTextRange).end)
        let insets = e.textView.adjustedContentInset
        let visibleMidY = e.textView.contentOffset.y + insets.top + (e.textView.bounds.height - insets.top - insets.bottom) / 2
        XCTAssertEqual(caret.midY, visibleMidY, accuracy: 30, "the caret's line sits in the middle of the visible area")

        // Exiting distraction-free restores the formatting bar
        e.setWritingOptions(WritingOptions(), formattingEnabled: true)
        XCTAssertNotNil(e.textView.inputAccessoryView)
        XCTAssertEqual(e.textView.textContainerInset.top, 20)
    }

    func testRelativeAndWikiNoteLinksResolveInFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SwashNoteLinks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let indexURL = folder.appendingPathComponent("Index.md")
        let otherURL = folder.appendingPathComponent("Other.md")
        let ideasURL = folder.appendingPathComponent("Ideas.md")
        let markdown = "See [other](Other.md) and [[Ideas]] for more."
        try markdown.write(to: indexURL, atomically: true, encoding: .utf8)
        try "# Other\n".write(to: otherURL, atomically: true, encoding: .utf8)
        try "# Ideas\n".write(to: ideasURL, atomically: true, encoding: .utf8)

        let e = try editor(markdown)
        e.setWritingOptions(WritingOptions(), baseURL: indexURL)

        let ns = markdown as NSString
        let relativePos = NSRange(location: ns.range(of: "other").location + 1, length: 0)
        XCTAssertEqual(e.textView.noteURL(at: relativePos)?.standardizedFileURL, otherURL.standardizedFileURL)

        let wikiPos = NSRange(location: ns.range(of: "Ideas").location + 1, length: 0)
        XCTAssertEqual(e.textView.noteURL(at: wikiPos)?.standardizedFileURL, ideasURL.standardizedFileURL)
    }

    func testConflictResolutionChoicesAndKeepCurrent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SwashConflicts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let fileURL = folder.appendingPathComponent("Note.md")
        try "# Current\n\nBody text.".write(to: fileURL, atomically: true, encoding: .utf8)

        XCTAssertTrue(DocumentConflicts.unresolved(at: fileURL).isEmpty)
        let choices = DocumentConflicts.choices(at: fileURL)
        XCTAssertEqual(choices.count, 1)
        XCTAssertEqual(choices.first?.title, "This Version")
        XCTAssertNil(try DocumentConflicts.resolve(at: fileURL, keeping: choices.first?.version))
    }

    func testSanitizedDeviceName() {
        XCTAssertEqual(DocumentConflicts.sanitizedDeviceName(nil), "other device")
        XCTAssertEqual(DocumentConflicts.sanitizedDeviceName(""), "other device")
        XCTAssertEqual(DocumentConflicts.sanitizedDeviceName("   \n\t  "), "other device")
        XCTAssertEqual(DocumentConflicts.sanitizedDeviceName("iPad"), "iPad")
        XCTAssertEqual(DocumentConflicts.sanitizedDeviceName("Jack's MacBook Pro"), "Jack's MacBook Pro")
        XCTAssertEqual(DocumentConflicts.sanitizedDeviceName("iPhone/Work"), "iPhoneWork")
        XCTAssertEqual(DocumentConflicts.sanitizedDeviceName("device:1?*<test>"), "device1test")
        XCTAssertEqual(DocumentConflicts.sanitizedDeviceName("/:\\?%*|\"<>"), "other device")
    }

    func testUniqueURLCollisionResolution() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SwashUniqueURL-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let firstURL = DocumentConflicts.uniqueURL(in: folder, name: "Note (from iPad)", extension: "md")
        XCTAssertEqual(firstURL.lastPathComponent, "Note (from iPad).md")
        try "test".write(to: firstURL, atomically: true, encoding: .utf8)

        let secondURL = DocumentConflicts.uniqueURL(in: folder, name: "Note (from iPad)", extension: "md")
        XCTAssertEqual(secondURL.lastPathComponent, "Note (from iPad) 2.md")
        try "test".write(to: secondURL, atomically: true, encoding: .utf8)

        let thirdURL = DocumentConflicts.uniqueURL(in: folder, name: "Note (from iPad)", extension: "md")
        XCTAssertEqual(thirdURL.lastPathComponent, "Note (from iPad) 3.md")

        let noExt1 = DocumentConflicts.uniqueURL(in: folder, name: "Plain", extension: "")
        XCTAssertEqual(noExt1.lastPathComponent, "Plain")
        try "test".write(to: noExt1, atomically: true, encoding: .utf8)

        let noExt2 = DocumentConflicts.uniqueURL(in: folder, name: "Plain", extension: "")
        XCTAssertEqual(noExt2.lastPathComponent, "Plain 2")
    }

    func testResolveKeepingBothWithoutConflictsReturnsEmpty() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SwashConflictsBoth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let fileURL = folder.appendingPathComponent("Document.md")
        try "# Text".write(to: fileURL, atomically: true, encoding: .utf8)

        let createdURLs = try DocumentConflicts.resolveKeepingBoth(at: fileURL)
        XCTAssertTrue(createdURLs.isEmpty)
    }

    // MARK: - Caret size (SWA-64 / #186)

    func testCaretRectHeightMatchesVisibleTextAndNeverCollapsesToDot() throws {
        let markdown = "# Heading\n\nIntro with **bold** and *italic* text.\n\n- List item\n\n"
        let e = try editor(markdown)

        func caretRectAt(raw: NSRange) throws -> CGRect {
            e.select(raw: raw)
            let pos = try XCTUnwrap(e.textView.selectedTextRange?.start)
            return e.textView.caretRect(for: pos)
        }

        let baseHeight = e.coordinator.baseFont.lineHeight

        // 1. Heading: at start of heading, caret height matches heading font line height (~28+ pt)
        // and is never a dot (< 5 pt) or stretched by paragraphSpacingBefore
        let headingRange = (markdown as NSString).range(of: "Heading")
        let headingCaret = try caretRectAt(raw: NSRange(location: headingRange.location, length: 0))
        let headingFont = try XCTUnwrap(e.storage.attribute(.font, at: e.coordinator.storageRange(forRaw: headingRange, in: e.textView).location, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(headingCaret.height, headingFont.lineHeight, accuracy: 0.5, "caret at heading matches heading line height")
        XCTAssertGreaterThan(headingCaret.height, baseHeight, "heading caret is larger than body text")

        // 2. Empty line between heading and body: matches baseFont line height, never heading height or dot
        let emptyLine1Location = (markdown as NSString).range(of: "\n\nIntro").location + 1
        let emptyLineCaret = try caretRectAt(raw: NSRange(location: emptyLine1Location, length: 0))
        XCTAssertEqual(emptyLineCaret.height, baseHeight, accuracy: 0.5, "caret on empty line matches body font line height")

        // 3. Normal body text: matches baseFont line height
        let bodyRange = (markdown as NSString).range(of: "Intro with")
        let bodyCaret = try caretRectAt(raw: NSRange(location: bodyRange.location, length: 0))
        XCTAssertEqual(bodyCaret.height, baseHeight, accuracy: 0.5, "caret in body text matches body font line height")

        // 4. Next to bold markers: **bold**
        let boldRange = (markdown as NSString).range(of: "bold")
        // Just before "bold" (at or next to the leading ** marker)
        let boldStartCaret = try caretRectAt(raw: NSRange(location: boldRange.location, length: 0))
        XCTAssertEqual(boldStartCaret.height, baseHeight, accuracy: 0.5, "caret next to bold marker matches body text")
        XCTAssertGreaterThan(boldStartCaret.height, 10, "caret is never a collapsed dot")
        // Just after "bold" (next to trailing ** marker)
        let boldEndCaret = try caretRectAt(raw: NSRange(location: NSMaxRange(boldRange), length: 0))
        XCTAssertEqual(boldEndCaret.height, baseHeight, accuracy: 0.5, "caret after bold matches body text")

        // 5. Next to italic markers: *italic*
        let italicRange = (markdown as NSString).range(of: "italic")
        let italicStartCaret = try caretRectAt(raw: NSRange(location: italicRange.location, length: 0))
        XCTAssertEqual(italicStartCaret.height, baseHeight, accuracy: 0.5, "caret next to italic marker matches body text")
        let italicEndCaret = try caretRectAt(raw: NSRange(location: NSMaxRange(italicRange), length: 0))
        XCTAssertEqual(italicEndCaret.height, baseHeight, accuracy: 0.5, "caret after italic matches body text")

        // 6. List item: next to hidden prefix marker "- "
        let listRange = (markdown as NSString).range(of: "List item")
        let listCaret = try caretRectAt(raw: NSRange(location: listRange.location, length: 0))
        XCTAssertEqual(listCaret.height, baseHeight, accuracy: 0.5, "caret at list item matches body text")
        XCTAssertGreaterThan(listCaret.height, 10, "caret at list item is never a dot")

        // 7. Trailing empty line at end of document
        let trailingCaret = try caretRectAt(raw: NSRange(location: (markdown as NSString).length, length: 0))
        XCTAssertEqual(trailingCaret.height, baseHeight, accuracy: 0.5, "caret at trailing empty line matches body text")

        // 8. Empty document
        let emptyDoc = try editor("")
        let emptyPos = try XCTUnwrap(emptyDoc.textView.position(from: emptyDoc.textView.beginningOfDocument, offset: 0))
        let emptyDocCaret = emptyDoc.textView.caretRect(for: emptyPos)
        XCTAssertEqual(emptyDocCaret.height, emptyDoc.coordinator.baseFont.lineHeight, accuracy: 0.5, "caret in empty document matches body font line height")
    }

    // MARK: - List formatting commands (SWA-68 / #190)

    private func listMarkers(in e: EditorHarness) -> [(range: NSRange, info: ListMarkerInfo)] {
        var result: [(NSRange, ListMarkerInfo)] = []
        e.storage.enumerateAttribute(.listMarker, in: NSRange(location: 0, length: e.storage.length), options: []) { value, range, _ in
            if let info = value as? ListMarkerInfo { result.append((range, info)) }
        }
        return result
    }

    func testChoosingEachListTypeOnAnEmptyLineAppliesImmediatelyAndTogglesOff() throws {
        let cases: [(command: FormatCommand, marker: String, glyph: String)] = [
            (.bulletList, "- ", "•"),
            (.numberedList, "1. ", "1."),
            (.taskList, "- [ ] ", "☐"),
        ]

        for item in cases {
            // 1. Empty document / single empty line
            let empty = try editor("")
            empty.textView.invokeFormatCommand(item.command)
            XCTAssertEqual(empty.text, item.marker, "\(item.command) on empty line inserts \(item.marker.debugDescription) immediately")
            XCTAssertEqual(empty.rawSelection, NSRange(location: (item.marker as NSString).length, length: 0), "caret sits after the marker")
            XCTAssertEqual(empty.textView.selectedRange, NSRange(location: (item.marker as NSString).length, length: 0))
            XCTAssertEqual(listMarkers(in: empty).map(\.info.text), [item.glyph], "marker is styled synchronously without waiting for the next keystroke")
            XCTAssertTrue(empty.textView.activeFormats.contains(item.command), "format button shows active on the empty list item")

            // Caret rect on the empty list item has body line height and sits at the line's baseline
            let caretPos = try XCTUnwrap(empty.textView.selectedTextRange?.end)
            let caretRect = empty.textView.caretRect(for: caretPos)
            XCTAssertEqual(caretRect.height, empty.coordinator.baseFont.lineHeight, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(caretRect.minY, empty.textView.textContainerInset.top - 1)

            // Picking the same list type again on the empty item removes the list (toggle)
            empty.textView.invokeFormatCommand(item.command)
            XCTAssertEqual(empty.text, "", "picking \(item.command) again removes the marker")
            XCTAssertEqual(empty.rawSelection, NSRange(location: 0, length: 0))
            XCTAssertTrue(listMarkers(in: empty).isEmpty, "list marker attribute is removed immediately")
            XCTAssertFalse(empty.textView.activeFormats.contains(item.command))

            // 2. Empty line between paragraphs, followed by typing into the new item
            let between = try editor("First\n\nLast")
            between.select(raw: NSRange(location: 6, length: 0))
            between.textView.invokeFormatCommand(item.command)
            let expectedEmptyMid = "First\n\(item.marker)\nLast"
            XCTAssertEqual(between.text, expectedEmptyMid, "\(item.command) on blank middle line")
            XCTAssertEqual(between.rawSelection, NSRange(location: 6 + (item.marker as NSString).length, length: 0))
            XCTAssertEqual(listMarkers(in: between).map(\.info.text), [item.glyph], "marker is styled immediately on middle line")
            XCTAssertTrue(between.textView.activeFormats.contains(item.command))

            between.type("Item text")
            XCTAssertEqual(between.text, "First\n\(item.marker)Item text\nLast", "next typed text lands inside the list item")
            XCTAssertEqual(listMarkers(in: between).map(\.info.text), [item.glyph])
        }
    }

    func testChoosingEachListTypeOnALineWithTextAppliesImmediatelyAndTogglesOff() throws {
        let cases: [(command: FormatCommand, marker: String, glyph: String)] = [
            (.bulletList, "- ", "•"),
            (.numberedList, "1. ", "1."),
            (.taskList, "- [ ] ", "☐"),
        ]

        for item in cases {
            let e = try editor("Buy groceries")
            e.caret(after: "Buy")
            let initialCaret = e.rawSelection.location

            e.textView.invokeFormatCommand(item.command)
            let markerLen = (item.marker as NSString).length
            XCTAssertEqual(e.text, "\(item.marker)Buy groceries", "\(item.command) on line with text")
            XCTAssertEqual(e.rawSelection, NSRange(location: initialCaret + markerLen, length: 0), "caret stays at the same place in the text")
            XCTAssertEqual(listMarkers(in: e).map(\.info.text), [item.glyph], "marker is styled synchronously")
            XCTAssertTrue(e.textView.activeFormats.contains(item.command), "format button shows active")

            // Picking the same list type again removes the list (toggle)
            e.textView.invokeFormatCommand(item.command)
            XCTAssertEqual(e.text, "Buy groceries", "picking \(item.command) again toggles the list off")
            XCTAssertEqual(e.rawSelection, NSRange(location: initialCaret, length: 0))
            XCTAssertTrue(listMarkers(in: e).isEmpty)
            XCTAssertFalse(e.textView.activeFormats.contains(item.command))
        }
    }

    func testSwitchingBetweenListTypesOnEmptyAndNonEmptyLines() throws {
        let e = try editor("")
        e.textView.invokeFormatCommand(.bulletList)
        XCTAssertEqual(e.text, "- ")
        XCTAssertEqual(listMarkers(in: e).map(\.info.text), ["•"])

        // Switch empty bullet item directly to numbered, then to task list
        e.textView.invokeFormatCommand(.numberedList)
        XCTAssertEqual(e.text, "1. ")
        XCTAssertEqual(e.rawSelection, NSRange(location: 3, length: 0))
        XCTAssertEqual(listMarkers(in: e).map(\.info.text), ["1."])
        XCTAssertTrue(e.textView.activeFormats.contains(.numberedList))
        XCTAssertFalse(e.textView.activeFormats.contains(.bulletList))

        e.textView.invokeFormatCommand(.taskList)
        XCTAssertEqual(e.text, "- [ ] ")
        XCTAssertEqual(e.rawSelection, NSRange(location: 6, length: 0))
        XCTAssertEqual(listMarkers(in: e).map(\.info.text), ["☐"])
        XCTAssertTrue(e.textView.activeFormats.contains(.taskList))

        // Type text and switch back to bullet list
        e.type("milk")
        XCTAssertEqual(e.text, "- [ ] milk")
        e.textView.invokeFormatCommand(.bulletList)
        XCTAssertEqual(e.text, "- milk")
        XCTAssertEqual(listMarkers(in: e).map(\.info.text), ["•"])
    }

    // MARK: - Insert Affordance Overlay (SWA-94)

    /// The affordance's idle delay plus room for the timer to fire.
    static let affordanceWait = StyledTextView.Coordinator.insertAffordanceDelay + 0.1

    func testInsertAffordanceRevealsAfterDebounceOnEmptyLine() throws {
        let e = try editor("Hello\n\nWorld")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)

        // Caret on the empty middle line
        e.select(raw: NSRange(location: 6, length: 0))
        e.pump(0.1)

        // Before debounce finishes, affordance shouldn't be visible
        if let button = e.textView.insertAffordanceButton {
            XCTAssertTrue(button.isHidden || button.alpha == 0, "Affordance should not be visible immediately")
        }

        // Wait for 750ms debounce (plus buffer)
        e.waitForInsertAffordance()

        let button = try XCTUnwrap(e.textView.insertAffordanceButton, "Affordance button must exist after debounce")
        XCTAssertFalse(button.isHidden, "Affordance button should be visible")
        XCTAssertEqual(button.alpha, 1.0, accuracy: 0.05, "Affordance button alpha should be 1.0")

        // The button sits just after the caret, on its line (#382)
        let caret = e.textView.caretRect(for: e.textView.selectedTextRange!.start)
        XCTAssertEqual(button.frame.minX, caret.maxX + 12, accuracy: 2.0)
        XCTAssertEqual(button.center.y, caret.midY, accuracy: 2.0)
    }

    func testInsertAffordanceDoesNotShowOnNonEmptyLine() throws {
        let e = try editor("Hello\nWorld")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)

        // Move caret to non-empty line
        e.select(raw: NSRange(location: 2, length: 0))
        e.pump(0.1)

        // Wait beyond debounce
        e.pump(0.85)

        if let button = e.textView.insertAffordanceButton {
            XCTAssertTrue(button.isHidden || button.alpha == 0, "Affordance must not show on a non-empty line")
        }
    }

    func testInsertAffordanceHidesImmediatelyOnTyping() throws {
        let e = try editor("")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)
        e.select(raw: NSRange(location: 0, length: 0))
        e.waitForInsertAffordance()

        let button = try XCTUnwrap(e.textView.insertAffordanceButton)
        XCTAssertFalse(button.isHidden)

        // Type a character
        e.type("a")

        XCTAssertTrue(button.isHidden, "Affordance must hide immediately upon typing")
        XCTAssertEqual(button.alpha, 0, "Affordance alpha must be 0 immediately upon typing")
    }

    func testInsertAffordanceHidesOnSelectionChange() throws {
        let e = try editor("First\n\nSecond")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)

        // Move to empty line and wait for affordance
        e.select(raw: NSRange(location: 6, length: 0))
        e.waitForInsertAffordance()

        let button = try XCTUnwrap(e.textView.insertAffordanceButton)
        XCTAssertFalse(button.isHidden)

        // Move selection to non-empty line
        e.select(raw: NSRange(location: 1, length: 0))

        XCTAssertTrue(button.isHidden, "Affordance must hide immediately upon selection change")
    }

    func testInsertAffordanceHidesOnScroll() throws {
        let e = try editor("First\n\nSecond")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)

        e.select(raw: NSRange(location: 6, length: 0))
        e.waitForInsertAffordance()

        let button = try XCTUnwrap(e.textView.insertAffordanceButton)
        XCTAssertFalse(button.isHidden)

        // UIKit's own scrolling (caret into view, offset restored after a styling pass) keeps it
        e.textView.setContentOffset(CGPoint(x: 0, y: 50), animated: false)
        e.coordinator.scrollViewDidScroll(e.textView)
        XCTAssertFalse(button.isHidden, "a programmatic scroll must not hide the affordance")

        // The person's drag hides it
        e.coordinator.scrollViewDidScroll(DraggingScrollView())
        XCTAssertTrue(button.isHidden, "Affordance must hide immediately upon scrolling")
    }

    /// A scroll view the person is dragging, for the scroll delegate.
    private final class DraggingScrollView: UIScrollView {
        override var isDragging: Bool { true }
    }

    func testInsertAffordanceAppearsAfterReturnMakesAnEmptyLine() throws {
        let e = try editor("Hello")
        _ = e.textView.becomeFirstResponder()
        e.caret(after: "Hello")
        e.pump(0.1)

        e.pressReturn()
        XCTAssertEqual(e.text, "Hello\n")
        e.pump(Self.affordanceWait)

        let button = try XCTUnwrap(e.textView.insertAffordanceButton, "Return onto an empty line must reveal the affordance")
        XCTAssertTrue(button.isShowing)
    }

    func testInsertAffordanceSkipsBlankLinesInCodeMathAndFrontMatter() throws {
        for (markdown, caret) in [
            ("```\nlet a = 1\n\nlet b = 2\n```", 14),   // fenced code
            ("$$\nx = 1\n\ny = 2\n$$", 9),               // display math
            ("---\ntitle: A\n\nauthor: B\n---\n\nBody", 13), // front matter
        ] {
            let e = try editor(markdown)
            _ = e.textView.becomeFirstResponder()
            e.pump(0.1)
            XCTAssertEqual((markdown as NSString).substring(with: NSRange(location: caret - 1, length: 2)), "\n\n", "caret on the blank line")
            e.select(raw: NSRange(location: caret, length: 0))
            e.pump(Self.affordanceWait)
            XCTAssertFalse(e.textView.insertAffordanceButton?.isShowing ?? false, "no affordance in \(markdown.debugDescription)")
        }
    }

    func testInsertAffordanceNotShownInSlackOrWithoutFormatting() throws {
        let slack = try EditorHarness("Hello\n\nWorld", flavor: .slack)
        harnesses.append(slack)
        _ = slack.textView.becomeFirstResponder()
        slack.select(raw: NSRange(location: 6, length: 0))
        slack.pump(Self.affordanceWait)
        XCTAssertFalse(slack.textView.insertAffordanceButton?.isShowing ?? false, "Slack mrkdwn has no blocks to insert")
        slack.tearDown()

        let e = try editor("Hello\n\nWorld")
        e.setWritingOptions(WritingOptions(), formattingEnabled: false)
        _ = e.textView.becomeFirstResponder()
        e.select(raw: NSRange(location: 6, length: 0))
        e.pump(Self.affordanceWait)
        XCTAssertFalse(e.textView.insertAffordanceButton?.isShowing ?? false, "distraction-free editing shows no affordance")
    }

    func testInsertAffordanceTimerCancelledIfInterruptedBeforeFiring() throws {
        let e = try editor("")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)
        e.select(raw: NSRange(location: 0, length: 0))

        // Wait 350ms (less than 750ms)
        e.pump(0.35)

        // Type before timer fires
        e.type("x")

        // Wait remainder of time
        e.pump(0.55)

        if let button = e.textView.insertAffordanceButton {
            XCTAssertTrue(button.isHidden || button.alpha == 0, "Affordance must not show if typing occurred before debounce elapsed")
        }
    }

    func testInsertAffordanceTapOpensInsertPanel() throws {
        let e = try editor("")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)
        e.select(raw: NSRange(location: 0, length: 0))
        e.waitForInsertAffordance()

        let button = try XCTUnwrap(e.textView.insertAffordanceButton)
        XCTAssertFalse(button.isHidden)
        XCTAssertTrue(button.isAccessibilityElement)

        // One handler, for the primary action only, so one tap runs it once
        XCTAssertEqual(button.allControlEvents, .primaryActionTriggered)

        // Tap the affordance button
        button.sendActions(for: .primaryActionTriggered)
        e.pump(0.1)

        // The button should hide immediately and fall out of accessibility tree
        XCTAssertTrue(button.isHidden, "Affordance must hide immediately upon tap")
        XCTAssertEqual(button.alpha, 0, "Affordance alpha must be 0 upon tap")
        XCTAssertFalse(button.isAccessibilityElement, "Affordance must not be an accessibility element when hidden")

        // The insert panel should now be presented
        XCTAssertTrue(e.textView.isShowingInsertPanel, "Tapping insert affordance should open insert panel")
        XCTAssertTrue(e.textView.inputView is InsertPanelInputView, "Input view should be InsertPanelInputView")
    }

    func testInsertAffordanceVoiceOverAccessibilityState() throws {
        let e = try editor("First\n\nSecond")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)

        // Caret on empty line (offset 6)
        e.select(raw: NSRange(location: 6, length: 0))
        e.pump(0.1)

        // Before debounce, button is either nil or not an accessibility element
        if let button = e.textView.insertAffordanceButton {
            XCTAssertFalse(button.isAccessibilityElement, "Affordance must not be an accessibility element before visible")
        }

        // Wait for debounce reveal
        e.waitForInsertAffordance()

        let button = try XCTUnwrap(e.textView.insertAffordanceButton)
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.alpha, 1.0, accuracy: 0.05)
        XCTAssertTrue(button.isAccessibilityElement, "Affordance must be an accessibility element strictly while visible")
        XCTAssertEqual(button.accessibilityLabel, "Insert block", "Accessibility label must be 'Insert block'")
        XCTAssertTrue(button.accessibilityTraits.contains(.button), "Accessibility traits must include .button")
        XCTAssertEqual(button.accessibilityIdentifier, "EmptyLineInsertButton")

        // Accessibility activation triggers the button action
        XCTAssertTrue(button.accessibilityActivate())
        e.pump(0.1)

        XCTAssertTrue(button.isHidden)
        XCTAssertFalse(button.isAccessibilityElement, "Affordance must not be accessible after tap/activation")
        XCTAssertTrue(e.textView.isShowingInsertPanel)
    }

    func testTappingEmptyLineInsertAffordanceOpensInsertPanelAndInsertsAtTargetLine() throws {
        let e = try editor("Intro\n\nOutro")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)

        // Caret on the empty line (offset 6)
        e.select(raw: NSRange(location: 6, length: 0))
        e.waitForInsertAffordance()

        let button = try XCTUnwrap(e.textView.insertAffordanceButton)
        XCTAssertFalse(button.isHidden)

        // Tap affordance
        button.sendActions(for: .primaryActionTriggered)
        e.pump(0.1)

        XCTAssertTrue(button.isHidden)
        XCTAssertFalse(button.isAccessibilityElement)
        XCTAssertTrue(e.textView.isShowingInsertPanel)

        // Insert a callout block via the insert panel callback
        e.textView.handleInsertBlock(.callout)
        e.pump(0.1)

        XCTAssertFalse(e.textView.isShowingInsertPanel)
        XCTAssertNil(e.textView.inputView)
        // Blank lines on both sides, so "Outro" isn't a lazy continuation of the callout
        XCTAssertEqual(e.textView.markdownText, "Intro\n\n> [!NOTE]\n> \n\nOutro")
        XCTAssertEqual(e.textView.markdownSelection.location, "Intro\n\n> [!NOTE]\n> ".count)
    }

    func testInsertedBlocksKeepTheirNeighbours() {
        // A table on the blank line between paragraphs: "Outro" stays a paragraph
        let table = MarkdownEditingCommands.insertBlock(.table, text: "Intro\n\nOutro", at: 6)
        XCTAssertEqual(table.text, "Intro\n\n| Column 1 | Column 2 |\n| --- | --- |\n|  |  |\n\nOutro")
        XCTAssertEqual(table.selection.location, ("Intro\n\n| Column 1 | Column 2 |\n| --- | --- |\n| " as NSString).length)
        let tables = MarkdownDocument.parse(table.text, flavor: .github).root.children.filter {
            if case .table = $0.kind { return true }; return false
        }
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(MarkdownDocument.parse(table.text, flavor: .github).root.children.last.map {
            (table.text as NSString).substring(with: $0.range)
        }, "Outro")

        // An image between paragraphs is a paragraph of its own
        let image = MarkdownEditingCommands.insertBlock(.image, text: "Intro\n\nOutro", at: 6)
        XCTAssertEqual(image.text, "Intro\n\n![Image]()\n\nOutro")

        // On a line with text (the keyboard bar's +), the block goes below it and the text stays
        let below = MarkdownEditingCommands.insertBlock(.codeBlock, text: "Intro\nOutro", at: 2)
        XCTAssertEqual(below.text, "Intro\n\n```\n\n```\n\nOutro")
        XCTAssertEqual(below.selection.location, ("Intro\n\n```\n" as NSString).length)
        let last = MarkdownEditingCommands.insertBlock(.callout, text: "Only line", at: 4)
        XCTAssertEqual(last.text, "Only line\n\n> [!NOTE]\n> ")

        // A blank line already there isn't doubled
        let spaced = MarkdownEditingCommands.insertBlock(.math, text: "Intro\n\n\n\nOutro", at: 7)
        XCTAssertEqual(spaced.text, "Intro\n\n$$\n\n$$\n\nOutro")
    }

    func testBlockInsertKindCommands() throws {
        // Table
        let tableEdit = MarkdownEditingCommands.insertBlock(.table, text: "Intro\n\nOutro", at: 6)
        XCTAssertTrue(tableEdit.text.contains("| Column 1 | Column 2 |"))
        XCTAssertTrue(tableEdit.text.contains("| --- | --- |"))
        XCTAssertTrue(tableEdit.text.contains("|  |  |"))

        // Code block
        let codeEdit = MarkdownEditingCommands.insertBlock(.codeBlock, text: "", at: 0)
        XCTAssertEqual(codeEdit.text, "```\n\n```")
        XCTAssertEqual(codeEdit.selection.location, 4)

        // Math
        let mathEdit = MarkdownEditingCommands.insertBlock(.math, text: "", at: 0)
        XCTAssertEqual(mathEdit.text, "$$\n\n$$")
        XCTAssertEqual(mathEdit.selection.location, 3)

        // Mermaid
        let mermaidEdit = MarkdownEditingCommands.insertBlock(.mermaid, text: "", at: 0)
        XCTAssertEqual(mermaidEdit.text, "```mermaid\ngraph TD\n    \n```")
        XCTAssertEqual(mermaidEdit.selection.location, "```mermaid\ngraph TD\n    ".count)

        // Image
        let imageEdit = MarkdownEditingCommands.insertBlock(.image, text: "", at: 0)
        XCTAssertEqual(imageEdit.text, "![Image]()")
        XCTAssertEqual(imageEdit.selection.location, "![Image](".count)

        // Divider: a rule on its own, never a setext underline for the text above, caret below it
        let dividerEdit = MarkdownEditingCommands.insertBlock(.divider, text: "", at: 0)
        XCTAssertEqual(dividerEdit.text, "---\n")
        XCTAssertEqual(dividerEdit.selection.location, 4)
        let afterText = MarkdownEditingCommands.insertBlock(.divider, text: "Intro\nOutro", at: 2)
        XCTAssertEqual(afterText.text, "Intro\n\n---\n\n\nOutro", "the caret line, then a blank line before Outro")
        XCTAssertEqual(afterText.selection.location, "Intro\n\n---\n".count)
        let quoted = MarkdownEditingCommands.insertBlock(.divider, text: "> Quote\n> ", at: 10)
        XCTAssertEqual(quoted.text, "> Quote\n>\n> ---\n> ")
    }

    /// The "+" sits after the caret, never over it (#382), and its 44-point hit area stays clear too.
    func testInsertAffordanceStaysClearOfTheCaret() throws {
        let e = try editor("Title\n\n")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)
        e.select(raw: NSRange(location: "Title\n\n".utf16.count, length: 0))
        e.pump(Self.affordanceWait)

        let button = try XCTUnwrap(e.textView.insertAffordanceButton)
        XCTAssertTrue(button.isShowing)
        let caret = e.textView.caretRect(for: try XCTUnwrap(e.textView.selectedTextRange).start)
        XCTAssertFalse(button.frame.intersects(caret), "The + must not cover the caret")
        XCTAssertGreaterThan(button.frame.minX - 10, caret.maxX, "The + hit area must not reach the caret")
        XCTAssertEqual(button.frame.midY, caret.midY, accuracy: 0.5)
    }

    func testInsertAffordanceFrameFollowsWritingDirection() {
        let caret = CGRect(x: 100, y: 40, width: 2, height: 20)
        let ltr = StyledUITextView.insertAffordanceFrame(at: caret)
        let rtl = StyledUITextView.insertAffordanceFrame(at: caret, rightToLeft: true)
        XCTAssertGreaterThan(ltr.minX, caret.maxX)
        XCTAssertLessThan(rtl.maxX, caret.minX)
        XCTAssertFalse(ltr.insetBy(dx: -10, dy: 0).intersects(caret))
        XCTAssertFalse(rtl.insetBy(dx: -10, dy: 0).intersects(caret))
    }

    /// Distraction-free writing still hides the "+" (#194); there's no setting for it any more (#385).
    func testDistractionFreeDismissesActiveAffordanceImmediately() throws {
        let e = try editor("")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.1)
        e.select(raw: NSRange(location: 0, length: 0))
        e.pump(Self.affordanceWait)

        let button = try XCTUnwrap(e.textView.insertAffordanceButton)
        XCTAssertTrue(button.isShowing)

        e.setWritingOptions(WritingOptions(), formattingEnabled: false)
        XCTAssertFalse(button.isShowing, "Distraction-free writing must dismiss the affordance at once")
    }

    // MARK: - Insert Panel & Keyboard Bar Toggle (SWA-92)

    func testInsertPanelToggleAndMutualExclusivityWithFormatPanel() throws {
        let e = try editor("# Test")
        let textView = e.textView

        // Initially neither panel is showing
        XCTAssertFalse(textView.isShowingInsertPanel)
        XCTAssertFalse(textView.isShowingFormatPanel)

        // Toggle Insert panel
        textView.toggleInsertPanel()
        XCTAssertTrue(textView.isShowingInsertPanel)
        XCTAssertFalse(textView.isShowingFormatPanel)
        XCTAssertTrue(textView.inputView is InsertPanelInputView)

        // Opening format panel while insert panel is showing dismisses insert panel
        textView.toggleFormatPanel()
        XCTAssertTrue(textView.isShowingFormatPanel)
        XCTAssertFalse(textView.isShowingInsertPanel)
        XCTAssertTrue(textView.inputView is FormatPanelInputView)

        // Opening insert panel while format panel is showing dismisses format panel
        textView.toggleInsertPanel()
        XCTAssertTrue(textView.isShowingInsertPanel)
        XCTAssertFalse(textView.isShowingFormatPanel)
        XCTAssertTrue(textView.inputView is InsertPanelInputView)

        // Resigning first responder dismisses the panel
        _ = textView.resignFirstResponder()
        XCTAssertFalse(textView.isShowingInsertPanel)
        XCTAssertNil(textView.inputView)
    }

    // MARK: - Hardware Keyboard Shortcut for Insert Panel (SWA-123)

    func testCommandSlashKeyCommandTogglesAndEscapeDismissesInsertPanel() throws {
        let e = try editor("# Test")
        let textView = e.textView

        let commands = try XCTUnwrap(textView.keyCommands)
        let insertCommand = try XCTUnwrap(commands.first { $0.input == "/" && $0.modifierFlags == .command })
        XCTAssertEqual(insertCommand.title, "Insert")
        XCTAssertTrue(insertCommand.wantsPriorityOverSystemBehavior)
        XCTAssertFalse(commands.contains { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty })

        // Command-/ presents the Insert panel
        e.keyCommand("/", modifiers: .command)
        XCTAssertTrue(textView.isShowingInsertPanel)
        XCTAssertTrue(textView.inputView is InsertPanelInputView)

        // Escape is registered while the Insert panel is showing and dismisses it
        let openCommands = try XCTUnwrap(textView.keyCommands)
        XCTAssertTrue(openCommands.contains { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty })
        e.keyCommand(UIKeyCommand.inputEscape)
        XCTAssertFalse(textView.isShowingInsertPanel)
        XCTAssertNil(textView.inputView)
        XCTAssertTrue(textView.isFirstResponder)

        // Command-/ opens and then toggles the Insert panel back off
        e.keyCommand("/", modifiers: .command)
        XCTAssertTrue(textView.isShowingInsertPanel)
        e.keyCommand("/", modifiers: .command)
        XCTAssertFalse(textView.isShowingInsertPanel)
        XCTAssertNil(textView.inputView)
    }

    func testCommandSlashInsertShortcutUnavailableWhenReadOnlyOrSlack() throws {
        let e = try editor("# Test")
        let textView = e.textView

        textView.flavor = .slack
        XCTAssertFalse((textView.keyCommands ?? []).contains { $0.input == "/" && $0.modifierFlags == .command })
        textView.handleInsertPanelKeyCommand()
        XCTAssertFalse(textView.isShowingInsertPanel)

        textView.flavor = .github
        textView.isEditable = false
        XCTAssertFalse((textView.keyCommands ?? []).contains { $0.input == "/" && $0.modifierFlags == .command })
        textView.handleInsertPanelKeyCommand()
        XCTAssertFalse(textView.isShowingInsertPanel)
    }

    // MARK: - Active formats and keyboard bar list/format state (SWA-67 / #189)

    func testActiveFormatsDetectsListsHeadingsInlineFormatsAndFlavors() throws {
        let markdown = """
        Plain paragraph

        # Heading One
        ### Heading Three

        - Bullet item
        * Star bullet
        1. Numbered item
        - [ ] Open task
        - [x] Done task

        > Quoted line
        > - Quoted bullet

        Here is **bold**, *italic*, ~~strike~~, `code`, [***bold italic***](https://example.com) text.

        ```swift
        let insideCode = 1
        ```
        """
        let ns = markdown as NSString
        func caret(in snippet: String, offset: Int = 2) -> NSRange {
            let range = ns.range(of: snippet)
            XCTAssertNotEqual(range.location, NSNotFound, "missing \(snippet)")
            return NSRange(location: range.location + offset, length: 0)
        }

        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Plain paragraph")), [.paragraph])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Heading One")), [.heading(1)])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Heading Three")), [.heading(3)])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Bullet item")), [.bulletList])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Star bullet")), [.bulletList])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Numbered item")), [.numberedList])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Open task")), [.taskList])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Done task")), [.taskList])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Quoted line")), [.quote])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "Quoted bullet")), [.quote, .bulletList])

        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "**bold**", offset: 4)), [.paragraph, .bold])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "*italic*", offset: 3)), [.paragraph, .italic])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "~~strike~~", offset: 4)), [.paragraph, .strikethrough])
        XCTAssertEqual(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "`code`", offset: 2)), [.paragraph, .code])
        XCTAssertEqual(
            FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "[***bold italic***]", offset: 10)),
            [.paragraph, .bold, .italic, .link]
        )
        XCTAssertTrue(FormatManifestLayout.activeFormats(text: markdown, selection: caret(in: "insideCode")).contains(.codeBlock))

        // Slack mrkdwn flavor
        let slack = "Slack *bold* and _italic_ and ~strike~ and <https://example.com|site>"
        let slackNS = slack as NSString
        XCTAssertEqual(
            FormatCommandEdits.activeFormats(text: slack, selection: NSRange(location: slackNS.range(of: "bold").location + 1, length: 0), flavor: .slack),
            [.paragraph, .bold]
        )
        XCTAssertEqual(
            FormatCommandEdits.activeFormats(text: slack, selection: NSRange(location: slackNS.range(of: "italic").location + 1, length: 0), flavor: .slack),
            [.paragraph, .italic]
        )
        XCTAssertEqual(
            FormatCommandEdits.activeFormats(text: slack, selection: NSRange(location: slackNS.range(of: "strike").location + 1, length: 0), flavor: .slack),
            [.paragraph, .strikethrough]
        )
        XCTAssertEqual(
            FormatCommandEdits.activeFormats(text: slack, selection: NSRange(location: slackNS.range(of: "site").location + 1, length: 0), flavor: .slack),
            [.paragraph, .link]
        )
    }

    func testMovingCaretIntoListTypesAndInlineFormatsUpdatesKeyboardBarAndMenus() throws {
        let suiteName = "SwashActiveListBarTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let markdown = "Plain text\n\n1. Numbered item\n\n- [ ] Task item\n\n- Bullet item\n\n## Section Two\n\nSome **bold** and *italic* and ~~strike~~ and `code` and [link](https://example.com)."
        let e = try editor(markdown)
        e.textView.recentFormats = RecentFormatCommands(defaults: defaults)

        // Start in plain text: list button is unselected with list.bullet
        e.caret(after: "Plain")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        let listSlotButton = try XCTUnwrap(e.textView.recentButton(for: .bulletList))
        let headingSlotButton = try XCTUnwrap(e.textView.recentButton(for: .heading(1)))
        XCTAssertFalse(listSlotButton.isSelected)
        XCTAssertEqual(e.textView.displayedSymbolName(for: listSlotButton), "list.bullet")
        XCTAssertEqual(listSlotButton.configuration?.baseForegroundColor, .label)
        XCTAssertFalse(headingSlotButton.isSelected)
        XCTAssertEqual(e.textView.displayedSymbolName(for: headingSlotButton), "1.square")

        // Moving caret into a numbered list shows the numbered-list icon (list.number), highlighted, in the bar
        e.caret(after: "Numbered")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertTrue(listSlotButton.isSelected, "list button highlights in a numbered list")
        XCTAssertEqual(e.textView.displayedSymbolName(for: listSlotButton), "list.number")
        XCTAssertEqual(e.textView.displayedCommand(for: listSlotButton), .numberedList)
        XCTAssertEqual(listSlotButton.configuration?.baseForegroundColor, .tintColor)
        XCTAssertTrue(e.textView.recentButton(for: .numberedList) === listSlotButton)
        let numberedMenuActions = listSlotButton.menu?.children.compactMap { $0 as? UIAction } ?? []
        XCTAssertEqual(numberedMenuActions.first { $0.title == "Numbered List" }?.state, .on)
        XCTAssertEqual(numberedMenuActions.first { $0.title == "Bullet List" }?.state, .off)

        // Moving caret into plain text clears it and restores list.bullet
        e.caret(after: "Plain")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertFalse(listSlotButton.isSelected, "moving into plain text clears list highlight")
        XCTAssertEqual(e.textView.displayedSymbolName(for: listSlotButton), "list.bullet")
        XCTAssertEqual(listSlotButton.configuration?.baseForegroundColor, .label)
        let plainMenuActions = listSlotButton.menu?.children.compactMap { $0 as? UIAction } ?? []
        XCTAssertTrue(plainMenuActions.allSatisfy { $0.state == .off })

        // Moving caret into a task list shows checklist icon, highlighted
        e.caret(after: "Task")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertTrue(listSlotButton.isSelected)
        XCTAssertEqual(e.textView.displayedSymbolName(for: listSlotButton), "checklist")
        XCTAssertEqual(listSlotButton.configuration?.baseForegroundColor, .tintColor)
        let taskMenuActions = listSlotButton.menu?.children.compactMap { $0 as? UIAction } ?? []
        XCTAssertEqual(taskMenuActions.first { $0.title == FormatCommand.taskList.label }?.state, .on)

        // Moving caret into a bullet list shows list.bullet icon, highlighted
        e.caret(after: "Bullet")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertTrue(listSlotButton.isSelected)
        XCTAssertEqual(e.textView.displayedSymbolName(for: listSlotButton), "list.bullet")
        XCTAssertEqual(listSlotButton.configuration?.baseForegroundColor, .tintColor)

        // Moving caret into Heading 2 shows 2.square icon, highlighted
        e.caret(after: "Section")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertFalse(listSlotButton.isSelected)
        XCTAssertTrue(headingSlotButton.isSelected)
        XCTAssertEqual(e.textView.displayedSymbolName(for: headingSlotButton), "2.square")
        XCTAssertEqual(headingSlotButton.configuration?.baseForegroundColor, .tintColor)
        let headingMenuActions = headingSlotButton.menu?.children.compactMap { $0 as? UIAction } ?? []
        XCTAssertEqual(headingMenuActions.first { $0.title == "Heading 2" }?.state, .on)

        // Bold, italic and link buttons show selected inside formatted text
        e.caret(after: "**bo")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertEqual(e.textView.recentButton(for: .bold)?.isSelected, true)
        XCTAssertEqual(e.textView.recentButton(for: .italic)?.isSelected, false)

        e.caret(after: "*ita")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertEqual(e.textView.recentButton(for: .italic)?.isSelected, true)
        XCTAssertEqual(e.textView.recentButton(for: .bold)?.isSelected, false)

        e.caret(after: "[li")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertEqual(e.textView.recentButton(for: .link)?.isSelected, true)

        // Edit menu marks active inline and block formats with UIAction.state = .on
        let boldRange = (markdown as NSString).range(of: "bold")
        e.select(raw: boldRange)
        let menu = try XCTUnwrap(e.textView.editMenu(for: e.textView.selectedRange, suggestedActions: []))
        let palette = try XCTUnwrap(menu.children.compactMap { $0 as? UIMenu }.first { $0.options.contains(.displayAsPalette) })
        let boldAction = try XCTUnwrap(palette.children.compactMap { $0 as? UIAction }.first { $0.title == "Bold" })
        let italicAction = try XCTUnwrap(palette.children.compactMap { $0 as? UIAction }.first { $0.title == "Italic" })
        XCTAssertEqual(boldAction.state, .on)
        XCTAssertEqual(italicAction.state, .off)
    }

    func testKeyboardBarRebuildsVariantMenuOnlyWhenTheActiveVariantChanges() throws {
        let suiteName = "SwashBarVariantMenuTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let e = try editor("1. first\n2. second\n\n# Alpha\n\n# Beta\n\n## Gamma\n\nPlain text")
        e.textView.recentFormats = RecentFormatCommands(defaults: defaults)

        // Moving within the same list type keeps the long-press menu; leaving the list rebuilds it
        e.caret(after: "fir")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        let listButton = try XCTUnwrap(e.textView.recentButton(for: .bulletList))
        let numberedMenu = try XCTUnwrap(listButton.menu)
        e.caret(after: "sec")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertTrue(listButton.menu === numberedMenu, "same list type keeps the same menu")
        e.caret(after: "Plain")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertFalse(listButton.menu === numberedMenu, "leaving the list rebuilds the menu")
        let plainActions = listButton.menu?.children.compactMap { $0 as? UIAction } ?? []
        XCTAssertTrue(plainActions.allSatisfy { $0.state == .off })

        // Moving within the same heading level keeps the menu; switching levels or leaving rebuilds it
        e.caret(after: "Alp")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        let headingButton = try XCTUnwrap(e.textView.recentButton(for: .heading(1)))
        let h1Menu = try XCTUnwrap(headingButton.menu)
        e.caret(after: "Bet")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertTrue(headingButton.menu === h1Menu, "same heading level keeps the same menu")

        e.caret(after: "Gam")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        let h2Menu = try XCTUnwrap(headingButton.menu)
        XCTAssertFalse(h2Menu === h1Menu, "switching heading level rebuilds the menu")
        let h2Actions = h2Menu.children.compactMap { $0 as? UIAction }
        XCTAssertEqual(h2Actions.first { $0.title == "Heading 2" }?.state, .on)
        XCTAssertEqual(h2Actions.first { $0.title == "Heading 1" }?.state, .off)

        e.caret(after: "Plain")
        e.textView.delegate?.textViewDidChangeSelection?(e.textView)
        XCTAssertFalse(headingButton.menu === h2Menu, "leaving headings rebuilds the menu")
        let plainHeadingActions = headingButton.menu?.children.compactMap { $0 as? UIAction } ?? []
        XCTAssertTrue(plainHeadingActions.allSatisfy { $0.state == .off })
    }

    func testManifestVariantEntriesResolutionAndNonVariantButtons() throws {
        let headingVariants = FormatManifestLayout.manifestVariantEntries(for: .heading(1))
        XCTAssertEqual(headingVariants.map(\.command), [.heading(1), .heading(2), .heading(3)])
        XCTAssertEqual(headingVariants.map(\.label), ["Heading 1", "Heading 2", "Heading 3"])
        XCTAssertEqual(headingVariants.compactMap(\.shortcut).count, headingVariants.count)

        let nonVariantCommands: [FormatCommand] = [
            .bold, .italic, .strikethrough, .code, .link, .paragraph, .quote, .codeBlock
        ]
        for command in nonVariantCommands {
            XCTAssertTrue(
                FormatManifestLayout.manifestVariantEntries(for: command).isEmpty,
                "non-variant command \(command) should have no manifest variant entries"
            )
        }

        let suiteName = "SwashNonVariantMenuTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let e = try editor("Plain text")
        var recents = RecentFormatCommands(defaults: defaults)
        recents.record(.quote)
        recents.record(.codeBlock)
        recents.record(.bold)
        e.textView.recentFormats = recents

        for command in [FormatCommand.bold, .italic, .link, .quote, .codeBlock] {
            let button = try XCTUnwrap(e.textView.recentButton(for: command))
            let titles = (button.menu?.children ?? []).flatMap { ($0 as? UIMenu)?.children ?? [$0] }.compactMap { ($0 as? UIAction)?.title }
            XCTAssertEqual(titles, ["Remove from Bar"], "a non-variant button for \(command) offers only Remove from Bar")
            XCTAssertFalse(button.showsMenuAsPrimaryAction)
        }
    }

    func testKeyboardBarVariantPickerFormattedMode() throws {
        let suiteName = "SwashVariantPickerFormattedTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let e = try editor("Hello world")
        e.textView.recentFormats = RecentFormatCommands(defaults: defaults)

        let headingButton = try XCTUnwrap(e.textView.recentButton(for: .heading(1)))
        XCTAssertFalse(headingButton.showsMenuAsPrimaryAction, "tap must apply immediately, not open menu")
        let initialMenu = try XCTUnwrap(headingButton.menu)
        XCTAssertEqual(initialMenu.title, FormatCommand.heading(1).definition?.label ?? "Heading")
        let initialActions = initialMenu.children.compactMap { $0 as? UIAction }
        XCTAssertEqual(initialActions.map(\.title), ["Heading 1", "Heading 2", "Heading 3"])
        XCTAssertTrue(initialActions.allSatisfy { $0.state == .off })

        // Tapping applies Heading 1 immediately without opening the Aa format panel, and tapping again toggles off
        e.caret(after: "Hello")
        headingButton.sendActions(for: .primaryActionTriggered)
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "# Hello world")
        XCTAssertFalse(e.textView.isShowingFormatPanel)

        let updatedH1Button = try XCTUnwrap(e.textView.recentButton(for: .heading(1)))
        updatedH1Button.sendActions(for: .primaryActionTriggered)
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "Hello world")
        XCTAssertFalse(e.textView.isShowingFormatPanel)

        // Apply Heading 1 again, then switch to Heading 2 and Heading 3 via the secondary menu's UIActions
        e.caret(after: "Hello")
        try XCTUnwrap(e.textView.recentButton(for: .heading(1))).sendActions(for: .primaryActionTriggered)
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "# Hello world")

        let h1ButtonAfterApply = try XCTUnwrap(e.textView.recentButton(for: .heading(1)))
        let h2Action = try XCTUnwrap(
            h1ButtonAfterApply.menu?.children.compactMap { $0 as? UIAction }.first { $0.title == "Heading 2" }
        )
        h2Action.performWithSender(nil, target: nil)
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "## Hello world")
        XCTAssertFalse(e.textView.isShowingFormatPanel)
        XCTAssertEqual(e.textView.recentFormats.commands.last, .heading(2), "the chosen variant is added at the end of the bar")
        XCTAssertTrue(e.textView.recentFormats.commands.contains(.heading(1)), "the Heading 1 slot stays on the bar")

        let h2Button = try XCTUnwrap(e.textView.recentButton(for: .heading(2)))
        XCTAssertFalse(h2Button.showsMenuAsPrimaryAction)
        let h2MenuActions = h2Button.menu?.children.compactMap { $0 as? UIAction } ?? []
        XCTAssertEqual(h2MenuActions.first { $0.title == "Heading 2" }?.state, .on)
        XCTAssertEqual(h2MenuActions.first { $0.title == "Heading 1" }?.state, .off)

        let h3Action = try XCTUnwrap(h2MenuActions.first { $0.title == "Heading 3" })
        h3Action.performWithSender(nil, target: nil)
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "### Hello world")
        XCTAssertFalse(e.textView.isShowingFormatPanel)

        // Single undoable step reverts Heading 3 back to Heading 2
        e.textView.undoManager?.undo()
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "## Hello world")
    }

    func testKeyboardBarVariantPickerSourceMode() throws {
        let suiteName = "SwashVariantPickerSourceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        final class TextBox {
            var text: String
            init(_ text: String) { self.text = text }
            nonisolated deinit {}
        }

        let box = TextBox("Hello world")
        let controller = IOSEditorController()
        controller.flavor = .github
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let host = UIHostingController(rootView: SourceTextView(text: binding, controller: controller))

        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: CGSize(width: 390, height: 800))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let textView = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view))
        controller.onFormatCommand = { command in
            guard let edit = FormatCommandEdits.edit(for: command, text: box.text, selection: controller.selection, flavor: .github) else { return }
            controller.apply(edit, actionName: command.label ?? "Format")
            box.text = edit.text
        }
        textView.recentFormats = RecentFormatCommands(defaults: defaults)
        textView.undoManager?.groupsByEvent = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        textView.selectedRange = NSRange(location: 5, length: 0)
        textView.delegate?.textViewDidChangeSelection?(textView)

        let headingButton = try XCTUnwrap(textView.recentButton(for: .heading(1)))
        XCTAssertFalse(headingButton.showsMenuAsPrimaryAction)
        XCTAssertEqual(headingButton.menu?.title, FormatCommand.heading(1).definition?.label ?? "Heading")

        // Tap applies Heading 1 immediately without opening Aa format panel, and tapping again toggles off
        headingButton.sendActions(for: .primaryActionTriggered)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(box.text, "# Hello world")
        XCTAssertFalse(textView.isShowingFormatPanel)

        let h1ButtonAfterTap = try XCTUnwrap(textView.recentButton(for: .heading(1)))
        h1ButtonAfterTap.sendActions(for: .primaryActionTriggered)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(box.text, "Hello world")
        XCTAssertFalse(textView.isShowingFormatPanel)

        // Secondary menu action switches directly to Heading 2 and registers a single undoable step
        let h1Button = try XCTUnwrap(textView.recentButton(for: .heading(1)))
        let h2Action = try XCTUnwrap(
            h1Button.menu?.children.compactMap { $0 as? UIAction }.first { $0.title == "Heading 2" }
        )
        h2Action.performWithSender(nil, target: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(box.text, "## Hello world")
        XCTAssertFalse(textView.isShowingFormatPanel)
        XCTAssertEqual(textView.recentFormats.commands.last, .heading(2))

        let h2Button = try XCTUnwrap(textView.recentButton(for: .heading(2)))
        let h2MenuActions = h2Button.menu?.children.compactMap { $0 as? UIAction } ?? []
        XCTAssertEqual(h2MenuActions.first { $0.title == "Heading 2" }?.state, .on)
        XCTAssertEqual(h2MenuActions.first { $0.title == "Heading 1" }?.state, .off)

        textView.undoManager?.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(box.text, "Hello world")
    }

    // MARK: - Find and replace (#271)

    /// Default find-bar options: case-insensitive, matching anywhere in a word.
    private static let findOptions = UITextSearchOptions()

    func testFindMatchesTheStorageAndNotHiddenSources() throws {
        let e = try editor(Self.mixed)
        let matches = e.textView.findMatches(of: "paragraph", options: nil)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual((e.storage.string as NSString).substring(with: matches[0]), "paragraph")
        XCTAssertTrue(e.textView.findMatches(of: "x.png", options: nil).isEmpty, "an image's source isn't on screen")
    }

    func testReplaceGoesThroughTheEditorAndRestylesTheBlock() throws {
        let e = try editor(Self.mixed)
        let searcher = try XCTUnwrap(e.textView.textSearcher)
        let match = try XCTUnwrap(e.textView.findMatches(of: "bold", options: nil).first)
        let start = try XCTUnwrap(e.textView.position(from: e.textView.beginningOfDocument, offset: match.location))
        let end = try XCTUnwrap(e.textView.position(from: start, offset: match.length))
        let range = try XCTUnwrap(e.textView.textRange(from: start, to: end))
        XCTAssertTrue(searcher.shouldReplace(foundTextRange: range, document: nil, withText: "strong"))
        let passesBefore = e.coordinator.incrementalPassCount + e.coordinator.fullPassCount
        searcher.replace(foundTextRange: range, document: nil, withText: "strong")
        e.pumpUntilStyled()
        XCTAssertTrue(e.text.contains("Intro with **strong** and"), "the binding has the replacement: \(e.text)")
        XCTAssertEqual(swashRawMarkdown(from: e.storage), e.text)
        XCTAssertGreaterThan(e.coordinator.incrementalPassCount + e.coordinator.fullPassCount, passesBefore, "the block was restyled")
        let styled = e.fingerprint()
        e.forceFullRestyle()
        XCTAssertEqual(styled, e.fingerprint(), firstDifference(styled, e.fingerprint()))
        XCTAssertEqual(e.attachments().count, 2, "the image and table survive")
    }

    func testReplaceAllIsOneUndoStepAndKeepsAttachments() throws {
        let original = "One cat.\n\n![cat](cat.png)\n\nTwo cat, three Cat, four cat.\n\n| cat | B |\n|---|---|\n| 1 | 2 |\n\nLast cat."
        let e = try editor(original)
        let searcher = try XCTUnwrap(e.textView.textSearcher)
        searcher.replaceAll(queryString: "cat", options: Self.findOptions, withText: "dog")
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "One dog.\n\n![cat](cat.png)\n\nTwo dog, three Cat, four dog.\n\n| cat | B |\n|---|---|\n| 1 | 2 |\n\nLast dog.",
                       "every match on screen is replaced (case-sensitively, the bar's default); the image and table sources are left alone")
        XCTAssertEqual(e.attachments().count, 2)
        let undoManager = try XCTUnwrap(e.textView.undoManager)
        XCTAssertEqual(undoManager.undoActionName, "Replace All")
        undoManager.undo()
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, original, "one undo puts every match back")
        XCTAssertEqual(e.attachments().count, 2)
    }

    func testReplacingSkipsMatchesAcrossHiddenMarkers() throws {
        let e = try editor("Some **bold** text and bold again.")
        let crossing = try XCTUnwrap(e.textView.findMatches(of: "bold**", options: nil).first)
        XCTAssertFalse(e.textView.canReplaceFoundRange(crossing), "the match takes in the hidden closing **")
        let plain = e.textView.findMatches(of: "bold", options: nil)
        XCTAssertEqual(plain.count, 2)
        XCTAssertTrue(plain.allSatisfy(e.textView.canReplaceFoundRange))

        var hints: [EditorFindHint?] = []
        e.controller.onFindHintChange = { hints.append($0) }
        let searcher = try XCTUnwrap(e.textView.textSearcher)
        searcher.replaceAll(queryString: "bold**", options: Self.findOptions, withText: "x")
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "Some **bold** text and bold again.", "nothing that crosses a marker is replaced")
        XCTAssertEqual(hints.last??.skipped, 1, "the skipped match is counted")
    }

    func testFindCountsMatchesInsideTablesAndImages() throws {
        let e = try editor(Self.mixed)
        var hints: [EditorFindHint?] = []
        e.controller.onFindHintChange = { hints.append($0) }
        XCTAssertTrue(e.textView.findMatches(of: "img", options: nil).isEmpty)
        e.textView.noteSearch("img", options: Self.findOptions)
        XCTAssertEqual(hints.last??.images, 1)
        XCTAssertEqual(hints.last??.tables, 0)
        e.textView.noteSearch("2 |", options: Self.findOptions)
        XCTAssertEqual(hints.last??.tables, 1)
        XCTAssertEqual(hints.last??.message, "1 more in a table")
        e.textView.noteSearch("paragraph", options: Self.findOptions)
        XCTAssertNil(hints.last ?? nil, "no hint when every match is on screen")
    }

    func testFindKeyCommandsLeaveCommandEToInlineCode() throws {
        let e = try editor("Text")
        let commands = e.textView.keyCommands ?? []
        func has(_ input: String, _ modifiers: UIKeyModifierFlags) -> Bool {
            commands.contains { $0.input == input && $0.modifierFlags == modifiers }
        }
        XCTAssertTrue(has("f", .command))
        XCTAssertTrue(has("f", [.command, .alternate]))
        XCTAssertTrue(has("g", .command))
        XCTAssertTrue(has("g", [.command, .shift]))
        XCTAssertFalse(commands.contains { $0.input == "e" && $0.modifierFlags == .command && $0.title.contains("Find") })
    }

    func testControllerPresentsTheFindBar() throws {
        let e = try editor("Find me here.")
        let interaction = try XCTUnwrap(e.textView.findInteraction)
        XCTAssertTrue(e.textView.findInteraction === e.textView.editorFindInteraction, "UITextView's find actions use Swash's bar")
        e.controller.presentFind(showingReplace: true)
        e.pump(0.5)
        XCTAssertTrue(interaction.isFindNavigatorVisible)
        dismissFind(in: e)
    }

    func testShowInSourceRunsSearchAndCountsAllMatches() throws {
        try verifyShowInSourceRunsSearch(showingReplace: false)
    }

    func testShowInSourceWithReplaceRunsSearch() throws {
        try verifyShowInSourceRunsSearch(showingReplace: true)
    }

    private func verifyShowInSourceRunsSearch(showingReplace: Bool) throws {
        let md = "Intro cat.\n\n| cat | B |\n|---|---|\n| 1 | 2 |\n\n![cat photo](cat.png)\n\nLast cat."
        let e = try editor(md)
        let formattedVisibleCount = e.textView.findMatches(of: "cat", options: nil).count
        let expectedSourceCount = EditorFind.matches(of: "cat", in: md as NSString).count
        XCTAssertGreaterThan(expectedSourceCount, formattedVisibleCount)

        e.controller.presentFindInNextEditor(query: "cat", showingReplace: showingReplace)
        e.controller.detach(e.textView)

        let box = EditorHarness.TextBox(md)
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: SourceTextView(text: binding, controller: e.controller))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        e.pump(0.5)

        let sourceTextView = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view))
        let interaction = try XCTUnwrap(sourceTextView.findInteraction)
        XCTAssertTrue(interaction.isFindNavigatorVisible)
        XCTAssertEqual(interaction.searchText, "cat")
        XCTAssertEqual(interaction.activeFindSession?.resultCount, expectedSourceCount)
        XCTAssertEqual(interaction.activeFindSession?.highlightedResultIndex, 0)

        interaction.dismissFindNavigator()
        e.pump(0.3)
        _ = sourceTextView.becomeFirstResponder()
        e.pump(0.1)
        sourceTextView.resignFirstResponder()
        e.pump(0.1)
    }

    /// Closes the find bar and gives the keyboard back to the editor: left with the bar's field,
    /// it smart-punctuates later tests' edits (`---` became `—`).
    private func dismissFind(in e: EditorHarness) {
        e.textView.findInteraction?.dismissFindNavigator()
        e.pump(0.3)
        e.textView.becomeFirstResponder()
        e.pump(0.1)
        e.textView.resignFirstResponder()
        e.pump(0.1)
    }

    /// The find bar's field has the keyboard while Replace runs; its smart punctuation mustn't
    /// reach the Markdown (`---` is a table rule or a thematic break, not an em dash).
    func testReplacingFromTheFindBarKeepsPunctuationAsTyped() throws {
        let e = try editor("Before\n\nRULE\n\nAfter \"quoted\" text.")
        e.controller.presentFind(showingReplace: true)
        e.pump(0.5)
        let searcher = try XCTUnwrap(e.textView.textSearcher)
        searcher.replaceAll(queryString: "RULE", options: Self.findOptions, withText: "---")
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "Before\n\n---\n\nAfter \"quoted\" text.")
        dismissFind(in: e)
    }

    /// Once the find bar's field has had the keyboard, UIKit smart-punctuates the editor's own
    /// edits through the delegate; they must land as made (GOTCHAS #126).
    func testEditsAfterTheFindBarKeepTheirPunctuation() throws {
        let find = try editor("x")
        find.controller.presentFind(showingReplace: false)
        find.pump(0.5)
        find.textView.findInteraction?.dismissFindNavigator()
        find.pump(0.3)
        let e = try editor("Intro\n\n")
        e.textView.becomeFirstResponder()
        e.pump(0.3)
        e.select(raw: NSRange(location: 7, length: 0))
        e.type("/")
        let expected = try XCTUnwrap(MarkdownEditingCommands.insertBlock(.table, text: "Intro\n\n/", slashLocation: 7))
        let button = try XCTUnwrap(blockMenuButtons(in: e)[MarkdownEditingCommands.BlockInsert.table.title])
        button.sendActions(for: .primaryActionTriggered)
        e.pump()
        XCTAssertEqual(e.text, expected.text, "the table's --- rule isn't turned into dashes")
        XCTAssertEqual(e.attachments().count, 1)
    }

    func testApplyEditPreservesDashesAndStraightQuotesInBothEditors() throws {
        let initial = "Intro\n\n"
        let nonTableSnippet = """
        ---

        Wait -- really --- "yes" and 'no'.

        ```sh
        echo "hi" --flag ---opt
        ```
        """
        let tableSnippet = """
        | Col 1 | Col 2 |
        | --- | --- |
        | "quotes" | a -- b |

        """ + nonTableSnippet
        let nonTableExpected = initial + nonTableSnippet
        let tableExpected = initial + tableSnippet
        let nonTableEnd = NSRange(location: (nonTableExpected as NSString).length, length: 0)
        let tableEnd = NSRange(location: (tableExpected as NSString).length, length: 0)

        func primeSmartPunctuation(in window: UIWindow) {
            let field = UITextField(frame: CGRect(x: 0, y: 0, width: 120, height: 32))
            field.smartDashesType = .yes
            field.smartQuotesType = .yes
            window.addSubview(field)
            _ = field.becomeFirstResponder()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            _ = field.resignFirstResponder()
            field.removeFromSuperview()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        // 1. StyledTextView (Edit Text): fresh and after a smart-punctuation field held focus
        for afterSmartField in [false, true] {
            let e = try editor(initial)
            if afterSmartField { primeSmartPunctuation(in: e.window) }
            _ = e.textView.becomeFirstResponder()
            e.pump(0.05)

            // Non-attachment edit verifies verbatim dashes/quotes plus single-step undo & redo
            e.coordinator.applyEdit(in: e.textView, newRawText: nonTableExpected, rawSelection: nonTableEnd, actionName: "Insert Block")
            e.pumpUntilStyled()

            XCTAssertEqual(e.text, nonTableExpected)
            XCTAssertEqual(swashRawMarkdown(from: e.storage), nonTableExpected)

            let undoManager = try XCTUnwrap(e.textView.undoManager)
            XCTAssertTrue(undoManager.canUndo)
            XCTAssertEqual(undoManager.undoActionName, "Insert Block")
            undoManager.undo()
            e.pumpUntilStyled()
            XCTAssertEqual(e.text, initial)

            // Table edit verifies separator `---` and cell `"quotes"` / `--` survive and collapse into a TableTextAttachment
            e.coordinator.applyEdit(in: e.textView, newRawText: tableExpected, rawSelection: tableEnd, actionName: "Insert Table")
            e.pumpUntilStyled()

            XCTAssertEqual(e.text, tableExpected)
            XCTAssertEqual(swashRawMarkdown(from: e.storage), tableExpected)
            XCTAssertEqual(e.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1)
        }

        // 2. SourceTextView: fresh, after a smart-punctuation field held focus, and typeFromBar("---")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for afterSmartField in [false, true] {
            let box = EditorHarness.TextBox(initial)
            let controller = IOSEditorController()
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let host = UIHostingController(rootView: SourceTextView(text: binding, controller: controller))
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
            window.rootViewController = host
            window.isHidden = false
            window.layoutIfNeeded()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))

            let sourceTextView = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view))
            if afterSmartField { primeSmartPunctuation(in: window) }
            _ = sourceTextView.becomeFirstResponder()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            controller.apply(MarkdownEdit(text: tableExpected, selection: tableEnd), actionName: "Insert Block")
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            XCTAssertEqual(box.text, tableExpected)
            XCTAssertEqual(sourceTextView.text, tableExpected)

            let undoManager = try XCTUnwrap(sourceTextView.undoManager)
            XCTAssertTrue(undoManager.canUndo)
            XCTAssertEqual(undoManager.undoActionName, "Insert Block")
            undoManager.undo()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(box.text, initial)
            XCTAssertEqual(sourceTextView.text, initial)

            XCTAssertTrue(undoManager.canRedo)
            undoManager.redo()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(box.text, tableExpected)
            XCTAssertEqual(sourceTextView.text, tableExpected)

            if !afterSmartField {
                sourceTextView.selectedRange = NSRange(location: (tableExpected as NSString).length, length: 0)
                sourceTextView.typeFromBar("---")
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                XCTAssertEqual(box.text, tableExpected + "---")
                XCTAssertEqual(sourceTextView.text, tableExpected + "---")
                XCTAssertTrue(undoManager.canUndo)
                undoManager.undo()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                XCTAssertEqual(box.text, tableExpected)
            }
        }
    }

    func testEditorFindHelpers() {
        let text = "cat catalog Cat bobcat" as NSString
        XCTAssertEqual(EditorFind.matches(of: "cat", in: text).count, 4)
        XCTAssertEqual(EditorFind.matches(of: "cat", in: text, options: []).count, 3, "case-sensitive")
        XCTAssertEqual(EditorFind.matches(of: "cat", in: text, wordMatch: .fullWord).count, 2)
        XCTAssertEqual(EditorFind.matches(of: "cat", in: text, wordMatch: .startsWith).count, 3)
        XCTAssertEqual(EditorFind.matches(of: "aa", in: "aaaa").count, 2, "matches don't overlap")
    }

    // MARK: - Typing attributes

    /// Each typed character goes in at its styled size: typing attributes follow each styling pass,
    /// and a hidden marker gives the font it had (the heading's), not the body font, so heading text
    /// doesn't grow on the pass after each keystroke.
    func testTypedTextKeepsItsStyledSize() throws {
        for (markdown, bold) in [("## ", true), ("# Title", true), ("Some text", false), ("Plain **bold**", false), ("Plain `code`", false)] {
            let e = try editor(markdown)
            e.select(raw: NSRange(location: (markdown as NSString).length, length: 0))
            e.pump()
            for character in "abc" {
                e.textView.insertText(String(character))
                let index = e.textView.selectedRange.location - 1
                let typed = try XCTUnwrap(e.storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont)
                e.pumpUntilStyled()
                let styled = try XCTUnwrap(e.storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont)
                XCTAssertEqual(typed.pointSize, styled.pointSize, "\(markdown.debugDescription): \(character) typed at \(typed.pointSize) pt, styled at \(styled.pointSize) pt")
                XCTAssertEqual(styled.fontDescriptor.symbolicTraits.contains(.traitBold), bold, markdown.debugDescription)
                XCTAssertFalse(styled.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), markdown.debugDescription)
            }
        }
    }

    /// Return at the end of a heading: the new line is body text from its first character.
    func testTypingAfterReturnAtTheEndOfAHeadingIsBodyText() throws {
        let e = try editor("## Heading")
        e.select(raw: NSRange(location: 10, length: 0))
        e.pump()
        e.pressReturn()
        e.textView.insertText("x")
        let index = e.textView.selectedRange.location - 1
        let typed = try XCTUnwrap(e.storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont)
        e.pumpUntilStyled()
        let styled = try XCTUnwrap(e.storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(typed.pointSize, styled.pointSize)
        XCTAssertEqual(styled.pointSize, e.coordinator.baseFont.pointSize)
    }

    /// Code block text, a plain block's included, is readable in both appearances.
    func testCodeBlockTextFollowsTheAppearance() throws {
        let e = try editor("Intro\n\n```\nplain text\n```")
        let index = (e.storage.string as NSString).range(of: "plain").location
        let color = try XCTUnwrap(e.storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor)
        func white(_ style: UIUserInterfaceStyle) -> CGFloat {
            var white: CGFloat = 0, alpha: CGFloat = 0
            color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getWhite(&white, alpha: &alpha)
            return white
        }
        XCTAssertLessThan(white(.light), 0.5)
        XCTAssertGreaterThan(white(.dark), 0.5)
        XCTAssertGreaterThan(CodeBlockView.plainTextColor(dark: true).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).cgColor.components?.first ?? 0, 0.5)
    }
}
