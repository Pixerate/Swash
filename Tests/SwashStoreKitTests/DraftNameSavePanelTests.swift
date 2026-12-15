//
//  DraftNameSavePanelTests.swift
//  SwashMacTests
//
//  The Save panel for an untitled document offers the title its text suggests, read from the
//  document's current contents rather than from a name stored when the text last changed.
//

#if os(macOS)
import AppKit
import XCTest
@testable import Swash

/// An untitled document that saves `text`, as SwiftUI's document class does through `fileWrapper(ofType:)`.
private final class TextDocument: NSDocument {
    var text = ""

    override func data(ofType typeName: String) throws -> Data {
        Data(text.utf8)
    }
}

@MainActor
final class DraftNameSavePanelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MarkdownTitleSuggestion.installMacDraftNameHook()
    }

    private func savePanelName(for text: String, storedName: String? = nil) -> String {
        let document = TextDocument()
        document.fileType = "net.daringfireball.markdown"
        document.text = text
        document.swashSuggestedDraftName = storedName
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Untitled.md"
        _ = document.prepareSavePanel(panel)
        return panel.nameFieldStringValue
    }

    func testSavePanelOffersTheHeading() {
        XCTAssertEqual(savePanelName(for: "# Trip Plan\n\nSome notes"), "Trip Plan.md")
    }

    /// The text is read when Save is chosen, so a name stored for older text (or none) doesn't win.
    func testSavePanelReadsTheCurrentText() {
        XCTAssertEqual(savePanelName(for: "# Packing List\n", storedName: nil), "Packing List.md")
        XCTAssertEqual(savePanelName(for: "# Packing List\n", storedName: "Old Title"), "Packing List.md")
    }

    /// Slashes and colons, which Finder won't take in a name, are left out.
    func testSavePanelNameIsAFileName() {
        XCTAssertEqual(savePanelName(for: "# Trip: Paris/Rome\n"), "Trip ParisRome.md")
    }

    func testTextWithNoTitleKeepsUntitled() {
        XCTAssertEqual(savePanelName(for: ""), "Untitled.md")
    }

    func testDraftName() {
        XCTAssertEqual(MarkdownTitleSuggestion.draftName(for: "# A/B: C\n"), "AB C")
        XCTAssertNil(MarkdownTitleSuggestion.draftName(for: "   "))
        XCTAssertEqual(MarkdownTitleSuggestion.saveName("Plan", keepingExtensionOf: "Untitled.md"), "Plan.md")
        XCTAssertEqual(MarkdownTitleSuggestion.saveName("Plan", keepingExtensionOf: "Untitled"), "Plan")
    }
}
#endif
