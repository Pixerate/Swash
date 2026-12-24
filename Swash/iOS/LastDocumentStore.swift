//
//  LastDocumentStore.swift
//  Swash
//
//  Remembers the document each window had open, so relaunching Swash on iPhone and iPad opens it
//  again instead of the document browser. DocumentGroup on iOS doesn't restore the open document.
//
//  The document screen records a bookmark of its file as it appears (and again when the file is
//  renamed or moved) and forgets it only when the person closes the document back to the browser.
//  Backgrounding, or the system or the app switcher ending the process, leaves it in place.
//
//  Each window (UISceneSession) has its own entry, so iPad windows each reopen their own document.
//  The most recent document is also kept as the fallback for the first window that activates in a
//  process when that window has no entry of its own (a session the system discarded, or the first
//  launch after updating). A window the person opens later with no entry shows the browser.
//

#if os(iOS)
import Foundation
import UIKit

@MainActor
struct LastDocumentStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static let globalKey = "lastOpenDocument"
    static let scenesKey = "lastOpenDocumentByScene"

    /// A remembered document: the bookmark to resolve and the path it had, which lets a close
    /// forget only the entry that is still this document's.
    struct Entry: Codable, Equatable {
        var bookmark: Data
        var path: String
    }

    /// Records that `url` is open in the window `sceneID` (nil when the window isn't known).
    func record(_ url: URL, sceneID: String?) {
        guard let entry = Self.makeEntry(for: url) else { return }
        setGlobal(entry)
        if let sceneID {
            var scenes = sceneEntries
            scenes[sceneID] = entry
            setSceneEntries(scenes)
        }
    }

    /// Forgets `url`, closed back to the browser in the window `sceneID`. Entries that have since
    /// moved on to another document (opening one document from another) are left alone.
    func forget(_ url: URL, sceneID: String?) {
        let path = url.standardizedFileURL.path
        if let global, global.path == path { defaults.removeObject(forKey: Self.globalKey) }
        var scenes = sceneEntries
        if let sceneID, scenes[sceneID]?.path == path {
            scenes[sceneID] = nil
        } else if sceneID == nil {
            scenes = scenes.filter { $0.value.path != path }
        }
        setSceneEntries(scenes)
    }

    /// Forgets the windows the system or the person discarded (the app switcher).
    func forgetScenes(_ sceneIDs: Set<String>) {
        var scenes = sceneEntries
        for id in sceneIDs { scenes[id] = nil }
        setSceneEntries(scenes)
    }

    /// The entry to reopen in the window `sceneID`: its own, else, for the first window activated
    /// in this process, the most recent document.
    func entry(forScene sceneID: String?, isFirstWindow: Bool) -> Entry? {
        if let sceneID, let own = sceneEntries[sceneID] { return own }
        return isFirstWindow ? global : nil
    }

    /// Resolves `entry` to a file that still exists, refreshing a stale bookmark. Returns nil, and
    /// forgets the entry, when the file is gone. A file in iCloud that isn't downloaded resolves
    /// (it has a placeholder) and the document browser downloads it as it opens.
    func resolve(_ entry: Entry, sceneID: String?) -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: entry.bookmark, options: [], relativeTo: nil,
                                 bookmarkDataIsStale: &isStale),
              Self.exists(url) else {
            forget(URL(fileURLWithPath: entry.path), sceneID: sceneID)
            return nil
        }
        if isStale || url.standardizedFileURL.path != entry.path {
            // Moved or renamed while Swash wasn't running: remember where it is now
            forget(URL(fileURLWithPath: entry.path), sceneID: sceneID)
            record(url, sceneID: sceneID)
        }
        return url
    }

    // MARK: Storage

    var global: Entry? {
        defaults.data(forKey: Self.globalKey).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
    }

    var sceneEntries: [String: Entry] {
        defaults.data(forKey: Self.scenesKey).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    private func setGlobal(_ entry: Entry) {
        defaults.set(try? JSONEncoder().encode(entry), forKey: Self.globalKey)
    }

    private func setSceneEntries(_ scenes: [String: Entry]) {
        if scenes.isEmpty {
            defaults.removeObject(forKey: Self.scenesKey)
        } else {
            defaults.set(try? JSONEncoder().encode(scenes), forKey: Self.scenesKey)
        }
    }

    static func makeEntry(for url: URL) -> Entry? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            return nil
        }
        return Entry(bookmark: bookmark, path: url.standardizedFileURL.path)
    }

    private static func exists(_ url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if FileManager.default.fileExists(atPath: url.path) { return true }
        // An iCloud file that isn't downloaded can still be represented by a placeholder
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey])
        return values?.isUbiquitousItem == true
    }
}

/// Reopens each window's last document once per process, at its first activation, unless
/// something else (a link, a shared note, a file opened from another app) is being opened.
@MainActor
enum LastDocumentReopener {
    static var store = LastDocumentStore()
    /// Windows already considered in this process.
    private static var consideredScenes: Set<String> = []
    private static var hasConsideredAnyWindow = false
    /// Whether the person can be closing documents in `scene`. Tests replace it: their host app's
    /// window never becomes active.
    static var isInFront: (UIWindowScene) -> Bool = { scene in
        UIApplication.shared.applicationState == .active
            && (scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive)
    }

    /// Called as a window becomes active. `openingSomethingElse` is true when the window was
    /// connected with a URL to open.
    static func windowDidBecomeActive(_ scene: UIWindowScene, openingSomethingElse: Bool) {
        let sceneID = scene.session.persistentIdentifier
        guard !consideredScenes.contains(sceneID) else { return }
        consideredScenes.insert(sceneID)
        let isFirstWindow = !hasConsideredAnyWindow
        hasConsideredAnyWindow = true
        guard !openingSomethingElse else { return }
        // On the next turn, after SwiftUI's own activation work (the share extension's inbox) runs
        DispatchQueue.main.async {
            guard !DocumentOpener.hasRequestedOpen, !DocumentOpener.inboxHasNotes,
                  DocumentOpener.openDocuments(in: scene).isEmpty,
                  let entry = store.entry(forScene: sceneID, isFirstWindow: isFirstWindow),
                  let url = store.resolve(entry, sceneID: sceneID) else { return }
            DocumentOpener.open(url, in: scene)
        }
    }

    /// The window that shows `url`, for recording it.
    static func sceneID(showing url: URL) -> String? {
        let path = url.standardizedFileURL.path
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            if DocumentOpener.openDocuments(in: scene).contains(where: { $0.fileURL.standardizedFileURL.path == path }) {
                return scene.session.persistentIdentifier
            }
        }
        return nil
    }

    /// The document screen for `url` appeared, or its file moved there. `recorded` receives the
    /// window it was recorded for, which the screen hands back when it closes.
    /// `knownSceneID` is the window recorded before a rename, used if the document doesn't report
    /// its new location yet.
    static func documentDidOpen(_ url: URL, knownSceneID: String? = nil,
                                recorded: @escaping (String?) -> Void = { _ in }) {
        // The UIDocumentViewController holds the document by the time the next turn runs
        DispatchQueue.main.async {
            let id = sceneID(showing: url) ?? knownSceneID
            store.record(url, sceneID: id)
            recorded(id)
        }
    }

    /// Called when a scene disconnects in the background so reconnecting can reopen its last
    /// document instead of resetting to the browser.
    static func sceneDidDisconnect(_ scene: UIWindowScene) {
        consideredScenes.remove(scene.session.persistentIdentifier)
        let hasOtherActiveScene = UIApplication.shared.connectedScenes.contains { other in
            guard let windowScene = other as? UIWindowScene, windowScene !== scene else { return false }
            return windowScene.activationState == .foregroundActive || windowScene.activationState == .foregroundInactive
        }
        if !hasOtherActiveScene {
            DocumentOpener.resetLaunchOpenRequest()
        }
    }

    static func isSceneConsideredForTesting(_ sceneID: String) -> Bool {
        consideredScenes.contains(sceneID)
    }

    static func resetForTesting() {
        consideredScenes.removeAll()
        hasConsideredAnyWindow = false
    }

    /// The document screen for `url` went away in the window `sceneID`. Only a close the person made
    /// there, in the foreground, forgets it: a window torn down in the background (even while another
    /// window is in front), or a transient disappear during a rename or SwiftUI rebuild, keeps its
    /// document. The document finishes saving and closing after its screen has gone, so while it's
    /// still open this looks again for a few seconds.
    static func documentDidClose(_ url: URL, sceneID: String?, attempts: Int = 10) {
        let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
        DispatchQueue.main.async {
            let documents: [UIDocument]
            if let sceneID {
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                guard let scene = scenes.first(where: { $0.session.persistentIdentifier == sceneID }),
                      isInFront(scene) else { return }
                // The same document can stay open in another window
                documents = DocumentOpener.openDocuments(in: scene)
            } else {
                guard UIApplication.shared.applicationState == .active else { return }
                documents = DocumentOpener.openDocuments()
            }
            let stillOpen = documents.contains { doc in
                guard !doc.documentState.contains(.closed) else { return false }
                let fileMatch = doc.fileURL.standardizedFileURL.resolvingSymlinksInPath() == normalized
                let presentedMatch = doc.presentedItemURL?.standardizedFileURL.resolvingSymlinksInPath() == normalized
                return fileMatch || presentedMatch
            }
            guard stillOpen else {
                store.forget(url, sceneID: sceneID)
                return
            }
            guard attempts > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                documentDidClose(url, sceneID: sceneID, attempts: attempts - 1)
            }
        }
    }
}
#endif
