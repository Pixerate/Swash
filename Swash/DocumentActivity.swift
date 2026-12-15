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
//  and the writing aids are off. Existing documents open for reading (plan PR 6); new and empty
//  ones open for writing (`openingActivity(isNew:)`). Each document has its own writing aids (`aids`),
//  copied from the starting point as it enters writing (plan section 4). Compiled into every target that compiles
//  `Swash/`, the Quick Look extension included (GOTCHAS #119), so it uses Foundation and
//  Observation only.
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

    /// This document's Focus dimming and typewriter scrolling (plan section 4). Copied from the
    /// starting point (`WritingDefaults.startingAids`, plus anything a shortcut asked for) as the
    /// document enters writing; after that, changed only by `changeAids(_:)` (the Writing menu,
    /// shortcuts and toolbar items) and by Set Writing Mode, so other open documents keep theirs.
    /// While reading it shows what writing would start with; `WritingOptions` applies it only
    /// while writing.
    private(set) var aids: WritingAids
    /// Where the starting point is read and choices are remembered: `.standard`, or a suite in
    /// tests and previews.
    @ObservationIgnored let defaults: UserDefaults
    /// The file shown, so a shortcut can reach a document that's already open (`model(at:)`).
    /// Setting it also reads this document's remembered writing partner mode the first time, keeps
    /// an untitled document's choice once it's saved, and carries the choice along a rename or move
    /// (`WritingPartnerDocumentModes`).
    @ObservationIgnored var fileURL: URL? {
        didSet { fileURLDidChange(from: oldValue) }
    }
    /// The writing partner mode chosen in this document, or nil while it follows the app-wide
    /// default (`WritingPartnerDefaults.mode`, Settings). Changed only by `choosePartnerMode(_:)`,
    /// so other open documents keep theirs (GOTCHAS #206).
    #if !SWASH_WITHOUT_WRITING_PARTNER
    private(set) var chosenPartnerMode: WritingPartnerMode?
    #endif
    /// What a shortcut asked this document's aids to be when it starts writing (`OpenDocumentIntent`).
    @ObservationIgnored private(set) var requestedAids: WritingAidsRequest

    /// Whether the editor should take the keyboard when it first appears: set for a document that
    /// opens for writing because it's new (plan section 1.3), cleared once an editor has taken focus
    /// (`openingFocusTaken()`). Restored and existing documents open in reading and never set it.
    @ObservationIgnored private(set) var wantsOpeningFocus: Bool

    /// Starts in writing unless told otherwise; the document screens use `opening(isNew:canWrite:)`.
    /// A document that can't be written starts, and stays, in reading. `focusesOnOpen` asks the
    /// editor to take focus when it appears, if the document starts in writing.
    /// `defaults` holds the starting point; `requestedAids` is what a shortcut asked for.
    init(canWrite: Bool = true, startingIn activity: DocumentActivity = .writing, focusesOnOpen: Bool = false,
         defaults: UserDefaults = .standard, requestedAids: WritingAidsRequest = WritingAidsRequest()) {
        self.canWrite = canWrite
        self.activity = canWrite ? activity : .reading
        self.wantsOpeningFocus = focusesOnOpen && canWrite && activity == .writing
        self.defaults = defaults
        self.requestedAids = requestedAids
        self.aids = requestedAids.applied(to: WritingDefaults.startingAids(in: defaults))
        Self.openModels.append(WeakModel(model: self))
    }

    /// The model a document screen opens a document with: a new document (`isNewDocument(text:fileURL:)`,
    /// or one `DocumentCreation` registered) opens for writing with the editor focused, and so does
    /// one a shortcut opened for writing (`DocumentOpenRequests`); any other opens for reading
    /// (`openingActivity(isNew:)`).
    static func opening(isNew: Bool, canWrite: Bool = true, request: DocumentOpenRequest? = nil,
                        defaults: UserDefaults = .standard) -> DocumentActivityModel {
        let startsWriting = isNew || request?.startWriting == true
        return DocumentActivityModel(canWrite: canWrite, startingIn: openingActivity(isNew: startsWriting),
                                     focusesOnOpen: startsWriting, defaults: defaults,
                                     requestedAids: request?.aids ?? WritingAidsRequest())
    }

    /// Turns this document's aids on or off, or changes the Focus unit (the Writing menu, ⇧⌘D, ⌃⌘T,
    /// the toolbar items), and remembers what changed as the starting point for the next document.
    /// Other open documents keep their own.
    func changeAids(_ newAids: WritingAids) {
        guard newAids != aids else { return }
        WritingDefaults.remember(changeFrom: aids, to: newAids, in: defaults)
        aids = newAids
    }

    /// Set Writing Mode, or a Focus filter starting: a document being written takes the new
    /// starting point; one being read takes it when it enters writing anyway.
    func applyStartingAids() {
        guard isWriting else { return }
        aids = requestedAids.applied(to: WritingDefaults.startingAids(in: defaults))
    }

    /// Open Markdown Document on a document that's already open: the aids it asked for apply now if
    /// the document is being written, or as it enters writing; Open for Writing enters writing.
    func apply(_ request: DocumentOpenRequest) {
        if isWriting {
            aids = request.aids.applied(to: aids)
        } else {
            requestedAids = request.aids
        }
        if request.startWriting { enterWriting(.command) }
    }

    /// Called once an editor has become first responder for `wantsOpeningFocus`, so folding an iPhone
    /// Duo or switching Source and Formatted doesn't take the keyboard again.
    func openingFocusTaken() {
        wantsOpeningFocus = false
    }

    /// Moves the document into writing. One way only: there is no `enterReading()`. Returns whether
    /// the document is being written afterwards, so the trigger knows whether to go ahead with the
    /// keystroke, paste or command; false only when it can't be written.
    @discardableResult
    func enterWriting(_ trigger: WritingTrigger) -> Bool {
        guard canWrite else { return false }
        if activity != .writing {
            aids = requestedAids.applied(to: WritingDefaults.startingAids(in: defaults))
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

    /// What a document opens in: reading for an existing document, writing for a new one (no file
    /// yet, or no text), which has nothing to read, or one `DocumentCreation` says was just created.
    /// Debug builds open every document for writing
    /// with the launch argument `-startInWriting YES` (or the user default `startInWriting`), to
    /// compare with how documents opened before reading.
    static func openingActivity(isNew: Bool) -> DocumentActivity {
        if isNew { return .writing }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: startInWritingKey) { return .writing }
        #endif
        return .reading
    }

    /// Whether a document opening with `text` at `fileURL` counts as new for `openingActivity(isNew:)`:
    /// an untitled document (no file yet) or one with nothing but white space in it.
    static func isNewDocument(text: String, fileURL: URL?) -> Bool {
        fileURL == nil || text.allSatisfy(\.isWhitespace)
    }

    /// The Debug-only user default (and launch argument) behind `openingActivity(isNew:)`.
    nonisolated static let startInWritingKey = "startInWriting"

    // MARK: Open documents

    private struct WeakModel {
        weak var model: DocumentActivityModel?
    }

    /// Every model still alive, so intents can reach open documents. Models remove themselves by
    /// going away; the list is pruned as it's read.
    private static var openModels: [WeakModel] = []

    /// The open documents' models, oldest first.
    static var openDocuments: [DocumentActivityModel] {
        openModels.removeAll { $0.model == nil }
        return openModels.compactMap(\.model)
    }

    /// The open document showing the file at `url`, if any.
    static func model(at url: URL) -> DocumentActivityModel? {
        let key = DocumentOpenRequests.key(for: url)
        return openDocuments.last { $0.fileURL.map(DocumentOpenRequests.key(for:)) == key }
    }

    /// Set Writing Mode, or a Focus filter starting: every document being written takes the new
    /// starting point.
    static func applyStartingAidsToOpenDocuments() {
        for model in openDocuments { model.applyStartingAids() }
    }

    // MARK: Writing partner mode (GOTCHAS #206)

    // Left out of the command-line runners that test opening and Shortcuts without the partner
    // engine (`-DSWASH_WITHOUT_WRITING_PARTNER`, GOTCHAS #14).
    #if !SWASH_WITHOUT_WRITING_PARTNER
    /// This document's mode before Swash Pro gating: its own choice, or the default. Views that
    /// show it read the default through `@AppStorage` and pass it in, so they update when it changes.
    func storedPartnerMode(default defaultMode: WritingPartnerMode) -> WritingPartnerMode {
        chosenPartnerMode ?? defaultMode
    }

    /// This document's mode before Swash Pro gating, reading the default from `defaults`.
    var storedPartnerMode: WritingPartnerMode {
        storedPartnerMode(default: WritingPartnerDefaults.storedMode(defaults))
    }

    /// Chooses `mode` for this document alone (the toolbar switch, Edit › Writing Partner, its
    /// shortcuts, "Not now"), remembers it for the file, and tells its editors. The default and
    /// other open documents are left as they are.
    func choosePartnerMode(_ mode: WritingPartnerMode) {
        guard mode != chosenPartnerMode else { return }
        chosenPartnerMode = mode
        if let fileURL { WritingPartnerDocumentModes.setMode(mode, for: fileURL, in: defaults) }
        WritingPartnerDocumentModes.setOpenDocument(ObjectIdentifier(self), isOn: mode.isOn)
        NotificationCenter.default.post(name: WritingPartnerDocumentModes.didChange, object: self)
    }

    private func fileURLDidChange(from oldURL: URL?) {
        guard fileURL != oldURL, let fileURL else { return }
        if let oldURL {
            // Renamed or moved while open: the choice goes with it
            WritingPartnerDocumentModes.move(from: oldURL, to: fileURL, in: defaults)
            if let chosenPartnerMode, WritingPartnerDocumentModes.mode(for: fileURL, in: defaults) == nil {
                WritingPartnerDocumentModes.setMode(chosenPartnerMode, for: fileURL, in: defaults)
            }
        } else if let chosenPartnerMode {
            // An untitled document saved for the first time keeps what was chosen in it
            WritingPartnerDocumentModes.setMode(chosenPartnerMode, for: fileURL, in: defaults)
        } else if let remembered = WritingPartnerDocumentModes.mode(for: fileURL, in: defaults) {
            // Opened: what was chosen in it last time. Set before anything observes the model
            // (the document screens set `fileURL` as they make it), so no view update is disturbed.
            chosenPartnerMode = remembered
            WritingPartnerDocumentModes.setOpenDocument(ObjectIdentifier(self), isOn: remembered.isOn)
        }
    }
    #else
    private func fileURLDidChange(from oldURL: URL?) {}
    #endif

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {
        #if !SWASH_WITHOUT_WRITING_PARTNER
        WritingPartnerDocumentModes.setOpenDocument(ObjectIdentifier(self), isOn: false)
        #endif
    }
}

#if !SWASH_WITHOUT_WRITING_PARTNER
extension WritingPartnerProBridge {
    /// Attempts to select `newMode` for `document` alone, or as the default in `defaults` when
    /// there's no document (GOTCHAS #206). If `newMode` needs Swash Pro here, changes nothing,
    /// invokes `onPaywall()`, and returns `false`. Here rather than in WritingPartner.swift, which
    /// the command-line partner runners compile without the document model.
    @discardableResult
    func selectMode(
        _ newMode: WritingPartnerMode,
        for document: DocumentActivityModel?,
        defaults: UserDefaults = .standard,
        onPaywall: () -> Void
    ) -> Bool {
        guard let document else { return selectMode(newMode, defaults: defaults, onPaywall: onPaywall) }
        if needsPro(newMode) {
            onPaywall()
            return false
        }
        document.choosePartnerMode(newMode)
        return true
    }
}
#endif

/// One `DocumentActivityModel` per file, for windows that switch files (the Mac's folder windows,
/// through `documentID`): switching files is opening another document, so it starts afresh. A plain
/// class, so asking for the current model during a view update changes no SwiftUI state.
@MainActor
final class DocumentActivityStore {
    private var key: URL?
    private var model: DocumentActivityModel?

    /// `startingIn` is what a new model starts in; nil for `DocumentActivityModel.opening(isNew:canWrite:)`,
    /// asked only when a model is made (`isNew` and `request` are autoclosures, so they aren't
    /// worked out on every view update, and the `DocumentCreation` and `DocumentOpenRequests`
    /// claims in them are made once per file).
    func model(for key: URL?, canWrite: Bool, startingIn activity: DocumentActivity? = nil,
               isNew: @autoclosure () -> Bool = false,
               request: @autoclosure () -> DocumentOpenRequest? = nil,
               defaults: UserDefaults = .standard) -> DocumentActivityModel {
        if let model, key == self.key, model.canWrite == canWrite { return model }
        let model = activity.map { DocumentActivityModel(canWrite: canWrite, startingIn: $0, defaults: defaults) }
            ?? DocumentActivityModel.opening(isNew: isNew(), canWrite: canWrite, request: request(), defaults: defaults)
        model.fileURL = key
        self.key = key
        self.model = model
        return model
    }

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {}
}
