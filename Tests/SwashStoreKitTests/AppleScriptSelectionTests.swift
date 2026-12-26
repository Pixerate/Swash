//
//  AppleScriptSelectionTests.swift
//  SwashMacTests
//

#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Swash

@MainActor
final class AppleScriptSelectionTests: XCTestCase {
    private func makeEditorWindow(text: String, startInWriting: Bool = false) -> (window: NSWindow, editor: SwashEditorController, textView: SwashNSTextView, activity: DocumentActivityModel) {
        let storage = NSTextStorage(string: text)
        let layoutManager = SwashLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(containerSize: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let textView = SwashNSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scrollView.documentView = textView

        let editor = SwashEditorController()
        let activity = DocumentActivityModel(canWrite: true)
        if startInWriting { _ = activity.enterWriting(.command) }
        editor.activity = activity

        let parent = SwashTextView(
            text: .constant(text),
            selectedRange: .constant(nil),
            selectionRect: .constant(nil),
            isStyled: true,
            flavor: .github,
            controller: editor
        )
        let coordinator = SwashTextView.Coordinator(parent)
        coordinator.currentTextView = textView
        textView.delegate = coordinator
        editor.textView = textView
        editor.coordinator = coordinator
        editor.applyActivity()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = scrollView
        SwashEditorWindowRegistry.register(window: window, editor: editor)
        return (window, editor, textView, activity)
    }

    func testSdefResourceExistsAndIsValidXML() throws {
        let sdefURL = try XCTUnwrap(Bundle.main.url(forResource: "Swash", withExtension: "sdef"))
        let doc = try XMLDocument(contentsOf: sdefURL, options: [.nodeLoadExternalEntitiesNever])
        let root = try XCTUnwrap(doc.rootElement())
        XCTAssertEqual(root.name, "dictionary")
        let xmlString = doc.xmlString
        XCTAssertTrue(xmlString.contains("swashSelection"))
        XCTAssertTrue(xmlString.contains("swashSelectedText"))
    }

    func testWindowSelectionRoundTripPreservesReadingModeAndUneditedState() {
        let sample = "# Heading\n\nFirst paragraph.\n\nMost of the work happens in the second paragraph of this note.\n"
        let (window, _, textView, activity) = makeEditorWindow(text: sample, startInWriting: false)
        defer { SwashEditorWindowRegistry.unregister(window: window) }

        XCTAssertFalse(activity.isWriting)
        XCTAssertFalse(window.isDocumentEdited)

        window.setValue([NSNumber(value: 29), NSNumber(value: 4)], forKey: "swashSelection")
        let selection = window.value(forKey: "swashSelection") as? [NSNumber]
        XCTAssertEqual(selection?.map(\.intValue), [29, 4])
        XCTAssertEqual(window.value(forKey: "swashSelectedText") as? String, "Most")
        XCTAssertTrue(window.firstResponder === textView)
        XCTAssertFalse(activity.isWriting, "Setting selection via AppleScript must not enter writing mode")
        XCTAssertFalse(window.isDocumentEdited, "Setting selection must not mark the window as edited")
    }

    func testClampingOutOfBoundsAndEmojiBoundaries() {
        let emojiText = "Hi 👍 there"
        let total = (emojiText as NSString).length
        let (window, _, _, _) = makeEditorWindow(text: emojiText, startInWriting: false)
        defer { SwashEditorWindowRegistry.unregister(window: window) }

        // Clamp out-of-bounds positive ranges
        window.setValue([NSNumber(value: 9999), NSNumber(value: 5)], forKey: "swashSelection")
        XCTAssertEqual((window.value(forKey: "swashSelection") as? [NSNumber])?.map(\.intValue), [total, 0])

        window.setValue([NSNumber(value: 3), NSNumber(value: 9999)], forKey: "swashSelection")
        XCTAssertEqual((window.value(forKey: "swashSelection") as? [NSNumber])?.map(\.intValue), [3, total - 3])

        // Never split an emoji surrogate pair (👍 occupies UTF-16 indices 3..4)
        window.setValue([NSNumber(value: 4), NSNumber(value: 0)], forKey: "swashSelection")
        XCTAssertEqual((window.value(forKey: "swashSelection") as? [NSNumber])?.map(\.intValue), [3, 0])

        window.setValue([NSNumber(value: 3), NSNumber(value: 1)], forKey: "swashSelection")
        XCTAssertEqual((window.value(forKey: "swashSelection") as? [NSNumber])?.map(\.intValue), [3, 2])
        XCTAssertEqual(window.value(forKey: "swashSelectedText") as? String, "👍")
    }

    func testNativeAccessibilitySelectedTextRangeInReadingAndWritingModes() {
        let sample = "Hello Swash world"
        let (window, editor, textView, activity) = makeEditorWindow(text: sample, startInWriting: false)
        defer { SwashEditorWindowRegistry.unregister(window: window) }

        XCTAssertTrue(textView.isAccessibilitySelectorAllowed(#selector(NSAccessibilityProtocol.setAccessibilitySelectedTextRange(_:))))
        textView.setAccessibilitySelectedTextRange(NSRange(location: 6, length: 5))
        XCTAssertEqual(textView.accessibilitySelectedTextRange(), NSRange(location: 6, length: 5))
        XCTAssertFalse(activity.isWriting)

        _ = editor.enterWriting(.command, focus: false)
        XCTAssertTrue(activity.isWriting)
        textView.setAccessibilitySelectedTextRange(NSRange(location: 0, length: 5))
        XCTAssertEqual(textView.accessibilitySelectedTextRange(), NSRange(location: 0, length: 5))
    }
}
#endif
