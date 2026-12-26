//
//  EditTextUndoTests.swift
//  SwashiOSTests
//
//  Undo in the Edit Text editor: a deletion comes back whole, typing near tables and images
//  stays undoable, and a backspace that unformats is its own step.
//

import UIKit
import XCTest
import PixerateMarkdown
@testable import Swash

@MainActor
final class EditTextUndoTests: XCTestCase {
    private var harnesses: [EditorHarness] = []
    private var savedDefaults: [String: Any?] = [:]
    private var savedCopyeditAvailable = WritingBandleaderFactory.isCopyeditAvailable
    private let keys = [WritingPartnerDefaults.mode, WritingPartnerDefaults.spelling, WritingPartnerDefaults.stats,
                        WritingPartnerDefaults.introShown, WritingPartnerDefaults.undoReminderShown]

    override func setUp() async throws {
        try await super.setUp()
        let defaults = UserDefaults.standard
        for key in keys { savedDefaults[key] = defaults.object(forKey: key) }
        defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
        defaults.set(false, forKey: WritingPartnerDefaults.spelling)
        defaults.removeObject(forKey: WritingPartnerDefaults.stats)
        WritingPartnerDefaults.setIntroShown(true, defaults)
        WritingPartnerDefaults.setUndoReminderShown(true, defaults)
        savedCopyeditAvailable = WritingBandleaderFactory.isCopyeditAvailable
        WritingBandleaderFactory.isCopyeditAvailable = { true }
    }

    override func tearDown() async throws {
        for harness in harnesses { harness.tearDown() }
        harnesses.removeAll()
        WritingBandleaderFactory.isCopyeditAvailable = savedCopyeditAvailable
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        try await super.tearDown()
    }

    private func editor(_ markdown: String = "", partner: WritingPartnerMode = .copyedit,
                        file: StaticString = #filePath, line: UInt = #line) throws -> EditorHarness {
        UserDefaults.standard.set(partner.rawValue, forKey: WritingPartnerDefaults.mode)
        let harness = try EditorHarness(markdown, file: file, line: line)
        harnesses.append(harness)
        harness.textView.becomeFirstResponder()
        return harness
    }

    private func waitForPartner(_ harness: EditorHarness, limit: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(limit)
        harness.pump(0.05)
        while Date() < deadline, !harness.coordinator.writingPartner.isIdle { harness.pump(0.02) }
        harness.pump(0.1)
    }

    /// Types through `UITextInput.replace(_:withText:)`, as the keyboard does, so each change is undoable.
    private func typeUndoably(_ string: String, in harness: EditorHarness) {
        for character in string {
            replaceUndoably(harness.textView.selectedRange, with: String(character), in: harness)
        }
        harness.pumpUntilStyled()
    }

    /// One change through `UITextInput`, after asking the delegate (a storage range).
    private func replaceUndoably(_ range: NSRange, with text: String, in harness: EditorHarness) {
        let textView = harness.textView
        guard textView.delegate?.textView?(textView, shouldChangeTextIn: range, replacementText: text) ?? true,
              let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end) else { return }
        textView.replace(textRange, withText: text)
        harness.pump(0.02)
    }

    /// Deletes `count` characters before the caret one keystroke at a time, as Backspace does.
    private func backspaceUndoably(_ count: Int, in harness: EditorHarness) {
        for _ in 0..<count {
            let caret = harness.textView.selectedRange.location
            guard caret > 0 else { return }
            replaceUndoably(NSRange(location: caret - 1, length: 1), with: "", in: harness)
        }
        harness.pumpUntilStyled()
    }

    private var undoManager: UndoManager { harnesses.last!.textView.undoManager! }

    // MARK: Restyling keeps the history (GOTCHAS #131)

    func testTypingAfterATableStaysUndoable() throws {
        let harness = try editor("| a | b |\n| - | - |\n| 1 | 2 |\n\nText", partner: .off)
        harness.caret(after: "Text")
        typeUndoably(" more", in: harness)
        XCTAssertEqual(harness.attachments().count, 1, "the table is still an attachment")
        XCTAssertTrue(undoManager.canUndo, "restyling the table before the paragraph cleared the history")
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertNotEqual(harness.text, "| a | b |\n| - | - |\n| 1 | 2 |\n\nText more")
        XCTAssertTrue(harness.text.hasPrefix("| a | b |\n| - | - |\n| 1 | 2 |\n\nText"))
    }

    func testTypingInAParagraphWithAnImageStaysUndoable() throws {
        let harness = try editor("Before ![alt](missing.png) after", partner: .off)
        harness.caret(after: "after")
        typeUndoably(" more", in: harness)
        XCTAssertEqual(harness.attachments().count, 1, "the image is still an attachment")
        XCTAssertTrue(undoManager.canUndo, "restyling the image's paragraph cleared the history")
        while undoManager.canUndo { undoManager.undo(); harness.pumpUntilStyled() }
        XCTAssertEqual(harness.text, "Before ![alt](missing.png) after")
        XCTAssertEqual(harness.attachments().count, 1)
    }

    func testAttributeOnlyRestyleMatchesAFullPass() throws {
        let harness = try editor("# Title\n\nBefore ![alt](missing.png) after\n\n| a | b |\n| - | - |\n| 1 | 2 |\n\nEnd", partner: .off)
        harness.caret(after: "after")
        typeUndoably(" more **bold**", in: harness)
        let incremental = harness.fingerprint()
        harness.forceFullRestyle()
        XCTAssertEqual(incremental, harness.fingerprint(), firstDifference(incremental, harness.fingerprint()))
        XCTAssertTrue(undoManager.canUndo, "a full pass over unchanged attachments keeps the history")
    }

    func testToolbarHearsEachRestyle() throws {
        let harness = try editor("Text", partner: .off)
        let restyled = expectation(forNotification: StyledUITextView.didRestyle, object: harness.textView)
        harness.caret(after: "Text")
        typeUndoably("s", in: harness)
        wait(for: [restyled], timeout: 5)
    }

    // MARK: Deleting and undoing

    /// UIKit selects the text an undo restores. Moving the caret afterwards makes it record a step
    /// of its own, so the next Undo takes away the restored text again (GOTCHAS #217): leave it.
    func testUndoingADeletionRestoresItAndTheStepBefore() throws {
        let harness = try editor("The cat", partner: .off)
        harness.caret(after: "The cat")
        typeUndoably(" sat", in: harness)
        replaceUndoably(NSRange(location: 7, length: 4), with: "", in: harness)
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "The cat")
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "The cat sat")
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "The cat sa", "the next Undo takes back the last keystroke")
    }

    func testBackspaceThatUnformatsIsItsOwnUndoStep() throws {
        let harness = try editor("Text\n\n- ", partner: .off)
        harness.caret(after: "Text")
        typeUndoably("s", in: harness)
        harness.caret(after: "- ")
        harness.pump()
        backspaceUndoably(1, in: harness)
        XCTAssertEqual(harness.text, "Texts\n\n")
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "Texts\n\n- ", "one Undo takes back the unformat only")
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "Text\n\n- ")
    }

    // MARK: Spelling the partner put back

    private static let nonsense = "qzxvbnq"

    func testARestoredWordIsMarkedWithLearnSpelling() throws {
        UserDefaults.standard.set(true, forKey: WritingPartnerDefaults.spelling)
        let harness = try editor("I saw \(Self.nonsense) there")
        let partner = harness.coordinator.writingPartner
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let range = (harness.text as NSString).range(of: Self.nonsense)
        partner.markRestoredWord(in: range, original: Self.nonsense, host: host)
        let mark = try XCTUnwrap(partner.marks.first, "the restored word is marked")
        XCTAssertEqual(mark.range, range)
        XCTAssertTrue(PartnerChoices.forMark(mark).items.contains { $0.action == .learnSpelling })
    }

    func testAddToDictionaryLearnsTheWordAndClearsItsMark() throws {
        UserDefaults.standard.set(true, forKey: WritingPartnerDefaults.spelling)
        defer { UITextChecker.unlearnWord(Self.nonsense) }
        let harness = try editor("I saw \(Self.nonsense) there")
        let partner = harness.coordinator.writingPartner
        let host = try XCTUnwrap(harness.coordinator.partnerHost)
        let range = (harness.text as NSString).range(of: Self.nonsense)
        partner.markRestoredWord(in: range, original: Self.nonsense, host: host)
        XCTAssertEqual(partner.marks.count, 1)

        harness.select(raw: NSRange(location: range.location + 2, length: 0))
        let titles = harness.textView.writingPartnerMenu()?.children.map(\.title) ?? []
        XCTAssertTrue(titles.contains("Add to Dictionary"), "\(titles)")
        let unknown = try XCTUnwrap(partner.unknownWord(at: harness.textView.markdownSelection, in: host))
        XCTAssertEqual(unknown.word, Self.nonsense)
        partner.addToDictionary(unknown.word, in: host)
        XCTAssertTrue(partner.marks.isEmpty, "learning the word takes its mark away")
        XCTAssertTrue(UITextChecker.hasLearnedWord(Self.nonsense))
        XCTAssertNil(partner.unknownWord(at: harness.textView.markdownSelection, in: host), "no longer offered")

        // Only where the simulator's spell checker has its dictionary: without it every word is unknown
        let known = UITextChecker().rangeOfMisspelledWord(in: "saw", range: NSRange(location: 0, length: 3), startingAt: 0,
                                                          wrap: false, language: IOSWritingPartnerHost.checkerLanguage)
        if known.location == NSNotFound {
            harness.caret(after: "I saw")
            XCTAssertNil(partner.unknownWord(at: harness.textView.markdownSelection, in: host), "not for a real word")
        }
    }

    func testUndoingASpellingFixMarksTheWord() throws {
        UserDefaults.standard.set(true, forKey: WritingPartnerDefaults.spelling)
        let harness = try editor()
        typeUndoably("I saw teh ", in: harness)
        waitForPartner(harness)
        guard harness.text == "I saw the " else {
            throw XCTSkip("this device's spell checker didn't fix “teh” (GOTCHAS #78): \(harness.text)")
        }
        XCTAssertEqual(undoManager.undoActionName, WritingPartnerDefaults.actionName)
        undoManager.undo()
        harness.pumpUntilStyled()
        waitForPartner(harness)
        XCTAssertEqual(harness.text, "I saw teh ")
        let partner = harness.coordinator.writingPartner
        XCTAssertTrue(partner.marks.contains { $0.original == "teh" }, "the restored word is marked to learn or fix")
        // The partner puts the caret back after undoing its fix: the next Undo must still be the
        // last keystroke, not the restored word again
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "I saw teh", "the next Undo takes back the last keystroke")
    }

    func testUIKitPreservesAttachmentOnPreCollapsedReplaceUndoRedo() throws {
        let harness = try editor("Intro\n\nOutro", partner: .off)
        let tv = StyledUITextView()
        tv.text = "Intro\n\nOutro"
        harness.textView.window?.addSubview(tv)
        defer { tv.removeFromSuperview() }
        _ = tv.becomeFirstResponder()

        let tableMarkdown = "| Column 1 | Column 2 |\n| --- | --- |\n|  |  |"
        let tableData = MarkdownTableData(headers: ["Column 1", "Column 2"], alignments: [.left, .left], rows: [["", ""]])
        let attachment = TableTextAttachment(tableData: tableData, flavor: .github, originalMarkdown: tableMarkdown, onUpdate: nil)

        // Insert pre-collapsed U+FFFC through UITextInput, then attach TableTextAttachment via setAttributes
        tv.replaceUndoably(NSRange(location: 7, length: 0), with: "\u{FFFC}\n\n", actionName: "Insert Table")
        tv.textStorage.setAttributes([.attachment: attachment], range: NSRange(location: 7, length: 1))

        XCTAssertEqual(swashRawMarkdown(from: tv.textStorage), "Intro\n\n\(tableMarkdown)\n\nOutro")
        XCTAssertTrue(tv.undoManager?.canUndo ?? false)

        tv.undoManager?.undo()
        XCTAssertEqual(swashRawMarkdown(from: tv.textStorage), "Intro\n\nOutro")
        XCTAssertTrue(tv.undoManager?.canRedo ?? false)

        tv.undoManager?.redo()
        let redoneAttachment = tv.textStorage.attribute(.attachment, at: 7, effectiveRange: nil) as? TableTextAttachment
        XCTAssertNotNil(redoneAttachment, "UIKit must retain .attachment across undo/redo")
        XCTAssertEqual(redoneAttachment?.originalMarkdown, tableMarkdown)
        XCTAssertEqual(swashRawMarkdown(from: tv.textStorage), "Intro\n\n\(tableMarkdown)\n\nOutro")
    }

    // MARK: Programmatic attachment inserts and replacements (SWA-150)

    func testSlashMenuInsertTableAndImageUndoBackToSlashAndRedo() throws {
        let tableHarness = try editor("Intro\n\n", partner: .off)
        tableHarness.caret(after: "\n\n")
        typeUndoably("/", in: tableHarness)
        XCTAssertEqual(tableHarness.text, "Intro\n\n/")

        tableHarness.coordinator.insertBlock(.table, slashLocation: 7, in: tableHarness.textView)
        tableHarness.pumpUntilStyled()
        let expectedTable = "Intro\n\n| Column 1 | Column 2 |\n| --- | --- |\n|  |  |\n\n"
        XCTAssertEqual(tableHarness.text, expectedTable)
        XCTAssertEqual(tableHarness.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1)

        // First Undo reverts the table back to the typed "/" as its own step
        undoManager.undo()
        tableHarness.pumpUntilStyled()
        XCTAssertEqual(tableHarness.text, "Intro\n\n/")
        XCTAssertEqual(tableHarness.attachments().count, 0)
        XCTAssertTrue(undoManager.canRedo)

        undoManager.redo()
        tableHarness.pumpUntilStyled()
        XCTAssertEqual(tableHarness.text, expectedTable)
        XCTAssertEqual(tableHarness.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1)

        // Image via Insert panel / programmatic image insert
        let imageHarness = try editor("Note\n\n", partner: .off)
        imageHarness.textView.presentsImagePickerOnInsert = false
        imageHarness.textView.targetedInsertLocation = 6
        imageHarness.textView.handleInsertBlock(.image)
        imageHarness.pumpUntilStyled()
        XCTAssertEqual(imageHarness.text, "Note\n\n![Image]()")
        XCTAssertEqual(imageHarness.attachments().compactMap { $0.attachment as? ImageTextAttachment }.count, 1)

        undoManager.undo()
        imageHarness.pumpUntilStyled()
        XCTAssertEqual(imageHarness.text, "Note\n\n")
        XCTAssertEqual(imageHarness.attachments().count, 0)

        undoManager.redo()
        imageHarness.pumpUntilStyled()
        XCTAssertEqual(imageHarness.text, "Note\n\n![Image]()")
        XCTAssertEqual(imageHarness.attachments().compactMap { $0.attachment as? ImageTextAttachment }.count, 1)
    }

    func testMixedTypingAndTableInsertUndoRedoStack() throws {
        let harness = try editor("Start", partner: .off)
        harness.caret(after: "Start")
        typeUndoably("\n\nOutro", in: harness)

        harness.textView.targetedInsertLocation = 6
        harness.textView.handleInsertBlock(.table)
        harness.pumpUntilStyled()
        let withTable = "Start\n\n| Column 1 | Column 2 |\n| --- | --- |\n|  |  |\n\nOutro"
        XCTAssertEqual(harness.text, withTable)
        XCTAssertEqual(harness.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1)

        harness.caret(after: "Outro")
        typeUndoably("!", in: harness)
        XCTAssertEqual(harness.text, withTable + "!")

        // Step 1 undo: removes "!", keeps table
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, withTable)
        XCTAssertEqual(harness.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1)
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertTrue(undoManager.canRedo)

        // Step 2 undo: removes table, keeps "Start\n\nOutro"
        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, "Start\n\nOutro")
        XCTAssertEqual(harness.attachments().count, 0)
        XCTAssertTrue(undoManager.canUndo)
        XCTAssertTrue(undoManager.canRedo)

        // Remaining undos: remove "\n\nOutro" back to "Start"
        while undoManager.canUndo {
            undoManager.undo()
            harness.pumpUntilStyled()
        }
        XCTAssertEqual(harness.text, "Start")
        XCTAssertFalse(undoManager.canUndo)
        XCTAssertTrue(undoManager.canRedo)

        // Redo all steps back to withTable + "!"
        while harness.text != withTable && undoManager.canRedo {
            undoManager.redo()
            harness.pumpUntilStyled()
        }
        XCTAssertEqual(harness.text, withTable)
        XCTAssertEqual(harness.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1)

        undoManager.redo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, withTable + "!")
        XCTAssertEqual(harness.attachments().compactMap { $0.attachment as? TableTextAttachment }.count, 1)
        XCTAssertFalse(undoManager.canRedo)
    }

    func testReplacingAttachmentWithAttachmentIsUndoableAndRedoable() throws {
        let initial = "Before ![old](a.png) after"
        let replaced = "Before ![new](b.png) after"
        let harness = try editor(initial, partner: .off)
        XCTAssertEqual(harness.attachments().count, 1)

        harness.coordinator.applyEdit(
            in: harness.textView,
            newRawText: replaced,
            rawSelection: NSRange(location: (replaced as NSString).length, length: 0),
            actionName: "Update Image"
        )
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, replaced)
        XCTAssertEqual(harness.attachments().count, 1)
        XCTAssertTrue(undoManager.canUndo)

        undoManager.undo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, initial)
        XCTAssertEqual(harness.attachments().count, 1)
        XCTAssertTrue(undoManager.canRedo)

        undoManager.redo()
        harness.pumpUntilStyled()
        XCTAssertEqual(harness.text, replaced)
        XCTAssertEqual(harness.attachments().count, 1)
    }
}
