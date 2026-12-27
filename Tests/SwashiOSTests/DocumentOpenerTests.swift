//
//  DocumentOpenerTests.swift
//  SwashiOSTests
//
//  Tests for opening documents safely from code and preserving open document edits.
//

#if os(iOS)
import XCTest
import UIKit
@testable import Swash

final class TestDocument: UIDocument {
    var savedText: String = ""
    var saveCallCount = 0

    override func contents(forType typeName: String) throws -> Any {
        saveCallCount += 1
        return savedText.data(using: .utf8) ?? Data()
    }
}

/// Saves normally until `failsToWrite` is set, so a test can open it first: `save(_:)` skips
/// closed documents, and a never-saved `UIDocument` is closed.
final class FailingTestDocument: UIDocument {
    var failsToWrite = false

    override func contents(forType typeName: String) throws -> Any {
        if failsToWrite {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: nil)
        }
        return Data()
    }

    override func load(fromContents contents: Any, ofType typeName: String?) throws {}
}

@MainActor
final class DocumentOpenerTests: XCTestCase {
    private var tempFolder: URL!
    private var beginBackgroundTaskCount = 0
    private var endBackgroundTaskCount = 0
    private var nextBackgroundTaskID = 100
    private var stubbedOpenDocuments: [UIDocument] = []
    private let originalImportHandler = DocumentOpener.importHandler

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempFolder, withIntermediateDirectories: true)
        resetDocumentOpenerHooks()
    }

    override func tearDownWithError() throws {
        resetDocumentOpenerHooks()
        try? FileManager.default.removeItem(at: tempFolder)
        tempFolder = nil
        try super.tearDownWithError()
    }

    private func resetDocumentOpenerHooks() {
        DocumentOpener.cancelPendingBackgroundSave()
        DocumentOpener.backgroundSaveDebounceInterval = .milliseconds(750)
        DocumentOpener.openDocumentsProvider = { DocumentOpener.openDocuments() }
        DocumentOpener.beginBackgroundTaskHandler = { name, expirationHandler in
            UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expirationHandler)
        }
        DocumentOpener.endBackgroundTaskHandler = { taskID in
            UIApplication.shared.endBackgroundTask(taskID)
        }
        DocumentOpener.saveDocumentsHandler = { await DocumentOpener.save($0) }
        DocumentOpener.importHandler = originalImportHandler
        beginBackgroundTaskCount = 0
        endBackgroundTaskCount = 0
        nextBackgroundTaskID = 100
        stubbedOpenDocuments = []
    }

    private func installBackgroundSaveTestHooks(documents: [UIDocument]) {
        stubbedOpenDocuments = documents
        DocumentOpener.backgroundSaveDebounceInterval = .milliseconds(80)
        DocumentOpener.openDocumentsProvider = { [weak self] in
            self?.stubbedOpenDocuments ?? []
        }
        DocumentOpener.beginBackgroundTaskHandler = { [weak self] _, _ in
            guard let self else { return .invalid }
            self.beginBackgroundTaskCount += 1
            self.nextBackgroundTaskID += 1
            return UIBackgroundTaskIdentifier(rawValue: self.nextBackgroundTaskID)
        }
        DocumentOpener.endBackgroundTaskHandler = { [weak self] _ in
            self?.endBackgroundTaskCount += 1
        }
    }

    private func makeDirtyDocument(name: String = "Note.md", initial: String = "Initial", updated: String = "Updated") async throws -> TestDocument {
        let fileURL = tempFolder.appendingPathComponent(name)
        let doc = TestDocument(fileURL: fileURL)
        doc.savedText = initial
        let created = await doc.save(to: fileURL, for: .forCreating)
        XCTAssertTrue(created)

        doc.savedText = updated
        doc.updateChangeCount(.done)
        XCTAssertTrue(doc.hasUnsavedChanges)
        return doc
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testFindOpenDocumentsInHierarchy() {
        let fileURL = tempFolder.appendingPathComponent("TestDoc.md")
        let doc = TestDocument(fileURL: fileURL)
        let docVC = UIDocumentViewController(document: doc)

        let root = UIViewController()
        let childNav = UINavigationController(rootViewController: docVC)
        root.addChild(childNav)

        var found: [UIDocument] = []
        DocumentOpener.findOpenDocuments(in: root, into: &found)

        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.first === doc)
    }

    func testFindOpenDocumentsSkipsControllersWithoutDocument() {
        let root = UIViewController()
        let blankDocVC = UIDocumentViewController()
        root.addChild(blankDocVC)

        var found: [UIDocument] = []
        DocumentOpener.findOpenDocuments(in: root, into: &found)

        XCTAssertTrue(found.isEmpty)
    }

    func testSaveOpenDocumentsSavesAllActiveDocuments() async throws {
        let fileURL = tempFolder.appendingPathComponent("UnsavedNote.md")
        let doc = TestDocument(fileURL: fileURL)
        doc.savedText = "Initial content"

        let initialSaved = await doc.save(to: fileURL, for: .forCreating)
        XCTAssertTrue(initialSaved)

        doc.savedText = "Recent unsaved edits made during the session"
        doc.updateChangeCount(.done)
        XCTAssertTrue(doc.hasUnsavedChanges)

        let docVC = UIDocumentViewController(document: doc)
        var found: [UIDocument] = []
        DocumentOpener.findOpenDocuments(in: docVC, into: &found)
        XCTAssertEqual(found.count, 1)

        let callsBefore = doc.saveCallCount
        let saveSuccess = await DocumentOpener.save(found)
        XCTAssertTrue(saveSuccess)
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertEqual(doc.saveCallCount, callsBefore + 1)

        // A document with nothing unsaved isn't written again
        let unchanged = await DocumentOpener.save(found)
        XCTAssertTrue(unchanged)
        XCTAssertEqual(doc.saveCallCount, callsBefore + 1)

        let readOnDisk = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertEqual(readOnDisk, "Recent unsaved edits made during the session")
    }

    func testCreateDocumentWritesNoteToDocumentsFolder() throws {
        let note = try DocumentOpener.createDocument(title: "Shared Note", text: "Note content from share extension")
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path))
        // "Shared Note" is a placeholder: the note is named after its own first line (#209)
        XCTAssertTrue(note.lastPathComponent.hasPrefix("Note content from share extension"), note.lastPathComponent)
        XCTAssertEqual(note.pathExtension, "md")

        let content = try String(contentsOf: note, encoding: .utf8)
        XCTAssertEqual(content, "Note content from share extension")

        try? FileManager.default.removeItem(at: note)
    }

    // MARK: New Document in an open document (GOTCHAS #227)

    func testNewDocumentGoesBesideTheOpenOne() async throws {
        DocumentCreation.clearForTesting()
        let open = tempFolder.appendingPathComponent("Open.md")
        let destination = tempFolder.appendingPathComponent("Untitled 2.md")
        var staged: URL?
        DocumentOpener.importHandler = { file, neighbour in
            XCTAssertEqual(neighbour, open)
            XCTAssertEqual(file.lastPathComponent, "Untitled.md")
            XCTAssertEqual(try? Data(contentsOf: file), Data())
            staged = file
            try? FileManager.default.moveItem(at: file, to: destination)
            return destination
        }

        let created = await DocumentOpener.createDocument(beside: open)

        XCTAssertEqual(created, destination)
        XCTAssertTrue(DocumentCreation.claim(destination), "It opens for writing")
        let stagingFolder = try XCTUnwrap(staged).deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingFolder.path))
    }

    func testNewDocumentFallsBackToDocumentsWhenItCannotGoBesideTheOpenOne() async throws {
        DocumentCreation.clearForTesting()
        var staged: URL?
        DocumentOpener.importHandler = { file, _ in
            staged = file
            return nil
        }

        let result = await DocumentOpener.createDocument(beside: tempFolder.appendingPathComponent("Open.md"))
        let created = try XCTUnwrap(result)
        defer { try? FileManager.default.removeItem(at: created) }

        XCTAssertEqual(created.deletingLastPathComponent().standardizedFileURL,
                       try DocumentOpener.documentsFolder.standardizedFileURL)
        XCTAssertTrue(DocumentCreation.claim(created))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(staged).path))
    }

    // MARK: New documents open for writing (READING_AND_WRITING_PLAN.md section 1.3)

    /// The document screen's choice for a file opening: claimed registration, or the new/empty rule.
    private func openingModel(text: String, fileURL: URL) -> DocumentActivityModel {
        DocumentActivityModel.opening(isNew: DocumentCreation.claim(fileURL)
            || DocumentActivityModel.isNewDocument(text: text, fileURL: fileURL))
    }

    func testCreatedDocumentIsClaimedOnceAndOpensForWriting() throws {
        DocumentCreation.clearForTesting()
        let text = "# Shared\n\nA note with text in it"
        let note = try DocumentOpener.createDocument(title: "Created Note", text: text)
        defer { try? FileManager.default.removeItem(at: note) }
        XCTAssertEqual(DocumentCreation.pendingCount, 1)

        // DocumentGroup hands the file back under /private/var; the claim matches it all the same
        let model = openingModel(text: text, fileURL: note.resolvingSymlinksInPath())
        XCTAssertEqual(model.activity, .writing, "a created note with text should open for writing")
        XCTAssertTrue(model.wantsOpeningFocus, "a created note should bring up the keyboard")

        let reopened = openingModel(text: text, fileURL: note)
        XCTAssertEqual(reopened.activity, .reading, "the registration should be claimed once")
        XCTAssertFalse(reopened.wantsOpeningFocus)
    }

    func testStaleRegistrationExpires() throws {
        DocumentCreation.clearForTesting()
        var clock = Date()
        DocumentCreation.now = { clock }
        defer { DocumentCreation.now = { Date() } }
        let text = "Written a while ago"
        let note = try DocumentOpener.createDocument(title: "Stale Note", text: text)
        defer { try? FileManager.default.removeItem(at: note) }

        clock = clock.addingTimeInterval(DocumentCreation.lifetime + 1)
        XCTAssertEqual(DocumentCreation.pendingCount, 0, "an unclaimed registration should expire")
        let model = openingModel(text: text, fileURL: note)
        XCTAssertEqual(model.activity, .reading, "a stale registration shouldn't make a reopen start in writing")
        XCTAssertFalse(model.wantsOpeningFocus)
    }

    func testUnregisteredDocumentOpensForReading() throws {
        DocumentCreation.clearForTesting()
        let file = tempFolder.appendingPathComponent("Existing.md")
        try "# Existing".write(to: file, atomically: true, encoding: .utf8)
        let model = openingModel(text: "# Existing", fileURL: file)
        XCTAssertEqual(model.activity, .reading)
        XCTAssertFalse(model.wantsOpeningFocus)

        // A rescue copy is written but not opened, so it isn't registered
        let rescue = try DocumentOpener.createDocument(title: "Rescue", text: "Saved text", opensForWriting: false)
        defer { try? FileManager.default.removeItem(at: rescue) }
        XCTAssertFalse(DocumentCreation.claim(rescue))
    }

    func testHandleRejectsNonSwashScheme() {
        let httpURL = URL(string: "https://example.com/note")!
        XCTAssertFalse(DocumentOpener.handle(httpURL))
    }

    func testSaveFailurePostsNotification() async {
        let fileURL = tempFolder.appendingPathComponent("FailingDoc.md")
        let doc = FailingTestDocument(fileURL: fileURL)
        let created = await doc.save(to: fileURL, for: .forCreating)
        XCTAssertTrue(created)
        doc.failsToWrite = true
        doc.updateChangeCount(.done)
        XCTAssertTrue(doc.hasUnsavedChanges)

        var notifiedDoc: UIDocument?
        let token = NotificationCenter.default.addObserver(
            forName: DocumentOpener.documentSaveDidFailNotification,
            object: doc,
            queue: .main
        ) { note in
            notifiedDoc = note.object as? UIDocument
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let result = await DocumentOpener.save([doc])
        XCTAssertFalse(result)
        XCTAssertTrue(notifiedDoc === doc)
    }

    func testWriteEmergencyCopyCreatesCollisionFreeMarkdown() throws {
        let rescue1 = try DocumentSaveRecovery.writeEmergencyCopy(text: "# Rescue 1", title: "My Note.md")
        let rescue2 = try DocumentSaveRecovery.writeEmergencyCopy(text: "# Rescue 2", title: "My Note.md")
        defer {
            try? FileManager.default.removeItem(at: rescue1)
            try? FileManager.default.removeItem(at: rescue2)
        }
        XCTAssertNotEqual(rescue1, rescue2)
        XCTAssertEqual(try String(contentsOf: rescue1, encoding: .utf8), "# Rescue 1")
        XCTAssertEqual(try String(contentsOf: rescue2, encoding: .utf8), "# Rescue 2")
    }

    func testPresentExportPickerPresentsDocumentPicker() {
        var presentedVC: UIViewController?
        IOSPresenter.onPresent = { vc in presentedVC = vc }
        defer { IOSPresenter.onPresent = nil }

        DocumentSaveRecovery.presentExportPicker(text: "# Exported", title: "Rescued Note") { _ in }
        XCTAssertTrue(presentedVC is UIDocumentPickerViewController)
    }

    func testSaveOpenDocumentsOnBackgroundDoesNotSaveImmediatelyOnTransientDeactivation() async throws {
        let fileURL = tempFolder.appendingPathComponent("TransientNote.md")
        let doc = TestDocument(fileURL: fileURL)
        doc.savedText = "Initial"
        let created = await doc.save(to: fileURL, for: .forCreating)
        XCTAssertTrue(created)

        doc.savedText = "Unsaved edit"
        doc.updateChangeCount(.done)
        XCTAssertTrue(doc.hasUnsavedChanges)

        let windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = try XCTUnwrap(windowScene?.windows.first)
        let originalRoot = window.rootViewController
        let docVC = UIDocumentViewController(document: doc)
        window.rootViewController = docVC
        defer { window.rootViewController = originalRoot }

        let callsBefore = doc.saveCallCount
        DocumentOpener.saveOpenDocumentsOnBackground()
        try await Task.sleep(for: .milliseconds(100))

        // Transient deactivation should debounce rather than saving immediately within 100ms.
        XCTAssertEqual(doc.saveCallCount, callsBefore)
    }

    func testTransientDeactivationCancelledOnReturnToActive() async throws {
        let doc = try await makeDirtyDocument(name: "CancelledNote.md")
        installBackgroundSaveTestHooks(documents: [doc])
        let callsBefore = doc.saveCallCount

        DocumentOpener.saveOpenDocumentsOnBackground()
        try await Task.sleep(for: .milliseconds(20))
        DocumentOpener.cancelPendingBackgroundSave()

        // Wait past the 80ms debounce window to verify no save or background task occurs.
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(doc.saveCallCount, callsBefore)
        XCTAssertEqual(beginBackgroundTaskCount, 0)
        XCTAssertEqual(endBackgroundTaskCount, 0)
        XCTAssertTrue(doc.hasUnsavedChanges)
    }

    func testRapidDeactivationBurstCoalescesIntoSingleBackgroundSave() async throws {
        let doc = try await makeDirtyDocument(name: "BurstNote.md")
        installBackgroundSaveTestHooks(documents: [doc])
        let callsBefore = doc.saveCallCount

        for _ in 0..<4 {
            DocumentOpener.saveOpenDocumentsOnBackground()
            try await Task.sleep(for: .milliseconds(20))
        }

        // Still within the trailing debounce window of the last call.
        XCTAssertEqual(doc.saveCallCount, callsBefore)
        XCTAssertEqual(beginBackgroundTaskCount, 0)

        // A longer wait than the default: on a loaded CI runner the debounced save can take more
        // than 2 s to finish. The assertions below still check it ran exactly once.
        try await waitUntil(timeout: .seconds(10)) { self.endBackgroundTaskCount == 1 }
        XCTAssertEqual(beginBackgroundTaskCount, 1)
        XCTAssertEqual(endBackgroundTaskCount, 1)
        XCTAssertEqual(doc.saveCallCount, callsBefore + 1)
        XCTAssertFalse(doc.hasUnsavedChanges)
    }

    func testInactiveThenBackgroundFlushesImmediatelyWithoutDuplicateSave() async throws {
        let doc = try await makeDirtyDocument(name: "ImmediateFlushNote.md")
        installBackgroundSaveTestHooks(documents: [doc])
        let callsBefore = doc.saveCallCount

        DocumentOpener.saveOpenDocumentsOnBackground()
        DocumentOpener.saveOpenDocumentsOnBackground(immediately: true)

        XCTAssertEqual(beginBackgroundTaskCount, 1)
        try await waitUntil { self.endBackgroundTaskCount == 1 }
        try await Task.sleep(for: .milliseconds(120))

        XCTAssertEqual(beginBackgroundTaskCount, 1)
        XCTAssertEqual(endBackgroundTaskCount, 1)
        XCTAssertEqual(doc.saveCallCount, callsBefore + 1)
        XCTAssertFalse(doc.hasUnsavedChanges)
    }

    func testCleanOrEmptyDocumentsSkipBackgroundTask() async throws {
        let fileURL = tempFolder.appendingPathComponent("CleanNote.md")
        let cleanDoc = TestDocument(fileURL: fileURL)
        cleanDoc.savedText = "Clean"
        let created = await cleanDoc.save(to: fileURL, for: .forCreating)
        XCTAssertTrue(created)
        XCTAssertFalse(cleanDoc.hasUnsavedChanges)

        installBackgroundSaveTestHooks(documents: [cleanDoc])
        let callsBefore = cleanDoc.saveCallCount

        DocumentOpener.saveOpenDocumentsOnBackground()
        try await Task.sleep(for: .milliseconds(120))
        DocumentOpener.saveOpenDocumentsOnBackground(immediately: true)
        try await Task.sleep(for: .milliseconds(40))

        XCTAssertEqual(beginBackgroundTaskCount, 0)
        XCTAssertEqual(endBackgroundTaskCount, 0)
        XCTAssertEqual(cleanDoc.saveCallCount, callsBefore)

        installBackgroundSaveTestHooks(documents: [])
        DocumentOpener.saveOpenDocumentsOnBackground(immediately: true)
        try await Task.sleep(for: .milliseconds(40))

        XCTAssertEqual(beginBackgroundTaskCount, 0)
        XCTAssertEqual(endBackgroundTaskCount, 0)
    }

    func testInFlightSaveCoalescesFollowUpAndOnlyRewritesWhenDirty() async throws {
        let doc = try await makeDirtyDocument(name: "InFlightNote.md", initial: "V1", updated: "V2")
        installBackgroundSaveTestHooks(documents: [doc])

        var saveContinuation: CheckedContinuation<Void, Never>?
        var enteredFirstSave = false
        DocumentOpener.saveDocumentsHandler = { docs in
            let result = await DocumentOpener.save(docs)
            if !enteredFirstSave {
                enteredFirstSave = true
                await withCheckedContinuation { continuation in
                    saveContinuation = continuation
                }
            }
            return result
        }

        let callsBefore = doc.saveCallCount
        DocumentOpener.saveOpenDocumentsOnBackground(immediately: true)
        try await waitUntil { saveContinuation != nil }

        XCTAssertEqual(beginBackgroundTaskCount, 1)
        XCTAssertEqual(endBackgroundTaskCount, 0)

        // Trigger another immediate save while the first is in flight and add a mid-save edit.
        doc.savedText = "V3"
        doc.updateChangeCount(.done)
        DocumentOpener.saveOpenDocumentsOnBackground(immediately: true)
        XCTAssertEqual(beginBackgroundTaskCount, 1)

        saveContinuation?.resume()
        saveContinuation = nil

        try await waitUntil { self.endBackgroundTaskCount == 1 }
        XCTAssertEqual(beginBackgroundTaskCount, 1)
        XCTAssertEqual(endBackgroundTaskCount, 1)
        XCTAssertEqual(doc.saveCallCount, callsBefore + 2)
        XCTAssertFalse(doc.hasUnsavedChanges)
        let onDisk = try String(contentsOf: doc.fileURL, encoding: .utf8)
        XCTAssertEqual(onDisk, "V3")
    }

    func testRenameOpenDocumentSavesDirtyEditsBeforeMoving() async throws {
        let doc = try await makeDirtyDocument(name: "Untitled 3.md", initial: "", updated: "Important unsaved work")
        let sourceURL = doc.fileURL
        let destURL = tempFolder.appendingPathComponent("Renamed Note.md")
        stubbedOpenDocuments = [doc]
        DocumentOpener.openDocumentsProvider = { [weak self] in
            self?.stubbedOpenDocuments ?? []
        }

        let movedTo = try await DocumentOpener.renameOpenDocument(from: sourceURL, to: destURL)
        XCTAssertEqual(movedTo.standardizedFileURL.path, destURL.standardizedFileURL.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertEqual(try String(contentsOf: destURL, encoding: .utf8), "Important unsaved work")
    }

    func testRenameOpenDocumentDoesNotMoveWhenSaveFails() async throws {
        let sourceURL = tempFolder.appendingPathComponent("Untitled 4.md")
        let destURL = tempFolder.appendingPathComponent("Should Not Exist.md")
        let doc = FailingTestDocument(fileURL: sourceURL)
        let created = await doc.save(to: sourceURL, for: .forCreating)
        XCTAssertTrue(created)
        doc.failsToWrite = true
        doc.updateChangeCount(.done)

        stubbedOpenDocuments = [doc]
        DocumentOpener.openDocumentsProvider = { [weak self] in
            self?.stubbedOpenDocuments ?? []
        }

        do {
            _ = try await DocumentOpener.renameOpenDocument(from: sourceURL, to: destURL)
            XCTFail("Expected renameOpenDocument to throw when save fails")
        } catch {
            // Expected
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destURL.path))
    }
}
#endif
