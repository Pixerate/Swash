import Foundation
import Testing
@testable import MacAppKitExtras

struct FolderAccessManagerTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "MacAppKitExtrasTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func grantingAccessSavesABookmarkUnderTheConfiguredKeyAndAnnouncesIt() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var hookedURL: URL?
        let manager = FolderAccessManager(configuration: .init(bookmarksDefaultsKey: "test_bookmarks", defaults: defaults, onAccessGranted: { hookedURL = $0 }))
        let before = manager.accessGrantedTrigger

        let notification = NotificationCenter.default.notifications(named: FolderAccessManager.accessGrantedNotification)
        let granted = await withCheckedContinuation { continuation in
            manager.grantAccess(to: folder) { continuation.resume(returning: $0) }
        }

        #expect(granted)
        #expect(hookedURL == folder.standardizedFileURL)
        let saved = defaults.dictionary(forKey: "test_bookmarks") as? [String: Data]
        #expect(saved?[folder.standardizedFileURL.path] != nil)
        #expect(manager.accessGrantedTrigger != before)
        let posted = await notification.first { ($0.object as AnyObject?) === manager }
        #expect(posted?.userInfo?[FolderAccessManager.grantedURLKey] as? URL == folder.standardizedFileURL)
    }

    @Test func readableFoldersNeedNoBookmark() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = FolderAccessManager(configuration: .init(defaults: defaults))

        #expect(manager.hasAccess(to: folder))
        #expect(manager.ensureAccess(for: folder))
        #expect(defaults.dictionary(forKey: manager.configuration.bookmarksDefaultsKey) == nil)
    }

    @Test func defaultPanelMessageNamesTheFolder() {
        let message = FolderAccessManager.Configuration().panelMessage("Notes")
        #expect(message.contains("“Notes”"))
    }

    @Test func renewAccessReResolvesActiveBookmarkAndStopsPriorScope() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stdFolder = folder.standardizedFileURL

        let initialData = Data("bookmark-v1".utf8)
        defaults.set([stdFolder.path: initialData], forKey: "test_bookmarks")

        var startedCount = 0
        var stoppedCount = 0
        var resolveCount = 0
        let ops = FolderAccessManager.BookmarkOperations(
            startAccessing: { _ in startedCount += 1; return true },
            stopAccessing: { _ in stoppedCount += 1 },
            createBookmark: { _ in Data("bookmark-v2".utf8) },
            resolveBookmark: { _, isStale in
                resolveCount += 1
                isStale = false
                return stdFolder
            }
        )
        let manager = FolderAccessManager(
            configuration: .init(bookmarksDefaultsKey: "test_bookmarks", defaults: defaults),
            bookmarkOperations: ops
        )

        // Even though the folder is readable on disk, renewAccess forces re-resolution
        #expect(manager.renewAccess(for: folder))
        #expect(resolveCount == 1)
        #expect(startedCount == 1)
        #expect(stoppedCount == 0)

        // Second renewal stops the previous scoped URL before starting the new one
        #expect(manager.renewAccess(for: folder))
        #expect(resolveCount == 2)
        #expect(startedCount == 2)
        #expect(stoppedCount == 1)
    }

    @Test func renewAccessRefreshesStaleBookmarkDataInUserDefaults() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stdFolder = folder.standardizedFileURL

        defaults.set([stdFolder.path: Data("stale".utf8)], forKey: "test_bookmarks")

        let freshData = Data("fresh".utf8)
        let ops = FolderAccessManager.BookmarkOperations(
            startAccessing: { _ in true },
            stopAccessing: { _ in },
            createBookmark: { _ in freshData },
            resolveBookmark: { _, isStale in
                isStale = true
                return stdFolder
            }
        )
        let manager = FolderAccessManager(
            configuration: .init(bookmarksDefaultsKey: "test_bookmarks", defaults: defaults),
            bookmarkOperations: ops
        )

        #expect(manager.renewAccess(for: folder))
        let saved = defaults.dictionary(forKey: "test_bookmarks") as? [String: Data]
        #expect(saved?[stdFolder.path] == freshData)
    }

    @Test func renewAccessResolvesParentBookmarkForChildFolder() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let parent = try makeFolder()
        defer { try? FileManager.default.removeItem(at: parent) }
        let child = parent.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let stdParent = parent.standardizedFileURL

        defaults.set([stdParent.path: Data("parent-bm".utf8)], forKey: "test_bookmarks")

        var resolvedURLs: [URL] = []
        let ops = FolderAccessManager.BookmarkOperations(
            startAccessing: { _ in true },
            stopAccessing: { _ in },
            createBookmark: { _ in Data("parent-bm".utf8) },
            resolveBookmark: { _, isStale in
                isStale = false
                resolvedURLs.append(stdParent)
                return stdParent
            }
        )
        let manager = FolderAccessManager(
            configuration: .init(bookmarksDefaultsKey: "test_bookmarks", defaults: defaults),
            bookmarkOperations: ops
        )

        #expect(manager.renewAccess(for: child))
        #expect(resolvedURLs == [stdParent])
    }

    @Test func renewAccessReturnsFalseWhenMissingOrResolutionFails() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stdFolder = folder.standardizedFileURL

        let ops = FolderAccessManager.BookmarkOperations(
            startAccessing: { _ in true },
            stopAccessing: { _ in },
            createBookmark: { _ in Data() },
            resolveBookmark: { _, _ in throw CocoaError(.fileNoSuchFile) }
        )
        let manager = FolderAccessManager(
            configuration: .init(bookmarksDefaultsKey: "test_bookmarks", defaults: defaults),
            bookmarkOperations: ops
        )

        // Missing bookmark
        #expect(!manager.renewAccess(for: folder))

        // Corrupt/unresolvable bookmark
        defaults.set([stdFolder.path: Data("bad".utf8)], forKey: "test_bookmarks")
        #expect(!manager.renewAccess(for: folder))
    }

    @Test func regrantingAccessStopsPriorScopeAndCustomPickerHandlesGrantAndCancel() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stdFolder = folder.standardizedFileURL

        var startedCount = 0
        var stoppedCount = 0
        var pickerResult: URL? = folder
        let ops = FolderAccessManager.BookmarkOperations(
            startAccessing: { _ in startedCount += 1; return true },
            stopAccessing: { _ in stoppedCount += 1 },
            createBookmark: { _ in Data("bm".utf8) },
            resolveBookmark: { _, isStale in isStale = false; return stdFolder }
        )
        let manager = FolderAccessManager(
            configuration: .init(
                bookmarksDefaultsKey: "test_bookmarks",
                defaults: defaults,
                customFolderPicker: { _, _, completion in completion(pickerResult) }
            ),
            bookmarkOperations: ops
        )

        let firstGrant = await withCheckedContinuation { continuation in
            Task { @MainActor in
                manager.promptForAccess(to: folder) { continuation.resume(returning: $0) }
            }
        }
        #expect(firstGrant)
        #expect(startedCount == 1)
        #expect(stoppedCount == 0)

        let secondGrant = await withCheckedContinuation { continuation in
            Task { @MainActor in
                manager.promptForAccess(to: folder) { continuation.resume(returning: $0) }
            }
        }
        #expect(secondGrant)
        #expect(startedCount == 2)
        #expect(stoppedCount == 1)

        pickerResult = nil
        let cancelled = await withCheckedContinuation { continuation in
            Task { @MainActor in
                manager.promptForAccess(to: folder) { continuation.resume(returning: $0) }
            }
        }
        #expect(!cancelled)
    }
}
