//
//  DocumentOpener.swift
//  Swash
//
//  Opens documents from code on iOS, where SwiftUI offers no openDocument / newDocument action:
//  swash:// links, the Create Document shortcut and notes saved by the share extension. New
//  notes are written to the app's Documents folder (On My iPhone › Swash) and handed to the
//  document browser that DocumentGroup hosts, as UIDocumentBrowserViewController apps do.
//

#if os(iOS)
import OSLog
import UIKit

@MainActor
enum DocumentOpener {
    private static let logger = Logger(subsystem: "com.pixerate.Swash", category: "DocumentOpener")
    /// Shared with the share extension, which leaves notes in its `Inbox` folder.
    nonisolated static let appGroupIdentifier = "group.com.pixerate.Swash.shared"
    /// Posted when saving an open `UIDocument` fails (e.g., on backgrounding or fold transition).
    static let documentSaveDidFailNotification = Notification.Name("SwashIOSDocumentSaveDidFail")

    /// Trailing debounce interval applied to `.inactive` scene deactivations before saving.
    static var backgroundSaveDebounceInterval: Duration = .milliseconds(750)
    static var openDocumentsProvider: () -> [UIDocument] = { openDocuments() }
    static var beginBackgroundTaskHandler: (String?, (@MainActor @Sendable () -> Void)?) -> UIBackgroundTaskIdentifier = { name, expirationHandler in
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expirationHandler)
    }
    static var endBackgroundTaskHandler: (UIBackgroundTaskIdentifier) -> Void = { taskID in
        UIApplication.shared.endBackgroundTask(taskID)
    }
    static var saveDocumentsHandler: ([UIDocument]) async -> Bool = { await save($0) }

    private static var pendingBackgroundSaveTask: Task<Void, Never>?
    private static var activeBackgroundSaveTask: Task<Void, Never>?
    private static var activeBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private static var needsFollowUpBackgroundSave = false
    /// Whether anything asked to open a document in this process (a link, a shared note), so
    /// relaunching doesn't also reopen the last document over it (`LastDocumentReopener`).
    private(set) static var hasRequestedOpen = false

    static var documentsFolder: URL {
        get throws {
            try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        }
    }

    /// The share extension's drop folder, or nil when the App Group isn't available (unsigned builds).
    nonisolated static var inboxFolder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent("Inbox", isDirectory: true)
    }

    /// Handles `swash://new?title=…&text=…` and `swash://open?path=…`. Returns false for other URLs.
    @discardableResult
    static func handle(_ url: URL) -> Bool {
        guard url.scheme == "swash" else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        switch url.host {
        case "new":
            let text = value("text") ?? ""
            let givenTitle = value("title")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title: String
            if let givenTitle, !givenTitle.isEmpty, givenTitle != "Untitled", givenTitle != "Shared Note" {
                title = givenTitle
            } else {
                title = MarkdownTitleSuggestion.suggest(from: text) ?? "Untitled"
            }
            guard let file = try? createDocument(title: title, text: text) else { return false }
            open(file)
            return true
        case "open":
            guard let path = value("path") else { return false }
            open(URL(fileURLWithPath: path))
            return true
        default:
            return false
        }
    }

    /// Writes a new note into Documents under a unique name and returns its URL. Unless
    /// `opensForWriting` is false (a rescue copy that isn't opened), it's registered with
    /// `DocumentCreation`, so it opens for writing with the keyboard up.
    static func createDocument(title: String? = nil, text: String, opensForWriting: Bool = true) throws -> URL {
        let folder = try documentsFolder
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedTitle: String
        if trimmed.isEmpty || trimmed == "Untitled" || trimmed == "Shared Note" {
            resolvedTitle = MarkdownTitleSuggestion.suggest(from: text) ?? "Untitled"
        } else {
            resolvedTitle = trimmed
        }
        let base = IOSDocumentFeaturesModel.fileName(resolvedTitle)
        let file = uniqueURL(in: folder, base: base)
        try text.write(to: file, atomically: true, encoding: .utf8)
        // Opens for writing with the keyboard up, though it has text (READING_AND_WRITING_PLAN.md 1.3)
        if opensForWriting { DocumentCreation.register(file) }
        return file
    }

    /// When the New Document in progress started: a second tap meanwhile would make a second note.
    private static var newDocumentStarted: Date?

    /// The New Document button: makes an empty note beside the open document at `neighbour` and
    /// opens it for writing.
    static func openNewDocument(beside neighbour: URL?) async {
        if let started = newDocumentStarted, Date().timeIntervalSince(started) < 15 { return }
        let started = Date()
        newDocumentStarted = started
        defer { if newDocumentStarted == started { newDocumentStarted = nil } }
        guard let file = await createDocument(beside: neighbour) else { return }
        await saveOpenDocuments()
        guard let browser = documentBrowser() else { return }
        hasRequestedOpen = true
        // The browser made the URL (or it's in Swash's own folder), so it needs no revealing first
        pick(file, in: browser)
    }

    /// Makes an empty note beside the document at `neighbour`, registered to open for writing. The
    /// document browser moves it into place, as it does for Create Document: only it may write to
    /// that folder (iCloud Drive, another provider), it picks a free name, and it marks the note as
    /// used, which is what lists it in Recents (GOTCHAS #227). With no neighbour, or if the browser
    /// can't put a file there, the note goes in the app's Documents folder.
    static func createDocument(beside neighbour: URL?) async -> URL? {
        if let neighbour, let imported = await importNewDocument(beside: neighbour) {
            DocumentCreation.register(imported)
            return imported
        }
        return try? createDocument(text: "")
    }

    /// Replaced in tests: the browser runs in another process.
    static var importHandler: (_ file: URL, _ neighbour: URL) async -> URL? = { file, neighbour in
        guard let browser = documentBrowser() else { return nil }
        return await withCheckedContinuation { continuation in
            browser.importDocument(at: file, nextToDocumentAt: neighbour, mode: .move) { url, error in
                if let error { logger.error("New Document beside the open one failed: \(error.localizedDescription, privacy: .public)") }
                continuation.resume(returning: error == nil ? url : nil)
            }
        }
    }

    private static func importNewDocument(beside neighbour: URL) async -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("New-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Untitled.md")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: file)
        } catch {
            return nil
        }
        return await importHandler(file, neighbour)
    }

    /// Whether the share extension left notes that `importInbox()` will open.
    static var inboxHasNotes: Bool {
        guard let inbox = inboxFolder,
              let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else { return false }
        return files.contains { $0.pathExtension.lowercased() == "md" }
    }

    /// Moves notes the share extension saved into Documents; returns the newest, if any, registered
    /// with `DocumentCreation` so it opens for writing.
    @discardableResult
    static func importInbox() -> URL? {
        guard let inbox = inboxFolder, let folder = try? documentsFolder,
              let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        var newest: (url: URL, date: Date)?
        for file in files where file.pathExtension.lowercased() == "md" {
            let baseName = file.deletingPathExtension().lastPathComponent
            let destinationBase: String
            if baseName == "Shared Note" || baseName.hasPrefix("Shared Note ") {
                let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                destinationBase = MarkdownTitleSuggestion.suggest(from: text) ?? baseName
            } else {
                destinationBase = baseName
            }
            let destination = uniqueURL(in: folder, base: destinationBase)
            guard (try? FileManager.default.moveItem(at: file, to: destination)) != nil else { continue }
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if newest == nil || date > newest!.date { newest = (destination, date) }
        }
        // The newest note is the one that opens: for writing, like any note Swash creates
        if let newest { DocumentCreation.register(newest.url) }
        return newest?.url
    }

    /// Opens `url` in the document browser, retrying briefly while the app finishes launching.
    /// Any open document is saved before the new document is picked, so unsaved edits are never lost.
    static func open(_ url: URL, attempts: Int = 10) {
        hasRequestedOpen = true
        if let current = openDocuments().first, current.fileURL.standardizedFileURL == url.standardizedFileURL {
            return
        }

        guard let browser = documentBrowser() else {
            if attempts > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { open(url, attempts: attempts - 1) }
            }
            return
        }
        Task { @MainActor in
            await saveOpenDocuments()
            reveal(url, in: browser)
        }
    }

    /// Opens `url` in the document browser of `scene` (the last document, reopened at launch).
    /// Unlike `open(_:)` it doesn't count as a request that stops the last document reopening.
    static func open(_ url: URL, in scene: UIWindowScene, attempts: Int = 15) {
        guard openDocuments(in: scene).isEmpty, !hasRequestedOpen else { return }
        let isReady = scene.activationState == .foregroundActive
            && scene.windows.contains { window in
                guard let root = window.rootViewController else { return false }
                return root.viewIfLoaded?.window != nil
                    && root.transitionCoordinator == nil
                    && findBrowser(in: root) != nil
            }
        guard isReady,
              let browser = scene.windows.lazy.compactMap({ findBrowser(in: $0.rootViewController) }).first else {
            if attempts > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { open(url, in: scene, attempts: attempts - 1) }
            }
            return
        }
        reveal(url, in: browser)
    }

    /// Resets the launch open-request latch when no foreground scenes remain (e.g., after a scene
    /// disconnect), so reconnecting can reopen the last document instead of resetting to the browser.
    static func resetLaunchOpenRequest() {
        hasRequestedOpen = false
    }

    /// Finds all open `UIDocument`s in the given view controller hierarchy.
    static func findOpenDocuments(in controller: UIViewController?, into documents: inout [UIDocument]) {
        guard let controller = controller else { return }
        if let documentController = controller as? UIDocumentViewController,
           let document = documentController.document {
            if !documents.contains(where: { $0 === document }) {
                documents.append(document)
            }
        }
        for child in controller.children {
            findOpenDocuments(in: child, into: &documents)
        }
        if let presented = controller.presentedViewController, presented.presentingViewController === controller {
            findOpenDocuments(in: presented, into: &documents)
        }
    }

    /// Finds the open `UIDocument`s in one window scene.
    static func openDocuments(in scene: UIWindowScene) -> [UIDocument] {
        var documents: [UIDocument] = []
        for window in scene.windows {
            findOpenDocuments(in: window.rootViewController, into: &documents)
        }
        return documents
    }

    /// Finds all open `UIDocument`s across all connected window scenes.
    static func openDocuments() -> [UIDocument] {
        var documents: [UIDocument] = []
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                findOpenDocuments(in: window.rootViewController, into: &documents)
            }
        }
        return documents
    }

    /// Saves all open documents across all connected window scenes.
    @discardableResult
    static func saveOpenDocuments() async -> Bool {
        await save(openDocuments())
    }

    /// Saves those of `documents` that are open and have unsaved changes. Uses `autosave()` so
    /// `UIDocument` serializes on its file-access queue and follows the latest moved URL after a
    /// rename. Unchanged documents are left alone so Control Centre / app-switcher transitions do
    /// not rewrite unchanged files.
    @discardableResult
    static func save(_ documents: [UIDocument]) async -> Bool {
        var allSucceeded = true
        for document in documents where !document.documentState.contains(.closed) && document.hasUnsavedChanges {
            let success = await document.autosave()
            if !success {
                allSucceeded = false
                NotificationCenter.default.post(name: documentSaveDidFailNotification, object: document)
            }
        }
        return allSucceeded
    }

    /// Flushes any dirty open `UIDocument` at `sourceURL` before performing a coordinated move off
    /// the main thread so presenter callbacks (`relinquishPresentedItem`, `presentedItemDidMove`)
    /// never deadlock and in-progress edits are never replaced by a stale empty file.
    static func renameOpenDocument(from sourceURL: URL, to destinationURL: URL) async throws -> URL {
        let normalizedSource = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        if let doc = openDocumentsProvider().first(where: { candidate in
            guard !candidate.documentState.contains(.closed) else { return false }
            let fileMatch = candidate.fileURL.standardizedFileURL.resolvingSymlinksInPath() == normalizedSource
            let presentedMatch = candidate.presentedItemURL?.standardizedFileURL.resolvingSymlinksInPath() == normalizedSource
            return fileMatch || presentedMatch
        }), doc.hasUnsavedChanges {
            let saved = await save([doc])
            guard saved else {
                throw NSError(
                    domain: "SwashDocumentRename",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "The document couldn’t be saved before renaming."]
                )
            }
        }

        return try await Task.detached(priority: .userInitiated) {
            let isAccessing = sourceURL.startAccessingSecurityScopedResource()
            defer { if isAccessing { sourceURL.stopAccessingSecurityScopedResource() } }

            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinatorError: NSError?
            var moveError: Error?
            var movedTo: URL?
            coordinator.coordinate(
                writingItemAt: sourceURL,
                options: .forMoving,
                writingItemAt: destinationURL,
                options: .forReplacing,
                error: &coordinatorError
            ) { newSourceURL, newDestinationURL in
                do {
                    coordinator.item(at: newSourceURL, willMoveTo: newDestinationURL)
                    try FileManager.default.moveItem(at: newSourceURL, to: newDestinationURL)
                    coordinator.item(at: newSourceURL, didMoveTo: newDestinationURL)
                    movedTo = newDestinationURL
                } catch {
                    moveError = error
                }
            }
            if let movedTo {
                return movedTo
            }
            throw moveError ?? coordinatorError ?? NSError(
                domain: NSCocoaErrorDomain,
                code: NSFileWriteUnknownError,
                userInfo: nil
            )
        }.value
    }

    /// Returns open, non-closed documents that currently have unsaved changes.
    private static func unsavedOpenDocuments() -> [UIDocument] {
        openDocumentsProvider().filter { !$0.documentState.contains(.closed) && $0.hasUnsavedChanges }
    }

    /// Cancels any pending debounced `.inactive` save when the scene becomes active again.
    /// An already-running coordinated write is allowed to finish cleanly.
    static func cancelPendingBackgroundSave() {
        pendingBackgroundSaveTask?.cancel()
        pendingBackgroundSaveTask = nil
    }

    /// Saves all open documents on scene backgrounding or deactivation, requesting background execution time.
    ///
    /// Pass `immediately: false` (default) for transient `.inactive` transitions so brief system overlays
    /// (Control Center, Notification Center) are debounced, and `immediately: true` on `.background`
    /// to flush right away before iOS suspends the process.
    static func saveOpenDocumentsOnBackground(immediately: Bool = false) {
        cancelPendingBackgroundSave()
        guard !immediately else {
            performBackgroundSave()
            return
        }

        pendingBackgroundSaveTask = Task { @MainActor in
            try? await Task.sleep(for: backgroundSaveDebounceInterval)
            guard !Task.isCancelled else { return }
            pendingBackgroundSaveTask = nil
            performBackgroundSave()
        }
    }

    private static func performBackgroundSave() {
        if activeBackgroundSaveTask != nil {
            needsFollowUpBackgroundSave = true
            return
        }

        let initialUnsaved = unsavedOpenDocuments()
        guard !initialUnsaved.isEmpty else { return }

        needsFollowUpBackgroundSave = false
        activeBackgroundTaskID = beginBackgroundTaskHandler("SwashSaveOpenDocuments") {
            endActiveBackgroundTaskIfNeeded()
        }

        activeBackgroundSaveTask = Task { @MainActor in
            var pendingDocs = initialUnsaved
            while !pendingDocs.isEmpty {
                needsFollowUpBackgroundSave = false
                await saveDocumentsHandler(pendingDocs)
                guard needsFollowUpBackgroundSave else { break }
                pendingDocs = unsavedOpenDocuments()
            }
            activeBackgroundSaveTask = nil
            needsFollowUpBackgroundSave = false
            endActiveBackgroundTaskIfNeeded()
        }
    }

    private static func endActiveBackgroundTaskIfNeeded() {
        guard activeBackgroundTaskID != .invalid else { return }
        let taskID = activeBackgroundTaskID
        activeBackgroundTaskID = .invalid
        endBackgroundTaskHandler(taskID)
    }

    /// Hands `url` to the browser as if the user had picked it. Files outside the app's own folder
    /// are revealed first, which gives the browser a URL it can open. Security-scoped access stays
    /// active through `revealDocument` / `didPickDocumentsAt` for iCloud Drive and external files.
    private static func reveal(_ url: URL, in browser: UIDocumentBrowserViewController) {
        let accessing = url.startAccessingSecurityScopedResource()
        let local = (try? documentsFolder).map { url.standardizedFileURL.path.hasPrefix($0.standardizedFileURL.path) } ?? false
        if local {
            if accessing { url.stopAccessingSecurityScopedResource() }
            pick(url, in: browser)
            return
        }
        browser.revealDocument(at: url, importIfNeeded: false) { revealed, error in
            DispatchQueue.main.async {
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                guard let revealed = revealed, error == nil else { return }
                browser.delegate?.documentBrowser?(browser, didPickDocumentsAt: [revealed])
            }
        }
    }

    private static func pick(_ url: URL, in browser: UIDocumentBrowserViewController) {
        let accessing = url.startAccessingSecurityScopedResource()
        browser.delegate?.documentBrowser?(browser, didPickDocumentsAt: [url])
        if accessing {
            DispatchQueue.main.async { url.stopAccessingSecurityScopedResource() }
        }
    }

    /// The document browser of the foreground scene. DocumentGroup hosts its documents in a
    /// UIDocumentViewController whose launch options hold the browser, on screen or not.
    private static func documentBrowser() -> UIDocumentBrowserViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let ordered = scenes.filter { $0.activationState == .foregroundActive } + scenes.filter { $0.activationState != .foregroundActive }
        for scene in ordered {
            for window in scene.windows {
                if let browser = findBrowser(in: window.rootViewController) { return browser }
            }
        }
        return nil
    }

    private static func findBrowser(in controller: UIViewController?) -> UIDocumentBrowserViewController? {
        guard let controller = controller else { return nil }
        if let documentController = controller as? UIDocumentViewController { return documentController.launchOptions.browserViewController }
        if let browser = controller as? UIDocumentBrowserViewController { return browser }
        for child in controller.children {
            if let browser = findBrowser(in: child) { return browser }
        }
        // DocumentGroup's launch screen presents the browser as a card
        if let presented = controller.presentedViewController, presented.presentingViewController === controller {
            return findBrowser(in: presented)
        }
        return nil
    }

    private static func uniqueURL(in folder: URL, base: String) -> URL {
        var candidate = folder.appendingPathComponent(base).appendingPathExtension("md")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(counter)").appendingPathExtension("md")
            counter += 1
        }
        return candidate
    }
}
#endif
