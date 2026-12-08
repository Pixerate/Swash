//
//  SizeClassContinuityTests.swift
//  SwashiOSTests
//
//  Opening or closing an iPhone Duo (or rotating a Pro Max, resizing an iPad window) changes the
//  horizontal size class, which swaps the document screen between the outline split view and the
//  bare editor. The editor must come through with the same text view: caret, focus, undo history
//  and, when the keyboard is down, scroll position intact (#65).
//

import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class SizeClassContinuityTests: XCTestCase {
    final class DocumentBox {
        var document: SwashDocument
        init(_ document: SwashDocument) { self.document = document }
        /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
        nonisolated deinit {}
    }

    private var window: UIWindow?
    private var host: UIHostingController<AnyView>?
    private var box: DocumentBox?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        host = nil
        box = nil
    }

    private func pump(_ seconds: TimeInterval = 0.3) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window?.layoutIfNeeded()
    }

    /// Pumps the run loop until `condition` holds or `timeout` passes.
    private func wait(until condition: () -> Bool, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { pump(0.1) }
    }

    /// Waits until the editor's styling passes have stopped changing its content height and
    /// offset, for two samples in a row: one quiet sample on a slow runner can fall before the
    /// work has started.
    private func settle(_ textView: UIScrollView) {
        let deadline = Date().addingTimeInterval(10)
        var last = (textView.contentSize.height, textView.contentOffset.y)
        var stable = 0
        repeat {
            pump(0.3)
            let current = (textView.contentSize.height, textView.contentOffset.y)
            stable = abs(current.0 - last.0) < 0.5 && abs(current.1 - last.1) < 0.5 ? stable + 1 : 0
            if stable >= 2 { return }
            last = current
        } while Date() < deadline
    }

    /// The document screen at compact width, with a long document. Without a file it's a new
    /// document, which opens for writing (with the keyboard put away again here); `existing` gives it one, so it opens for reading as
    /// existing documents do (READING_AND_WRITING_PLAN.md PR 6).
    private func hostDocument(startingIn activity: DocumentActivity? = nil, existing: Bool = false) throws -> (UIHostingController<AnyView>, MarkdownEditingTextView) {
        var text = "# Fold Test\n\n"
        for index in 1...60 { text += "## Section \(index)\n\nParagraph \(index): the quick brown fox.\n\n" }
        let box = DocumentBox(SwashDocument(text: text))
        self.box = box
        let binding = Binding(get: { box.document }, set: { box.document = $0 })
        var fileURL: URL?
        if existing {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Fold Test.md")
            try text.write(to: url, atomically: true, encoding: .utf8)
            fileURL = url
        }
        let host = UIHostingController(rootView: AnyView(NavigationStack { IOSContentView(document: binding, fileURL: fileURL, startingIn: activity) }))
        self.host = host
        host.traitOverrides.horizontalSizeClass = .compact

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 800)
        window.rootViewController = host
        window.isHidden = false
        pump(1)
        let editor = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor in the document screen")
        // A new document takes the keyboard as it opens (READING_AND_WRITING_PLAN.md PR 7); these
        // tests start with it down, as if the person had dismissed it, and raise it when they need it
        // Focus waits for the scene to be foreground-active, and a system alert (the StoreKit
        // sign-in of GOTCHAS #184) keeps it inactive, so the message says what focus waited for
        wait(until: { editor.controller?.activity?.wantsOpeningFocus != true }, timeout: 3)
        XCTAssertFalse(
            editor.controller?.activity?.wantsOpeningFocus ?? false,
            "the new document never took focus (scene activation state: "
                + "\(editor.window?.windowScene?.activationState.rawValue ?? -9), key window: "
                + "\(editor.window?.isKeyWindow ?? false), first responder: \(editor.isFirstResponder))"
        )
        // A new editor takes the focus back for a moment after taking it (`keepOpeningFocus`, a
        // chain of 0.25 s timers), and on a slow CI runner those fire late: put the keyboard away
        // until it stays away for longer than that, not after a fixed pause (GOTCHAS #154)
        let deadline = Date().addingTimeInterval(10)
        var downSince: Date?
        while Date() < deadline {
            if editor.isFirstResponder {
                _ = editor.resignFirstResponder()
                downSince = nil
            } else if let since = downSince {
                if Date().timeIntervalSince(since) > 1.5 { break }
            } else {
                downSince = Date()
            }
            pump(0.1)
        }
        XCTAssertFalse(editor.isFirstResponder, "the new document kept taking the keyboard")
        return (host, editor)
    }

    private let sizeClasses: [UIUserInterfaceSizeClass] = [.regular, .compact, .regular]

    /// Typing: the same text view keeps the caret, the keyboard and its undo stack, and the caret
    /// stays in view (UIKit scrolls it there when the text reflows).
    func testTypingSurvivesSizeClassChanges() throws {
        let (host, original) = try hostDocument()
        XCTAssertTrue(original.becomeFirstResponder())
        original.selectedRange = NSRange(location: 40, length: 0)
        original.insertText("Typed. ")
        pump()
        let selection = original.selectedRange
        // The hosted test window doesn't always report `canUndo` for typed text, so check that the
        // undo stack itself survives
        let undoManager = original.undoManager
        let couldUndo = undoManager?.canUndo ?? false

        for sizeClass in sizeClasses {
            host.traitOverrides.horizontalSizeClass = sizeClass
            pump(0.6)
            let label = "at size class \(sizeClass.rawValue)"
            let current = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor \(label)")
            XCTAssertTrue(current === original, "the editor's text view was rebuilt \(label)")
            XCTAssertEqual(current.selectedRange, selection, "caret moved \(label)")
            // The editor takes the keyboard back asynchronously, which can take longer than the
            // pump on a slow CI runner
            wait(until: { current.isFirstResponder }, timeout: 3)
            XCTAssertTrue(current.isFirstResponder,
                          "focus lost \(label) (in a window: \(current.window != nil), key: \(current.window?.isKeyWindow ?? false))")
            XCTAssertTrue(current.undoManager === undoManager, "undo manager replaced \(label)")
            XCTAssertEqual(current.undoManager?.canUndo ?? false, couldUndo, "undo history lost \(label)")
            // UIKit scrolls the caret back into view once the reflow settles, which can take
            // longer than the pump on a slow CI runner (GOTCHAS #154)
            func caretIsVisible() -> Bool {
                guard let caret = current.selectedTextRange?.end else { return true }
                return current.bounds.inset(by: current.adjustedContentInset).intersects(current.caretRect(for: caret))
            }
            wait(until: caretIsVisible, timeout: 3)
            XCTAssertTrue(caretIsVisible(), "caret scrolled out of view \(label)")
        }
        XCTAssertTrue(box?.document.text.contains("Typed. ") ?? false)
    }

    /// The document's reading or writing state (docs/READING_AND_WRITING.md) lives in the document
    /// screen, above the retained editors, so folding keeps it: a document being written stays
    /// written, even with the keyboard down.
    func testWritingStateSurvivesSizeClassChanges() throws {
        // A new document (no file) opens for writing
        let (host, original) = try hostDocument()
        let activity = try XCTUnwrap(original.controller?.activity, "the editor has no reading/writing state")
        XCTAssertTrue(activity.isWriting)
        XCTAssertTrue(activity.enterWriting(.caret))

        for sizeClass in sizeClasses {
            host.traitOverrides.horizontalSizeClass = sizeClass
            pump(0.6)
            let label = "at size class \(sizeClass.rawValue)"
            let current = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor \(label)")
            XCTAssertFalse(current.isFirstResponder, "the keyboard came up \(label)")
            XCTAssertTrue(current.controller?.activity === activity, "the reading/writing state was replaced \(label)")
            XCTAssertTrue(activity.isWriting, "the document left writing \(label)")
        }
    }

    /// Writing entered by a tap (READING_AND_WRITING_PLAN.md PR 5) keeps its caret, keyboard and
    /// state across folds.
    func testWritingEnteredByATapSurvivesSizeClassChanges() throws {
        let (host, original) = try hostDocument(existing: true)
        let activity = try XCTUnwrap(original.controller?.activity)
        XCTAssertFalse(activity.isWriting)
        let visible = original.bounds.inset(by: original.adjustedContentInset)
        original.handleReadingTap(at: CGPoint(x: visible.midX, y: visible.minY + 60))
        pump()
        XCTAssertTrue(activity.isWriting, "the tap didn't enter writing")
        XCTAssertTrue(original.isFirstResponder)
        let selection = original.selectedRange

        for sizeClass in sizeClasses {
            host.traitOverrides.horizontalSizeClass = sizeClass
            pump(0.6)
            let label = "at size class \(sizeClass.rawValue)"
            let current = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor \(label)")
            XCTAssertTrue(current === original, "the editor's text view was rebuilt \(label)")
            XCTAssertTrue(current.controller?.activity === activity, "the reading/writing state was replaced \(label)")
            XCTAssertTrue(activity.isWriting, "the document left writing \(label)")
            XCTAssertTrue(current.isEditable, "the editor went read-only \(label)")
            XCTAssertEqual(current.selectedRange, selection, "caret moved \(label)")
            wait(until: { current.isFirstResponder }, timeout: 3)
            XCTAssertTrue(current.isFirstResponder, "focus lost \(label)")
        }
    }

    /// An existing document opens for reading, and stays in reading across folds: folding isn't a
    /// trigger.
    func testReadingSurvivesSizeClassChanges() throws {
        let (host, original) = try hostDocument(existing: true)
        let activity = try XCTUnwrap(original.controller?.activity)
        XCTAssertFalse(activity.isWriting, "an existing document opened for writing")
        for sizeClass in sizeClasses {
            host.traitOverrides.horizontalSizeClass = sizeClass
            pump(0.6)
            let label = "at size class \(sizeClass.rawValue)"
            let current = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor \(label)")
            XCTAssertTrue(current.controller?.activity === activity, "the reading/writing state was replaced \(label)")
            XCTAssertFalse(activity.isWriting, "folding entered writing \(label)")
            XCTAssertFalse(current.isEditable, "the editor became editable \(label)")
            XCTAssertNil(current.inputAccessoryView, "the formatting bar came back \(label)")
        }
    }

    /// An iPhone Duo folding with the Insert panel open: the same text view takes the keyboard
    /// back with the panel still in its place (not the keyboard), aimed at the same line, and the
    /// keyboard bar's + still highlighted. The format panel (Aa) comes through the same way.
    func testKeyboardPanelsSurviveSizeClassChanges() throws {
        let (host, original) = try hostDocument()
        XCTAssertTrue(original.becomeFirstResponder())
        original.selectedRange = NSRange(location: 40, length: 0)
        pump()
        original.toggleInsertPanel()
        pump()
        XCTAssertTrue(original.isShowingInsertPanel, "the Insert panel didn't open")
        let target = original.targetedInsertLocation

        for sizeClass in sizeClasses {
            host.traitOverrides.horizontalSizeClass = sizeClass
            pump(0.6)
            let label = "at size class \(sizeClass.rawValue)"
            let current = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor \(label)")
            XCTAssertTrue(current === original, "the editor's text view was rebuilt \(label)")
            wait(until: { current.isFirstResponder && current.isShowingInsertPanel }, timeout: 3)
            XCTAssertTrue(current.isFirstResponder, "focus lost \(label)")
            XCTAssertTrue(current.isShowingInsertPanel, "the Insert panel closed \(label)")
            XCTAssertEqual(current.targetedInsertLocation, target, "the Insert panel's target moved \(label)")
            if let insertButton = current.insertButton {
                XCTAssertTrue(insertButton.isSelected, "the + lost its highlight \(label)")
            }
        }

        original.toggleFormatPanel()
        pump()
        XCTAssertTrue(original.isShowingFormatPanel, "the format panel didn't open")
        for sizeClass in sizeClasses.reversed().map({ $0 == .regular ? UIUserInterfaceSizeClass.compact : .regular }) {
            host.traitOverrides.horizontalSizeClass = sizeClass
            pump(0.6)
            let label = "at size class \(sizeClass.rawValue)"
            wait(until: { original.isFirstResponder && original.isShowingFormatPanel }, timeout: 3)
            XCTAssertTrue(original.isFirstResponder, "focus lost \(label)")
            XCTAssertTrue(original.isShowingFormatPanel, "the format panel closed \(label)")
            XCTAssertFalse(original.isShowingInsertPanel, "the Insert panel came back \(label)")
        }

        // Closing the keyboard on purpose still closes the panel: it doesn't come back next time
        XCTAssertTrue(original.resignFirstResponder())
        XCTAssertFalse(original.isShowingFormatPanel)
        XCTAssertTrue(original.becomeFirstResponder())
        XCTAssertFalse(original.isShowingFormatPanel, "the panel came back when editing started again")
    }

    /// The character at the top of the visible text.
    private func topCharacter(of textView: UITextView) -> Int {
        let top = textView.contentOffset.y + textView.adjustedContentInset.top - textView.textContainerInset.top
        let glyph = textView.layoutManager.glyphIndex(for: CGPoint(x: 0, y: top), in: textView.textContainer)
        return textView.layoutManager.characterIndexForGlyph(at: glyph)
    }

    /// Reading at a new width (an iPhone Duo opening or closing): the same text stays at the top,
    /// not the same pixel offset, which shows other text once the lines rewrap.
    func testReadingPositionFollowsTheTextAcrossWidthChanges() throws {
        // An existing document opens for reading, with no keyboard to race (GOTCHAS #154)
        let (_, editor) = try hostDocument(existing: true)
        let window = try XCTUnwrap(window)
        settle(editor)
        editor.setContentOffset(CGPoint(x: 0, y: 600), animated: false)
        settle(editor)
        let anchor = topCharacter(of: editor)
        XCTAssertGreaterThan(anchor, 100, "the document didn't scroll")

        for width in [CGFloat(420), 800, 360] {
            window.frame.size.width = width
            settle(editor)
            XCTAssertTrue(editor.isReading, "a width change entered writing at width \(width)")
            assertTopShows(anchor, in: editor, "at width \(width)")
        }
    }

    /// Reading (keyboard down): the same text view keeps the same text at the top. Not the same
    /// pixel offset: moving the view into the new host sets its width to 0 and back, and the
    /// content height it reports (estimated, with non-contiguous layout) differs every time.
    func testReadingPositionSurvivesSizeClassChanges() throws {
        // An existing document opens for reading, with no keyboard to race (GOTCHAS #154)
        let (host, original) = try hostDocument(existing: true)
        settle(original)
        original.setContentOffset(CGPoint(x: 0, y: 400), animated: false)
        settle(original)
        let anchor = topCharacter(of: original)
        XCTAssertGreaterThan(anchor, 100, "the document didn't scroll")

        for sizeClass in sizeClasses {
            host.traitOverrides.horizontalSizeClass = sizeClass
            pump(0.6)
            let label = "at size class \(sizeClass.rawValue)"
            let current = try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor \(label)")
            XCTAssertTrue(current === original, "the editor's text view was rebuilt \(label)")
            // With a hardware keyboard (as on a Mac's simulator) the reading editor is first
            // responder, with no caret or keyboard (GOTCHAS #132); it must still be reading
            XCTAssertTrue(current.isReading, "folding entered writing \(label)")
            XCTAssertFalse(current.isEditable, "the editor became editable \(label)")
            settle(current)
            assertTopShows(anchor, in: current, label)
        }
    }

    /// The line holding `anchor` is the one at the top of the visible text.
    private func assertTopShows(_ anchor: Int, in textView: UITextView, _ label: String,
                                file: StaticString = #filePath, line sourceLine: UInt = #line) {
        let glyph = textView.layoutManager.glyphIndexForCharacter(at: anchor)
        let line = textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let visibleTop = textView.contentOffset.y + textView.adjustedContentInset.top - textView.textContainerInset.top
        XCTAssertEqual(line.minY, visibleTop, accuracy: line.height + 1,
                       "\(label) the top shows character \(topCharacter(of: textView)), not \(anchor)'s line",
                       file: file, line: sourceLine)
    }
}
