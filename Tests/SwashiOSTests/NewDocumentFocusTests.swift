//
//  NewDocumentFocusTests.swift
//  SwashiOSTests
//
//  New documents open for writing with the editor focused, so the keyboard comes up
//  (docs/READING_AND_WRITING_PLAN.md section 1.3, PR 7): a file Swash just created (registered with
//  `DocumentCreation`, even with text in it), an untitled document and an empty existing file. An
//  existing file with text opens for reading and doesn't take the keyboard.
//

import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class NewDocumentFocusTests: XCTestCase {
    final class DocumentBox {
        var document: SwashDocument
        init(_ document: SwashDocument) { self.document = document }
        /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
        nonisolated deinit {}
    }

    private var window: UIWindow?
    private var host: UIHostingController<AnyView>?
    private var box: DocumentBox?
    private var files: [URL] = []

    override func setUp() async throws {
        await MainActor.run { DocumentCreation.clearForTesting() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            if let editor = host.flatMap({ EditorHarness.find(MarkdownEditingTextView.self, in: $0.view) }) {
                _ = editor.resignFirstResponder()
            }
            // Let the keyboard go before the window does: the keyboard process reports the change a
            // moment later, and would otherwise make the next test's new editor resign
            pump(0.5)
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
            host = nil
            box = nil
            for file in files { try? FileManager.default.removeItem(at: file) }
            files = []
            DocumentCreation.clearForTesting()
        }
    }

    private func pump(_ seconds: TimeInterval = 0.3) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window?.layoutIfNeeded()
    }

    /// What the editor's focus depends on, for failure messages.
    private func focusState(_ editor: MarkdownEditingTextView) -> String {
        "wantsOpeningFocus: \(editor.controller?.activity?.wantsOpeningFocus ?? false), in a window: \(editor.window != nil), "
            + "key: \(editor.window?.isKeyWindow ?? false), scene: \(editor.window?.windowScene?.activationState.rawValue ?? -9), "
            + "editor is first responder: \(editor.isFirstResponder)"
    }

    private func wait(until condition: () -> Bool, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { pump(0.1) }
    }

    /// A file on disk with `text`, as the document browser would open it.
    private func file(named name: String, text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString) \(name).md")
        try text.write(to: url, atomically: true, encoding: .utf8)
        files.append(url)
        return url
    }

    /// The document screen in a window of the test app's (foreground-active) scene, as
    /// `DocumentGroup` shows it.
    private func open(_ text: String, fileURL: URL?) throws -> MarkdownEditingTextView {
        let box = DocumentBox(SwashDocument(text: text))
        self.box = box
        let binding = Binding(get: { box.document }, set: { box.document = $0 })
        let host = UIHostingController(rootView: AnyView(NavigationStack { IOSContentView(document: binding, fileURL: fileURL) }))
        self.host = host
        host.traitOverrides.horizontalSizeClass = .compact
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        window.rootViewController = host
        window.makeKeyAndVisible()
        pump(1)
        return try XCTUnwrap(EditorHarness.find(MarkdownEditingTextView.self, in: host.view), "no editor in the document screen")
    }

    func testCreatedDocumentWithTextTakesTheKeyboard() throws {
        let text = "# Shared note\n\nSome text from the share sheet."
        let url = try file(named: "Created", text: text)
        DocumentCreation.register(url)
        let editor = try open(text, fileURL: url)
        let activity = try XCTUnwrap(editor.controller?.activity)
        XCTAssertTrue(activity.isWriting, "a document Swash just created should open for writing")
        wait(until: { editor.isFirstResponder }, timeout: 3)
        XCTAssertTrue(editor.isFirstResponder, "a new document's editor should be first responder (\(focusState(editor)))")
        XCTAssertTrue(editor.isEditable)
        XCTAssertEqual(editor.selectedRange, NSRange(location: editor.textStorage.length, length: 0),
                       "the caret should be at the end of the new note's text")
        XCTAssertFalse(activity.wantsOpeningFocus, "focus should be taken once")
        XCTAssertEqual(DocumentCreation.pendingCount, 0, "the registration should be claimed")
    }

    func testUntitledDocumentTakesTheKeyboard() throws {
        let editor = try open("", fileURL: nil)
        XCTAssertTrue(editor.controller?.activity?.isWriting ?? false)
        wait(until: { editor.isFirstResponder }, timeout: 3)
        XCTAssertTrue(editor.isFirstResponder, focusState(editor))
    }

    func testEmptyExistingFileOpensForWritingWithTheKeyboard() throws {
        let url = try file(named: "Empty", text: " \n")
        let editor = try open(" \n", fileURL: url)
        XCTAssertTrue(editor.controller?.activity?.isWriting ?? false, "an empty file has nothing to read")
        wait(until: { editor.isFirstResponder }, timeout: 3)
        XCTAssertTrue(editor.isFirstResponder, "an empty file's editor should be first responder (\(focusState(editor)))")
    }

    func testExistingFileOpensForReadingWithoutTheKeyboard() throws {
        let text = "# Existing\n\nA document that was already here."
        let url = try file(named: "Existing", text: text)
        let editor = try open(text, fileURL: url)
        XCTAssertFalse(editor.controller?.activity?.isWriting ?? true, "an existing file should open for reading")
        pump(0.5)
        // With a hardware keyboard a reading editor claims key presses (`claimHardwareKeysWhileReading`)
        if !MarkdownEditingTextView.hasHardwareKeyboard {
            XCTAssertFalse(editor.isFirstResponder, "an existing file's editor shouldn't take the keyboard")
        }
        XCTAssertFalse(editor.isEditable)
    }

    /// A registration that's never claimed in time doesn't make a later opening start in writing.
    func testStaleRegistrationOpensForReading() throws {
        var clock = Date()
        DocumentCreation.now = { clock }
        defer { DocumentCreation.now = { Date() } }
        let text = "# Old note"
        let url = try file(named: "Stale", text: text)
        DocumentCreation.register(url)
        clock = clock.addingTimeInterval(DocumentCreation.lifetime + 1)
        let editor = try open(text, fileURL: url)
        XCTAssertFalse(editor.controller?.activity?.isWriting ?? true)
    }
}
