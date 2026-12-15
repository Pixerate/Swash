//
//  WritingPartnerDocumentModeTests.swift
//  SwashiOSTests
//
//  The writing partner's mode belongs to each document (GOTCHAS #208): the app-wide mode is only the
//  default for documents that haven't chosen one, choosing one in a document leaves other open
//  documents and the default alone, and the choice comes back when the file is opened again,
//  including after a rename or move and after an untitled document is first saved.
//

import Foundation
import Testing
@testable import Swash

/// Serialized: the request gate counts every open document.
@Suite(.serialized) @MainActor
final class WritingPartnerDocumentModeTests {
    private let suiteName = "com.pixerate.SwashiOSTests.WritingPartnerDocumentModes.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let folder = URL(fileURLWithPath: "/tmp/WritingPartnerDocumentModeTests", isDirectory: true)

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    private func open(_ name: String?) -> DocumentActivityModel {
        let model = DocumentActivityModel(startingIn: .writing, defaults: defaults)
        model.fileURL = name.map { folder.appendingPathComponent($0) }
        return model
    }

    // MARK: Independent documents

    @Test func aDocumentFollowsTheDefaultUntilAModeIsChosenInIt() {
        let model = open("a.md")
        #expect(model.chosenPartnerMode == nil)
        #expect(model.storedPartnerMode == .copyedit)
        defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        #expect(model.storedPartnerMode == .off)
    }

    @Test func choosingAModeInOneDocumentLeavesTheOtherAndTheDefault() {
        let a = open("a.md"), b = open("b.md")
        a.choosePartnerMode(.off)
        #expect(a.storedPartnerMode == .off)
        #expect(b.storedPartnerMode == .copyedit)
        #expect(WritingPartnerDefaults.storedMode(defaults) == .copyedit)
        b.choosePartnerMode(.ghostwrite)
        #expect(a.storedPartnerMode == .off)
        #expect(b.storedPartnerMode == .ghostwrite)
    }

    @Test func changingTheDefaultLeavesADocumentWithItsOwnMode() {
        let a = open("a.md"), b = open("b.md")
        a.choosePartnerMode(.copyedit)
        defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        #expect(a.storedPartnerMode == .copyedit)
        #expect(b.storedPartnerMode == .off)
    }

    @Test func choosingInADocumentTellsItsSessionsWhichDocument() {
        let a = open("a.md")
        final class Posted: @unchecked Sendable { var objects: [ObjectIdentifier] = [] }
        let posted = Posted()
        let observer = NotificationCenter.default.addObserver(forName: WritingPartnerDocumentModes.didChange,
                                                              object: a, queue: nil) { note in
            if let object = note.object as AnyObject? { posted.objects.append(ObjectIdentifier(object)) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        a.choosePartnerMode(.off)
        // Choosing the mode it already has changes nothing
        a.choosePartnerMode(.off)
        #expect(posted.objects == [ObjectIdentifier(a)])
    }

    @Test func theMenuControlShowsTheFocusedDocumentsMode() {
        let a = open("a.md"), b = open("b.md")
        a.choosePartnerMode(.ghostwrite)
        #expect(WritingPartnerModeControl(a).storedMode(default: .copyedit) == .ghostwrite)
        #expect(WritingPartnerModeControl(b).storedMode(default: .off) == .off)
    }

    @Test func selectingThroughTheProBridgeChangesOnlyTheDocument() {
        let a = open("a.md"), b = open("b.md")
        let bridge = WritingPartnerProBridge.preview(isSubscribed: true)
        var paywalled = false
        #expect(bridge.selectMode(.off, for: a, defaults: defaults) { paywalled = true })
        #expect(!paywalled)
        #expect(a.storedPartnerMode == .off)
        #expect(b.storedPartnerMode == .copyedit)
        #expect(WritingPartnerDefaults.storedMode(defaults) == .copyedit)
    }

    @Test func ghostwriteWithoutProOpensThePaywallAndChangesNothing() {
        let a = open("a.md")
        let bridge = WritingPartnerProBridge.preview(isSubscribed: false)
        var paywalled = false
        #expect(!bridge.selectMode(.ghostwrite, for: a, defaults: defaults) { paywalled = true })
        #expect(paywalled)
        #expect(a.chosenPartnerMode == nil)
    }

    // MARK: Remembered across opening

    @Test func reopeningAFileRestoresItsMode() {
        open("a.md").choosePartnerMode(.off)
        // A relaunch: a new model for the same file
        #expect(open("a.md").chosenPartnerMode == .off)
        #expect(open("b.md").chosenPartnerMode == nil)
    }

    @Test func anUntitledDocumentKeepsItsChoiceOnceSaved() {
        let model = open(nil)
        model.choosePartnerMode(.off)
        #expect(model.storedPartnerMode == .off)
        model.fileURL = folder.appendingPathComponent("Untitled.md")
        #expect(open("Untitled.md").chosenPartnerMode == .off)
    }

    @Test func renamingAnOpenDocumentCarriesItsMode() {
        let model = open("a.md")
        model.choosePartnerMode(.ghostwrite)
        model.fileURL = folder.appendingPathComponent("renamed.md")
        #expect(open("renamed.md").chosenPartnerMode == .ghostwrite)
        #expect(open("a.md").chosenPartnerMode == nil)
    }

    @Test func renamingAFolderCarriesTheModesOfItsFiles() {
        open("notes/a.md").choosePartnerMode(.off)
        WritingPartnerDocumentModes.moveFolder(from: folder.appendingPathComponent("notes"),
                                               to: folder.appendingPathComponent("journal"), in: defaults)
        #expect(open("journal/a.md").chosenPartnerMode == .off)
        #expect(open("notes/a.md").chosenPartnerMode == nil)
    }

    @Test func theOldestChoicesAreForgottenPastTheLimit() {
        for index in 0...WritingPartnerDocumentModes.limit {
            WritingPartnerDocumentModes.setMode(.off, for: folder.appendingPathComponent("\(index).md"), in: defaults)
        }
        #expect(WritingPartnerDocumentModes.mode(for: folder.appendingPathComponent("0.md"), in: defaults) == nil)
        #expect(WritingPartnerDocumentModes.mode(for: folder.appendingPathComponent("1.md"), in: defaults) == .off)
    }

    /// On iOS the app's container moves when the app is updated, so paths inside it are kept
    /// relative to it.
    @Test func pathsInTheAppsHomeAreKeptRelativeToIt() {
        let home = "/var/mobile/Containers/Data/Application/1111"
        let file = URL(fileURLWithPath: home + "/Documents/a.md")
        #expect(WritingPartnerDocumentModes.storageKey(for: file, home: home) == "~/Documents/a.md")
        let outside = URL(fileURLWithPath: "/var/mobile/Library/Mobile Documents/a.md")
        #expect(WritingPartnerDocumentModes.storageKey(for: outside, home: home) == outside.path)
        #expect(WritingPartnerDocumentModes.storageKey(for: URL(fileURLWithPath: home + "2/a.md"), home: home)
                == home + "2/a.md")
    }

    // MARK: The request gate

    @Test func anOpenDocumentWithThePartnerOnOpensTheRequestGate() {
        defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        var model: DocumentActivityModel? = open("a.md")
        model?.choosePartnerMode(.copyedit)
        #expect(WritingPartnerDocumentModes.anyOpenDocumentOn)
        model?.choosePartnerMode(.off)
        model?.choosePartnerMode(.ghostwrite)
        model = nil
        #expect(!WritingPartnerDocumentModes.anyOpenDocumentOn)
    }
}

import XCTest

/// Two editors open side by side, each with its own document: the partner in each follows its own
/// document's mode, and "Not now" turns it off in one document only.
@MainActor
final class WritingPartnerDocumentModeEditorTests: XCTestCase {
    private var harnesses: [EditorHarness] = []
    private var savedDefaults: [String: Any?] = [:]
    private var savedCopyeditAvailable = WritingBandleaderFactory.isCopyeditAvailable
    private let keys = [WritingPartnerDefaults.mode, WritingPartnerDefaults.spelling, WritingPartnerDefaults.stats,
                        WritingPartnerDefaults.introShown, WritingPartnerDefaults.undoReminderShown,
                        WritingPartnerDocumentModes.key]

    override func setUp() async throws {
        try await super.setUp()
        let defaults = UserDefaults.standard
        for key in keys { savedDefaults[key] = defaults.object(forKey: key) }
        defaults.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
        // What the system spell checker corrects depends on the device (GOTCHAS #78)
        defaults.set(false, forKey: WritingPartnerDefaults.spelling)
        defaults.removeObject(forKey: WritingPartnerDefaults.stats)
        WritingPartnerDefaults.setIntroShown(true, defaults)
        WritingPartnerDefaults.setUndoReminderShown(true, defaults)
        // Copyedit needs Apple Intelligence or Swash Pro, which would make this depend on the Mac (GOTCHAS #149)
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

    /// An editor showing an open document, as the document screen hands it over.
    private func editor(for name: String) throws -> (EditorHarness, DocumentActivityModel) {
        let harness = try EditorHarness("")
        harnesses.append(harness)
        let model = DocumentActivityModel(startingIn: .writing)
        model.fileURL = URL(fileURLWithPath: "/tmp/WritingPartnerDocumentModeEditorTests-\(UUID().uuidString)/\(name)")
        harness.controller.activity = model
        harness.pump()
        return (harness, model)
    }

    private func waitForPartner(_ harness: EditorHarness, limit: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(limit)
        harness.pump(0.05)
        while Date() < deadline, !harness.coordinator.writingPartner.isIdle { harness.pump(0.02) }
        harness.pump(0.1)
    }

    private func type(_ text: String, in harness: EditorHarness) {
        for character in text { harness.type(String(character)) }
    }

    func testEachEditorFollowsItsOwnDocumentsMode() throws {
        let (a, modelA) = try editor(for: "a.md")
        let (b, _) = try editor(for: "b.md")
        modelA.choosePartnerMode(.off)
        XCTAssertEqual(WritingPartnerDefaults.storedMode(), .copyedit, "the default is left alone")

        a.textView.becomeFirstResponder()
        type("so i dont know ", in: a)
        waitForPartner(a)
        b.textView.becomeFirstResponder()
        type("so i dont know ", in: b)
        waitForPartner(b)

        XCTAssertEqual(a.text, "so i dont know ", "off in this document")
        XCTAssertEqual(b.text, "So I don't know ", "the other document still has the default, Copyedit")
    }

    func testNotNowTurnsThePartnerOffInThatDocumentOnly() throws {
        WritingPartnerDefaults.setIntroShown(false)
        let (a, modelA) = try editor(for: "a.md")
        let (_, modelB) = try editor(for: "b.md")
        a.textView.becomeFirstResponder()
        a.type("s")
        a.pump()
        XCTAssertTrue(a.coordinator.writingPartner.hasActiveIntroduction)
        XCTAssertTrue(a.coordinator.writingPartner.dismissIntroduction())
        XCTAssertEqual(modelA.chosenPartnerMode, .off)
        XCTAssertNil(modelB.chosenPartnerMode)
        XCTAssertEqual(WritingPartnerDefaults.storedMode(), .copyedit)
    }
}
