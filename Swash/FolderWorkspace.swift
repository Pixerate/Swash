//
//  FolderWorkspace.swift
//  Swash
//
//  A folder of Markdown files opened together. It lists the folder's Markdown files (subfolders
//  included), loads the selected one into a `SwashDocument`, saves edits back to disk shortly after
//  they are made, searches the files and follows links between them. The pure logic lives in
//  `FolderIndex.swift`.
//
//  All file access relies on the folder's security-scoped bookmark, started by
//  `FolderAccessManager` when the window opens: everything here stays inside `folderURL`.
//

#if os(macOS)
import Foundation
import AppKit
import Combine
import MacAppKitExtras
#if canImport(CoreServices)
import CoreServices
#endif

struct FileConflict: Identifiable, Equatable {
    let id: UUID
    let file: URL
    let diskText: String
    let localText: String

    init(id: UUID = UUID(), file: URL, diskText: String, localText: String) {
        self.id = id
        self.file = file
        self.diskText = diskText
        self.localText = localText
    }
}

enum ConflictResolution {
    case mine
    case theirs
    case copy
}

final class FolderWorkspace: ObservableObject {
    static var markdownExtensions: Set<String> { FolderScanner.markdownExtensions }

    let folderURL: URL

    /// The folder's subfolders and Markdown files, folders first.
    @Published private(set) var tree: [FolderNode] = []
    /// Every Markdown file in `tree`.
    @Published private(set) var files: [URL] = []
    /// The folder is too large or deep to list completely.
    @Published private(set) var isTruncated = false
    /// The first scan hasn't finished.
    @Published private(set) var isLoading = true
    @Published private(set) var selectedFile: URL?
    @Published var document = SwashDocument() {
        didSet {
            if document.text != savedText { scheduleSave() }
        }
    }
    /// A selection to show once the selected file is in the editor (a search result).
    @Published private(set) var revealRequest: TextRevealRequest?
    /// The last read or write that failed, for the window to show.
    @Published var errorMessage: String?
    /// Actionable save failure state for banner and alert recovery.
    @Published var saveFailure: SaveFailure?
    /// True when the actionable save-failure alert should be presented.
    @Published var shouldPresentSaveFailureAlert = false
    /// Active file conflict when the file on disk changed while unsaved edits exist in memory.
    @Published private(set) var activeConflict: FileConflict?
    /// Set when an open file with unsaved edits was deleted externally and recreated on disk.
    @Published private(set) var recreatedFile: URL?

    /// Full-text search results for `searchQuery`.
    @Published private(set) var searchResults: [FolderSearchMatch] = []
    @Published private(set) var isSearching = false
    private(set) var searchQuery = ""

    /// The selected file's text as it is on disk.
    private var savedText = ""
    /// The modification date of the selected file when `savedText` was read or saved.
    private var savedModificationDate: Date?
    /// The disk text of a conflict the person cancelled: autosave doesn't ask again about it
    /// until the file changes again or they save, switch or rename explicitly.
    private var dismissedConflictDiskText: String?
    /// System file resource identifier for the selected file, to track external renames and moves.
    private var selectedResourceIdentifier: AnyHashable?
    private let accessManager: FolderAccessManager
    weak var hostWindow: NSWindow?

    private var pendingSave: DispatchWorkItem?
    private var eventStream: FSEventStreamRef?
    private var scanTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var pendingReload: DispatchWorkItem?
    private var isPromptingForAccess = false
    private var isRecoveringSave = false
    private var dismissedAccessPrompt = false
    private var pendingSelectionAfterGrant: (url: URL, range: NSRange?)?
    private var accessObserver: NSObjectProtocol?

    init(folderURL: URL, accessManager: FolderAccessManager = .shared) {
        self.folderURL = folderURL.standardizedFileURL
        self.accessManager = accessManager
        accessObserver = NotificationCenter.default.addObserver(
            forName: FolderAccessManager.accessGrantedNotification,
            object: accessManager,
            queue: .main
        ) { [weak self] notification in
            let grantedURL = notification.userInfo?[FolderAccessManager.grantedURLKey] as? URL
            MainActor.assumeIsolated {
                self?.handleExternalAccessGrant(grantedURL)
            }
        }
    }

    deinit {
        if let accessObserver {
            NotificationCenter.default.removeObserver(accessObserver)
        }
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    var hasUnsavedChanges: Bool {
        selectedFile != nil && document.text != savedText
    }

    /// `url`'s path below the folder, for subtitles and search results.
    func relativePath(of url: URL) -> String {
        FolderScanner.relativePath(of: url, in: folderURL)
    }

    /// Lists the folder, opens its first Markdown file and starts watching for changes.
    @MainActor
    func open() {
        reloadFiles { [weak self] in
            guard let self, self.selectedFile == nil else { return }
            // A file at the top of the folder rather than the first one in a subfolder
            let topLevel = self.tree.first { !$0.isFolder }?.url
            if let first = topLevel ?? self.files.first { self.select(first) }
        }
        startWatching()
    }

    /// Saves any pending edit and stops watching the folder.
    @MainActor
    func close() {
        saveBeforeClosing()
        scanTask?.cancel()
        searchTask?.cancel()
        stopWatching()
    }

    /// Opens `url` in the editor, optionally selecting `range` (raw-Markdown offsets) once it is shown.
    /// Returns true if the file was selected, or false if saving the current file or reading the new file failed.
    @MainActor
    @discardableResult
    func select(_ url: URL, revealing range: NSRange? = nil) -> Bool {
        let url = url.standardizedFileURL
        if url == selectedFile {
            if let range { revealRequest = TextRevealRequest(fileURL: url, range: range) }
            return true
        }
        pendingSelectionAfterGrant = nil
        if !save() {
            if isPromptingForAccess {
                pendingSelectionAfterGrant = (url, range)
            }
            return false
        }
        do {
            let text = try Self.read(url)
            savedText = text
            savedModificationDate = Self.modificationDate(for: url)
            revealRequest = range.map { TextRevealRequest(fileURL: url, range: $0) }
            selectedFile = url
            selectedResourceIdentifier = Self.resourceIdentifier(for: url)
            recreatedFile = nil
            document = SwashDocument(text: text)
            return true
        } catch {
            errorMessage = "“\(url.lastPathComponent)” couldn’t be opened. \(error.localizedDescription)"
            return false
        }
    }

    // MARK: File operations

    /// Creates an empty Markdown file in `folder` (the workspace folder by default) and selects it,
    /// registered with `DocumentCreation` so it opens for writing.
    @MainActor
    @discardableResult
    func createFile(in folder: URL? = nil) -> URL? {
        let folder = folder ?? folderURL
        guard FolderScanner.contains(folderURL, folder) else { return nil }
        var url = folder.appendingPathComponent("Untitled.md")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("Untitled \(counter).md")
            counter += 1
        }
        do {
            try Data().write(to: url, options: .withoutOverwriting)
        } catch {
            errorMessage = "A new file couldn’t be created. \(error.localizedDescription)"
            return nil
        }
        // Opens for writing with the editor focused (READING_AND_WRITING_PLAN.md section 1.3)
        DocumentCreation.register(url)
        select(url)
        reloadFiles()
        return url
    }

    /// Renames a file or folder in place. Returns the new URL, or nil (with `errorMessage` set).
    @MainActor
    @discardableResult
    func rename(_ url: URL, to name: String) -> URL? {
        let url = url.standardizedFileURL
        guard FolderScanner.contains(folderURL, url), url != folderURL else { return nil }
        if let problem = FolderScanner.renameProblem(name) {
            errorMessage = problem
            return nil
        }
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let newName = FolderScanner.renamedFileName(for: url, to: name, isFolder: isFolder)
        let destination = url.deletingLastPathComponent().appendingPathComponent(newName).standardizedFileURL
        guard destination != url else { return url }
        // A case-only rename ("notes" → "Notes") is the same item on a case-insensitive volume
        let caseOnly = destination.path.lowercased() == url.path.lowercased()
        if !caseOnly, FileManager.default.fileExists(atPath: destination.path) {
            errorMessage = "“\(newName)” already exists."
            return nil
        }
        guard save() else { return nil }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            errorMessage = "“\(url.lastPathComponent)” couldn’t be renamed. \(error.localizedDescription)"
            return nil
        }
        // Writing partner modes chosen in the file, or in files in the folder, go with them (GOTCHAS #206)
        if isFolder {
            WritingPartnerDocumentModes.moveFolder(from: url, to: destination)
        } else {
            WritingPartnerDocumentModes.move(from: url, to: destination)
        }
        if let selected = selectedFile, let moved = FolderScanner.relocate(selected, from: url, to: destination) {
            selectedFile = moved
            selectedResourceIdentifier = Self.resourceIdentifier(for: moved)
            recreatedFile = nil
        }
        reloadFiles()
        return destination
    }

    /// Moves a file or folder to the Trash (never deletes it). The caller confirms first.
    @MainActor
    func moveToTrash(_ url: URL) {
        let url = url.standardizedFileURL
        guard FolderScanner.contains(folderURL, url), url != folderURL else { return }
        let containsSelection = selectedFile.map { FolderScanner.relocate($0, from: url, to: url) != nil } ?? false
        // Unsaved edits go to the Trash with the file
        save()
        guard activeConflict == nil else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            errorMessage = "“\(url.lastPathComponent)” couldn’t be moved to the Trash. \(error.localizedDescription)"
            return
        }
        if containsSelection { clearSelection() }
        reloadFiles { [weak self] in
            guard let self, self.selectedFile == nil, let first = self.files.first else { return }
            self.select(first)
        }
    }

    // MARK: Saving

    /// Writes the selected file if its text has changed. Returns true if saving succeeded or wasn't needed;
    /// false if writing failed or another app changed the file (then `activeConflict` asks what to keep).
    /// `prompting: false` (autosave) doesn't ask again about a conflict the person cancelled.
    @MainActor
    @discardableResult
    func save(prompting: Bool = true) -> Bool {
        performSave(prompting: prompting, allowRecovery: true, allowPrompt: true)
    }

    @MainActor
    @discardableResult
    private func performSave(prompting: Bool, allowRecovery: Bool, allowPrompt: Bool) -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        guard !isPromptingForAccess else { return false }
        guard let url = selectedFile, document.text != savedText else { return true }
        // Unresolved: neither overwrite the other app's change nor drop these edits
        guard activeConflict == nil else { return false }

        let currentModDate = Self.modificationDate(for: url)
        if currentModDate != savedModificationDate {
            if let diskText = try? Self.read(url), diskText != savedText {
                if !prompting, diskText == dismissedConflictDiskText { return false }
                activeConflict = FileConflict(file: url, diskText: diskText, localText: document.text)
                return false
            }
        }

        let text = document.text
        let existedOnDisk = FileManager.default.fileExists(atPath: url.path)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            savedText = text
            savedModificationDate = Self.modificationDate(for: url)
            dismissedConflictDiskText = nil
            dismissedAccessPrompt = false
            selectedResourceIdentifier = Self.resourceIdentifier(for: url)
            saveFailure = nil
            shouldPresentSaveFailureAlert = false
            if !existedOnDisk {
                recreatedFile = url
            }
            return true
        } catch {
            if allowRecovery && Self.isBookmarkPermissionError(error, for: url) {
                if attemptSilentBookmarkRenewal(),
                   performSave(prompting: prompting, allowRecovery: false, allowPrompt: false) {
                    return true
                }

                if allowPrompt && (prompting || !dismissedAccessPrompt) && canPromptForAccess {
                    promptForAccessAndRetry(for: url, originalError: error) { [weak self] in
                        guard let self else { return }
                        let saved = self.performSave(prompting: prompting, allowRecovery: false, allowPrompt: false)
                        if saved, let pending = self.pendingSelectionAfterGrant {
                            self.pendingSelectionAfterGrant = nil
                            self.select(pending.url, revealing: pending.range)
                        } else {
                            self.pendingSelectionAfterGrant = nil
                        }
                    }
                    return false
                }

                if !prompting && dismissedAccessPrompt {
                    recordSaveFailure(error, for: url, prompting: false)
                    return false
                }
            }

            recordSaveFailure(error, for: url, prompting: prompting)
            return false
        }
    }

    private func recordSaveFailure(_ error: Error, for url: URL, prompting: Bool) {
        let isFirstFailure = saveFailure == nil
        saveFailure = SaveFailure.from(error: error, fileURL: url, title: url.lastPathComponent)
        if prompting || isFirstFailure {
            shouldPresentSaveFailureAlert = true
        }
    }

    /// Writes the current edits to `url`. If `url` is inside `folderURL`, selects it in place;
    /// otherwise opens the rescued copy and reconciles `savedText` to unblock navigation.
    @MainActor
    func rescueCurrentDocument(to url: URL, openExternalCopy: Bool = true) throws {
        let standardizedTarget = url.standardizedFileURL
        let text = document.text
        try text.write(to: standardizedTarget, atomically: true, encoding: .utf8)
        saveFailure = nil
        shouldPresentSaveFailureAlert = false

        let folderPath = folderURL.standardizedFileURL.path
        let targetPath = standardizedTarget.path
        let folderPrefix = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
        if targetPath == folderPath || targetPath.hasPrefix(folderPrefix) {
            savedText = text
            savedModificationDate = Self.modificationDate(for: standardizedTarget)
            selectedFile = standardizedTarget
            selectedResourceIdentifier = Self.resourceIdentifier(for: standardizedTarget)
            dismissedConflictDiskText = nil
            reloadFiles()
        } else {
            savedText = text
            dismissedConflictDiskText = nil
            if openExternalCopy {
                DocumentOpener.shared.open([standardizedTarget])
            }
        }
    }

    private var canPromptForAccess: Bool {
        hostWindow != nil || accessManager.configuration.customFolderPicker != nil
    }

    @MainActor
    private func attemptSilentBookmarkRenewal() -> Bool {
        isRecoveringSave = true
        let renewed = accessManager.renewAccess(for: folderURL)
        isRecoveringSave = false
        guard renewed else { return false }
        stopWatching()
        startWatching()
        reloadFiles()
        return true
    }

    @MainActor
    private func promptForAccessAndRetry(
        for url: URL,
        originalError: Error,
        retry: @escaping @MainActor () -> Void
    ) {
        isPromptingForAccess = true
        accessManager.promptForAccess(to: folderURL, window: hostWindow) { [weak self] granted in
            guard let self else { return }
            self.isPromptingForAccess = false
            if granted {
                self.dismissedAccessPrompt = false
                self.stopWatching()
                self.startWatching()
                self.reloadFiles()
                retry()
            } else {
                self.dismissedAccessPrompt = true
                self.pendingSelectionAfterGrant = nil
                self.recordSaveFailure(originalError, for: url, prompting: true)
            }
        }
    }

    /// Writes a 1-click local emergency rescue copy in the temporary recovery folder.
    @MainActor
    @discardableResult
    func rescueToEmergencyFile(revealInFinder: Bool = true) throws -> URL {
        let title = selectedFile?.lastPathComponent ?? "Untitled"
        let ext = selectedFile?.pathExtension ?? "md"
        let url = try DocumentSaveRecovery.writeEmergencyCopy(
            text: document.text,
            title: title,
            pathExtension: ext,
            revealInFinder: revealInFinder
        )
        saveFailure = nil
        shouldPresentSaveFailureAlert = false
        savedText = document.text
        dismissedConflictDiskText = nil
        return url
    }

    func dismissRecreatedFileBanner() {
        recreatedFile = nil
    }

    @MainActor
    private func handleExternalAccessGrant(_ grantedURL: URL?) {
        guard !isRecoveringSave, !isPromptingForAccess else { return }
        if let grantedURL, !FolderScanner.contains(grantedURL.standardizedFileURL, folderURL) {
            return
        }
        dismissedAccessPrompt = false
        stopWatching()
        startWatching()
        reloadFiles()
        if hasUnsavedChanges {
            scheduleSave()
        }
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                _ = self?.save(prompting: false)
            }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func clearSelection() {
        pendingSave?.cancel()
        pendingSave = nil
        selectedFile = nil
        selectedResourceIdentifier = nil
        savedText = ""
        savedModificationDate = nil
        saveFailure = nil
        shouldPresentSaveFailureAlert = false
        dismissedConflictDiskText = nil
        activeConflict = nil
        recreatedFile = nil
        revealRequest = nil
        document = SwashDocument()
    }

    // MARK: Listing

    /// Rescans the folder off the main thread, then calls `completion` with the new listing in place.
    func reloadFiles(completion: (@MainActor () -> Void)? = nil) {
        scanTask?.cancel()
        let root = folderURL
        scanTask = Task { @MainActor [weak self] in
            let scan = await Task.detached(priority: .userInitiated) {
                FolderScanner.scan(root, isCancelled: { Task.isCancelled })
            }.value
            guard !Task.isCancelled, let self else { return }
            self.apply(scan)
            completion?()
        }
    }

    @MainActor
    private func apply(_ scan: FolderScan) {
        if scan.nodes != tree { tree = scan.nodes }
        if scan.files != files { files = scan.files }
        if scan.isTruncated != isTruncated { isTruncated = scan.isTruncated }
        if isLoading { isLoading = false }

        guard let selected = selectedFile else { return }

        if FileManager.default.fileExists(atPath: selected.path) {
            selectedResourceIdentifier = Self.resourceIdentifier(for: selected)
            if !hasUnsavedChanges, let text = try? Self.read(selected), text != savedText {
                // Changed by another app, with no edits here to lose
                savedText = text
                savedModificationDate = Self.modificationDate(for: selected)
                document = SwashDocument(text: text)
            }
            return
        }

        // Gone from its path: find it by its file identifier in case it was renamed or moved
        // within the folder (only looked up now, as it reads every file's resource values)
        let renamed: URL? = selectedResourceIdentifier.flatMap { currentID in
            scan.files.first { Self.resourceIdentifier(for: $0) == currentID }
        }
        if let renamed {
            selectedFile = renamed
            selectedResourceIdentifier = Self.resourceIdentifier(for: renamed)
            if recreatedFile == selected {
                recreatedFile = renamed
            }
            if !hasUnsavedChanges {
                if let text = try? Self.read(renamed), text != savedText {
                    savedText = text
                    document = SwashDocument(text: text)
                }
                savedModificationDate = Self.modificationDate(for: renamed)
            } else {
                scheduleSave()
            }
        } else if hasUnsavedChanges {
            // Deleted elsewhere with edits here: write them back to its path rather than lose them.
            // A failed save (its folder is gone too) keeps the edits and shows the error once;
            // the next folder event doesn't loop on it, and FSEvents reports a successful write.
            save()
        } else {
            clearSelection()
            if let first = files.first { select(first) }
        }
    }

    /// Reloads when anything in the folder or its subfolders is added, removed, renamed or saved.
    private func startWatching() {
        guard eventStream == nil else { return }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let workspace = Unmanaged<FolderWorkspace>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { workspace.scheduleReload() }
        }
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context, [folderURL.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        eventStream = stream
    }

    private func stopWatching() {
        guard let stream = eventStream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        eventStream = nil
    }

    /// Coalesces bursts of file-system events (an app saving several files) into one rescan.
    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reloadFiles()
            // Results may point at text that has changed
            if let self, !self.searchQuery.isEmpty { self.search(self.searchQuery, debounce: false) }
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    // MARK: Search

    /// Searches every Markdown file's text for `query`, off the main thread, after a short pause
    /// in typing. The open file is searched as edited, not as saved.
    func search(_ query: String, debounce: Bool = true) {
        searchTask?.cancel()
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchQuery = query
        guard !query.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        let files = self.files
        var texts: [URL: String] = [:]
        if let selected = selectedFile { texts[selected] = document.text }
        searchTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
            }
            let results = await Task.detached(priority: .userInitiated) {
                FolderSearch.search(query, in: files, texts: texts, isCancelled: { Task.isCancelled })
            }.value
            guard !Task.isCancelled, let self else { return }
            self.searchResults = results
            self.isSearching = false
        }
    }

    // MARK: Links

    /// Opens the note a clicked link points to, if it is a Markdown file in this folder: a relative
    /// link or a `[[wiki link]]`. Returns false for anything else, which opens as usual.
    @MainActor
    func openLink(_ url: URL) -> Bool {
        guard let current = selectedFile else { return false }
        let target: URL?
        if url.scheme == wikiLinkScheme {
            let name = (url.absoluteString.dropFirst(wikiLinkScheme.count + 1)).removingPercentEncoding ?? ""
            target = NoteLinkResolver.resolveWiki(name, from: current, root: folderURL, files: files)
            if target == nil {
                errorMessage = "There’s no note named “\(name)” in “\(folderURL.lastPathComponent)”."
                return true
            }
        } else {
            // Relative links have no scheme; their text is the destination as written
            let destination = url.scheme == nil ? url.relativeString : url.absoluteString
            target = NoteLinkResolver.resolve(destination, from: current, root: folderURL)
        }
        guard let target else { return false }
        select(target)
        return true
    }

    private static func resourceIdentifier(for url: URL) -> AnyHashable? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? AnyHashable
    }

    private static func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return text
    }

    private static func modificationDate(for url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    // MARK: Conflict resolution

    @MainActor
    func resolveConflict(keeping resolution: ConflictResolution) {
        guard let conflict = activeConflict else { return }
        switch resolution {
        case .mine:
            writeConflictMine(conflict, allowRecovery: true, allowPrompt: true)
        case .theirs:
            savedText = conflict.diskText
            savedModificationDate = Self.modificationDate(for: conflict.file)
            document = SwashDocument(text: conflict.diskText)
            activeConflict = nil
            saveFailure = nil
            shouldPresentSaveFailureAlert = false
        case .copy:
            writeConflictCopy(conflict, allowRecovery: true, allowPrompt: true)
        }
    }

    @MainActor
    private func writeConflictMine(_ conflict: FileConflict, allowRecovery: Bool, allowPrompt: Bool) {
        let text = document.text
        do {
            try text.write(to: conflict.file, atomically: true, encoding: .utf8)
            savedText = text
            savedModificationDate = Self.modificationDate(for: conflict.file)
            dismissedAccessPrompt = false
            activeConflict = nil
            saveFailure = nil
            shouldPresentSaveFailureAlert = false
        } catch {
            if allowRecovery && Self.isBookmarkPermissionError(error, for: conflict.file) {
                if attemptSilentBookmarkRenewal() {
                    writeConflictMine(conflict, allowRecovery: false, allowPrompt: false)
                    return
                }
                if allowPrompt && canPromptForAccess {
                    promptForAccessAndRetry(for: conflict.file, originalError: error) { [weak self] in
                        self?.writeConflictMine(conflict, allowRecovery: false, allowPrompt: false)
                    }
                    return
                }
            }
            recordSaveFailure(error, for: conflict.file, prompting: true)
        }
    }

    @MainActor
    private func writeConflictCopy(_ conflict: FileConflict, allowRecovery: Bool, allowPrompt: Bool) {
        let copyURL = conflictCopyURL(for: conflict.file)
        let text = document.text
        do {
            try text.write(to: copyURL, atomically: true, encoding: .utf8)
            savedText = conflict.diskText
            savedModificationDate = Self.modificationDate(for: conflict.file)
            dismissedAccessPrompt = false
            document = SwashDocument(text: conflict.diskText)
            activeConflict = nil
            saveFailure = nil
            shouldPresentSaveFailureAlert = false
            select(copyURL)
            reloadFiles()
        } catch {
            if allowRecovery && Self.isBookmarkPermissionError(error, for: copyURL) {
                if attemptSilentBookmarkRenewal() {
                    writeConflictCopy(conflict, allowRecovery: false, allowPrompt: false)
                    return
                }
                if allowPrompt && canPromptForAccess {
                    promptForAccessAndRetry(for: copyURL, originalError: error) { [weak self] in
                        self?.writeConflictCopy(conflict, allowRecovery: false, allowPrompt: false)
                    }
                    return
                }
            }
            recordSaveFailure(error, for: copyURL, prompting: true)
        }
    }

    /// Cancel: the edits stay unsaved here and the file on disk keeps the other app's change.
    func dismissConflict() {
        dismissedConflictDiskText = activeConflict?.diskText
        activeConflict = nil
    }

    /// Saves when the window closes or the app quits, when there's no chance to ask: if another
    /// app changed the file, the edits go to a "(Conflict)" copy beside it instead of being lost.
    /// If saving or writing the conflict copy fails, writes an emergency rescue copy to temp storage.
    @MainActor
    func saveBeforeClosing(revealEmergencyInFinder: Bool = true) {
        if performSave(prompting: false, allowRecovery: true, allowPrompt: false) { return }
        guard let url = selectedFile, document.text != savedText else { return }
        if let diskText = activeConflict?.diskText ?? (try? Self.read(url)), diskText != savedText {
            let copyURL = conflictCopyURL(for: url)
            do {
                try document.text.write(to: copyURL, atomically: true, encoding: .utf8)
                savedText = document.text
                activeConflict = nil
                return
            } catch {
                if Self.isBookmarkPermissionError(error, for: copyURL), attemptSilentBookmarkRenewal(),
                   (try? document.text.write(to: copyURL, atomically: true, encoding: .utf8)) != nil {
                    savedText = document.text
                    activeConflict = nil
                    return
                }
                // Fall through to an emergency rescue copy below
            }
        }
        _ = try? rescueToEmergencyFile(revealInFinder: revealEmergencyInFinder)
    }

    /// Returns `true` when `error` is a sandbox/permission failure (Cocoa `513`/`257` or POSIX `EPERM`/`EACCES`)
    /// rather than a Finder-locked (`UF_IMMUTABLE`) file.
    static func isBookmarkPermissionError(_ error: Error, for targetURL: URL) -> Bool {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: targetURL.path),
           (attrs[.immutable] as? Bool) == true {
            return false
        }
        var queue: [NSError] = [error as NSError]
        var visited = Set<ObjectIdentifier>()
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let id = ObjectIdentifier(current)
            guard visited.insert(id).inserted else { continue }
            if current.domain == NSCocoaErrorDomain,
               current.code == CocoaError.fileWriteNoPermission.rawValue
                || current.code == CocoaError.fileReadNoPermission.rawValue {
                return true
            }
            if current.domain == NSPOSIXErrorDomain,
               current.code == Int(POSIXError.EPERM.rawValue)
                || current.code == Int(POSIXError.EACCES.rawValue) {
                return true
            }
            if let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError {
                queue.append(underlying)
            }
            for underlying in current.underlyingErrors {
                queue.append(underlying as NSError)
            }
        }
        return false
    }

    func conflictCopyURL(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let baseName = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var counter = 1
        while true {
            let name = counter == 1 ? "\(baseName) (Conflict)" : "\(baseName) (Conflict \(counter))"
            let candidate = ext.isEmpty
                ? folder.appendingPathComponent(name)
                : folder.appendingPathComponent(name).appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate.standardizedFileURL
            }
            counter += 1
        }
    }
}
#endif
