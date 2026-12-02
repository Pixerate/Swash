//
//  DocumentCreation.swift
//  Swash
//
//  The one place that knows a document was just created, so it opens for writing with the editor
//  focused (docs/READING_AND_WRITING.md, principle 1; READING_AND_WRITING_PLAN.md section 1.3).
//
//  Code that writes a new file before it opens registers the file's URL here:
//  `DocumentOpener.createDocument` on iOS (`swash://new`, the Create Note shortcut, notes from the
//  share extension) and `FolderWorkspace.createFile` on the Mac (a folder window's new
//  `Untitled.md`). The document screen claims the registration once, as it makes the document's
//  `DocumentActivityModel` (`IOSContentView` by `fileURL`, `ContentView` by `documentID`), and a
//  claimed registration opens the document for writing even when it already has text in it.
//  Registrations expire after `lifetime`, so one that was never claimed (the file opened somewhere
//  else, or not at all) can't make a later reopen start in writing.
//
//  Documents the rule in `DocumentActivityModel.isNewDocument(text:fileURL:)` already covers need
//  no registration: untitled documents (the Mac's ⌘N and `NewDocumentSeed`: Quick Capture,
//  Services, `swash://new`, Import) and empty files.
//
//  Compiled into every target that compiles `Swash/`, the Quick Look extension included
//  (GOTCHAS #119), so the registry uses Foundation only; the Mac focus helper is AppKit.
//

import Foundation
#if os(macOS)
import AppKit
#endif

@MainActor
enum DocumentCreation {
    /// How long a registration waits to be claimed.
    static var lifetime: TimeInterval = 60
    /// The clock registrations are timed by; tests move it on.
    static var now: () -> Date = { Date() }

    private static var registrations: [URL: Date] = [:]

    /// Records that the file at `url` was just created, before it's opened.
    static func register(_ url: URL) {
        pruneExpired()
        registrations[key(for: url)] = now()
    }

    /// Whether the document at `url` was just created. True once per registration: the registration
    /// is removed, so another window or a later reopen of the same file opens it as usual.
    static func claim(_ url: URL?) -> Bool {
        pruneExpired()
        guard let url else { return false }
        return registrations.removeValue(forKey: key(for: url)) != nil
    }

    /// Registrations not yet claimed or expired.
    static var pendingCount: Int {
        pruneExpired()
        return registrations.count
    }

    static func clearForTesting() {
        registrations.removeAll()
    }

    private static func pruneExpired() {
        let cutoff = now().addingTimeInterval(-lifetime)
        registrations = registrations.filter { $0.value > cutoff }
    }

    /// The same file however the path was spelt: iOS hands documents back under `/private/var`
    /// for files written under `/var`, and the other way round.
    private static func key(for url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }
}

#if os(macOS)
extension NSTextView {
    /// Gives a document that just opened for writing the keyboard: makes this view its window's
    /// first responder with the caret at the end of the text (of a seeded note, say), scrolled into
    /// view. Returns false when the view isn't in a window yet, or isn't editable.
    @discardableResult
    func takeFocusAsNewDocument() -> Bool {
        guard let window, isEditable else { return false }
        if window.firstResponder !== self, !window.makeFirstResponder(self) { return false }
        let end = NSRange(location: (string as NSString).length, length: 0)
        setSelectedRange(end)
        scrollRangeToVisible(end)
        return true
    }
}
#endif
