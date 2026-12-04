//
//  ReadingEditorTests.swift
//  SwashiOSTests
//
//  Reading in the editors (docs/READING_AND_WRITING_PLAN.md, PR 3): while a document is being
//  read, the editors are read-only but selectable, with no first responder, formatting bar, insert
//  affordance or editable tables; entering writing makes them editable without moving the text.
//  Also the two UIKit spikes the plan asks for: whether toggling `isEditable` moves the selection
//  or scroll offset, and whether a read-only text view keeps first responder without a selection.
//

import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class ReadingEditorTests: XCTestCase {
    private var harness: EditorHarness?

    override func tearDown() async throws {
        await MainActor.run {
            harness?.tearDown()
            harness = nil
        }
    }

    /// Paragraphs enough to scroll well past the first screen.
    private static let longDocument = (1...80).map { "Paragraph \($0) has enough words in it to wrap onto a second line on a phone." }
        .joined(separator: "\n\n")

    private func makeHarness(_ markdown: String = longDocument) throws -> EditorHarness {
        let made = try EditorHarness(markdown)
        harness = made
        return made
    }

    // MARK: Reading

    func testReadingEditorIsReadOnlyWithoutFirstResponderOrBar() throws {
        let harness = try makeHarness()
        let model = DocumentActivityModel(startingIn: .reading)
        harness.controller.activity = model
        harness.pump()

        let textView = harness.textView
        XCTAssertFalse(textView.isEditable, "a document being read has an editable editor")
        XCTAssertTrue(textView.isSelectable, "reading must still select and copy")
        XCTAssertNil(textView.inputAccessoryView, "the formatting bar is installed while reading")
        XCTAssertFalse(textView.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard, "the editor took first responder while reading")
        XCTAssertFalse(harness.coordinator.insertAffordanceIsAvailable, "the empty-line insert button is offered while reading")

        // SwiftUI updates (here, new writing options) keep it read-only
        harness.setWritingOptions(WritingOptions())
        XCTAssertFalse(textView.isEditable)
        XCTAssertNil(textView.inputAccessoryView)
    }

    // MARK: Spelling underlines (READING_AND_WRITING_PLAN.md, PR 9)

    private static let misspelt = "Thiss sentense has sevral mispelled wurds in it."

    /// Whether UIKit has drawn any spelling underlines: it draws them in a private underline view's
    /// shape layer (`_UITextUnderlineView`, iOS 27.2), so an empty path means nothing is marked. The
    /// simulator's test host never draws them (the path stays empty with checking on, though
    /// `UITextChecker` finds the words), so the tests also check `spellCheckingType` (GOTCHAS #152).
    private func hasSpellingUnderlines(_ textView: UITextView) -> Bool {
        func search(_ view: UIView) -> Bool {
            if String(describing: type(of: view)).contains("UnderlineView") {
                let shapes = (view.layer.sublayers ?? []).compactMap { $0 as? CAShapeLayer }
                if shapes.contains(where: { ($0.path?.boundingBoxOfPath.width ?? 0) > 0 }) { return true }
            }
            return view.subviews.contains(where: search)
        }
        return search(textView)
    }

    /// Turns the writing partner off until the test ends: with Suggestions on, it turns the
    /// system's checking off itself while writing (#315).
    private func partnerOff() {
        let key = WritingPartnerDefaults.mode
        let saved = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(WritingPartnerMode.off.rawValue, forKey: key)
        addTeardownBlock {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    func testReadingTurnsSpellCheckingOffAndWritingTurnsItBackOn() throws {
        partnerOff()
        let harness = try makeHarness(Self.misspelt)
        let model = DocumentActivityModel(startingIn: .reading)
        harness.controller.activity = model
        harness.pump(0.5)
        XCTAssertEqual(harness.textView.spellCheckingType, .no, "checking is on while reading")
        XCTAssertFalse(hasSpellingUnderlines(harness.textView), "a misspelling is marked while reading")

        // A tap in the text enters writing with the keyboard
        harness.select(raw: NSRange(location: (Self.misspelt as NSString).length, length: 0))
        XCTAssertTrue(harness.textView.enterWriting(.caret, focus: true))
        XCTAssertTrue(model.isWriting)
        XCTAssertEqual(harness.textView.spellCheckingType, .default, "checking didn't come back on entering writing")
        // SwiftUI updates while writing keep it on
        harness.setWritingOptions(WritingOptions())
        XCTAssertEqual(harness.textView.spellCheckingType, .default)
    }

    func testCheckingGoesOffWhenTheEditorIsHandedADocumentBeingRead() throws {
        // An editor that was writing before the document screen handed over its model (the model
        // arrives after the editor is on screen) stops checking once the model says it's reading
        partnerOff()
        let harness = try makeHarness(Self.misspelt)
        harness.textView.becomeFirstResponder()
        harness.type(" ")
        XCTAssertEqual(harness.textView.spellCheckingType, .default)
        harness.textView.resignFirstResponder()
        harness.controller.activity = DocumentActivityModel(startingIn: .reading)
        harness.pump()
        XCTAssertEqual(harness.textView.spellCheckingType, .no)
        XCTAssertFalse(hasSpellingUnderlines(harness.textView), "underlines drawn before reading are still on screen")
    }

    func testPartnerAndReadingBothKeepCheckingOffUntilNeitherDoes() throws {
        // The partner's marks standing in for the system's (#315) and reading are separate reasons:
        // the partner letting go while reading leaves checking off, and in writing the partner
        // alone keeps it off. The partner session owns the flag in the app and resets it as the
        // document enters writing, so the partner is off here (its session then only ever clears
        // the flag) and the flag is set again after entering writing.
        partnerOff()
        let harness = try makeHarness(Self.misspelt)
        let model = DocumentActivityModel(startingIn: .reading)
        harness.controller.activity = model
        harness.textView.partnerHidesSpellingUnderlines = true
        harness.textView.partnerHidesSpellingUnderlines = false
        XCTAssertEqual(harness.textView.spellCheckingType, .no, "the partner letting go turned checking on while reading")
        XCTAssertTrue(model.enterWriting(.caret))
        XCTAssertEqual(harness.textView.spellCheckingType, .default)
        harness.textView.partnerHidesSpellingUnderlines = true
        XCTAssertEqual(harness.textView.spellCheckingType, .no, "the partner can't keep checking off while writing")
        harness.textView.partnerHidesSpellingUnderlines = false
        XCTAssertEqual(harness.textView.spellCheckingType, .default)
    }

    func testReadingStillSelectsAndCopies() throws {
        let harness = try makeHarness("Some words to copy while reading.")
        harness.controller.activity = DocumentActivityModel(startingIn: .reading)
        harness.pump()
        harness.select(raw: NSRange(location: 5, length: 5))
        XCTAssertEqual(harness.rawSelection, NSRange(location: 5, length: 5))
        XCTAssertTrue(harness.textView.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil),
                      "Copy isn't offered while reading")
        XCTAssertFalse(harness.textView.canPerformAction(#selector(UIResponderStandardEditActions.cut(_:)), withSender: nil),
                       "Cut is offered while reading")
    }

    func testDistractionFreeKeepsTheBarOffWhenWritingStarts() throws {
        let harness = try makeHarness()
        let model = DocumentActivityModel(startingIn: .reading)
        harness.controller.activity = model
        harness.setWritingOptions(WritingOptions(), formattingEnabled: false)
        model.enterWriting(.caret)
        XCTAssertTrue(harness.textView.isEditable)
        XCTAssertNil(harness.textView.inputAccessoryView, "the bar came back in distraction-free")
    }

    // MARK: The switch

    func testEnteringWritingMakesTheEditorEditableWithoutMoving() throws {
        let harness = try makeHarness()
        let model = DocumentActivityModel(startingIn: .reading)
        harness.controller.activity = model
        harness.pump()
        let textView = harness.textView
        // With non-contiguous layout, the first scroll lays out more text, the estimated content
        // size changes, and UIKit puts back the offset it had: lay out the whole text first
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        textView.layoutIfNeeded()
        textView.contentOffset = CGPoint(x: 0, y: 1500)
        harness.select(raw: NSRange(location: 2000, length: 12))
        harness.pump()
        let offset = textView.contentOffset
        let selection = harness.rawSelection
        XCTAssertGreaterThan(offset.y, 1000, "the fixture didn't scroll")

        // Synchronously, so a trigger can go on to edit through the view
        XCTAssertTrue(model.enterWriting(.caret))
        XCTAssertTrue(textView.isEditable, "entering writing didn't make the editor editable")
        XCTAssertNotNil(textView.inputAccessoryView, "the formatting bar didn't come with writing")
        XCTAssertEqual(textView.contentOffset.y, offset.y, accuracy: 0.5, "entering writing scrolled the text")
        XCTAssertEqual(harness.rawSelection, selection, "entering writing moved the selection")

        harness.pump()
        XCTAssertEqual(textView.contentOffset.y, offset.y, accuracy: 0.5, "the text moved after entering writing")
        XCTAssertEqual(harness.rawSelection, selection)
        XCTAssertTrue(harness.coordinator.insertAffordanceIsAvailable)
    }

    func testWritingIsTheDefaultWithoutAModel() throws {
        let harness = try makeHarness("Text")
        XCTAssertNil(harness.controller.activity)
        XCTAssertTrue(harness.textView.isEditable)
        XCTAssertNotNil(harness.textView.inputAccessoryView)
    }

    // MARK: Tables

    func testTablesAreReadOnlyAtTheSameSize() throws {
        let markdown = "Before\n\n| Product | Price |\n| --- | ---: |\n| Laptop | $999 |\n| Mug | $15 |\n\nAfter the table."
        let harness = try makeHarness(markdown)
        let model = DocumentActivityModel(startingIn: .reading)
        harness.controller.activity = model
        harness.pump(0.3)
        guard let table = tableAttachment(in: harness), let host = table.host else {
            return XCTFail("no hosted table")
        }
        XCTAssertFalse(host.rootView.isEditable, "a table is editable while reading")
        XCTAssertTrue(host.rootView.reservesEditingSpace)
        let readingFrame = host.view.frame
        let readingFit = host.sizeThatFits(in: CGSize(width: readingFrame.width, height: .greatestFiniteMagnitude))

        model.enterWriting(.tableCell)
        harness.pump(0.3)
        XCTAssertTrue(host.rootView.isEditable, "the table stayed read-only in writing")
        let writingFit = host.sizeThatFits(in: CGSize(width: readingFrame.width, height: .greatestFiniteMagnitude))
        XCTAssertEqual(writingFit.height, readingFit.height, accuracy: 0.5, "the table changed height at the switch")
        XCTAssertEqual(host.view.frame.minY, readingFrame.minY, accuracy: 0.5)
        XCTAssertEqual(host.view.frame.height, readingFrame.height, accuracy: 0.5)
    }

    /// With typewriter scrolling on, the top inset is half the editor's height, so the keyboard
    /// coming up as the document enters writing moves the text: the table moves with its text
    /// instead of staying where the text used to be, over the paragraphs before it (GOTCHAS #162).
    func testTablesMoveWithTheTextWhenTypewriterInsetsChange() throws {
        let markdown = "Intro paragraph.\n\n## Tasks\n\n- [ ] One\n- [x] Two\n\n## Table\n\n| Name | Value |\n| --- | --- |\n| One | 1 |\n| Two | 2 |\n\nAfter the table."
        let harness = try makeHarness(markdown)
        harness.pump(0.3)
        guard let table = tableAttachment(in: harness), let host = table.host else {
            return XCTFail("no hosted table")
        }
        let textView = harness.textView
        func expectedTop() -> CGFloat {
            let range = (harness.storage.string as NSString).range(of: "\u{FFFC}")
            let glyphs = textView.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            return textView.layoutManager.boundingRect(forGlyphRange: glyphs, in: textView.textContainer).minY
                + textView.textContainerInset.top
        }
        XCTAssertEqual(host.view.frame.minY, expectedTop(), accuracy: 0.5, "the fixture's table isn't on its text")
        let topBefore = textView.textContainerInset.top

        harness.setWritingOptions(WritingOptions(typewriter: true))
        harness.pump(0.3)
        XCTAssertGreaterThan(textView.textContainerInset.top, topBefore + 100, "typewriter didn't change the top inset")
        XCTAssertEqual(host.view.frame.minY, expectedTop(), accuracy: 0.5, "the table stayed where the text used to be")

        // The keyboard shrinks the editor: only the height changes, so nothing restyles
        let insetBefore = textView.textContainerInset.top
        harness.window.frame.size.height = 450
        harness.window.layoutIfNeeded()
        harness.pump(0.3)
        XCTAssertLessThan(textView.textContainerInset.top, insetBefore - 100, "the half-screen inset didn't follow the height")
        XCTAssertEqual(host.view.frame.minY, expectedTop(), accuracy: 0.5, "the table stayed where the text was before the keyboard")
    }

    private func tableAttachment(in harness: EditorHarness) -> TableTextAttachment? {
        var found: TableTextAttachment?
        harness.storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: harness.storage.length)) { value, _, stop in
            if let table = value as? TableTextAttachment {
                found = table
                stop.pointee = true
            }
        }
        return found
    }

    // MARK: Source

    func testSourceEditorReadsAndWrites() throws {
        var text = "# Title\n\nSome source text."
        let binding = Binding(get: { text }, set: { text = $0 })
        let controller = IOSEditorController()
        let model = DocumentActivityModel(startingIn: .reading)
        controller.activity = model
        let host = UIHostingController(rootView: SourceTextView(text: binding, controller: controller))
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let textView = EditorHarness.find(MarkdownEditingTextView.self, in: host.view) else {
            return XCTFail("no source editor")
        }
        XCTAssertFalse(textView.isEditable)
        XCTAssertTrue(textView.isSelectable)
        XCTAssertNil(textView.inputAccessoryView)
        XCTAssertFalse(textView.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard)

        model.enterWriting(.typing)
        XCTAssertTrue(textView.isEditable)
        XCTAssertNotNil(textView.inputAccessoryView)
    }

    // MARK: Spikes (plan section 3, "What can still move at the switch"; PR 5's key presses)

    /// Spike: does toggling `isEditable` on a plain `UITextView` move its selection or scroll
    /// offset? Recorded in the test log; the editors put both back either way
    /// (`MarkdownEditingTextView.setEditableKeepingPosition`).
    func testSpikeIsEditableToggleOnPlainTextView() throws {
        for firstResponder in [false, true] {
            let (textView, window) = try plainTextView()
            defer { window.isHidden = true }
            textView.isEditable = false
            if firstResponder { _ = textView.becomeFirstResponder() }
            textView.layoutIfNeeded()
            textView.contentOffset = CGPoint(x: 0, y: 1500)
            textView.selectedRange = NSRange(location: 2000, length: 12)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let offset = textView.contentOffset
            let selection = textView.selectedRange

            textView.isEditable = true
            let offsetAfterSet = textView.contentOffset
            let selectionAfterSet = textView.selectedRange
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            window.layoutIfNeeded()
            print("SPIKE isEditable false→true (first responder: \(firstResponder)): offset \(offset.y) → \(offsetAfterSet.y) → \(textView.contentOffset.y) after a pump; selection \(selection) → \(selectionAfterSet) → \(textView.selectedRange)")
            if firstResponder { _ = textView.resignFirstResponder() }
        }
    }

    /// Spike: can a non-editable `UITextView` be first responder, and does it stay first responder
    /// without a selection? PR 5 needs that to see hardware-key presses while reading.
    func testSpikeReadOnlyTextViewKeepsFirstResponderWithoutSelection() throws {
        let (textView, window) = try plainTextView()
        defer { window.isHidden = true }
        textView.isEditable = false
        let canBecome = textView.canBecomeFirstResponder
        let became = textView.becomeFirstResponder()
        textView.selectedRange = NSRange(location: 0, length: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let stillFirst = textView.isFirstResponder
        print("SPIKE read-only UITextView: canBecomeFirstResponder \(canBecome), becomeFirstResponder \(became), first responder after clearing the selection and a pump: \(stillFirst), keyboard input view: \(String(describing: textView.inputView))")
        XCTAssertEqual(became, stillFirst, "first responder changed on its own")
        _ = textView.resignFirstResponder()
    }

    private func plainTextView() throws -> (UITextView, UIWindow) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        let controller = UIViewController()
        let textView = UITextView(frame: controller.view.bounds)
        textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        textView.text = Self.longDocument
        textView.font = .preferredFont(forTextStyle: .body)
        controller.view.addSubview(textView)
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        return (textView, window)
    }

    // MARK: The document screen at each device size

    /// iPhone, iPad and the iPhone Duo closed and open, as sizes and size classes: opening documents
    /// in the simulator hangs (GOTCHAS #116), so the screen is hosted here. Folding a Duo is a
    /// size-class flip at the same text view (#115), checked in both directions, in reading and
    /// after entering writing. Set `TEST_RUNNER_SWASH_RENDER_DIR` to save a PNG of each.
    func testDocumentScreenReadsAtEverySizeAndAcrossFolds() throws {
        let devices: [(name: String, size: CGSize, sizeClass: UIUserInterfaceSizeClass)] = [
            ("iphone", CGSize(width: 393, height: 852), .compact),
            ("ipad", CGSize(width: 1024, height: 1366), .regular),
            ("duo-closed", CGSize(width: 466, height: 678), .compact),
            ("duo-open", CGSize(width: 951, height: 669), .regular),
        ]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for device in devices {
            let host = UIHostingController(rootView: NavigationStack {
                IOSContentView(document: .constant(SwashSampleDocument.tablesAndMath), fileURL: nil, startingIn: .reading)
            })
            host.traitOverrides.horizontalSizeClass = device.sizeClass
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true; window.rootViewController = nil }
            window.frame = CGRect(origin: .zero, size: device.size)
            window.rootViewController = host
            window.isHidden = false
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            window.layoutIfNeeded()

            let editor = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor on \(device.name)")
            XCTAssertFalse(editor.isEditable, "editable while reading on \(device.name)")
            XCTAssertNil(editor.inputAccessoryView, "formatting bar while reading on \(device.name)")
            XCTAssertFalse(editor.isFirstResponder && !MarkdownEditingTextView.hasHardwareKeyboard, "first responder while reading on \(device.name)")
            render(window, "\(device.name)-reading")

            // A fold there and back (Duo closed ↔ open) keeps the same, still read-only, editor
            let other: UIUserInterfaceSizeClass = device.sizeClass == .compact ? .regular : .compact
            for sizeClass in [other, device.sizeClass] {
                host.traitOverrides.horizontalSizeClass = sizeClass
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                let current = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view))
                XCTAssertTrue(current === editor, "the editor was rebuilt on \(device.name) at size class \(sizeClass.rawValue)")
                XCTAssertFalse(current.isEditable, "a fold made the editor editable on \(device.name)")
                XCTAssertNil(current.inputAccessoryView)
            }

            // Writing survives a fold too
            let model = try XCTUnwrap(editor.controller?.activity, "the document screen didn't hand over its model")
            let offset = editor.contentOffset
            model.enterWriting(.caret)
            XCTAssertTrue(editor.isEditable, "entering writing didn't make the editor editable on \(device.name)")
            XCTAssertEqual(editor.contentOffset.y, offset.y, accuracy: 0.5, "entering writing scrolled on \(device.name)")
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            render(window, "\(device.name)-writing")
            for sizeClass in [other, device.sizeClass] {
                host.traitOverrides.horizontalSizeClass = sizeClass
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                let current = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view))
                XCTAssertTrue(current.isEditable, "a fold took writing away on \(device.name)")
                XCTAssertNotNil(current.inputAccessoryView, "a fold took the formatting bar away on \(device.name)")
            }
        }
    }

    private func render(_ window: UIWindow, _ name: String) {
        guard let directory = ProcessInfo.processInfo.environment["SWASH_RENDER_DIR"] else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
