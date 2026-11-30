//
//  DocumentActivity.swift
//  Swash
//
//  Whether an open document is being read or written (docs/READING_AND_WRITING.md, principle 1;
//  docs/READING_AND_WRITING_PLAN.md, section 1.1). The document screens (`ContentView` on the Mac,
//  `IOSContentView` on iOS) own one model per open document and hand it to the editor controllers,
//  so the text views can ask `isWriting` and call `enterWriting` without new bindings.
//
//  While reading, the editors are read-only (no caret, keyboard, formatting bar or bubble menu)
//  and the writing aids are off. Until existing documents open for reading (plan PR 6), every
//  document starts in writing, except with the Debug-only `-startInReading YES`. Compiled into every target that compiles `Swash/`,
//  the Quick Look extension included (GOTCHAS #119), so it uses Foundation and Observation only.
//

import Foundation
import Observation

/// Whether a document is being read or written.
nonisolated enum DocumentActivity: Equatable {
    case reading
    case writing
}

/// What the person did that moves a document from reading to writing (plan section 1.2).
nonisolated enum WritingTrigger: Equatable, CaseIterable {
    /// A click or tap that places a caret in the text.
    case caret
    /// A key that edits, typed on a hardware keyboard.
    case typing
    case paste
    /// Text or an image dropped into the editor.
    case drop
    /// A format or insert command (Format menu, shortcut, formatting bar), or Replace in Find.
    case command
    /// Ticking a task checkbox.
    case checkbox
    /// Editing a table cell.
    case tableCell
    /// A document that was just created opens for writing.
    case newDocument
    /// An edit by Pixie or another agent.
    case agentEdit
}

/// One open document's reading or writing state. It goes one way only: once a document is being
/// written it stays written for as long as it's open, whatever the keyboard, scrolling or an iPhone
/// Duo folding do. Closing and reopening the document (or switching files in a folder window)
/// makes a new model, which is why it's `@State` in the document screen and not stored anywhere.
@Observable @MainActor
final class DocumentActivityModel {
    private(set) var activity: DocumentActivity
    /// False for documents SwiftUI opened read-only (a locked file, a version being browsed),
    /// which never enter writing.
    let canWrite: Bool

    var isWriting: Bool { activity == .writing }

    /// Every document starts in writing until existing documents open for reading (plan PR 6). A
    /// document that can't be written starts, and stays, in reading.
    init(canWrite: Bool = true, startingIn activity: DocumentActivity = .writing) {
        self.canWrite = canWrite
        self.activity = canWrite ? activity : .reading
    }

    /// Moves the document into writing. One way only: there is no `enterReading()`. Returns whether
    /// the document is being written afterwards, so the trigger knows whether to go ahead with the
    /// keystroke, paste or command; false only when it can't be written.
    @discardableResult
    func enterWriting(_ trigger: WritingTrigger) -> Bool {
        guard canWrite else { return false }
        if activity != .writing {
            activity = .writing
            for handler in writingHandlers.values { handler() }
        }
        return true
    }

    /// Called right after the document enters writing, before `enterWriting` returns, so a trigger
    /// can go on to edit through a text view that is already editable. SwiftUI only sees the change
    /// on its next update, which is too late for AppKit and UIKit text views, which refuse edits
    /// while they aren't editable. One handler per `owner` (an editor controller); setting another
    /// replaces it.
    @ObservationIgnored private var writingHandlers: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func onEnterWriting(for owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        writingHandlers[ObjectIdentifier(owner)] = handler
    }

    /// What a document opens in. Writing until existing documents open for reading (plan PR 6);
    /// Debug builds start in reading with the launch argument `-startInReading YES` (or the user
    /// default `startInReading`), to try reading by hand.
    static var openingActivity: DocumentActivity {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: startInReadingKey) { return .reading }
        #endif
        return .writing
    }

    /// The Debug-only user default (and launch argument) behind `openingActivity`.
    nonisolated static let startInReadingKey = "startInReading"

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {}
}

/// One `DocumentActivityModel` per file, for windows that switch files (the Mac's folder windows,
/// through `documentID`): switching files is opening another document, so it starts afresh. A plain
/// class, so asking for the current model during a view update changes no SwiftUI state.
@MainActor
final class DocumentActivityStore {
    private var key: URL?
    private var model: DocumentActivityModel?

    /// `startingIn` is what a new model starts in; nil for `DocumentActivityModel.openingActivity`.
    func model(for key: URL?, canWrite: Bool, startingIn activity: DocumentActivity? = nil) -> DocumentActivityModel {
        if let model, key == self.key, model.canWrite == canWrite { return model }
        let model = DocumentActivityModel(canWrite: canWrite, startingIn: activity ?? DocumentActivityModel.openingActivity)
        self.key = key
        self.model = model
        return model
    }

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {}
}
