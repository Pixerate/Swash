//
//  DocumentOpening.swift
//  Swash
//
//  Opening, reopening and importing documents: open requests from Finder and URLs are coalesced
//  and checked first so failures get a specific explanation; folders open in a folder window;
//  closed documents can be reopened; Word, RTF and HTML files are imported as new Markdown
//  documents.
//

#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Combine
import OSLog
import PixerateMarkdown

// MARK: - Opening

enum DocumentOpenFailure: Equatable {
    case missing, folder, unreadable, tooLarge(Int64), notText

    var explanation: String {
        switch self {
        case .missing: return "The file no longer exists."
        case .folder: return "It is a folder, not a document."
        case .unreadable: return "Swash doesn't have permission to read it."
        case .tooLarge(let bytes):
            return "It is too large to edit (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))."
        case .notText: return "It isn't a text file."
        }
    }
}

@MainActor
final class DocumentOpener {
    static let shared = DocumentOpener()

    /// Opening more documents than this at once asks first.
    static let confirmationThreshold = 10
    nonisolated static let maximumFileSize: Int64 = 50 * 1024 * 1024

    private var pending: [URL] = []
    private var flushScheduled = false

    /// Opens a folder in a folder window. Set by `OpenFolderCommands`, which has SwiftUI's
    /// `openWindow` action; nil until the menus are built (and in harnesses without folder windows).
    var folderHandler: ((URL) -> Void)?

    /// A plain folder, not a package such as an app or a bundle, which Finder shows as a file.
    nonisolated static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        return !NSWorkspace.shared.isFilePackage(atPath: url.path)
    }

    /// Opens `url` in a folder window. False when folder windows aren't available.
    @discardableResult
    func openFolder(_ url: URL) -> Bool {
        guard let folderHandler else { return false }
        let folder = url.standardizedFileURL
        folderHandler(folder)
        // File › Open Recent lists it (GOTCHAS #194)
        RecentItems.shared.noteFolder(folder)
        return true
    }

    /// File › Open… (⌘O): one panel for Markdown files and folders, as in Xcode and BBEdit. A folder
    /// opens in a folder window, a file as a document. `AppDelegate.openDocument(_:)` answers the
    /// menu item ahead of SwiftUI's document controller, which can't be subclassed (GOTCHAS #175).
    ///
    /// Called directly by the menu items rather than sent up the responder chain, which could find
    /// no taker and do nothing (GOTCHAS #218). A panel that is already up, this one or the one
    /// AppKit shows at launch, is brought to the front instead of opening a second.
    func runOpenPanel(contentTypes: [UTType]? = nil) {
        let contentTypes = contentTypes ?? documentContentTypes
        NSApp.activate()
        if bringOpenPanelForward() { return }
        let panel = NSOpenPanel()
        openPanel = panel
        panel.allowedContentTypes = contentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = folderHandler != nil
        panel.begin { [weak self] response in
            guard let self else { return }
            if self.openPanel === panel { self.openPanel = nil }
            guard response == .OK else { return }
            // The panel's selection carries sandbox access to each item; open them straight away
            for url in panel.urls {
                if Self.isFolder(url), self.openFolder(url) { continue }
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    guard let error else { return }
                    let nsError = error as NSError
                    if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError { return }
                    NSApp.presentError(error)
                }
            }
        }
    }

    /// The document types File › Open… takes, besides folders. `SwashApp` sets them to
    /// `SwashDocument.readableContentTypes` at launch; this file doesn't name `SwashDocument`
    /// because the new-document seed tests compile it without it.
    var documentContentTypes: [UTType] = [.plainText]

    /// The panel `runOpenPanel` last began, until it closes.
    private var openPanel: NSOpenPanel?

    /// An Open panel already on screen, other than `other`: ours, or the document controller's
    /// launch panel.
    private func visibleOpenPanel(other: NSOpenPanel? = nil) -> NSOpenPanel? {
        if let openPanel, openPanel !== other, openPanel.isVisible { return openPanel }
        return NSApp.windows.lazy.compactMap { $0 as? NSOpenPanel }.first { $0 !== other && $0.isVisible }
    }

    /// Brings an Open panel already on screen (other than `other`) to the front. False when there
    /// is none.
    func bringOpenPanelForward(other: NSOpenPanel? = nil) -> Bool {
        guard let existing = visibleOpenPanel(other: other) else { return false }
        NSApp.activate()
        existing.makeKeyAndOrderFront(nil)
        return true
    }

    /// Queues `urls` for opening. Requests arriving within a moment of each other (a Finder
    /// multi-selection is delivered as several events) are handled together.
    func open(_ urls: [URL]) {
        for url in urls where !pending.contains(url) { pending.append(url) }
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.flush() }
    }

    private func flush() {
        flushScheduled = false
        let urls = pending
        pending = []
        guard !urls.isEmpty else { return }

        if urls.count > Self.confirmationThreshold {
            let alert = NSAlert()
            alert.messageText = "Open \(urls.count) documents?"
            alert.informativeText = "Each document opens in its own window."
            alert.addButton(withTitle: "Open All")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        var failures: [(URL, DocumentOpenFailure)] = []
        for url in urls {
            // A folder dropped on the Dock icon or opened from Finder opens a folder window
            if Self.isFolder(url), openFolder(url) { continue }
            if let failure = Self.check(url) {
                failures.append((url, failure))
                continue
            }
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                guard let error = error else { return }
                let nsError = error as NSError
                if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError { return }
                NSApp.presentError(error)
            }
        }
        if !failures.isEmpty { Self.report(failures) }
    }

    /// Why `url` can't be opened as a document, or nil when it looks fine.
    nonisolated static func check(_ url: URL) -> DocumentOpenFailure? {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return .missing }
        if isDirectory.boolValue { return .folder }
        guard manager.isReadableFile(atPath: url.path),
              let handle = try? FileHandle(forReadingFrom: url) else { return .unreadable }
        defer { try? handle.close() }
        if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int64, size > maximumFileSize {
            return .tooLarge(size)
        }
        let head = (try? handle.read(upToCount: 8192)) ?? Data()
        return looksLikeText(head) ? nil : .notText
    }

    /// Text has no NUL bytes, unless it is UTF-16 (which starts with a byte-order mark).
    nonisolated static func looksLikeText(_ head: Data) -> Bool {
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return true }
        return !head.contains(0)
    }

    private static func report(_ failures: [(URL, DocumentOpenFailure)]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if failures.count == 1, let (url, failure) = failures.first {
            alert.messageText = "“\(url.lastPathComponent)” can't be opened."
            alert.informativeText = failure.explanation
        } else {
            alert.messageText = "\(failures.count) files can't be opened."
            alert.informativeText = failures.map { "\($0.0.lastPathComponent): \($0.1.explanation)" }.joined(separator: "\n")
        }
        alert.runModal()
    }
}

/// Lets SwiftUI's document controller take folders (GOTCHAS #194). It can't be subclassed
/// (GOTCHAS #175), so `install()` gives the one instance a subclass made at run time, as key-value
/// observing does, overriding two methods AppKit calls on it:
/// - `beginOpenPanel(_:forTypes:completionHandler:)`, behind the Open panel shown at launch and when
///   the Dock icon is clicked with no windows open: it adds folders to the types the panel takes.
/// - `openDocument(withContentsOf:display:completionHandler:)`, which that panel and File › Open
///   Recent call: it opens a folder in a folder window rather than failing on it.
/// AppKit's own Open Recent leaves folders out whatever type they're given, so File › Open Recent
/// is Swash's (`RecentItems`).
enum FolderAwareDocumentController {
    private static let subclassPrefix = "SwashFolderAware_"
    @MainActor
    static func install() {
        let controller = NSDocumentController.shared
        guard let base = object_getClass(controller) else { return }
        let baseName = NSStringFromClass(base)
        guard !baseName.hasPrefix(subclassPrefix) else { return }
        let name = subclassPrefix + baseName
        let subclass: AnyClass
        if let existing = NSClassFromString(name) {
            subclass = existing
        } else {
            guard let made = objc_allocateClassPair(base, name, 0),
                  addOpenPanelOverride(to: made, base: base),
                  addOpenDocumentOverride(to: made, base: base) else {
                Logger(subsystem: "com.pixerate.Swash", category: "DocumentOpening")
                    .error("Couldn't extend \(baseName, privacy: .public) to open folders")
                return
            }
            objc_registerClassPair(made)
            subclass = made
        }
        object_setClass(controller, subclass)
    }

    private static func addOpenPanelOverride(to subclass: AnyClass, base: AnyClass) -> Bool {
        let selector = #selector(NSDocumentController.beginOpenPanel(_:forTypes:completionHandler:))
        guard let method = class_getInstanceMethod(base, selector) else { return false }
        typealias Super = @convention(c) (AnyObject, Selector, NSOpenPanel, [String]?, @escaping @convention(block) (Int) -> Void) -> Void
        let callSuper = unsafeBitCast(method_getImplementation(method), to: Super.self)
        let block: @convention(block) (AnyObject, NSOpenPanel, [String]?, @escaping @convention(block) (Int) -> Void) -> Void = { controller, panel, types, completion in
            // A panel is already up (File › Open…, or this one from an earlier Dock click): bring
            // that forward rather than stacking a second (GOTCHAS #218)
            let broughtForward = Thread.isMainThread && MainActor.assumeIsolated {
                DocumentOpener.shared.bringOpenPanelForward(other: panel)
            }
            if broughtForward {
                completion(NSApplication.ModalResponse.cancel.rawValue)
                return
            }
            // AppKit sets the panel's types from these, which also decides whether it can choose
            // folders: setting `canChooseDirectories` first is undone. Nil types allow everything.
            var types = types
            let takesFolders = MainActor.assumeIsolated { DocumentOpener.shared.folderHandler != nil }
            if takesFolders, let given = types, !given.contains(UTType.folder.identifier) {
                types = given + [UTType.folder.identifier]
            }
            callSuper(controller, selector, panel, types, completion)
        }
        return class_addMethod(subclass, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }

    private static func addOpenDocumentOverride(to subclass: AnyClass, base: AnyClass) -> Bool {
        let selector = #selector(NSDocumentController.openDocument(withContentsOf:display:completionHandler:))
        guard let method = class_getInstanceMethod(base, selector) else { return false }
        typealias Completion = @convention(block) (NSDocument?, Bool, NSError?) -> Void
        typealias Super = @convention(c) (AnyObject, Selector, NSURL, Bool, @escaping Completion) -> Void
        let callSuper = unsafeBitCast(method_getImplementation(method), to: Super.self)
        let block: @convention(block) (AnyObject, NSURL, Bool, @escaping Completion) -> Void = { controller, url, display, completion in
            let opened = Thread.isMainThread && MainActor.assumeIsolated {
                DocumentOpener.isFolder(url as URL) && DocumentOpener.shared.openFolder(url as URL)
            }
            if opened {
                completion(nil, false, nil)
            } else {
                callSuper(controller, selector, url, display, completion)
            }
        }
        return class_addMethod(subclass, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }
}

// MARK: - New documents with content

/// Initial text for untitled documents (quick capture, import). Each seed is bound to the specific
/// `NSDocument` (and `NSWindow`, once known) created for it, so a concurrent ⌘N or restored window
/// never claims another document's seed.
///
/// Seeds hold their document and window weakly and are matched by identity (`===`), not by
/// `ObjectIdentifier`: an identifier can be reused by a later object at the same address
/// (GOTCHAS #13), which would hand a stale seed to an unrelated window. A seed whose window closes
/// before it is claimed is dropped, and seeds whose document and window are both gone are pruned.
@MainActor
enum NewDocumentSeed {
    private struct Seed {
        weak var document: NSDocument?
        weak var window: NSWindow?
        let text: String
        var isOrphaned: Bool { document == nil && window == nil }
    }

    private static var seeds: [Seed] = []
    private static var closeObserver: NSObjectProtocol?
    private static let logger = Logger(subsystem: "com.pixerate.Swash", category: "Document")

    static func createDocument(with text: String) {
        do {
            let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true)
            let window = document.windowControllers.lazy.compactMap(\.window).first
            register(text: text, document: document, window: window)
        } catch {
            logger.error("Failed to open untitled document: \(error.localizedDescription)")
        }
    }

    /// The seed bound to `window` or to its document, removed so it is applied once.
    static func take(for window: NSWindow) -> String? {
        pruneOrphans()
        let document = document(for: window)
        guard let index = seeds.firstIndex(where: { seed in
            seed.window === window || (document != nil && seed.document === document)
        }) else { return nil }
        return seeds.remove(at: index).text
    }

    private static func register(text: String, document: NSDocument?, window: NSWindow?) {
        installCloseObserver()
        pruneOrphans()
        seeds.append(Seed(document: document, window: window, text: text))
    }

    private static func document(for window: NSWindow) -> NSDocument? {
        (window.windowController?.document as? NSDocument) ?? NSDocumentController.shared.document(for: window)
    }

    private static func pruneOrphans() {
        seeds.removeAll(where: \.isOrphaned)
    }

    /// Drops the seeds bound to `window`, or to its document, when the window closes unclaimed.
    private static func discardSeeds(forClosing window: NSWindow) {
        let document = document(for: window)
        seeds.removeAll { seed in
            seed.isOrphaned || seed.window === window || (document != nil && seed.document === document)
        }
    }

    private static func installCloseObserver() {
        guard closeObserver == nil else { return }
        // `queue: nil` delivers on the posting thread; windows close on the main thread.
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: nil
        ) { notification in
            guard let window = notification.object as? NSWindow else { return }
            MainActor.assumeIsolated { discardSeeds(forClosing: window) }
        }
    }

    #if DEBUG
    static func registerForTesting(text: String, document: NSDocument? = nil, window: NSWindow? = nil) {
        register(text: text, document: document, window: window)
    }

    /// Seeds still waiting to be claimed, after pruning those whose document and window are gone.
    static var pendingCountForTesting: Int {
        pruneOrphans()
        return seeds.count
    }

    static func clearForTesting() {
        seeds.removeAll()
    }
    #endif
}

// MARK: - Reopening

/// Recently closed document files, most recent last, for File ▸ Reopen Closed Document.
@MainActor
final class RecentlyClosedDocuments: ObservableObject {
    static let shared = RecentlyClosedDocuments()
    @Published private(set) var urls: [URL] = []
    private let limit = 20

    func push(_ url: URL) {
        urls.removeAll { $0 == url }
        urls.append(url)
        if urls.count > limit { urls.removeFirst(urls.count - limit) }
    }

    /// Reopens the most recently closed document that isn't open again already and still exists.
    func reopenLast() {
        let open = Set(NSDocumentController.shared.documents.compactMap { $0.fileURL?.standardizedFileURL })
        while let url = urls.popLast() {
            if open.contains(url.standardizedFileURL) { continue }
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            DocumentOpener.shared.open([url])
            return
        }
        NSSound.beep()
    }
}

// MARK: - Importing

enum DocumentImporter {
    static let importableTypes: [UTType] = [
        .rtf, .rtfd, .flatRTFD, .html, .webArchive,
        UTType("org.openxmlformats.wordprocessingml.document"),
        UTType("com.microsoft.word.doc"),
        UTType("org.oasis-open.opendocument.text"),
    ].compactMap { $0 }

    /// Asks for Word, RTF, HTML or OpenDocument files and opens each as a new Markdown document.
    @MainActor
    static func runImportPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import"
        panel.message = "Choose Word, RTF, HTML or OpenDocument files to convert to Markdown."
        panel.prompt = "Import"
        panel.allowedContentTypes = importableTypes
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var failed: [String] = []
        for url in panel.urls {
            if let markdown = markdown(from: url) {
                NewDocumentSeed.createDocument(with: markdown)
            } else {
                failed.append(url.lastPathComponent)
            }
        }
        if !failed.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = failed.count == 1 ? "“\(failed[0])” couldn't be imported." : "\(failed.count) files couldn't be imported."
            alert.informativeText = "Swash couldn't read any text from \(failed.count == 1 ? "it" : failed.joined(separator: ", "))."
            alert.runModal()
        }
    }

    /// Converts a rich-text document to Markdown through HTML, the same path as pasting rich text.
    static func markdown(from url: URL) -> String? {
        let html: String
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .html),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            html = source
        } else {
            guard let attributed = try? NSAttributedString(url: url, options: [:], documentAttributes: nil),
                  attributed.length > 0,
                  let data = try? attributed.data(from: NSRange(location: 0, length: attributed.length),
                                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.html]),
                  let converted = String(data: data, encoding: .utf8) else { return nil }
            html = converted
        }
        guard let markdown = HTMLToMarkdown.convert(html)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !markdown.isEmpty else { return nil }
        return markdown + "\n"
    }
}

// MARK: - Open Recent

/// What File › Open Recent lists: AppKit's recent documents, and the folders opened in folder
/// windows, which Swash keeps itself because AppKit drops folders from its list (GOTCHAS #194).
@MainActor
final class RecentItems: ObservableObject {
    static let shared = RecentItems()
    private static let foldersKey = "RecentFolderPaths"

    @Published private(set) var files: [URL] = []
    @Published private(set) var folders: [URL] = []
    private let defaults: UserDefaults
    private var observers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        folders = (defaults.stringArray(forKey: Self.foldersKey) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        // Not `NSDocumentController.shared` yet: the menus are built before SwiftUI makes its
        // controller, and making another one first crashes the launch (GOTCHAS #175). AppKit adds
        // a document as it opens, so its window becoming key is a good time to look.
        let names = [NSApplication.didFinishLaunchingNotification, NSWindow.didBecomeKeyNotification,
                     NSApplication.didBecomeActiveNotification]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFiles() }
            })
        }
        // Right after launch AppKit may not have loaded its list yet, and nothing above comes
        // again while the app sits idle (GOTCHAS #218): look a few more times, and whenever the
        // menu bar is opened.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { [weak self] _ in
            for delay in [0.5, 2, 5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.refreshFiles() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if (note.object as? NSMenu) === NSApp.mainMenu { self?.refreshFiles() }
            }
        })
    }

    private var limit: Int { max(NSDocumentController.shared.maximumRecentDocumentCount, 1) }

    func refreshFiles() {
        let urls = NSDocumentController.shared.recentDocumentURLs
        if urls != files { files = urls }
    }

    /// Puts `folder` first among the recent folders.
    func noteFolder(_ folder: URL) {
        let folder = folder.standardizedFileURL
        var updated = folders.filter { $0.standardizedFileURL.path != folder.path }
        updated.insert(folder, at: 0)
        folders = Array(updated.prefix(limit))
        defaults.set(folders.map(\.path), forKey: Self.foldersKey)
    }

    /// File › Open Recent › Clear Menu: documents and folders.
    func clear() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        folders = []
        defaults.removeObject(forKey: Self.foldersKey)
        refreshFiles()
    }

    /// Opens a recent document, or a recent folder in a folder window. A folder gets its access
    /// back from the bookmark kept when it was first opened.
    func open(_ url: URL) {
        DocumentOpener.shared.open([url])
    }
}

/// DocumentGroup adds its own Open… and Open Recent to the File menu, which `FileMenuCommands`
/// can't replace (they aren't in `.newItem`). Swash's take their place, so these are hidden: when
/// the app has launched and whenever the menu bar is opened, in case SwiftUI rebuilt the menu.
enum DocumentGroupOpenItems {
    private static var observer: NSObjectProtocol?

    @MainActor
    static func hideNow() {
        guard let file = NSApp.mainMenu?.items.first(where: { $0.submenu?.items.contains { $0.action == #selector(NSDocument.save(_:)) } == true })?.submenu else { return }
        for item in file.items where isDocumentGroupItem(item) && !item.isHidden {
            item.isHidden = true
        }
    }

    /// AppKit's Open Recent (its submenu's delegate is AppKit's), and DocumentGroup's Open…, which
    /// has no shortcut since Swash's took ⌘O.
    @MainActor
    static func isDocumentGroupItem(_ item: NSMenuItem) -> Bool {
        if let delegate = item.submenu?.delegate, NSStringFromClass(type(of: delegate)) == "NSDocumentControllerSubMenuDelegate" {
            return true
        }
        return item.action == #selector(NSDocumentController.openDocument(_:)) && item.keyEquivalent.isEmpty
    }

    @MainActor
    static func install() {
        DispatchQueue.main.async { hideNow() }
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                if (note.object as? NSMenu) === NSApp.mainMenu { hideNow() }
            }
        }
    }
}

/// File › Open Recent: recent documents, then recent folders, then Clear Menu.
struct OpenRecentMenu: View {
    let files: [URL]
    let folders: [URL]
    let open: (URL) -> Void
    let clear: () -> Void

    var body: some View {
        Menu("Open Recent") {
            ForEach(files, id: \.self) { url in
                Button(url.lastPathComponent) { open(url) }
            }
            if !files.isEmpty && !folders.isEmpty { Divider() }
            ForEach(folders, id: \.self) { url in
                Button {
                    open(url)
                } label: {
                    Label(url.lastPathComponent, systemImage: "folder")
                }
            }
            Divider()
            Button("Clear Menu", action: clear)
                .disabled(files.isEmpty && folders.isEmpty)
        }
    }
}

#Preview("Open Recent", traits: .sizeThatFitsLayout) {
    OpenRecentMenu(
        files: [URL(fileURLWithPath: "/Users/Shared/Notes/Ideas.md")],
        folders: [URL(fileURLWithPath: "/Users/Shared/Notes", isDirectory: true),
                  URL(fileURLWithPath: "/Users/Shared/Drafts", isDirectory: true)],
        open: { _ in }, clear: {}
    )
    .padding()
}

#Preview("Open Recent, empty", traits: .sizeThatFitsLayout) {
    OpenRecentMenu(files: [], folders: [], open: { _ in }, clear: {})
        .padding()
}

// MARK: - Menu commands

struct FileMenuCommands: Commands {
    @ObservedObject private var recentlyClosed = RecentlyClosedDocuments.shared
    @ObservedObject private var recent = RecentItems.shared

    var body: some Commands {
        // New, Open… and Open Recent, replacing DocumentGroup's: AppKit's Open Recent can't list
        // folders (GOTCHAS #194)
        CommandGroup(replacing: .newItem) {
            Button("New") { NSDocumentController.shared.newDocument(nil) }
                .keyboardShortcut("n", modifiers: .command)
            Button("Open…") {
                // Straight to the panel that also takes folders (GOTCHAS #175, #218)
                DocumentOpener.shared.runOpenPanel()
            }
            .keyboardShortcut("o", modifiers: .command)
            // The lists are read here, not in the view: Commands only update for what their own
            // body reads
            OpenRecentMenu(files: recent.files, folders: recent.folders, open: recent.open, clear: recent.clear)
        }
        CommandGroup(after: .newItem) {
            Button("Reopen Closed Document") { recentlyClosed.reopenLast() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(recentlyClosed.urls.isEmpty)
        }
        CommandGroup(after: .importExport) {
            Button("Import…") { DocumentImporter.runImportPanel() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
        }
    }
}
#endif
