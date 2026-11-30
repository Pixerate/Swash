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

final class FailingTestDocument: UIDocument {
    override func contents(forType typeName: String) throws -> Any {
        throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: nil)
    }
}

@MainActor
final class DocumentOpenerTests: XCTestCase {
    private var tempFolder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempFolder)
        tempFolder = nil
        try super.tearDownWithError()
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

    func testHandleRejectsNonSwashScheme() {
        let httpURL = URL(string: "https://example.com/note")!
        XCTAssertFalse(DocumentOpener.handle(httpURL))
    }

    func testSaveFailurePostsNotification() async {
        let fileURL = tempFolder.appendingPathComponent("FailingDoc.md")
        let doc = FailingTestDocument(fileURL: fileURL)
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
}
#endif
