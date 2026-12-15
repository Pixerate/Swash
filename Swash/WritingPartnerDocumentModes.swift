//
//  WritingPartnerDocumentModes.swift
//  Swash
//
//  Each document's writing partner mode (off, Copyedit, Ghostwrite). The app-wide mode
//  (`WritingPartnerDefaults.mode`, edited in Settings) is only the default: a document that hasn't
//  had a mode chosen follows it, and choosing one in a document (the toolbar switch, Edit › Writing
//  Partner, ⌃⌥⌘0/1/2, the first-run "Not now") changes that document alone, not the default and
//  not other open documents.
//
//  The choice is held by the document's `DocumentActivityModel` while it's open and remembered
//  here, in the app's own defaults, keyed by the file's path, so it survives a relaunch without
//  touching the Markdown file. Not an extended attribute: those change the file's metadata, which
//  iCloud Drive and other file providers sync or drop as they please, and every save would have to
//  keep them. An untitled document keeps its choice in memory until it's first saved. A rename or
//  move while the document is open (Rename to…, Move To…, a folder window's rename) carries the
//  choice to the new path; one made in the Finder or Files while it's closed loses it, and the
//  document follows the default again. GOTCHAS #208.
//
//  Foundation only, like `WritingAids`: compiled into every target that compiles `Swash/`.
//

import Foundation
import os

nonisolated enum WritingPartnerDocumentModes {
    /// The remembered modes: an array of `[pathKey: path, modeKey: mode]`, most recently chosen last.
    static let key = "writingPartnerDocumentModes"
    private static let pathKey = "path"
    private static let modeKey = "mode"
    /// How many documents' modes are remembered; the least recently chosen go first.
    static let limit = 500

    /// Posted (object: the `DocumentActivityModel`) when a document's mode changes, so its editors'
    /// writing partner sessions catch up. Sessions of other documents see their own mode unchanged
    /// and do nothing.
    static let didChange = Notification.Name("WritingPartnerDocumentModeDidChange")

    /// The key a file's mode is remembered under: its standardized path, with the app's home folder
    /// written as `~`, because on iOS that folder (the app's container) moves when the app is updated.
    static func storageKey(for url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let home = URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath().path
        if !home.isEmpty, home != "/", path == home || path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    /// The mode chosen for the file at `url`, or nil when it follows the default.
    static func mode(for url: URL, in defaults: UserDefaults = .standard) -> WritingPartnerMode? {
        let path = storageKey(for: url)
        return entries(in: defaults).last { $0[pathKey] == path }?[modeKey].flatMap(WritingPartnerMode.init(rawValue:))
    }

    /// Remembers `mode` for the file at `url`, or forgets it (nil) so the file follows the default.
    static func setMode(_ mode: WritingPartnerMode?, for url: URL, in defaults: UserDefaults = .standard) {
        let path = storageKey(for: url)
        var entries = entries(in: defaults).filter { $0[pathKey] != path }
        if let mode {
            entries.append([pathKey: path, modeKey: mode.rawValue])
            if entries.count > limit { entries.removeFirst(entries.count - limit) }
        }
        defaults.set(entries, forKey: key)
    }

    /// Carries the mode remembered for `oldURL` to `newURL` (a rename or move). Nothing is
    /// remembered for `newURL` when nothing was for `oldURL`.
    static func move(from oldURL: URL, to newURL: URL, in defaults: UserDefaults = .standard) {
        let oldPath = storageKey(for: oldURL), newPath = storageKey(for: newURL)
        guard oldPath != newPath else { return }
        var entries = entries(in: defaults)
        guard let index = entries.lastIndex(where: { $0[pathKey] == oldPath }) else { return }
        entries.removeAll { $0[pathKey] == newPath }
        let moved = entries.lastIndex(where: { $0[pathKey] == oldPath }) ?? index
        entries[moved][pathKey] = newPath
        defaults.set(entries, forKey: key)
    }

    /// Moves every mode remembered under the folder `oldFolder` to the same place under `newFolder`
    /// (a folder renamed in a folder window).
    static func moveFolder(from oldFolder: URL, to newFolder: URL, in defaults: UserDefaults = .standard) {
        let oldPrefix = storageKey(for: oldFolder) + "/", newPrefix = storageKey(for: newFolder) + "/"
        guard oldPrefix != newPrefix else { return }
        var entries = entries(in: defaults)
        var changed = false
        for index in entries.indices {
            guard let path = entries[index][pathKey], path.hasPrefix(oldPrefix) else { continue }
            entries[index][pathKey] = newPrefix + path.dropFirst(oldPrefix.count)
            changed = true
        }
        if changed { defaults.set(entries, forKey: key) }
    }

    private static func entries(in defaults: UserDefaults) -> [[String: String]] {
        (defaults.array(forKey: key) as? [[String: String]]) ?? []
    }

    // MARK: Open documents with the partner on

    /// The open documents whose own mode is on, for the request gate (`PixerateAccess.isFeatureEnabled`),
    /// which is asked off the main actor: a document can have the partner on while the default is off.
    private static let openDocumentsOn = OSAllocatedUnfairLock(initialState: Set<ObjectIdentifier>())

    /// Whether an open document has chosen a mode that's on.
    static var anyOpenDocumentOn: Bool {
        openDocumentsOn.withLock { !$0.isEmpty }
    }

    static func setOpenDocument(_ id: ObjectIdentifier, isOn: Bool) {
        openDocumentsOn.withLock { ids in
            if isOn { ids.insert(id) } else { ids.remove(id) }
        }
    }
}
