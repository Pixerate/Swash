//
//  LastDocumentStoreTests.swift
//  SwashiOSTests
//
//  Relaunching reopens each window's last document; closing it, or the file going away, doesn't.
//

#if os(iOS)
import XCTest
@testable import Swash

@MainActor
final class LastDocumentStoreTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var store: LastDocumentStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suiteName = "LastDocumentStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = LastDocumentStore(defaults: defaults)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func makeFile(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try "# \(name)".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testRecordedDocumentReopensInItsWindow() throws {
        let a = try makeFile("A.md")
        let b = try makeFile("B.md")
        store.record(a, sceneID: "one")
        store.record(b, sceneID: "two")

        let one = try XCTUnwrap(store.entry(forScene: "one", isFirstWindow: false))
        XCTAssertEqual(store.resolve(one, sceneID: "one")?.standardizedFileURL.path, a.standardizedFileURL.path)
        let two = try XCTUnwrap(store.entry(forScene: "two", isFirstWindow: true))
        XCTAssertEqual(store.resolve(two, sceneID: "two")?.standardizedFileURL.path, b.standardizedFileURL.path)
    }

    func testFirstWindowWithoutEntryFallsBackToMostRecent() throws {
        let a = try makeFile("A.md")
        store.record(a, sceneID: "gone")
        store.forgetScenes(["gone"])

        XCTAssertEqual(store.entry(forScene: "new", isFirstWindow: true)?.path, a.standardizedFileURL.path)
        // A window opened later with nothing of its own shows the browser
        XCTAssertNil(store.entry(forScene: "new", isFirstWindow: false))
    }

    func testClosingForgetsTheDocument() throws {
        let a = try makeFile("A.md")
        store.record(a, sceneID: "one")
        store.forget(a, sceneID: "one")

        XCTAssertNil(store.entry(forScene: "one", isFirstWindow: true))
    }

    func testClosingTheOldDocumentKeepsTheOneOpenedFromIt() throws {
        let a = try makeFile("A.md")
        let b = try makeFile("B.md")
        store.record(a, sceneID: "one")
        // B opens in the same window before A's screen goes away
        store.record(b, sceneID: "one")
        store.forget(a, sceneID: "one")

        XCTAssertEqual(store.entry(forScene: "one", isFirstWindow: false)?.path, b.standardizedFileURL.path)
        XCTAssertEqual(store.global?.path, b.standardizedFileURL.path)
    }

    func testMissingFileIsForgottenSilently() throws {
        let a = try makeFile("A.md")
        store.record(a, sceneID: "one")
        try FileManager.default.removeItem(at: a)

        let entry = try XCTUnwrap(store.entry(forScene: "one", isFirstWindow: true))
        XCTAssertNil(store.resolve(entry, sceneID: "one"))
        XCTAssertNil(store.entry(forScene: "one", isFirstWindow: true))
    }

    func testMovedFileIsFoundAndRememberedWhereItIs() throws {
        let a = try makeFile("A.md")
        store.record(a, sceneID: "one")
        let moved = folder.appendingPathComponent("Renamed.md")
        try FileManager.default.moveItem(at: a, to: moved)

        let entry = try XCTUnwrap(store.entry(forScene: "one", isFirstWindow: false))
        guard let resolved = store.resolve(entry, sceneID: "one") else {
            // Some file systems don't track moves through bookmarks; then it's simply forgotten
            XCTAssertNil(store.entry(forScene: "one", isFirstWindow: true))
            return
        }
        XCTAssertEqual(resolved.standardizedFileURL.path, moved.standardizedFileURL.path)
        XCTAssertEqual(store.entry(forScene: "one", isFirstWindow: false)?.path, moved.standardizedFileURL.path)
    }

    func testSceneDidDisconnectAllowsReconsideringSceneOnReconnect() throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("No connected UIWindowScene in test host")
        }
        LastDocumentReopener.resetForTesting()
        defer { LastDocumentReopener.resetForTesting() }

        let sceneID = scene.session.persistentIdentifier
        LastDocumentReopener.windowDidBecomeActive(scene, openingSomethingElse: true)
        XCTAssertTrue(LastDocumentReopener.isSceneConsideredForTesting(sceneID))

        LastDocumentReopener.sceneDidDisconnect(scene)
        XCTAssertFalse(LastDocumentReopener.isSceneConsideredForTesting(sceneID))
    }

    func testClosingForgetsTheDocumentButAWindowThatWentAwayKeepsIt() throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("No connected UIWindowScene in test host")
        }
        let isInFront = LastDocumentReopener.isInFront
        defer { LastDocumentReopener.isInFront = isInFront }
        let saved = LastDocumentReopener.store
        LastDocumentReopener.store = store
        defer { LastDocumentReopener.store = saved }
        let closed = try makeFile("Closed.md")
        let kept = try makeFile("Kept.md")
        let sceneID = scene.session.persistentIdentifier
        store.record(closed, sceneID: sceneID)
        store.record(kept, sceneID: "a window that disconnected")

        // Torn down in the background: kept
        LastDocumentReopener.isInFront = { _ in false }
        LastDocumentReopener.documentDidClose(closed, sceneID: sceneID)
        let background = expectation(description: "a turn later")
        DispatchQueue.main.async { background.fulfill() }
        wait(for: [background], timeout: 5)
        XCTAssertNotNil(store.entry(forScene: sceneID, isFirstWindow: false))

        // Closed by the person: forgotten, but not for a window that has gone
        LastDocumentReopener.isInFront = { _ in true }
        LastDocumentReopener.documentDidClose(closed, sceneID: sceneID)
        LastDocumentReopener.documentDidClose(kept, sceneID: "a window that disconnected")
        let turn = expectation(description: "a turn later")
        DispatchQueue.main.async { turn.fulfill() }
        wait(for: [turn], timeout: 5)

        XCTAssertNil(store.entry(forScene: sceneID, isFirstWindow: false))
        XCTAssertNotNil(store.entry(forScene: "a window that disconnected", isFirstWindow: false))
    }
}
#endif
