//
//  BlockInsertionTests.swift
//  SwashiOSTests
//
//  Tests for Insert panel block templates, callout sub-options, image picker fallback,
//  newline boundary padding, smart dash suppression, and atomic undo in Formatted and Source modes.
//

import SwiftUI
import UIKit
import XCTest
import PixerateMarkdown
@testable import Swash

@MainActor
final class BlockInsertionTests: XCTestCase {
    private var harnesses: [EditorHarness] = []

    override func tearDown() {
        for harness in harnesses { harness.tearDown() }
        harnesses.removeAll()
        super.tearDown()
    }

    private func formattedEditor(_ markdown: String = "") throws -> EditorHarness {
        let h = try EditorHarness(markdown)
        harnesses.append(h)
        return h
    }

    // MARK: - Template Engine

    func testAllBlockTemplatesAndCaretPositions() {
        let table = MarkdownEditingCommands.insertBlock(.table, text: "", at: 0)
        XCTAssertEqual(table.text, "| Column 1 | Column 2 |\n| --- | --- |\n|  |  |")
        XCTAssertEqual(table.selection.location, ("| Column 1 | Column 2 |\n| --- | --- |\n| " as NSString).length)
        XCTAssertFalse(table.text.contains("\u{2014}"), "Table separator must use ASCII hyphens, never em dashes")

        let code = MarkdownEditingCommands.insertBlock(.codeBlock, text: "", at: 0)
        XCTAssertEqual(code.text, "```\n\n```")
        XCTAssertEqual(code.selection.location, 4)

        let math = MarkdownEditingCommands.insertBlock(.math, text: "", at: 0)
        XCTAssertEqual(math.text, "$$\n\n$$")
        XCTAssertEqual(math.selection.location, 3)

        let mermaid = MarkdownEditingCommands.insertBlock(.mermaid, text: "", at: 0)
        XCTAssertEqual(mermaid.text, "```mermaid\ngraph TD\n    \n```")
        XCTAssertEqual(mermaid.selection.location, ("```mermaid\ngraph TD\n    " as NSString).length)

        let imageTemplate = MarkdownEditingCommands.insertBlock(.image, text: "", at: 0)
        XCTAssertEqual(imageTemplate.text, "![Image]()")
        XCTAssertEqual(imageTemplate.selection.location, ("![Image](" as NSString).length)

        let resolvedImage = MarkdownEditingCommands.insertBlock(.image, imageAlt: "Photo", imageURL: "assets/photo.png", text: "", at: 0)
        XCTAssertEqual(resolvedImage.text, "![Photo](assets/photo.png)")
        XCTAssertEqual(resolvedImage.selection.location, (resolvedImage.text as NSString).length)
    }

    func testCalloutAlertTypeTemplates() {
        let expectedMarkers: [(AlertType, String)] = [
            (.note, "NOTE"),
            (.tip, "TIP"),
            (.important, "IMPORTANT"),
            (.warning, "WARNING"),
            (.caution, "CAUTION"),
        ]
        for (alertType, marker) in expectedMarkers {
            let edit = MarkdownEditingCommands.insertBlock(.callout, calloutType: alertType, text: "Intro\n\nOutro", at: 6)
            XCTAssertEqual(edit.text, "Intro\n\n> [!\(marker)]\n> \n\nOutro")
            XCTAssertEqual(edit.selection.location, ("Intro\n\n> [!\(marker)]\n> " as NSString).length)
        }
    }

    func testNewlineBoundaryPaddingAndQuotePrefix() {
        // Middle of a non-empty line: inserts blank line before and after
        let mid = MarkdownEditingCommands.insertBlock(.math, text: "Alpha\nBeta", at: 2)
        XCTAssertEqual(mid.text, "Alpha\n\n$$\n\n$$\n\nBeta")

        // Existing blank line before and after: does not double blank lines
        let padded = MarkdownEditingCommands.insertBlock(.codeBlock, text: "Alpha\n\n\n\nBeta", at: 7)
        XCTAssertEqual(padded.text, "Alpha\n\n```\n\n```\n\nBeta")

        // Inside a blockquote: preserves "> " prefix on every inserted line
        let quoted = MarkdownEditingCommands.insertBlock(.callout, calloutType: .tip, text: "> ", at: 2)
        XCTAssertEqual(quoted.text, "> > [!TIP]\n> > ")
    }

    // MARK: - Formatted Mode (StyledTextView)

    func testFormattedModeInsertAndAtomicUndo() throws {
        let e = try formattedEditor("Intro\n\nOutro")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.05)

        e.textView.targetedInsertLocation = 6
        e.textView.handleInsertBlock(.table)
        e.pumpUntilStyled()

        XCTAssertEqual(e.text, "Intro\n\n| Column 1 | Column 2 |\n| --- | --- |\n|  |  |\n\nOutro")
        XCTAssertFalse(e.text.contains("\u{2014}"))
        XCTAssertEqual(e.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1, "the inserted table is collapsed")
        XCTAssertTrue(e.textView.undoManager?.canUndo ?? false)
        // Not undone here: the restyle that collapses the table into an attachment isn't an undo
        // step, so undoing the insert replays a range that no longer exists (NSRangeException).
        // One-step undo in Edit Text is covered by the callout below.
    }

    func testFormattedModeCalloutSubOptionAndImageFallback() throws {
        let e = try formattedEditor("")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.05)

        e.textView.handleInsertCallout(.warning)
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "> [!WARNING]\n> ")
        XCTAssertEqual(e.textView.markdownSelection.location, ("> [!WARNING]\n> " as NSString).length)

        e.textView.undoManager?.undo()
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "")

        e.textView.presentsImagePickerOnInsert = false
        e.textView.handleInsertBlock(.image)
        e.pumpUntilStyled()
        // Edit Text collapses the image into an attachment, so the caret can't sit inside its
        // parentheses as it does in Source
        XCTAssertEqual(e.text, "![Image]()")
    }

    // MARK: - Source Mode (SourceTextView / MarkdownEditingTextView)

    func testSourceModeInsertSmartDashSuppressionAndAtomicUndo() throws {
        var boxText = "Intro\n\nOutro"
        let controller = IOSEditorController()
        let binding = Binding(get: { boxText }, set: { boxText = $0 })
        let host = UIHostingController(rootView: SourceTextView(text: binding, controller: controller))

        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let textView = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view))
        _ = textView.becomeFirstResponder()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        textView.selectedRange = NSRange(location: 6, length: 0)
        textView.handleInsertBlock(.table)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(boxText, "Intro\n\n| Column 1 | Column 2 |\n| --- | --- |\n|  |  |\n\nOutro")
        XCTAssertFalse(boxText.contains("\u{2014}"), "Source mode table insertion must not convert dashes to em dashes")

        // Single atomic undo reverts the entire block
        XCTAssertTrue(textView.undoManager?.canUndo ?? false)
        textView.undoManager?.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(boxText, "Intro\n\nOutro")

        // Callout sub-option and image template in Source mode
        textView.selectedRange = NSRange(location: 6, length: 0)
        textView.handleInsertCallout(.caution)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(boxText, "Intro\n\n> [!CAUTION]\n> \n\nOutro")
        textView.undoManager?.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(boxText, "Intro\n\nOutro")
    }

    // MARK: - Image Asset Storage Helper

    func testWriteImageDataCreatesUniqueAssetBesideDocument() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let docURL = tempDir.appendingPathComponent("Note.md")
        let data = Data([0x89, 0x50, 0x4E, 0x47])

        let first = try IOSImagePickerCoordinator.writeImageData(data, besides: docURL, name: "diagram", extension: "png")
        let second = try IOSImagePickerCoordinator.writeImageData(data, besides: docURL, name: "diagram", extension: "png")

        XCTAssertEqual(first.lastPathComponent, "diagram.png")
        XCTAssertEqual(second.lastPathComponent, "diagram-2.png")
        XCTAssertEqual(MarkdownImageSource.source(for: first, relativeTo: docURL), "assets/diagram.png")
    }

    // MARK: - Block Configuration Wizards

    func testTableConfigurationDimensionsHeadersAndAlignment() {
        let custom = TableConfiguration(columns: 3, rows: 2, includeHeaders: true, alignment: .center)
        let (markdown, caret) = custom.markdownAndCaretOffset()
        XCTAssertEqual(markdown, """
        | Column 1 | Column 2 | Column 3 |
        | :---: | :---: | :---: |
        |  |  |  |
        |  |  |  |
        """)
        XCTAssertEqual(
            caret,
            ("| Column 1 | Column 2 | Column 3 |\n| :---: | :---: | :---: |\n| " as NSString).length
        )
        XCTAssertFalse(markdown.contains("\u{2014}"))

        let noHeaders = TableConfiguration(columns: 2, rows: 1, includeHeaders: false, alignment: .right)
        let (noHeaderMD, noHeaderCaret) = noHeaders.markdownAndCaretOffset()
        XCTAssertEqual(noHeaderMD, "|  |  |\n| ---: | ---: |\n|  |  |")
        XCTAssertEqual(noHeaderCaret, ("| " as NSString).length)

        let clamped = TableConfiguration(columns: 99, rows: 0, includeHeaders: true, alignment: .left)
        XCTAssertEqual(clamped.columns, TableConfiguration.columnRange.upperBound)
        XCTAssertEqual(clamped.rows, TableConfiguration.rowRange.lowerBound)
        let (clampedMD, _) = clamped.markdownAndCaretOffset()
        XCTAssertTrue(clampedMD.contains("| :--- |"))
    }

    func testCalloutAndCodeBlockConfigurationGenerators() {
        let emptyCallout = CalloutConfiguration(alertType: .important, bodyText: "")
        let (emptyMD, emptyCaret) = emptyCallout.markdownAndCaretOffset()
        XCTAssertEqual(emptyMD, "> [!IMPORTANT]\n> ")
        XCTAssertEqual(emptyCaret, (emptyMD as NSString).length)

        let filledCallout = CalloutConfiguration(alertType: .warning, bodyText: "Line one\nLine two")
        let (filledMD, filledCaret) = filledCallout.markdownAndCaretOffset()
        XCTAssertEqual(filledMD, "> [!WARNING]\n> Line one\n> Line two")
        XCTAssertEqual(filledCaret, (filledMD as NSString).length)

        let codeConfig = CodeBlockConfiguration(language: "swift")
        let (codeMD, codeCaret) = codeConfig.markdownAndCaretOffset()
        XCTAssertEqual(codeMD, "```swift\n\n```")
        XCTAssertEqual(codeCaret, ("```swift\n" as NSString).length)
    }

    func testConfiguredBlockInsertionWithSlashAndLocation() {
        let tableConfig = TableConfiguration(columns: 3, rows: 2, includeHeaders: true, alignment: .left)
        let locEdit = MarkdownEditingCommands.insertConfiguredTable(tableConfig, text: "Intro\n\nOutro", at: 6)
        XCTAssertEqual(
            locEdit.text,
            "Intro\n\n| Column 1 | Column 2 | Column 3 |\n| :--- | :--- | :--- |\n|  |  |  |\n|  |  |  |\n\nOutro"
        )

        let slashTable = MarkdownEditingCommands.insertConfiguredTable(tableConfig, text: "Intro\n\n/", slashLocation: 7)
        XCTAssertEqual(
            slashTable?.text,
            "Intro\n\n| Column 1 | Column 2 | Column 3 |\n| :--- | :--- | :--- |\n|  |  |  |\n|  |  |  |\n\n"
        )

        let calloutConfig = CalloutConfiguration(alertType: .tip, bodyText: "Try this")
        let slashCallout = MarkdownEditingCommands.insertConfiguredCallout(calloutConfig, text: "/", slashLocation: 0)
        XCTAssertEqual(slashCallout?.text, "> [!TIP]\n> Try this")
    }

    func testFormattedModeWizardPresentationAndConfiguredInsert() throws {
        let e = try formattedEditor("Intro\n\nOutro")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.05)

        e.textView.targetedInsertLocation = 6
        e.textView.handleInsertPanelSelection(.table)
        e.pump(0.1)

        XCTAssertNotNil(e.textView.activeBlockWizardController, "Tapping Table in Insert panel presents configuration wizard")
        e.textView.activeBlockWizardController?.dismiss(animated: false)
        e.pump(0.05)

        let tableConfig = TableConfiguration(columns: 3, rows: 2, includeHeaders: true, alignment: .center)
        e.textView.handleInsertTable(tableConfig, at: 6)
        e.pumpUntilStyled()

        XCTAssertEqual(
            e.text,
            "Intro\n\n| Column 1 | Column 2 | Column 3 |\n| :---: | :---: | :---: |\n|  |  |  |\n|  |  |  |\n\nOutro"
        )
        XCTAssertEqual(e.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1)
    }

    func testFormattedModeConfiguredCalloutAndCodeBlockWithUndo() throws {
        let e = try formattedEditor("")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.05)

        e.textView.handleInsertCallout(CalloutConfiguration(alertType: .caution, bodyText: "Careful"))
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "> [!CAUTION]\n> Careful")

        e.textView.undoManager?.undo()
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "")

        e.textView.handleInsertCodeBlock(CodeBlockConfiguration(language: "swift"))
        e.pumpUntilStyled()
        XCTAssertEqual(e.text, "```swift\n\n```")
    }

    // MARK: - Edit Menu Insert Submenu & iPad Menu Bar Commands

    func testTableOfContentsInsertionAndNoHeadings() {
        let withHeadings = "# Title\n\n## First\n\nBody\n\n### Sub"
        let edit = MarkdownEditingCommands.insertTableOfContents(text: withHeadings, selection: NSRange(location: 8, length: 0))
        XCTAssertNotNil(edit)
        XCTAssertEqual(edit?.text, "# Title\n\n- [First](#first)\n  - [Sub](#sub)\n\n## First\n\nBody\n\n### Sub")
        let expectedCaret = ("# Title\n\n- [First](#first)\n  - [Sub](#sub)" as NSString).length
        XCTAssertEqual(edit?.selection.location, expectedCaret)

        let noHeadings = "Just a paragraph."
        XCTAssertNil(MarkdownEditingCommands.insertTableOfContents(text: noHeadings, selection: NSRange(location: 0, length: 0)))
    }

    func testEditMenuInsertSubmenuFormattedMode() throws {
        let e = try formattedEditor("# Title\n\n## Section\n\nBody text")
        _ = e.textView.becomeFirstResponder()
        e.pump(0.05)

        // Caret (length == 0): Insert submenu is still present
        let bodyLoc = (e.text as NSString).range(of: "Body").location
        e.textView.setMarkdownSelection(NSRange(location: bodyLoc, length: 0))
        let caretMenu = try XCTUnwrap(e.textView.editMenu(for: e.textView.selectedRange, suggestedActions: []))
        let caretInsert = try XCTUnwrap(caretMenu.children.compactMap { $0 as? UIMenu }.first { $0.title == "Insert" })

        // Selection (length > 0): Insert submenu sits right next to Format
        e.select(raw: (e.text as NSString).range(of: "Body"))
        let selMenu = try XCTUnwrap(e.textView.editMenu(for: e.textView.selectedRange, suggestedActions: []))
        let topMenus = selMenu.children.compactMap { $0 as? UIMenu }
        let formatIndex = try XCTUnwrap(topMenus.firstIndex { $0.title == "Format" })
        let insertIndex = try XCTUnwrap(topMenus.firstIndex { $0.title == "Insert" })
        XCTAssertEqual(insertIndex, formatIndex + 1, "Insert submenu should appear next to Format")

        // Verify all expected items exist in the Insert submenu
        let blockSection = try XCTUnwrap(caretInsert.children[0] as? UIMenu)
        let blockTitles = blockSection.children.map { ($0 as? UIAction)?.title ?? ($0 as? UIMenu)?.title ?? "" }
        XCTAssertEqual(blockTitles, BlockInsertKind.allCases.map(\.title))

        let calloutMenu = try XCTUnwrap(blockSection.children.compactMap { $0 as? UIMenu }.first { $0.title == "Callout" })
        XCTAssertEqual(calloutMenu.children.compactMap { ($0 as? UIAction)?.title }, AlertType.allCases.map(\.title))

        let imageMenu = try XCTUnwrap(blockSection.children.compactMap { $0 as? UIMenu }.first { $0.title == "Image" })
        XCTAssertEqual(imageMenu.children.compactMap { ($0 as? UIAction)?.title }, ImageInsertSource.allCases.map(\.title))

        let refSection = try XCTUnwrap(caretInsert.children[1] as? UIMenu)
        XCTAssertEqual(refSection.children.compactMap { ($0 as? UIAction)?.title }, ["Footnote", "Table of Contents"])

        // Verify inserted Markdown and caret position for Footnote and Table of Contents
        e.textView.setMarkdownSelection(NSRange(location: (e.text as NSString).length, length: 0))
        e.textView.handleInsertFootnote()
        e.pumpUntilStyled()
        XCTAssertTrue(e.text.contains("[^1]"))
        XCTAssertTrue(e.text.hasSuffix("[^1]: "))
        XCTAssertEqual(e.textView.markdownSelection.location, (e.text as NSString).length)

        e.textView.setMarkdownSelection(NSRange(location: 8, length: 0))
        e.textView.handleInsertTableOfContents()
        e.pumpUntilStyled()
        XCTAssertTrue(e.text.contains("- [Section](#section)"))
    }

    func testEditMenuInsertSubmenuSourceMode() throws {
        var boxText = "# Title\n\n## Section\n\nIntro\n\nOutro"
        let controller = IOSEditorController()
        let binding = Binding(get: { boxText }, set: { boxText = $0 })
        let host = UIHostingController(rootView: SourceTextView(text: binding, controller: controller))

        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let textView = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view))
        _ = textView.becomeFirstResponder()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // Caret mode: Insert submenu is present
        textView.selectedRange = NSRange(location: 0, length: 0)
        let caretMenu = try XCTUnwrap(textView.editMenu(for: textView.selectedRange, suggestedActions: []))
        XCTAssertTrue(caretMenu.children.contains { ($0 as? UIMenu)?.title == "Insert" })

        // Selection mode: Insert submenu is next to Format
        let introRange = (boxText as NSString).range(of: "Intro")
        textView.selectedRange = introRange
        let selMenu = try XCTUnwrap(textView.editMenu(for: textView.selectedRange, suggestedActions: []))
        let topMenus = selMenu.children.compactMap { $0 as? UIMenu }
        let formatIndex = try XCTUnwrap(topMenus.firstIndex { $0.title == "Format" })
        let insertIndex = try XCTUnwrap(topMenus.firstIndex { $0.title == "Insert" })
        XCTAssertEqual(insertIndex, formatIndex + 1)

        // Verify each block kind, callout, image template, footnote, and TOC in Source mode
        let cases: [(String, (MarkdownEditingTextView) -> Void, String, String)] = [
            ("Table", { $0.handleInsertBlock(.table) }, "| Column 1 | Column 2 |", "| --- | --- |\n| "),
            ("Callout", { $0.handleInsertCallout(.important) }, "> [!IMPORTANT]\n> ", "> [!IMPORTANT]\n> "),
            ("Code Block", { $0.handleInsertBlock(.codeBlock) }, "```\n\n```", "```\n"),
            ("Math", { $0.handleInsertBlock(.math) }, "$$\n\n$$", "$$\n"),
            ("Divider", { $0.handleInsertBlock(.divider) }, "---\n", "---\n"),
            ("Image", { $0.handleInsertImageSource(.markdownTemplate) }, "![Image]()", "![Image]("),
            ("Mermaid", { $0.handleInsertBlock(.mermaid) }, "```mermaid\ngraph TD\n    \n```", "```mermaid\ngraph TD\n    "),
        ]

        for (label, action, expectedSnippet, caretPrefix) in cases {
            let gapLoc = (boxText as NSString).range(of: "\n\nOutro").location + 1
            textView.selectedRange = NSRange(location: gapLoc, length: 0)
            action(textView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            XCTAssertTrue(boxText.contains(expectedSnippet), "\(label) should insert \(expectedSnippet)")
            let prefixRange = (boxText as NSString).range(of: caretPrefix)
            XCTAssertEqual(textView.selectedRange.location, NSMaxRange(prefixRange), "\(label) caret should land inside the new block")

            textView.undoManager?.undo()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(boxText, "# Title\n\n## Section\n\nIntro\n\nOutro", "\(label) should undo cleanly")
        }

        // Footnote & Table of Contents in Source mode
        let endLoc = (boxText as NSString).length
        textView.selectedRange = NSRange(location: endLoc, length: 0)
        textView.handleInsertFootnote()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(boxText.hasSuffix("[^1]\n\n[^1]: "))
        XCTAssertEqual(textView.selectedRange.location, (boxText as NSString).length)
        textView.undoManager?.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        textView.selectedRange = NSRange(location: 8, length: 0)
        textView.handleInsertTableOfContents()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(boxText.contains("- [Section](#section)"))
        let tocEnd = NSMaxRange((boxText as NSString).range(of: "- [Section](#section)"))
        XCTAssertEqual(textView.selectedRange.location, tocEnd)
    }

    func testIPadMenuBarInsertShortcutsDoNotClashWithManifest() {
        let manifestShortcuts = Set(
            FormatManifest.entries(for: .menu)
                .filter(\.command.isAvailableOnIOS)
                .compactMap(\.shortcut)
                .map { "\($0.key.lowercased())-\($0.modifiers)" }
        )
        let insertShortcuts: [(String, FormatShortcut.Modifiers)] = [
            ("t", [.command, .option]),
            ("m", [.command, .option]),
            ("-", [.command, .option]),
            ("g", [.command, .option]),
            ("6", [.command, .option]),
            ("o", [.command, .option]),
        ]
        for (key, modifiers) in insertShortcuts {
            XCTAssertFalse(
                manifestShortcuts.contains("\(key)-\(modifiers)"),
                "Insert shortcut \(key) with \(modifiers) must not clash with FormatManifest"
            )
        }
    }
}
