//
//  KeyboardPanelRestoreTests.swift
//  SwashiOSTests
//
//  Giving the keyboard back to a text view brings back the panel it showed when it lost the
//  keyboard, and only that: a text view that never showed one gets the keyboard. The Source
//  editor was made with UIKit's `init(usingTextLayoutManager:)`, which skipped
//  MarkdownEditingTextView's stored-property defaults, so the panel it "last showed" read as the
//  Insert panel and switching to Source brought it up in place of the keyboard (GOTCHAS #146).
//

import UIKit
import XCTest
@testable import Swash

@MainActor
final class KeyboardPanelRestoreTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        await MainActor.run {
            window?.isHidden = true
            window = nil
        }
    }

    private func inWindow(_ textView: MarkdownEditingTextView) throws -> MarkdownEditingTextView {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIViewController()
        window.rootViewController = host
        textView.frame = host.view.bounds
        textView.text = "Hello world. Some text here."
        host.view.addSubview(textView)
        window.makeKeyAndVisible()
        textView.applyActivity(formattingEnabled: true)
        return textView
    }

    /// The Source editor is made this way (SourceTextView.makeUIView).
    func testAFreshSourceEditorIsTextKit1WithItsDefaults() {
        let textView = MarkdownEditingTextView.makeTextKit1()
        XCTAssertNil(textView.textLayoutManager, "the Source editor should be TextKit 1")
        XCTAssertTrue(textView.presentsImagePickerOnInsert, "stored-property defaults didn't run")
        XCTAssertTrue(textView.presentsBlockWizardOnInsert, "stored-property defaults didn't run")
    }

    func testAFreshSourceEditorGetsTheKeyboardNotTheInsertPanel() throws {
        let textView = try inWindow(.makeTextKit1())
        XCTAssertTrue(textView.restoreFocusAfterMove())
        XCTAssertTrue(textView.isFirstResponder)
        XCTAssertFalse(textView.isShowingInsertPanel, "a text view that never showed the Insert panel brought it back")
    }

    func testAnEditorThatLostTheKeyboardShowingTheInsertPanelGetsItBack() throws {
        let textView = try inWindow(.makeTextKit1())
        textView.presentInsertPanel()
        XCTAssertTrue(textView.isShowingInsertPanel)
        XCTAssertTrue(textView.resignFirstResponder())
        XCTAssertFalse(textView.isShowingInsertPanel)
        XCTAssertTrue(textView.restoreFocusAfterMove())
        XCTAssertTrue(textView.isShowingInsertPanel, "a fold should keep the Insert panel")
    }
}
