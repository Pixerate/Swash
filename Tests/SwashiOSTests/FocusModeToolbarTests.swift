//
//  FocusModeToolbarTests.swift
//  SwashiOSTests
//
//  Writing aids belong to writing (docs/READING_AND_WRITING.md, principles 2 and 5): Focus dimming
//  and typewriter scrolling apply only while a document is being written, Focus Mode no longer
//  hides the bar or the outline (only distraction-free writing does, and only while writing), and
//  the Writing menu is disabled while a document is being read.
//

import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class FocusModeToolbarTests: XCTestCase {
    private var testDefaults: UserDefaults!
    private var suiteName: String!
    private var window: UIWindow?

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "com.pixerate.SwashiOSTests.FocusMode.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        if let suiteName {
            testDefaults?.removePersistentDomain(forName: suiteName)
        }
        testDefaults = nil
        try await super.tearDown()
    }

    // MARK: Writing options

    func testWritingOptionsArePlainWhileReading() {
        let reading = DocumentActivityModel(startingIn: .reading)
        let options = WritingOptions(activity: reading.activity, focus: .sentence, typewriter: true,
                                     readableColumn: false)
        XCTAssertNil(options.focus, "Focus dimming applied while reading")
        XCTAssertFalse(options.typewriter, "typewriter scrolling applied while reading")
    }

    func testWritingOptionsApplyWhileWriting() {
        let writing = DocumentActivityModel()
        let options = WritingOptions(activity: writing.activity, focus: .sentence, typewriter: true,
                                     readableColumn: false)
        XCTAssertEqual(options.focus, .sentence)
        XCTAssertTrue(options.typewriter)
    }

    /// The readable column is layout from Settings › Appearance, so it's the same in both states
    /// and nothing reflows when reading becomes writing.
    func testReadableColumnIsTheSameInBothStates() {
        for readable in [false, true] {
            let reading = WritingOptions(activity: .reading, focus: .paragraph, typewriter: true,
                                         readableColumn: readable, columnWidth: 640)
            let writing = WritingOptions(activity: .writing, focus: .paragraph, typewriter: true,
                                         readableColumn: readable, columnWidth: 640)
            XCTAssertEqual(reading.readableColumn, readable)
            XCTAssertEqual(reading.readableColumn, writing.readableColumn)
            XCTAssertEqual(reading.columnWidth, writing.columnWidth)
        }
    }

    // MARK: The bar, the outline and the floating control

    func testOnlyDistractionFreeWhileWritingHidesTheInterface() {
        let cases: [(isWriting: Bool, distractionFree: Bool, hidden: Bool)] = [
            (true, false, false),
            (true, true, true),
            (false, false, false),
            // Distraction-free is a writing aid: it never hides a document being read
            (false, true, false),
        ]
        for (isWriting, distractionFree, hidden) in cases {
            let chrome = IOSDocumentChrome(isWriting: isWriting, distractionFree: distractionFree)
            let label = "writing: \(isWriting), distraction-free: \(distractionFree)"
            XCTAssertEqual(chrome.hidesInterface, hidden, label)
            XCTAssertEqual(chrome.navigationBarHidden, hidden, label)
            XCTAssertEqual(chrome.showsFloatingControl, hidden, label)
            XCTAssertEqual(chrome.showsOutline(true), !hidden, label)
            XCTAssertFalse(chrome.showsOutline(false), label)
        }
    }

    /// Focus Mode on: the document screen still has its navigation bar (it used to hide it).
    func testFocusModeKeepsTheNavigationBar() throws {
        testDefaults.set(true, forKey: WritingDefaults.focusMode)
        let host = UIHostingController(rootView: NavigationStack {
            IOSContentView(document: .constant(SwashSampleDocument.standard), fileURL: nil,
                           startingIn: .writing, writingDefaults: testDefaults)
        }
        .defaultAppStorage(testDefaults))

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.isHidden = false
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        window.layoutIfNeeded()

        let navigation = try XCTUnwrap(Self.navigationController(in: host), "no navigation controller")
        XCTAssertFalse(navigation.isNavigationBarHidden, "Focus Mode hid the navigation bar")
        XCTAssertNil(Self.view(identifiedBy: "ExitDistractionFreeButton", in: host.view),
                     "the distraction-free control showed outside distraction-free writing")
    }

    // MARK: The Writing menu

    func testWritingMenuIsDisabledWhileReading() {
        let state = WritingMenuState(activity: .reading, hasDistractionFreeToggle: true)
        XCTAssertFalse(state.aidsEnabled)
        XCTAssertFalse(state.distractionFreeEnabled)
    }

    func testWritingMenuIsEnabledWhileWriting() {
        let state = WritingMenuState(activity: .writing, hasDistractionFreeToggle: true)
        XCTAssertTrue(state.aidsEnabled)
        XCTAssertTrue(state.distractionFreeEnabled)
    }

    /// No document focused: Focus and Typewriter still set what writing starts with, but there's
    /// no window to make distraction-free.
    func testWritingMenuWithNoDocument() {
        let state = WritingMenuState(activity: nil, hasDistractionFreeToggle: false)
        XCTAssertTrue(state.aidsEnabled)
        XCTAssertFalse(state.distractionFreeEnabled)
    }

    func testEmptyLineInsertAffordanceSetting() {
        testDefaults.register(defaults: [AppSettings.showEmptyLineInsertAffordance: true])
        XCTAssertTrue(testDefaults.bool(forKey: AppSettings.showEmptyLineInsertAffordance))
        testDefaults.set(false, forKey: AppSettings.showEmptyLineInsertAffordance)
        XCTAssertFalse(testDefaults.bool(forKey: AppSettings.showEmptyLineInsertAffordance))
    }

    // MARK: Helpers

    private static func navigationController(in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController { return navigation }
        for child in controller.children {
            if let found = navigationController(in: child) { return found }
        }
        return nil
    }

    private static func view(identifiedBy identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for subview in view.subviews {
            if let found = self.view(identifiedBy: identifier, in: subview) { return found }
        }
        return nil
    }
}
