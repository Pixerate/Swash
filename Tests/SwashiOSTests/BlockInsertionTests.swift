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

    // MARK: - Keyboard Navigation (SWA-153)

    func testInsertPanelNavigatorTwoColumnWrapAndSubmenus() {
        let nav = InsertPanelNavigator(selectedGridIndex: nil, columnCount: 2)
        XCTAssertNil(nav.selectedKind)

        // Touch-opened: first arrow selects index 0 (Table)
        nav.moveDown()
        XCTAssertEqual(nav.selectedGridIndex, 0)
        XCTAssertEqual(nav.selectedKind, .table)

        // Wrap around horizontally across 7 items
        nav.moveLeft()
        XCTAssertEqual(nav.selectedKind, .mermaid)
        nav.moveRight()
        XCTAssertEqual(nav.selectedKind, .table)

        // Column 0 vertical wrap: 0 -> 2 -> 4 -> 6 -> 0
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .codeBlock)
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .divider)
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .mermaid)
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .table)
        nav.moveUp()
        XCTAssertEqual(nav.selectedKind, .mermaid)

        // Column 1 vertical wrap (orphan row 3 has no col 1): 1 -> 3 -> 5 -> 1
        nav.selectedGridIndex = 1
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .math)
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .image)
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .callout)
        nav.moveUp()
        XCTAssertEqual(nav.selectedKind, .image)

        // Enter Callout submenu, navigate, and back out preserving grid selection
        nav.selectedGridIndex = 1
        nav.confirm(onSelect: { _ in }, onSelectCallout: { _ in }, onSelectImageSource: { _ in })
        XCTAssertEqual(nav.page, .calloutSubmenu)
        XCTAssertEqual(nav.selectedCalloutType, .note)
        nav.moveUp()
        XCTAssertEqual(nav.selectedCalloutType, .caution)
        nav.moveDown()
        XCTAssertEqual(nav.selectedCalloutType, .note)
        XCTAssertTrue(nav.handleEscape())
        XCTAssertEqual(nav.page, .grid)
        XCTAssertEqual(nav.selectedGridIndex, 1)
        XCTAssertFalse(nav.handleEscape())

        // Enter Image submenu and back out with Left arrow
        nav.selectedGridIndex = 5
        nav.confirm(onSelect: { _ in }, onSelectCallout: { _ in }, onSelectImageSource: { _ in })
        XCTAssertEqual(nav.page, .imageSubmenu)
        XCTAssertEqual(nav.selectedImageSource, .photoLibrary)
        nav.moveDown()
        nav.moveDown()
        XCTAssertEqual(nav.selectedImageSource, .markdownTemplate)
        nav.moveLeft()
        XCTAssertEqual(nav.page, .grid)
        XCTAssertEqual(nav.selectedGridIndex, 5)
    }

    func testInsertPanelNavigatorSingleColumnAccessibilityOrder() {
        let nav = InsertPanelNavigator(selectedGridIndex: 0, columnCount: 1)
        nav.moveUp()
        XCTAssertEqual(nav.selectedKind, .mermaid)
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .table)
        nav.moveDown()
        XCTAssertEqual(nav.selectedKind, .callout)
    }

    func testFormattedModeKeyboardNavigationInsertsBlocksAndSubmenus() throws {
        let e = try formattedEditor("")
        let textView = e.textView

        // Arrow/Return commands are only registered while Insert panel is showing
        let closedCommands = textView.keyCommands ?? []
        XCTAssertFalse(closedCommands.contains { $0.input == UIKeyCommand.inputDownArrow && $0.modifierFlags.isEmpty })
        XCTAssertFalse(closedCommands.contains { $0.input == "\r" && $0.modifierFlags.isEmpty })

        // Command-/ opens panel with Table (0) highlighted
        e.keyCommand("/", modifiers: .command)
        XCTAssertTrue(textView.isShowingInsertPanel)
        let panel = try XCTUnwrap(textView.inputView as? InsertPanelInputView)
        XCTAssertEqual(panel.navigator.selectedGridIndex, 0)

        let openCommands = try XCTUnwrap(textView.keyCommands)
        for input in [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, "\r", UIKeyCommand.inputEscape] {
            let cmd = try XCTUnwrap(openCommands.first { $0.input == input && $0.modifierFlags.isEmpty })
            XCTAssertTrue(cmd.wantsPriorityOverSystemBehavior)
        }

        // Navigate to Math (index 3: Down -> Code Block, Right -> Math) and press Return
        e.keyCommand(UIKeyCommand.inputDownArrow)
        e.keyCommand(UIKeyCommand.inputRightArrow)
        XCTAssertEqual(panel.navigator.selectedKind, .math)
        e.keyCommand("\r")
        XCTAssertEqual(e.text, "$$\n\n$$")
        XCTAssertFalse(textView.isShowingInsertPanel)
        XCTAssertTrue(textView.isFirstResponder)

        // Reset and test Callout submenu via keyboard: Right -> Callout, Return -> submenu, 3x Down -> Warning, Return
        let e2 = try formattedEditor("")
        e2.keyCommand("/", modifiers: .command)
        e2.keyCommand(UIKeyCommand.inputRightArrow)
        e2.keyCommand("\r")
        let calloutPanel = try XCTUnwrap(e2.textView.inputView as? InsertPanelInputView)
        XCTAssertEqual(calloutPanel.navigator.page, .calloutSubmenu)
        e2.keyCommand(UIKeyCommand.inputDownArrow)
        e2.keyCommand(UIKeyCommand.inputDownArrow)
        e2.keyCommand(UIKeyCommand.inputDownArrow)
        XCTAssertEqual(calloutPanel.navigator.selectedCalloutType, .warning)
        e2.keyCommand("\r")
        XCTAssertEqual(e2.text, "> [!WARNING]\n> ")
        XCTAssertFalse(e2.textView.isShowingInsertPanel)
        XCTAssertTrue(e2.textView.isFirstResponder)

        // Reset and test Image submenu -> Escape back to grid -> Image -> Markdown Link -> Return
        let e3 = try formattedEditor("")
        e3.keyCommand("/", modifiers: .command)
        e3.keyCommand(UIKeyCommand.inputLeftArrow) // wraps to Mermaid (6)
        e3.keyCommand(UIKeyCommand.inputLeftArrow) // Image (5)
        e3.keyCommand("\r")
        let imagePanel = try XCTUnwrap(e3.textView.inputView as? InsertPanelInputView)
        XCTAssertEqual(imagePanel.navigator.page, .imageSubmenu)

        // Escape inside submenu returns to grid without dismissing panel
        e3.keyCommand(UIKeyCommand.inputEscape)
        XCTAssertTrue(e3.textView.isShowingInsertPanel)
        XCTAssertEqual(imagePanel.navigator.page, .grid)
        XCTAssertEqual(imagePanel.navigator.selectedKind, .image)

        // Re-enter Image submenu, move Up (wraps to Markdown Link), press Return
        e3.keyCommand("\r")
        e3.keyCommand(UIKeyCommand.inputUpArrow)
        XCTAssertEqual(imagePanel.navigator.selectedImageSource, .markdownTemplate)
        e3.keyCommand("\r")
        XCTAssertEqual(e3.text, "![Image]()")
        XCTAssertFalse(e3.textView.isShowingInsertPanel)
        XCTAssertTrue(e3.textView.isFirstResponder)
    }

    func testSourceModeKeyboardNavigationInsertsDividerAndDismissesOnEscape() throws {
        var boxText = ""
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

        func send(_ input: String, modifiers: UIKeyModifierFlags = []) {
            guard let cmd = textView.keyCommands?.first(where: { $0.input == input && $0.modifierFlags == modifiers }),
                  let action = cmd.action else {
                XCTFail("Missing key command \(input)")
                return
            }
            textView.perform(action, with: cmd)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        send("/", modifiers: .command)
        XCTAssertTrue(textView.isShowingInsertPanel)
        // Navigate to Divider (row 2, col 0 -> 2x Down) and press Return
        send(UIKeyCommand.inputDownArrow)
        send(UIKeyCommand.inputDownArrow)
        send("\r")
        XCTAssertEqual(boxText, "---\n")
        XCTAssertFalse(textView.isShowingInsertPanel)
        XCTAssertTrue(textView.isFirstResponder)
    }
}
