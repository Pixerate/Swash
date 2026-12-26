//
//  MarkdownEditingTextView.swift
//  Swash
//
//  Shared by the iOS Source and Edit Text editors: the controller SwiftUI uses to edit through
//  the live text view, and a UITextView with the formatting bar, Tab / Shift-Tab list indentation
//  and Markdown formatting in the edit menu.
//

#if os(iOS)
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import GameController
import MacAppKitExtras
import PixerateMarkdown

/// Lets SwiftUI read the selection and apply edits through whichever editor is on screen, so they
/// go through UIKit's undo manager and keep the selection (the iOS counterpart of
/// `SwashEditorController`, GOTCHAS #10). Selections and edits are in raw-Markdown offsets.
@MainActor
final class IOSEditorController {
    fileprivate(set) weak var textView: MarkdownEditingTextView?
    /// Whether the document is being read or written, set by `IOSContentView`, which owns it (one
    /// per document, above the retained editors, so it survives an iPhone Duo folding). The text
    /// views ask it and move it into writing; nil only before the document screen first appears.
    var activity: DocumentActivityModel? {
        didSet {
            // Editable the moment the document enters writing, so a trigger can go on to edit, and
            // the on-device model warms then rather than when the document opened (PR 9)
            activity?.onEnterWriting(for: self) { [weak self] in
                self?.textView?.applyActivity()
                self?.prewarmWritingPartner()
            }
            textView?.applyActivity()
            // A document that opens for writing (a new one) warms as it opens
            if activity?.isWriting == true { prewarmWritingPartner() }
        }
    }
    /// Whether the editors take edits: while the document is being written, or before the document
    /// screen has handed over its model.
    var isWriting: Bool { activity?.isWriting ?? true }
    /// Called by the formatting bar, the edit menu and Tab handling; set by the hosting view.
    var onFormatCommand: ((FormatCommand) -> Void)?
    /// The document's flavour, so the edit menu checks commands against the right parse (Slack
    /// mrkdwn has its own inline syntax, SlackMarkdown.swift); set by the hosting view.
    var flavor: MarkdownFlavor = .github {
        didSet {
            WritingPartnerActiveVoice.shared.documentFlavor = flavor
        }
    }

    var isAttached: Bool { textView != nil }

    /// The toolbar's search field (#394), kept here so it outlives editor rebuilds.
    let inlineFind = InlineFindModel()

    init() {
        inlineFind.resolveTarget = { [weak self] in self?.textView }
        inlineFind.presentReplace = { [weak self] query in
            guard self?.enterWriting(.command, focus: false) == true else { return }
            self?.textView?.presentFind(showingReplace: true, query: query)
        }
        inlineFind.presentFindBar = { [weak self] query in
            self?.textView?.presentFind(showingReplace: false, query: query)
            // Setting the bar's text doesn't search: go to the first match, as typing would
            DispatchQueue.main.async { self?.textView?.editorFindInteraction?.findNext() }
        }
    }

    /// Whether the writing partner is paused for this document (#112, #109). Kept here rather than
    /// in the editor's session, so switching between Source and Formatted keeps it.
    private(set) var partnerPaused = false
    /// Called when the partner pauses or resumes itself (the undo reminder's Pause button).
    var onPartnerPauseChange: ((Bool) -> Void)?
    var onRequestProPaywall: (() -> Void)?

    func setPartnerPaused(_ paused: Bool) {
        partnerPaused = paused
        textView?.writingPartner?.setPaused(paused, in: textView?.writingPartnerHost)
    }

    /// Warms the writing partner's on-device model, if the document is being written and the
    /// partner would use it: as it enters writing, and as the scene comes to the front.
    func prewarmWritingPartner() {
        textView?.writingPartner?.prewarmBandleaderIfNeeded(in: textView?.writingPartnerHost)
    }

    /// The partner's edits this session, on their Copyedit and Ghostwrite layers (#229).
    func partnerLayerEdits() -> [LayeredEdit] {
        guard let partner = textView?.writingPartner, let host = textView?.writingPartnerHost else { return [] }
        return partner.currentLayers(in: host).edits
    }

    /// Reverts the partner's edits `ids` as one undo step, leaving the person's typing alone.
    @discardableResult
    func revertPartnerEdits(_ ids: Set<Int>) -> Int {
        guard let partner = textView?.writingPartner, let host = textView?.writingPartnerHost else { return 0 }
        return partner.revertEdits(ids, in: host)
    }

    var selection: NSRange {
        textView?.markdownSelection ?? NSRange(location: 0, length: 0)
    }

    func apply(_ edit: MarkdownEdit, actionName: String) {
        textView?.applyMarkdownEdit(edit, actionName: actionName)
    }

    /// Raw-Markdown selection and hardware-keyboard focus captured when switching editors.
    private var pendingHandoff: (selection: NSRange, hadFocus: Bool)?

    func attach(_ textView: MarkdownEditingTextView) {
        let previous = self.textView
        let isNewEditor = previous !== textView
        let handoff: (selection: NSRange, hadFocus: Bool)?
        if isNewEditor {
            if let previous {
                handoff = (previous.markdownSelection, isWriting && previous.isFirstResponder)
                pendingHandoff = nil
            } else {
                handoff = pendingHandoff
                pendingHandoff = nil
            }
        } else {
            handoff = nil
        }

        self.textView = textView
        textView.controller = self
        if isNewEditor { inlineFind.targetDidChange() }
        if isNewEditor, let handoff {
            textView.setMarkdownSelection(handoff.selection)
            if handoff.hadFocus && isWriting {
                // Only while this is still the controller's editor: a quick switch back mustn't
                // give the keyboard to the editor that was left
                EditorViewRetainer<MarkdownEditingTextView>.restoreFocus(of: textView) { [weak self, weak textView] in
                    guard let self, let textView else { return false }
                    return self.textView === textView && self.isWriting
                }
            }
        }
        if activity?.wantsOpeningFocus == true {
            DispatchQueue.main.async { [weak self] in self?.takeOpeningFocusIfNeeded() }
        }
        if isNewEditor, let find = pendingFind {
            pendingFind = nil
            // Once the editor is in its window: the find bar attaches to it there
            DispatchQueue.main.async { [weak textView] in
                textView?.presentFind(showingReplace: find.showingReplace, query: find.query)
            }
        }
        if let partner = textView.writingPartner {
            if partner.isPaused != partnerPaused { partner.setPaused(partnerPaused, in: textView.writingPartnerHost) }
            partner.onPauseChange = { [weak self] paused in
                guard let self, paused != self.partnerPaused else { return }
                self.partnerPaused = paused
                self.onPartnerPauseChange?(paused)
            }
            partner.onRequestProPaywall = { [weak self] in
                self?.onRequestProPaywall?()
            }
        }
    }

    func detach(_ textView: MarkdownEditingTextView) {
        guard self.textView === textView else { return }
        pendingHandoff = (textView.markdownSelection, isWriting && textView.isFirstResponder)
        self.textView = nil
    }

    func focus() {
        textView?.becomeFirstResponder()
    }

    /// Gives a document that just opened for writing the keyboard (READING_AND_WRITING_PLAN.md
    /// section 1.3), once the editor is in a window whose scene is in the foreground and active:
    /// called when the text view moves into a window, when the editor attaches and when the scene
    /// becomes active. Only the scene showing this document's editor takes focus, so another iPad
    /// window keeps its own. With a hardware keyboard only the caret shows. The caret goes to the
    /// end of any text the new document already has (a shared note). Once per document: the model's
    /// `wantsOpeningFocus` is cleared, so folding an iPhone Duo doesn't take the keyboard again.
    func takeOpeningFocusIfNeeded(retries: Int = 10) {
        guard let activity, activity.wantsOpeningFocus, activity.isWriting,
              let textView, let scene = textView.window?.windowScene else { return }
        guard scene.activationState == .foregroundActive else {
            waitForActivation(of: scene)
            return
        }
        if !textView.isFirstResponder {
            if textView.selectedRange == NSRange(location: 0, length: 0) {
                textView.selectedRange = NSRange(location: textView.textStorage.length, length: 0)
            }
            guard textView.becomeFirstResponder() else {
                // Refused while SwiftUI is still putting the screen together (the window not yet
                // key, say): try again shortly
                if retries > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                        self?.takeOpeningFocusIfNeeded(retries: retries - 1)
                    }
                }
                return
            }
        }
        activity.openingFocusTaken()
        keepOpeningFocus(of: textView, until: Date().addingTimeInterval(1), checks: 4,
                         giveUp: Date().addingTimeInterval(10))
    }

    /// For a moment after taking opening focus, takes it back if the editor lost it while nothing
    /// else in the window has it: the keyboard process reports a document that just closed giving up
    /// the keyboard (opening a new note over another being written) a moment late, and UIKit then
    /// resigns the new editor too. Something else focused (a field the person tapped) is left alone.
    /// It lasts until `until` and for at least `checks` checks made with the editor in an active
    /// window: on a busy device or CI runner a stalled main thread can make the clock run out in
    /// one check, and a check made while the editor is out of its window (an iPhone Duo folding) or
    /// the scene isn't active waits rather than ending the guard (GOTCHAS #156). `giveUp` bounds it.
    private func keepOpeningFocus(of textView: MarkdownEditingTextView, until: Date, checks: Int, giveUp: Date) {
        guard checks > 0 || Date() < until, Date() < giveUp else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak textView] in
            guard let self, let textView, self.textView === textView, self.isWriting else { return }
            var checks = checks
            if let window = textView.window, window.windowScene?.activationState == .foregroundActive {
                checks -= 1
                if !textView.isFirstResponder, window.firstResponderView == nil {
                    textView.becomeFirstResponder()
                }
            }
            self.keepOpeningFocus(of: textView, until: until, checks: checks, giveUp: giveUp)
        }
    }

    /// Waiting for the scene showing the editor to come to the foreground, to take opening focus
    /// then. UIKit's notification rather than SwiftUI's `scenePhase`, which a hosted screen
    /// outside `DocumentGroup` (the tests') doesn't always see change.
    private nonisolated(unsafe) var sceneActivationObserver: NSObjectProtocol?

    private func waitForActivation(of scene: UIScene) {
        guard sceneActivationObserver == nil else { return }
        sceneActivationObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: scene, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let observer = self.sceneActivationObserver { NotificationCenter.default.removeObserver(observer) }
                self.sceneActivationObserver = nil
                self.takeOpeningFocusIfNeeded()
            }
        }
    }

    /// Moves the document into writing for `trigger` before it edits (READING_AND_WRITING_PLAN.md
    /// section 1.2), through the editor on screen, so a trigger with no selection to act on gets a
    /// caret on the first fully visible line. `focus` makes the editor first responder as it
    /// enters writing. Returns false when the document can't be written, so the trigger stops.
    @discardableResult
    func enterWriting(_ trigger: WritingTrigger, focus: Bool) -> Bool {
        if let textView { return textView.enterWriting(trigger, focus: focus) }
        return activity?.enterWriting(trigger) ?? true
    }

    // MARK: Find and replace (#271)

    /// Called when the find bar's search has matches it can't show (inside tables and images in
    /// Formatted) or Replace All skipped some; nil when there's nothing to say. Set by the hosting view.
    var onFindHintChange: ((EditorFindHint?) -> Void)?
    /// A search to start in the next editor that attaches ("Show in Source").
    private var pendingFind: (query: String, showingReplace: Bool)?

    // MARK: Undo (#377)

    /// Undoes in the editor on screen, as ⌘Z does.
    func undo() {
        guard let manager = textView?.undoManager, manager.canUndo else { return }
        manager.undo()
    }

    /// Redoes in the editor on screen, as ⇧⌘Z does.
    func redo() {
        guard let manager = textView?.undoManager, manager.canRedo else { return }
        manager.redo()
    }

    /// Shows the find bar (with Replace when `showingReplace`) in the editor on screen.
    func presentFind(showingReplace: Bool) {
        textView?.presentFind(showingReplace: showingReplace)
    }

    /// Find: the toolbar's search field where the toolbar shows it (#394), the find bar elsewhere.
    func find() {
        if inlineFind.isHosted {
            inlineFind.begin()
        } else {
            presentFind(showingReplace: false)
        }
    }

    /// Searches for `query` in the editor that attaches next, once it's on screen.
    func presentFindInNextEditor(query: String, showingReplace: Bool) {
        pendingFind = (query, showingReplace)
    }

    /// Editor coordinators (with their text views), one per editor kind, kept for as long as the
    /// document is open. SwiftUI rebuilds an editor whenever its container changes (the outline
    /// split view coming and going with the size class when an iPhone Duo opens or closes); the
    /// rebuilt editor takes the same text view back, with its caret, scroll offset, focus and
    /// undo stack (#65). The controller owns the coordinators, they own the text views, and the
    /// text views refer back weakly, so everything goes with the document.
    private var retainedEditors: [ObjectIdentifier: AnyObject] = [:]

    func retainedEditor<Coordinator: AnyObject>(_ type: Coordinator.Type) -> Coordinator? {
        retainedEditors[ObjectIdentifier(type)] as? Coordinator
    }

    func retainEditor<Coordinator: AnyObject>(_ coordinator: Coordinator) {
        retainedEditors[ObjectIdentifier(Coordinator.self)] = coordinator
    }

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {
        if let sceneActivationObserver { NotificationCenter.default.removeObserver(sceneActivationObserver) }
    }
}

/// Counts the times any text view or text field in the app starts editing, so a text view taken
/// down with the keyboard can tell, when it's put back, whether anything has taken the keyboard
/// since (`EditorViewRetainer.reattached`).
@MainActor
enum EditingGeneration {
    private(set) static var current = 0
    private static var observers: [NSObjectProtocol] = []

    static func startCounting() {
        guard observers.isEmpty else { return }
        observers = [UITextView.textDidBeginEditingNotification, UITextField.textDidBeginEditingNotification].map {
            // No queue: counted as it's posted (on the main thread), not afterwards
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { current &+= 1 }
            }
        }
    }
}

/// Holds an editor's text view across SwiftUI rebuilding the editor (see
/// `IOSEditorController.retainedEditor`).
@MainActor
final class EditorViewRetainer<TextView: MarkdownEditingTextView> {
    private var textView: TextView?
    private var key: AnyHashable?
    /// The `EditingGeneration` when the text view was taken down while it had the keyboard.
    private var dismantledWhileFocused: Int?
    /// Hosts the text view is in: SwiftUI can make the new host before taking down the old one.
    private var hosts = 0
    /// Counts rebuilds (a reattach, or the last host going). A focus restore stops once there's
    /// been another: on a busy device or CI runner it can still be retrying when the person puts
    /// the keyboard away and the editor is rebuilt, and gave the keyboard back (GOTCHAS #159).
    private var rebuilds = 0

    func keep(_ textView: TextView, key: AnyHashable?) {
        self.textView = textView
        self.key = key
        dismantledWhileFocused = nil
        hosts = 1
    }

    /// The kept text view, once it has one.
    var keptTextView: TextView? { textView }

    /// Whether the kept text view still shows `text` under the same `key`, so its editor can be
    /// taken back whole. One that has fallen behind the document (edited in the other editor
    /// meanwhile) isn't: replacing its text would leave undo actions pointing at text that's gone.
    func canReuse(showing text: String, key: AnyHashable?, current: (TextView) -> String) -> Bool {
        guard let textView else { return false }
        return self.key == key && current(textView) == text
    }

    func dismantled(_ textView: TextView) {
        EditingGeneration.startCounting()
        hosts = max(hosts - 1, 0)
        // Already in its new host (made first), which took care of the keyboard
        guard hosts == 0 else { return }
        rebuilds += 1
        if textView.isFirstResponder { dismantledWhileFocused = EditingGeneration.current }
    }

    /// Gives the keyboard back to a reused text view that had it when its old host went away (or
    /// still has it, if the new host was made first). "Had it" means nothing has started editing
    /// since it was taken down, not that it went less than a second ago: on a busy device or CI
    /// runner the new host can take longer than that to be made (GOTCHAS #156). Only while the
    /// text view is editable, so a document that went to reading meanwhile doesn't take it.
    func reattached(_ textView: TextView) {
        let hadFocus = textView.isFirstResponder || dismantledWhileFocused == EditingGeneration.current
        dismantledWhileFocused = nil
        hosts += 1
        rebuilds += 1
        guard hadFocus else { return }
        let rebuild = rebuilds
        Self.restoreFocus(of: textView) { [weak self, weak textView] in
            (textView?.isEditable ?? false) && self?.rebuilds == rebuild
        }
    }

    /// Keeps giving the keyboard back for a moment (`duration`) once the text view is in a window:
    /// the old host can take it away after the new one is built. The moment starts when the text
    /// view first has a window, not when this is called: SwiftUI puts a new or reused editor into
    /// the window some time after making it, and on a busy device or CI runner that alone can take
    /// longer than the moment, which left the editor without the keyboard (GOTCHAS #156). It waits
    /// for a window for up to `windowWait`, and makes at least `minimumTries` tries once in one, so
    /// a stalled main thread can't use the moment up in a single try. `while` stops it early (the
    /// controller moved on to another editor).
    static func restoreFocus(
        of textView: TextView,
        duration: TimeInterval = 1,
        windowWait: TimeInterval = 10,
        minimumTries: Int = 10,
        while stillWanted: @escaping @MainActor () -> Bool = { true }
    ) {
        scheduleRestore(of: textView, duration: duration, minimumTries: minimumTries,
                        giveUpWithoutWindow: Date().addingTimeInterval(windowWait),
                        inWindowUntil: nil, tries: 0, stillWanted: stillWanted)
    }

    private static func scheduleRestore(
        of textView: TextView, duration: TimeInterval, minimumTries: Int,
        giveUpWithoutWindow: Date, inWindowUntil: Date?, tries: Int,
        stillWanted: @escaping @MainActor () -> Bool
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak textView] in
            guard let textView, stillWanted() else { return }
            var deadline = inWindowUntil
            var tries = tries
            if textView.window != nil {
                // A sheet over the editor keeps the keyboard down: UIKit gives it back when the
                // sheet goes, and taking it now puts the keyboard over the sheet (GOTCHAS #165)
                guard !textView.isCoveredByPresentation else { return }
                let until = deadline ?? Date().addingTimeInterval(duration)
                deadline = until
                tries += 1
                if !textView.isFirstResponder { textView.restoreFocusAfterMove() }
                guard Date() < until || tries < minimumTries else { return }
            } else if let until = deadline {
                // Out of its window again after being in one (taken down meanwhile)
                guard Date() < until else { return }
            } else {
                guard Date() < giveUpWithoutWindow else { return }
            }
            scheduleRestore(of: textView, duration: duration, minimumTries: minimumTries,
                            giveUpWithoutWindow: giveUpWithoutWindow, inWindowUntil: deadline,
                            tries: tries, stillWanted: stillWanted)
        }
    }

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {}
}

/// A TextKit 1 UITextView (the same text system as the macOS editor) with Markdown editing aids.
/// Subclasses map selections and edits between the view's storage and the raw Markdown.
/// Make one with `makeTextKit1()` or `init(frame:textContainer:)`, never
/// `init(usingTextLayoutManager:)`, which skips this class's stored-property defaults (GOTCHAS #146).
class MarkdownEditingTextView: UITextView {
    /// A TextKit 1 text view built through a designated initialiser, so its stored properties get
    /// their defaults. UIKit's `init(usingTextLayoutManager: false)` (`+textViewUsingTextLayoutManager:`)
    /// makes the view without calling an initialiser this class overrides, so every default here was
    /// left zeroed: `panelAtResign` read as `.insert(target: 0)`, and the Source editor brought up
    /// the Insert panel the first time it took the keyboard (GOTCHAS #146).
    static func makeTextKit1() -> MarkdownEditingTextView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        return MarkdownEditingTextView(frame: .zero, textContainer: container)
    }

    fileprivate(set) weak var controller: IOSEditorController?
    private var formattingBarEnabled: Bool?
    /// Set while a Markdown edit replaces text, so the delegate doesn't intercept the replacement.
    var isApplyingEdit = false
    /// The document's flavour, for finding links (Slack mrkdwn writes them as `<url|text>`).
    var flavor: MarkdownFlavor = .github {
        didSet {
            guard oldValue != flavor else { return }
            // The Insert button comes and goes with Slack mrkdwn, which has none of its blocks
            if (oldValue == .slack) != (flavor == .slack) { rebuildFormattingBarItems() }
            refreshFormattingBarState()
        }
    }
    /// The document's file URL, for resolving relative and `[[wiki]]` note links in its folder.
    var baseURL: URL?
    /// The writing partner and this editor as its host, set by the editor's coordinator (#109).
    weak var writingPartner: WritingPartnerSession?
    weak var writingPartnerHost: IOSWritingPartnerHost?
    /// Store for the recently used format commands shown in the keyboard bar.
    var recentFormats: RecentFormatCommands = .shared {
        didSet {
            observeRecentFormats()
            rebuildFormattingBarItems()
        }
    }
    private nonisolated(unsafe) var recentsObserver: NSObjectProtocol?
    private nonisolated(unsafe) var windowKeyObserver: NSObjectProtocol?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        observeRecentFormats()
        installFind()
        installWritingTriggers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeRecentFormats()
        installFind()
        installWritingTriggers()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let windowKeyObserver {
            NotificationCenter.default.removeObserver(windowKeyObserver)
            self.windowKeyObserver = nil
        }
        guard let window else { return }
        windowKeyObserver = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.writingPartner?.prewarmBandleaderIfNeeded(in: self?.writingPartnerHost)
            }
        }
        // Opening a document doesn't warm the partner's model: entering writing does (PR 9), and
        // so does the window becoming key while the document is being written
        claimHardwareKeysWhileReading()
        // A new document's editor takes the keyboard once it's on screen (plan section 1.3)
        if controller?.activity?.wantsOpeningFocus == true {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.controller?.textView === self else { return }
                self.controller?.takeOpeningFocusIfNeeded()
            }
        }
    }

    nonisolated deinit {
        if let recentsObserver {
            NotificationCenter.default.removeObserver(recentsObserver)
        }
        if let windowKeyObserver {
            NotificationCenter.default.removeObserver(windowKeyObserver)
        }
        if let storageObserver {
            NotificationCenter.default.removeObserver(storageObserver)
        }
        if let keyboardObserver {
            NotificationCenter.default.removeObserver(keyboardObserver)
        }
    }

    // MARK: Reading position across width and size-class changes (#65)

    /// The character at the top of the view and how far into its line the view is scrolled, so a
    /// width change (an iPhone Duo opening or closing, a window resizing) keeps the same text at
    /// the top instead of the same pixel offset, which shows other text once the lines rewrap.
    private var readingAnchor: (character: Int, intoLine: CGFloat)?
    /// The width and top inset `readingAnchor` was measured at; scrolls at another geometry
    /// (mid-resize, mid-move between hosts) aren't recorded.
    private var readingAnchorGeometry = ReadingGeometry(width: 0, insetTop: 0)
    private var isRestoringReadingPosition = false
    /// Set when the frame is about to change width, until the next layout at a real width restores
    /// the anchor. SwiftUI moving the view into a new host after a size-class change (an iPhone
    /// Duo opening or closing) sets its width to 0 and back, and UITextView then "restores" its
    /// own scroll position from estimated line heights, which lands on other text; those offsets
    /// mustn't be recorded as the anchor, and the anchor must be restored though the width ends
    /// where it started.
    private var isAwaitingReadingRestore = false

    private struct ReadingGeometry: Equatable {
        var width: CGFloat
        /// `adjustedContentInset.top`: the split view's detail column and the bare document screen
        /// have different bars, and UIKit keeps the pixel offset when the inset changes.
        var insetTop: CGFloat

        func matches(_ other: ReadingGeometry) -> Bool {
            abs(width - other.width) < 0.5 && abs(insetTop - other.insetTop) < 0.5
        }
    }

    private var readingGeometry: ReadingGeometry {
        ReadingGeometry(width: bounds.width, insetTop: adjustedContentInset.top)
    }

    override var contentOffset: CGPoint {
        didSet { recordReadingAnchor() }
    }

    override var frame: CGRect {
        willSet { noteWidthChange(to: newValue.width) }
    }

    override var bounds: CGRect {
        willSet { noteWidthChange(to: newValue.width) }
    }

    private func noteWidthChange(to width: CGFloat) {
        if abs(width - bounds.width) >= 0.5 { isAwaitingReadingRestore = true }
    }

    override func adjustedContentInsetDidChange() {
        super.adjustedContentInsetDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        keepReadingPositionAcrossWidthChange()
        inlineFindHighlights?.layoutIfWidthChanged(in: self)
    }

    /// Restores the reading position once the width or top inset has changed. Called after layout
    /// (subclasses that change insets after `super.layoutSubviews()` get a second pass on the next
    /// run loop).
    func keepReadingPositionAcrossWidthChange() {
        let geometry = readingGeometry
        guard geometry.width > 0, isAwaitingReadingRestore || !geometry.matches(readingAnchorGeometry) else { return }
        let isFirstLayout = readingAnchorGeometry.width == 0
        readingAnchorGeometry = geometry
        isAwaitingReadingRestore = false
        // While typing, UIKit scrolls the caret into view as the text reflows, which is what the
        // person wants to see. Reading with a hardware keyboard also makes the editor first
        // responder (no caret, GOTCHAS #132), and that keeps the reading position (GOTCHAS #154).
        guard !isFirstLayout, let anchor = readingAnchor, !(isFirstResponder && !isReading) else {
            recordReadingAnchor()
            return
        }
        isRestoringReadingPosition = true
        scrollToReadingAnchor(anchor)
        // Insets, the readable column and restyling can still move the text this run loop
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.readingGeometry.matches(geometry) { self.scrollToReadingAnchor(anchor) }
            self.isRestoringReadingPosition = false
            self.recordReadingAnchor()
        }
    }

    private func recordReadingAnchor() {
        guard !isRestoringReadingPosition, !isAwaitingReadingRestore, bounds.width > 0,
              readingGeometry.matches(readingAnchorGeometry) else { return }
        let top = contentOffset.y + adjustedContentInset.top - textContainerInset.top
        guard top > 1, layoutManager.numberOfGlyphs > 0 else {
            // At the top: a width change keeps it at the top
            readingAnchor = nil
            return
        }
        let glyph = layoutManager.glyphIndex(for: CGPoint(x: 0, y: top), in: textContainer)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        readingAnchor = (layoutManager.characterIndexForGlyph(at: glyph), max(0, top - line.minY))
    }

    private func scrollToReadingAnchor(_ anchor: (character: Int, intoLine: CGFloat)) {
        let length = textStorage.length
        guard length > 0 else { return }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(anchor.character, length - 1))
        layoutManager.ensureLayout(forGlyphRange: NSRange(location: 0, length: glyph + 1))
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let target = line.minY + min(anchor.intoLine, line.height) + textContainerInset.top - adjustedContentInset.top
        let maxY = max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
        let y = min(max(target, -adjustedContentInset.top), maxY)
        if abs(contentOffset.y - y) > 0.5 { contentOffset.y = y }
    }

    private func observeRecentFormats() {
        if let recentsObserver {
            NotificationCenter.default.removeObserver(recentsObserver)
        }
        let defaults = recentFormats.defaults
        recentsObserver = NotificationCenter.default.addObserver(
            forName: RecentFormatCommands.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rebuildFormattingBarItems()
            }
        }
    }

    /// The selection in raw-Markdown offsets.
    var markdownSelection: NSRange { selectedRange }

    /// Moves the selection to `rawSelection` (in raw-Markdown UTF-16 offsets), clamped to the text.
    func setMarkdownSelection(_ rawSelection: NSRange) {
        let length = (text as NSString?)?.length ?? 0
        let location = min(max(0, rawSelection.location), length)
        let clampedLength = min(max(0, rawSelection.length), length - location)
        selectedRange = NSRange(location: location, length: clampedLength)
    }

    /// The document as raw Markdown.
    var markdownText: String { text ?? "" }

    /// Applies a whole-document rewrite as one undoable edit and selects `edit.selection`.
    func applyMarkdownEdit(_ edit: MarkdownEdit, actionName: String) {
        applyMinimalEdit(edit, actionName: actionName)
        delegate?.textViewDidChange?(self)
        refreshFormattingBarState()
    }

    /// Replaces only the span that differs with `edit.text`, through `UITextInput` so it is
    /// undoable, then selects `edit.selection`. Offsets are the view's own (storage) offsets.
    func applyMinimalEdit(_ edit: MarkdownEdit, actionName: String) {
        let old = text as NSString? ?? ""
        let new = edit.text as NSString
        var prefix = 0
        let maxPrefix = min(old.length, new.length)
        while prefix < maxPrefix, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < old.length - prefix, suffix < new.length - prefix,
              old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        let oldRange = NSRange(location: prefix, length: old.length - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        replaceUndoably(oldRange, with: replacement, actionName: actionName)
        let length = (text as NSString? ?? "").length
        let location = min(edit.selection.location, length)
        selectedRange = NSRange(location: location, length: min(edit.selection.length, length - location))
        scrollRangeToVisible(selectedRange)
    }

    /// The replacement `replaceUndoably` is making, while it makes it.
    private var applyingReplacement: (range: NSRange, text: String)?
    /// Prevents UIKit from re-entering `replace(_:withText:)` with smart punctuation during our own edit.
    private var isInOwnReplace = false

    override func replace(_ range: UITextRange, withText text: String) {
        guard !isInOwnReplace else { return }
        super.replace(range, withText: text)
    }

    /// Whether a change the delegate is asked about is allowed: anything, except while Swash makes
    /// its own replacement, when only that replacement is. Once a text field with smart punctuation
    /// has had the keyboard (the find bar's), UIKit follows `replace(_:withText:)` with its own
    /// changes through the delegate, whatever this view's `smartDashesType`: a table's `---` rule
    /// became `—` (GOTCHAS #126).
    func isOwnEditChange(_ range: NSRange, replacement: String) -> Bool {
        guard let applying = applyingReplacement else { return true }
        return applying.range == range && applying.text == replacement
    }

    /// Replaces a storage range through `UITextInput`, registering one undo step.
    func replaceUndoably(_ range: NSRange, with replacement: String, actionName: String) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end) else { return }
        isApplyingEdit = true
        applyingReplacement = (range, replacement)
        isInOwnReplace = true
        defer {
            isInOwnReplace = false
            isApplyingEdit = false
            applyingReplacement = nil
        }
        undoManager?.beginUndoGrouping()
        super.replace(textRange, withText: replacement)
        undoManager?.setActionName(actionName)
        undoManager?.endUndoGrouping()
    }

    /// Ends any active keyboard typing undo group without changing the selection (GOTCHAS #78, #102).
    func breakUndoCoalescing() {
        inputDelegate?.selectionWillChange(self)
        inputDelegate?.selectionDidChange(self)
    }

    // MARK: Paste & Image Insertion

    /// Maps a text-storage offset to a raw-Markdown offset (overridden by `StyledUITextView`).
    func rawOffset(forStorageOffset offset: Int) -> Int { offset }

    /// Maps a text-storage range to a raw-Markdown range (overridden by `StyledUITextView`).
    func rawRange(forStorageRange range: NSRange) -> NSRange { range }

    /// The current raw Markdown text in the editor (overridden by `StyledUITextView`).
    func currentRawText() -> String { text ?? "" }

    var presenterViewController: UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController { return vc }
            responder = next
        }
        return window?.rootViewController
    }

    /// Inserts `markdown` at `rawRange` (or the current selection) as one undoable edit,
    /// suppressing Writing Partner warnings. Overridden by `StyledUITextView`.
    func insertPastedOrDroppedMarkdown(_ markdown: String, atRawRange rawRange: NSRange?, actionName: String) {
        let currentLength = (text as NSString).length
        let target: NSRange
        if let rawRange {
            let loc = max(0, min(rawRange.location, currentLength))
            let len = max(0, min(rawRange.length, currentLength - loc))
            target = NSRange(location: loc, length: len)
        } else {
            target = selectedRange
        }
        if writingPartnerHost != nil {
            writingPartner?.isPasting = true
        }
        defer { writingPartner?.isPasting = false }
        guard delegate?.textView?(self, shouldChangeTextIn: target, replacementText: markdown) ?? true else { return }
        replaceUndoably(target, with: markdown, actionName: actionName)
        delegate?.textViewDidChange?(self)
        refreshFormattingBarState()
        scrollRangeToVisible(selectedRange)
    }

    /// Saves and inserts images from `pasteboard` when it holds image data (and not text or Swash Markdown).
    func insertImages(from pasteboard: UIPasteboard) -> Bool {
        guard IOSImageInsertion.hasPasteableImages(on: pasteboard) else { return false }
        let selectionRawRange = rawRange(forStorageRange: selectedRange)
        let documentURL = baseURL
        Task { @MainActor [weak self] in
            guard let items = await IOSImageInsertion.loadPasteboardItems(from: pasteboard), !items.isEmpty else { return }
            guard let self else { return }
            let actionName = items.count == 1 ? "Add Image" : "Add Images"
            IOSImageInsertion.storeAndFormat(items, documentURL: documentURL, presenter: self.presenterViewController) { [weak self] markdown in
                guard let self, let markdown else { return }
                self.insertPastedOrDroppedMarkdown(markdown, atRawRange: selectionRawRange, actionName: actionName)
            }
        }
        return true
    }

    /// Loads dropped image `NSItemProvider`s off the main thread, saves them beside `baseURL`,
    /// and inserts their Markdown links at the position matching `rawOffset`.
    func handleImageDrop(providers: [NSItemProvider], atRawOffset rawOffset: Int) {
        guard !providers.isEmpty else { return }
        let documentURL = baseURL
        let snapshotText = currentRawText()
        Task { @MainActor [weak self] in
            let items = await IOSImageInsertion.loadItems(from: providers)
            guard !items.isEmpty, let self else { return }
            let actionName = items.count == 1 ? "Add Image" : "Add Images"
            IOSImageInsertion.storeAndFormat(items, documentURL: documentURL, presenter: self.presenterViewController) { [weak self] markdown in
                guard let self, let markdown else { return }
                let adjusted = IOSImageInsertion.adjustedOffset(rawOffset, from: snapshotText, to: self.currentRawText())
                self.insertPastedOrDroppedMarkdown(markdown, atRawRange: NSRange(location: adjusted, length: 0), actionName: actionName)
            }
        }
    }

    override func paste(_ sender: Any?) {
        guard enterWriting(.paste, focus: true) else { return }
        if insertImages(from: .general) { return }
        performTrackedPaste { super.paste(sender) }
    }

    override func pasteAndMatchStyle(_ sender: Any?) {
        guard enterWriting(.paste, focus: true) else { return }
        performTrackedPaste { super.pasteAndMatchStyle(sender) }
    }

    /// UITextView offers Paste only while editable. While reading it's offered when there's text or
    /// an image to paste, and pasting enters writing first (READING_AND_WRITING_PLAN.md 1.2).
    /// Also returns true while editable when the pasteboard holds only images (plain-text UITextView
    /// otherwise hides Paste for image-only clipboards).
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) {
            if !isEditable {
                guard controller?.activity?.canWrite == true else { return false }
                let pasteboard = UIPasteboard.general
                return pasteboard.hasStrings || IOSImageInsertion.hasPasteableImages(on: pasteboard)
            }
            if IOSImageInsertion.hasPasteableImages(on: .general) {
                return true
            }
        }
        if !isEditable, controller?.activity?.canWrite == true,
           action == #selector(pasteAndMatchStyle(_:)) {
            return UIPasteboard.general.hasStrings
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// UITextView's own paste reaches the delegate later, after `isPasting` would be reset, so
    /// plain text is pasted here as one undo step; anything else goes to UIKit untracked. A
    /// programmatic replace skips the delegate (GOTCHAS #68), so it's asked first, as the keyboard
    /// does (GOTCHAS #131).
    private func performTrackedPaste(_ body: () -> Void) {
        guard let partner = writingPartner, writingPartnerHost != nil,
              let text = UIPasteboard.general.string, !text.isEmpty, let range = selectedTextRange else {
            body()
            return
        }
        partner.isPasting = true
        defer { partner.isPasting = false }
        guard delegate?.textView?(self, shouldChangeTextIn: selectedRange, replacementText: text) ?? true else { return }
        undoManager?.beginUndoGrouping()
        replace(range, withText: text)
        undoManager?.setActionName("Paste")
        undoManager?.endUndoGrouping()
        scrollRangeToVisible(selectedRange)
    }

    // MARK: Hardware keyboard

    override var keyCommands: [UIKeyCommand]? {
        let indent = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(indentLine))
        let outdent = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(outdentLine))
        indent.wantsPriorityOverSystemBehavior = true
        outdent.wantsPriorityOverSystemBehavior = true
        var commands = (super.keyCommands ?? []) + [indent, outdent]
        if isShowingInsertPanel {
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleInsertPanelEscape))
            escape.wantsPriorityOverSystemBehavior = true
            commands.append(escape)
        } else if let partner = writingPartner, partner.hasActiveIntroduction || partner.hasActiveUndoReminder
            || partner.hasActiveSuggestion || !partner.suggestions.isEmpty {
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(dismissPartner))
            escape.wantsPriorityOverSystemBehavior = true
            commands.append(escape)
        }
        if writingPartner?.hasActiveSuggestion == true {
            let accept = UIKeyCommand(input: "\r", modifierFlags: .alternate, action: #selector(acceptPartnerSuggestion))
            accept.discoverabilityTitle = "Accept Suggestion"
            commands.append(accept)
        }
        return commands + findKeyCommands + insertKeyCommands
    }

    private var insertKeyCommands: [UIKeyCommand] {
        guard isEditable, offersInsertPanel else { return [] }
        let insert = UIKeyCommand(title: "Insert", action: #selector(handleInsertPanelKeyCommand), input: "/", modifierFlags: .command)
        insert.wantsPriorityOverSystemBehavior = true
        return [insert]
    }

    @objc func handleInsertPanelKeyCommand() {
        guard isEditable, offersInsertPanel else { return }
        toggleInsertPanel()
    }

    @objc func handleInsertPanelEscape() {
        dismissInsertPanel(restoreFocus: true)
    }

    // MARK: Find and replace (#271)

    /// The find bar. Not UITextView's own (`isFindInteractionEnabled`): its `UITextSearching`
    /// methods are declared in a Swift extension, so a subclass can't override them, and replacing
    /// must go through the editor's edit path, skip hidden markers and be one undo step (GOTCHAS #126).
    private(set) var editorFindInteraction: UIFindInteraction?
    /// The find bar's searchable object and session delegate (the interaction holds it weakly).
    private(set) var textSearcher: EditorTextSearcher?
    private nonisolated(unsafe) var storageObserver: NSObjectProtocol?
    private var isFindRefreshScheduled = false
    /// The toolbar search's highlights (#394), while it runs.
    var inlineFindHighlights: InlineFindHighlights?

    /// UITextView's find actions (`find(_:)`, the system's Find menu items) present this one.
    override var findInteraction: UIFindInteraction? { editorFindInteraction }

    private func installFind() {
        let searcher = EditorTextSearcher(textView: self)
        let interaction = UIFindInteraction(sessionDelegate: searcher)
        addInteraction(interaction)
        textSearcher = searcher
        editorFindInteraction = interaction
        // Edits while the bar is up move or remove matches: search again once they've landed
        storageObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: textStorage, queue: .main
        ) { [weak self] notification in
            let characters = (notification.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) ?? true
            MainActor.assumeIsolated {
                if characters {
                    self?.scheduleFindRefresh()
                    self?.controller?.inlineFind.textDidChange()
                }
            }
        }
    }

    private func scheduleFindRefresh() {
        guard editorFindInteraction?.activeFindSession != nil, !isFindRefreshScheduled else { return }
        isFindRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isFindRefreshScheduled = false
            self.editorFindInteraction?.activeFindSession?.invalidateFoundResults()
        }
    }

    /// ⌘F, ⌥⌘F, ⌘G and ⇧⌘G, as on the Mac. Not ⌘E (Use Selection for Find there): the format
    /// manifest gives it to Inline Code.
    private var findKeyCommands: [UIKeyCommand] {
        guard editorFindInteraction != nil else { return [] }
        let find = UIKeyCommand(title: "Find", action: #selector(showFindNavigator), input: "f", modifierFlags: .command)
        let replace = UIKeyCommand(title: "Find and Replace", action: #selector(showFindAndReplaceNavigator), input: "f", modifierFlags: [.command, .alternate])
        let next = UIKeyCommand(title: "Find Next", action: #selector(findNextMatch), input: "g", modifierFlags: .command)
        let previous = UIKeyCommand(title: "Find Previous", action: #selector(findPreviousMatch), input: "g", modifierFlags: [.command, .shift])
        for command in [find, replace, next, previous] { command.wantsPriorityOverSystemBehavior = true }
        return [find, replace, next, previous]
    }

    @objc private func showFindNavigator() {
        guard let controller, controller.inlineFind.isHosted else { return presentFind(showingReplace: false) }
        controller.inlineFind.begin(query: selectedSearchText)
    }

    @objc private func showFindAndReplaceNavigator() {
        if let inline = controller?.inlineFind, inline.isActive {
            return inline.showReplace()
        }
        presentFind(showingReplace: true)
    }

    /// The selection, as a search, when it's a short run of text on one line.
    private var selectedSearchText: String? {
        guard selectedRange.length > 0, selectedRange.length <= 200 else { return nil }
        let text = textStorage.attributedSubstring(from: selectedRange).string
        return text.contains(where: \.isNewline) ? nil : text
    }

    @objc private func findNextMatch() {
        if let inline = controller?.inlineFind, inline.isActive { return inline.next() }
        guard let interaction = editorFindInteraction else { return }
        guard interaction.activeFindSession != nil else { return presentFind(showingReplace: false) }
        interaction.findNext()
    }

    @objc private func findPreviousMatch() {
        if let inline = controller?.inlineFind, inline.isActive { return inline.previous() }
        guard let interaction = editorFindInteraction else { return }
        guard interaction.activeFindSession != nil else { return presentFind(showingReplace: false) }
        interaction.findPrevious()
    }

    /// Shows the find bar, searching for `query` if given (otherwise the last search).
    func presentFind(showingReplace: Bool, query: String? = nil) {
        guard let interaction = editorFindInteraction else { return }
        // One search at a time: the toolbar's field closes as the bar opens
        controller?.inlineFind.end(focusEditor: false)
        if let query { interaction.searchText = query }
        interaction.presentFindNavigator(showingReplace: showingReplace)
    }

    /// What the find bar can't show for the current search; reported to the controller.
    var findHint: EditorFindHint? {
        didSet {
            if oldValue != findHint { controller?.onFindHintChange?(findHint) }
        }
    }

    /// Storage ranges of `query`, as the find bar's options ask.
    func findMatches(of query: String, options: UITextSearchOptions?) -> [NSRange] {
        EditorFind.matches(of: query, in: textStorage.string as NSString,
                           options: options?.stringCompareOptions ?? [.caseInsensitive],
                           wordMatch: options.map { EditorFindWordMatch($0.wordMatchMethod) } ?? .contains)
    }

    /// Whether a storage range may be replaced: not across a hidden marker or an attachment.
    func canReplaceFoundRange(_ range: NSRange) -> Bool {
        !EditorFind.crossesHiddenMarker(range, in: textStorage)
    }

    /// Replaces storage `ranges` with `replacement` as one undo step, leaving the caret after the
    /// last one, then tells the editor (`didReplaceFoundText`), which updates the binding and, in
    /// Formatted, restyles the blocks touched. Ranges that would cross a hidden marker are left
    /// alone; returns how many were.
    ///
    /// Each match is its own small replacement, not one edit from the first to the last: that span
    /// would expand the tables and images between them into their source, and the restyle that
    /// collapses them again changes the storage under the undo step, so undoing it went out of
    /// bounds (GOTCHAS #126).
    @discardableResult
    func replaceFoundRanges(_ ranges: [NSRange], with replacement: String, actionName: String) -> Int {
        let replaceable = ranges.filter(canReplaceFoundRange).sorted { $0.location < $1.location }
        let skipped = ranges.count - replaceable.count
        guard !replaceable.isEmpty else { return skipped }
        undoManager?.beginUndoGrouping()
        for range in replaceable.reversed() {
            replaceUndoably(range, with: replacement, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        undoManager?.endUndoGrouping()
        let added = (replacement as NSString).length
        let shift = replaceable.dropLast().reduce(0) { $0 + added - $1.length }
        let caret = min(replaceable[replaceable.count - 1].location + shift + added, textStorage.length)
        selectedRange = NSRange(location: caret, length: 0)
        didReplaceFoundText()
        return skipped
    }

    /// Find's replacements landed in the storage: the document follows them.
    func didReplaceFoundText() {
        delegate?.textViewDidChange?(self)
        refreshFormattingBarState()
    }

    /// The find bar's search ran: note what it can't show (matches inside tables and images).
    func noteSearch(_ query: String, options: UITextSearchOptions) {
        let inAttachments = EditorFind.attachmentMatches(of: query, in: textStorage,
                                                         options: options.stringCompareOptions, wordMatch: EditorFindWordMatch(options.wordMatchMethod))
        var hint = EditorFindHint(query: query, tables: inAttachments.tables, images: inAttachments.images)
        // A Replace All's skipped count stands until the search changes
        if let old = findHint, old.query == query { hint.skipped = old.skipped }
        findHint = hint.isEmpty ? nil : hint
    }

    /// Replace All ran, leaving `skipped` matches that cross hidden formatting.
    func noteReplaceAll(_ query: String, skipped: Int) {
        var hint = findHint ?? EditorFindHint(query: query)
        hint.query = query
        hint.skipped = skipped
        findHint = hint.isEmpty ? nil : hint
    }

    // MARK: Writing partner

    /// Tab accepts the partner's suggestion at the caret (as on the Mac) before it indents.
    @discardableResult
    func acceptPartnerSuggestionAtCaret() -> Bool {
        guard let partner = writingPartner, let host = writingPartnerHost else { return false }
        if partner.hasActiveSuggestion {
            partner.acceptActiveSuggestion()
            return true
        }
        return partner.acceptSuggestionAtCaret(in: host)
    }

    @objc private func acceptPartnerSuggestion() {
        acceptPartnerSuggestionAtCaret()
    }

    /// Esc: closes the partner's note, or dismisses the suggestion at the caret.
    @objc private func dismissPartner() {
        guard let partner = writingPartner, let host = writingPartnerHost else { return }
        if partner.dismissIntroduction(in: host) { return }
        if partner.dismissUndoReminder(in: host) { return }
        if partner.hasActiveSuggestion {
            partner.dismissActiveSuggestion()
            return
        }
        partner.dismissSuggestion(in: host)
    }

    /// The partner's actions for the edit menu: a suggestion at the caret, the marks to check.
    func writingPartnerMenu() -> UIMenu? {
        guard let partner = writingPartner, let host = writingPartnerHost else { return nil }
        var actions: [UIMenuElement] = []
        let atCaret = partner.suggestionsForCaret(in: host)
        if let suggestion = atCaret.last {
            let isMark = suggestion.markID != nil
            actions.append(UIAction(title: "Use “\(suggestion.edit.replacement)”", image: UIImage(systemName: "checkmark")) { [weak self] _ in
                self?.acceptPartnerSuggestionAtCaret()
            })
            actions.append(UIAction(title: isMark ? "Keep as Written" : "Dismiss Suggestion", image: UIImage(systemName: "xmark")) { [weak partner, weak host] _ in
                guard let partner, let host else { return }
                partner.dismissSuggestion(in: host)
            })
        }
        // The system's menu offers replacements for a misspelt word but no way to keep it; the
        // partner's marks offer Learn Spelling only for words they mark
        if let unknown = partner.unknownWord(at: markdownSelection, in: host) {
            actions.append(UIAction(title: "Add to Dictionary", image: UIImage(systemName: "character.book.closed")) { [weak self, weak partner, weak host] _ in
                guard let partner, let host else { return }
                partner.addToDictionary(unknown.word, in: host)
                self?.redrawSpellingUnderlines()
            })
        }
        if !partner.marks.isEmpty, atCaret.isEmpty {
            let count = partner.marks.count
            actions.append(UIAction(title: count == 1 ? "Check 1 Mark" : "Check \(count) Marks", image: UIImage(systemName: "text.badge.checkmark")) { [weak partner, weak host] _ in
                guard let partner, let host else { return }
                partner.reviewMarks(in: host)
            })
        }
        return actions.isEmpty ? nil : UIMenu(title: "Writing Partner", options: .displayInline, children: actions)
    }

    @objc private func indentLine() {
        guard enterWriting(.typing, focus: true) else { return }
        if acceptPartnerSuggestionAtCaret() { return }
        let text = markdownText
        let currentFlavor = controller?.flavor ?? flavor
        let document = cachedDocument(for: text, flavor: currentFlavor)
        if let edit = MarkdownEditingCommands.indent(text: text, selection: markdownSelection, document: document) {
            guard edit.text != text else { return }
            applyMarkdownEdit(edit, actionName: "Indent")
        } else {
            insertText("\t")
        }
    }

    @objc private func outdentLine() {
        guard enterWriting(.typing, focus: true) else { return }
        let text = markdownText
        let currentFlavor = controller?.flavor ?? flavor
        let document = cachedDocument(for: text, flavor: currentFlavor)
        guard let edit = MarkdownEditingCommands.outdent(text: text, selection: markdownSelection, document: document),
              edit.text != text else { return }
        applyMarkdownEdit(edit, actionName: "Outdent")
    }

    /// Indents the current list item line without falling back to Writing Partner suggestions or literal tabs.
    @discardableResult
    func indentListItem() -> Bool {
        let text = markdownText
        let currentFlavor = controller?.flavor ?? flavor
        let document = cachedDocument(for: text, flavor: currentFlavor)
        guard let edit = MarkdownEditingCommands.indent(text: text, selection: markdownSelection, document: document),
              edit.text != text else {
            return false
        }
        applyMarkdownEdit(edit, actionName: "Indent")
        return true
    }

    /// Outdents the current list item line.
    @discardableResult
    func outdentListItem() -> Bool {
        let text = markdownText
        let currentFlavor = controller?.flavor ?? flavor
        let document = cachedDocument(for: text, flavor: currentFlavor)
        guard let edit = MarkdownEditingCommands.outdent(text: text, selection: markdownSelection, document: document),
              edit.text != text else {
            return false
        }
        applyMarkdownEdit(edit, actionName: "Outdent")
        return true
    }

    // MARK: Edit menu

    /// The edit menu for delegates' `editMenuForTextIn`: the system actions, Open Note / Open Link
    /// when the selection is in a link (links aren't followed by tapping while editing, and iOS has
    /// no ⌘-click), and the Format submenu.
    func editMenu(for range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        var actions = suggestedActions
        if let partner = writingPartnerMenu() {
            actions.insert(partner, at: 0)
        }
        if let note = noteURL(at: markdownSelection) {
            let open = UIAction(title: "Open Note", image: UIImage(systemName: "doc.text")) { _ in
                DocumentOpener.open(note)
            }
            actions.insert(UIMenu(options: .displayInline, children: [open]), at: 0)
        } else if let url = linkURL(at: markdownSelection) {
            let open = UIAction(title: "Open Link", image: UIImage(systemName: "safari")) { _ in
                UIApplication.shared.open(url)
            }
            actions.insert(UIMenu(options: .displayInline, children: [open]), at: 0)
        }
        if let block = MarkdownParser.fencedCodeBlock(containing: markdownSelection, in: markdownText) {
            let current = (block.language ?? "").lowercased()
            let blockLocation = block.fullRange.location
            func action(_ title: String, _ value: String?) -> UIAction {
                UIAction(title: title, state: (value ?? "") == current ? .on : .off) { [weak self] _ in
                    guard let self = self, self.enterWriting(.command, focus: true) else { return }
                    let text = self.markdownText
                    guard let edit = MarkdownEditingCommands.setCodeLanguage(value, text: text, location: blockLocation) else { return }
                    // The command puts the caret at the block's start; keep the selection instead,
                    // shifted by the fence line's change in length.
                    let selection = self.markdownSelection
                    let delta = (edit.text as NSString).length - (text as NSString).length
                    let kept = selection.location > blockLocation
                        ? NSRange(location: selection.location + delta, length: selection.length) : selection
                    self.applyMarkdownEdit(MarkdownEdit(text: edit.text, selection: kept), actionName: "Code Language")
                }
            }
            var languages = MarkdownEditingCommands.commonLanguages.map { action($0.capitalized, $0) }
            if !current.isEmpty, !MarkdownEditingCommands.commonLanguages.contains(current) {
                languages.insert(action(block.language ?? current, block.language), at: 0)
            }
            let langMenu = UIMenu(title: "Code Language", image: UIImage(systemName: "chevron.left.forwardslash.chevron.right"), children: [
                UIMenu(options: .displayInline, children: [action("Plain Text", nil)]),
                UIMenu(options: .displayInline, children: languages),
            ])
            actions.insert(langMenu, at: 0)
        }
        if let menu = formattingMenu(for: range, suggestedActions: actions) { return menu }
        return actions.count == suggestedActions.count ? nil : UIMenu(children: actions)
    }

    /// The Markdown note in the document's folder that a relative link or `[[wiki]]` link at
    /// `selection` (raw-Markdown offsets) points to, if any.
    func noteURL(at selection: NSRange) -> URL? {
        guard let baseURL = baseURL else { return nil }
        let root = baseURL.deletingLastPathComponent().standardizedFileURL
        _ = FolderAccessManager.shared.ensureAccess(for: root)
        let text = markdownText
        for wiki in NoteLinkResolver.wikiLinks(in: text) {
            if NSLocationInRange(selection.location, wiki.range) || NSIntersectionRange(selection, wiki.range).length > 0 {
                let files = FolderScanner.scan(root).files
                if let resolved = NoteLinkResolver.resolveWiki(wiki.target, from: baseURL, root: root, files: files) {
                    return resolved
                }
            }
        }
        if let node = MarkdownFormatting(text: text).link(at: selection), case .link(let target, _, _) = node.kind {
            return NoteLinkResolver.resolve(target, from: baseURL, root: root)
        }
        return nil
    }

    /// The URL of the link at `selection` (raw-Markdown offsets), if it is one the system can
    /// open: a destination with a scheme, a `www.` autolink or an email address. Relative links
    /// and fragments have nowhere to go from here.
    func linkURL(at selection: NSRange) -> URL? {
        let text = markdownText
        var destination: String?
        if flavor == .slack {
            destination = LinkDetector.findLink(at: selection, in: text, flavor: .slack, includeBareURLs: true)?.url
        } else if let node = MarkdownFormatting(text: text).link(at: selection), case .link(let target, _, _) = node.kind {
            destination = target
        }
        guard var target = destination?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty else { return nil }
        if !target.contains(":") {
            if target.lowercased().hasPrefix("www.") {
                target = "https://" + target
            } else if target.contains("@"), !target.contains("/") {
                target = "mailto:" + target
            }
        }
        guard let url = MarkdownSyntax.url(target), let scheme = url.scheme, !scheme.isEmpty else { return nil }
        return url
    }

    /// The edit menu's formatting, which `editMenu(for:suggestedActions:)` adds. As in the Mac's
    /// bubble menu, it offers the manifest's `bubble` commands that apply to the selection
    /// (`enabledWhen`), with the manifest's labels, groups and order. Inline formats are actions of
    /// the menu itself (a palette), not a submenu, so the system menu scrolls through them and
    /// lists them when it expands, as in Notes (#72); block commands stay in Format.
    func formattingMenu(for range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard formattingBarEnabled == true, range.length > 0 else { return nil }
        let selection = markdownSelection
        let currentFlavor = controller?.flavor ?? flavor
        let formatting = MarkdownFormatting(text: markdownText, flavor: currentFlavor)
        let entries = FormatManifest.entries(for: .bubble).filter {
            $0.command.isAvailableOnIOS && formatting.isEnabled($0.command, selection: selection)
        }
        guard !entries.isEmpty else { return nil }
        let active = FormatManifestLayout.activeFormats(formatting: formatting, text: markdownText, selection: selection, flavor: currentFlavor)
        var formatElements: [UIMenuElement] = []
        let inline = entries.filter(\.command.isInlineFormat)
        if !inline.isEmpty {
            formatElements.append(UIMenu(options: [.displayInline, .displayAsPalette], children: inline.map { action($0, active: active) }))
        }
        let blocks = entries.filter { !$0.command.isInlineFormat }
        if !blocks.isEmpty {
            let sections = FormatManifestLayout.groups(blocks).map { group in
                UIMenu(options: .displayInline, children: menuElements(for: group, active: active))
            }
            formatElements.append(UIMenu(title: "Format", image: UIImage(systemName: "textformat"), children: sections))
        }
        return UIMenu(children: suggestedActions + formatElements)
    }

    // MARK: Reading and writing

    /// Whether the editor wants its formatting bar (not in distraction-free); it shows only while
    /// the document is being written.
    private var formattingRequested = true

    /// Read-only while the document is being read (still selectable, so selecting, copying, Look Up
    /// and Find work), with no formatting bar; editable with the bar while it's being written. The
    /// hosting view calls it on every update, and the controller when the document enters writing.
    func applyActivity(formattingEnabled: Bool? = nil) {
        if let formattingEnabled { formattingRequested = formattingEnabled }
        let isWriting = controller?.isWriting ?? true
        if isEditable != isWriting {
            setEditableKeepingPosition(isWriting)
            editabilityDidChange()
        }
        installFormattingBar(enabled: formattingRequested && isWriting)
        applySpellChecking()
    }

    // MARK: Spelling underlines

    /// Set by the writing partner's host while its marks stand in for the system's underlines (#315).
    var partnerHidesSpellingUnderlines = false {
        didSet { if partnerHidesSpellingUnderlines != oldValue { applySpellChecking() } }
    }

    /// The system's spell checking: off while the document is being read (reading shows no marks on
    /// the text, READING_AND_WRITING.md principle 3) and while the partner's marks stand in for it,
    /// on otherwise. Which marks show while writing is decided elsewhere.
    var wantedSpellCheckingType: UITextSpellCheckingType {
        isReading || partnerHidesSpellingUnderlines ? .no : .default
    }

    /// Applies `wantedSpellCheckingType`. UIKit keeps the underlines it has drawn when checking
    /// goes off, and draws none for text it has already checked when it comes back on, until the
    /// text is laid out again, so the text is redrawn.
    func applySpellChecking() {
        let wanted = wantedSpellCheckingType
        guard spellCheckingType != wanted else { return }
        spellCheckingType = wanted
        redrawSpellingUnderlines()
    }

    /// Asks UIKit to redraw the text, so underlines go when checking turns off and come back when
    /// it turns on.
    func redrawSpellingUnderlines() {
        if isFirstResponder { reloadInputViews() }
        let length = textStorage.length
        // TextKit 1 only: asking a TextKit 2 view for its layout manager would switch it over
        if length > 0, textLayoutManager == nil {
            layoutManager.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: length))
        }
        setNeedsDisplay()
    }

    /// Changes `isEditable` without moving the text: the selection and scroll offset are put back
    /// if UIKit moved them (READING_AND_WRITING_PLAN.md section 3, "What can still move").
    private func setEditableKeepingPosition(_ editable: Bool) {
        let offset = contentOffset
        let selection = selectedRange
        isEditable = editable
        if selectedRange != selection { selectedRange = selection }
        // Assigned, not `setContentOffset(_:animated:)`, which a text view can undo before it returns
        if contentOffset != offset { contentOffset = offset }
    }

    /// Called after `isEditable` changes with the document's state, for subclasses' own reading
    /// state (the Edit Text editor's tables and insert affordance).
    func editabilityDidChange() {}

    // MARK: What moves reading to writing (READING_AND_WRITING_PLAN.md section 1.2)

    /// Moves the document into writing before a trigger edits, as `IOSEditorController.enterWriting`
    /// describes. A trigger with no selection to act on (a key or command after only scrolling)
    /// gets a caret on the first fully visible line, so nothing scrolls; a selection made while
    /// reading is kept, so typing replaces it and a format command applies to it. A tap places its
    /// own caret (`.caret`). Returns false when the document can't be written.
    @discardableResult
    func enterWriting(_ trigger: WritingTrigger, focus: Bool) -> Bool {
        guard let activity = controller?.activity, !activity.isWriting else { return true }
        guard activity.canWrite else { return false }
        if trigger != .caret, selectedRange.length == 0 { placeCaretOnFirstVisibleLine() }
        activity.enterWriting(trigger)
        // The controller's handler flips the editor on screen; one that isn't (yet) gets it here
        applyActivity()
        if focus, !isFirstResponder { becomeFirstResponder() }
        return true
    }

    /// Whether the document is being read, so a trigger applies.
    var isReading: Bool { controller?.isWriting == false }

    /// The caret at the start of the first line wholly inside the visible area (below the bars).
    func placeCaretOnFirstVisibleLine() {
        selectedRange = NSRange(location: firstFullyVisibleCharacter(), length: 0)
    }

    /// The first character of the first line fragment that starts at or below the top of the
    /// visible area. TextKit 1, like the rest of the editors' geometry.
    func firstFullyVisibleCharacter() -> Int {
        guard textStorage.length > 0 else { return 0 }
        let visibleTop = contentOffset.y + adjustedContentInset.top - textContainerInset.top
        layoutManager.ensureLayout(forBoundingRect: CGRect(x: 0, y: max(0, visibleTop), width: textContainer.size.width, height: bounds.height),
                                   in: textContainer)
        var glyph = layoutManager.glyphIndex(for: CGPoint(x: 0, y: max(0, visibleTop)), in: textContainer)
        var lineGlyphs = NSRange()
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
        if line.minY < visibleTop - 0.5, NSMaxRange(lineGlyphs) < layoutManager.numberOfGlyphs {
            glyph = NSMaxRange(lineGlyphs)
            layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
        }
        return min(layoutManager.characterIndexForGlyph(at: lineGlyphs.location), textStorage.length)
    }

    /// The tap that places a caret while reading. Inactive while writing, when UIKit's own taps
    /// place the caret.
    private(set) var readingTapRecognizer: UITapGestureRecognizer?
    private let writingTriggerFilter = ReadingTapFilter()
    /// The tap that opens the partner's choices for a mark (`WritingPartnerSession.showChoices(at:)`).
    private(set) var partnerTapRecognizer: UITapGestureRecognizer?
    private let partnerTapFilter = PartnerTapFilter()
    /// Whether the touch that the reading tap saw began over a selection, which a tap only clears.
    fileprivate var readingTapBeganWithSelection = false
    private nonisolated(unsafe) var keyboardObserver: NSObjectProtocol?

    private func installWritingTriggers() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleReadingTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        writingTriggerFilter.textView = self
        tap.delegate = writingTriggerFilter
        addGestureRecognizer(tap)
        readingTapRecognizer = tap
        // A tap on one of the partner's marks opens its choices once UIKit has placed the caret
        let partnerTap = UITapGestureRecognizer(target: self, action: #selector(handlePartnerTap(_:)))
        partnerTap.cancelsTouchesInView = false
        partnerTap.delaysTouchesEnded = false
        partnerTapFilter.textView = self
        partnerTap.delegate = partnerTapFilter
        addGestureRecognizer(partnerTap)
        partnerTapRecognizer = partnerTap
        let pasteConfig = pasteConfiguration ?? UIPasteConfiguration()
        pasteConfig.addTypeIdentifiers(forAccepting: NSString.self)
        pasteConfig.addTypeIdentifiers(forAccepting: UIImage.self)
        pasteConfiguration = pasteConfig
        textDropDelegate = writingTriggerFilter
        // A hardware keyboard connected while reading: take its keys, so typing enters writing
        keyboardObserver = NotificationCenter.default.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.claimHardwareKeysWhileReading() }
        }
    }

    /// The touch the reading tap saw and when it began (`UITouch.timestamp`, which moves on to
    /// the time of its latest phase).
    fileprivate weak var readingTapTouch: UITouch?
    fileprivate var readingTapBeganAt: TimeInterval = 0
    /// Held down longer than this is a long press, which selects and stays in reading: UIKit's tap
    /// recogniser still ends after one. Measured from touch-down to touch-up, not to the action,
    /// which waits for a double tap to fail.
    static let longestReadingTap: TimeInterval = 0.4

    @objc private func handleReadingTap(_ recognizer: UITapGestureRecognizer) {
        let heldFor = readingTapTouch.map { $0.timestamp - readingTapBeganAt } ?? 0
        guard recognizer.state == .ended, !readingTapBeganWithSelection,
              heldFor <= Self.longestReadingTap, selectedRange.length == 0 else { return }
        handleReadingTap(at: recognizer.location(in: self))
    }

    @objc private func handlePartnerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let point = recognizer.location(in: self)
        // After UIKit's own tap has moved the caret into the word
        DispatchQueue.main.async { [weak self] in
            self?.showPartnerChoices(at: point)
        }
    }

    /// Opens the partner's choices for the mark at `point` (text view coordinates), if any.
    @discardableResult
    func showPartnerChoices(at point: CGPoint) -> Bool {
        guard let partner = writingPartner, let host = writingPartnerHost else { return false }
        return partner.showChoices(at: point, in: host)
    }

    /// Whether `point` is on one of the partner's marks or offered fixes.
    fileprivate func isOnPartnerMark(_ point: CGPoint) -> Bool {
        guard !isReading, let partner = writingPartner, let host = writingPartnerHost else { return false }
        return partner.mark(at: point, in: host) != nil || partner.suggestion(at: point, in: host) != nil
    }

    /// A tap while reading: enters writing with the caret at the tap and the keyboard up.
    func handleReadingTap(at point: CGPoint) {
        guard isReading, let position = closestPosition(to: point) else { return }
        let offset = self.offset(from: beginningOfDocument, to: position)
        guard enterWriting(.caret, focus: false) else { return }
        selectedRange = NSRange(location: offset, length: 0)
        becomeFirstResponder()
    }

    /// Whether the reading tap may place a caret at `point`: not on a link, which opens as it
    /// does while reading, nor on what subclasses handle themselves (task checkboxes).
    func readingTapShouldBegin(at point: CGPoint) -> Bool {
        guard textStorage.length > 0 else { return true }
        let containerPoint = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        var fraction: CGFloat = 0
        let index = layoutManager.characterIndex(for: containerPoint, in: textContainer,
                                                 fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard index < textStorage.length else { return true }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        let box = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        guard box.contains(containerPoint) else { return true }
        return textStorage.attribute(.link, at: index, effectiveRange: nil) == nil
    }

    /// While reading with a hardware keyboard, the read-only editor is first responder (it shows
    /// no caret or keyboard: GOTCHAS #132), so its keys reach `pressesBegan`. Without a hardware
    /// keyboard there are no keys to take, and it isn't.
    /// Whether a hardware keyboard is connected (in the simulator, when the Mac's keyboard is).
    static var hasHardwareKeyboard: Bool { GCKeyboard.coalesced != nil }

    func claimHardwareKeysWhileReading() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isReading, let window = self.window, !self.isFirstResponder,
                  Self.hasHardwareKeyboard, window.firstResponderView == nil else { return }
            self.becomeFirstResponder()
        }
    }

    /// What a key typed while reading does: insert, delete, or nothing (it doesn't edit, so the
    /// document stays in reading: arrows, Page Up/Down, Home/End, Escape and ⌘ or ⌃ shortcuts).
    enum ReadingKeyEdit: Equatable {
        case insert(String)
        case deleteBackward
        case deleteForward
    }

    static func readingKeyEdit(characters: String, modifiers: UIKeyModifierFlags, keyCode: UIKeyboardHIDUsage) -> ReadingKeyEdit? {
        if !modifiers.isDisjoint(with: [.command, .control]) { return nil }
        switch keyCode {
        case .keyboardReturnOrEnter, .keypadEnter: return .insert("\n")
        case .keyboardTab: return .insert("\t")
        case .keyboardDeleteOrBackspace: return .deleteBackward
        case .keyboardDeleteForward: return .deleteForward
        case .keyboardEscape, .keyboardUpArrow, .keyboardDownArrow, .keyboardLeftArrow, .keyboardRightArrow,
             .keyboardPageUp, .keyboardPageDown, .keyboardHome, .keyboardEnd: return nil
        default: break
        }
        guard !characters.isEmpty else { return nil }
        let printable = characters.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
                && !(0xF700...0xF8FF).contains(scalar.value) // function keys
        }
        return printable ? .insert(characters) : nil
    }

    /// Presses that entered writing, so their ends don't reach UIKit's text input either.
    private var handledReadingPresses = Set<UIPress>()

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isReading else { return super.pressesBegan(presses, with: event) }
        var rest = Set<UIPress>()
        for press in presses {
            if let key = press.key,
               let edit = Self.readingKeyEdit(characters: key.characters, modifiers: key.modifierFlags, keyCode: key.keyCode),
               performReadingKeyEdit(edit) {
                handledReadingPresses.insert(press)
            } else {
                rest.insert(press)
            }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.subtracting(handledReadingPresses)
        handledReadingPresses.subtract(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.subtracting(handledReadingPresses)
        handledReadingPresses.subtract(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    /// Enters writing and makes the key's edit, as the keyboard would: the delegate is asked first,
    /// so the editors' Markdown-aware Return, Backspace and Tab run. False when the document can't
    /// be written, and the key goes to UIKit, which ignores it in a read-only view.
    @discardableResult
    func performReadingKeyEdit(_ edit: ReadingKeyEdit) -> Bool {
        guard enterWriting(.typing, focus: true) else { return false }
        // The text input system picks up that the first responder became editable
        reloadInputViews()
        let selection = selectedRange
        func shouldChange(_ range: NSRange, _ replacement: String) -> Bool {
            delegate?.textView?(self, shouldChangeTextIn: range, replacementText: replacement) ?? true
        }
        switch edit {
        case .insert("\t"):
            indentLine()
        case .insert(let text):
            if shouldChange(selection, text) { insertText(text) }
        case .deleteBackward:
            let range = selection.length > 0 ? selection
                : NSRange(location: max(0, selection.location - 1), length: selection.location > 0 ? 1 : 0)
            if range.length > 0, shouldChange(range, "") { deleteBackward() }
        case .deleteForward:
            let range = selection.length > 0 ? selection
                : NSRange(location: selection.location, length: selection.location < textStorage.length ? 1 : 0)
            if range.length > 0, shouldChange(range, "") {
                selectedRange = range
                deleteBackward()
            }
        }
        return true
    }

    // MARK: Formatting bar

    /// Shows the formatting bar above the software keyboard.
    func installFormattingBar(enabled: Bool) {
        guard formattingBarEnabled != enabled else { return }
        formattingBarEnabled = enabled
        inputAccessoryView = enabled ? makeFormattingBar() : nil
        if !enabled { inputView = nil }
        reloadInputViews()
    }

    /// Whether the format panel is showing in place of the keyboard.
    var isShowingFormatPanel: Bool { inputView is FormatPanelInputView }

    /// Whether the insert panel is showing in place of the keyboard.
    var isShowingInsertPanel: Bool { inputView is InsertPanelInputView }

    /// Whether the document's flavour has the Insert panel's blocks (Slack mrkdwn has none of them).
    var offersInsertPanel: Bool { flavor != .slack }

    /// Swaps the keyboard for the format panel (Aa), or back, as Notes does.
    func toggleFormatPanel() {
        if isShowingInsertPanel {
            dismissInsertPanel()
        }
        if isShowingFormatPanel {
            inputView = nil
        } else {
            let active = activeFormats
            inputView = FormatPanelInputView(
                entries: FormatManifestLayout.formatPanelEntries,
                activeFormats: active,
                listIndentation: listIndentationState,
                apply: { [weak self] command in self?.invokeFormatCommand(command) },
                indent: { [weak self] in _ = self?.indentListItem() },
                outdent: { [weak self] in _ = self?.outdentListItem() },
                close: { [weak self] in self?.toggleFormatPanel() })
        }
        formatPanelButton?.isSelected = isShowingFormatPanel
        insertButton?.isSelected = isShowingInsertPanel
        if !isFirstResponder { becomeFirstResponder() }
        reloadInputViews()
    }

    /// Targeted location for block insertion (e.g. from the empty-line affordance).
    var targetedInsertLocation: Int?

    /// Presents the insert panel targeting the given markdown location (or the current selection location).
    func presentInsertPanel(targeting location: Int? = nil) {
        if isShowingFormatPanel {
            inputView = nil
            formatPanelButton?.isSelected = false
        }

        targetedInsertLocation = location ?? markdownSelection.location

        inputView = InsertPanelInputView(
            onSelect: { [weak self] kind in
                self?.handleInsertPanelSelection(kind)
            },
            onSelectCallout: { [weak self] alertType in
                self?.handleInsertCallout(alertType)
            },
            onSelectImageSource: { [weak self] source in
                self?.handleInsertImageSource(source)
            },
            close: { [weak self] in
                self?.dismissInsertPanel(restoreFocus: true)
            }
        )
        insertButton?.isSelected = true
        if !isFirstResponder { becomeFirstResponder() }
        reloadInputViews()
    }

    /// Toggles the insert panel, which replaces the keyboard on iPhone and iPad alike.
    func toggleInsertPanel() {
        if isShowingFormatPanel {
            inputView = nil
            formatPanelButton?.isSelected = false
        }

        if isShowingInsertPanel {
            dismissInsertPanel(restoreFocus: true)
        } else {
            presentInsertPanel(targeting: markdownSelection.location)
        }
    }

    /// Closes the insert panel if open, optionally restoring keyboard focus to the editor.
    func dismissInsertPanel(restoreFocus: Bool = false) {
        targetedInsertLocation = nil
        if inputView is InsertPanelInputView {
            inputView = nil
            reloadInputViews()
        }
        insertButton?.isSelected = false
        if restoreFocus && !isFirstResponder {
            becomeFirstResponder()
        }
    }

    /// Whether tapping Image from the Insert panel should attempt to present the system picker.
    /// Tests can set this to `false` to exercise the markdown-template fallback directly.
    var presentsImagePickerOnInsert = true
    /// Whether tapping complex blocks (Table, Callout, Code Block) in the Insert panel presents
    /// the interactive configuration wizard sheet/popover before inserting Markdown.
    var presentsBlockWizardOnInsert = true
    private var activeImagePicker: IOSImagePickerCoordinator?
    private(set) weak var activeBlockWizardController: UIViewController?

    /// Routes an Insert panel tile tap either to its configuration wizard or to direct insertion.
    func handleInsertPanelSelection(_ kind: BlockInsertKind) {
        let location = targetedInsertLocation ?? markdownSelection.location
        if presentsBlockWizardOnInsert,
           let wizardKind = kind.wizardKind,
           let presenter = nearestPresentingViewController() {
            presentBlockWizard(for: wizardKind, at: location, from: presenter)
            return
        }
        handleInsertBlock(kind)
    }

    /// Presents an interactive configuration sheet (compact) or popover (regular) for `kind`
    /// before generating and inserting Markdown at `location`.
    func presentBlockWizard(
        for kind: BlockWizardKind,
        at explicitLocation: Int? = nil,
        from explicitPresenter: UIViewController? = nil
    ) {
        let location = explicitLocation ?? targetedInsertLocation ?? markdownSelection.location
        dismissInsertPanel(restoreFocus: false)
        activeBlockWizardController?.dismiss(animated: false)
        activeBlockWizardController = nil

        guard let presenter = explicitPresenter ?? nearestPresentingViewController() else {
            return
        }

        let wizard = BlockConfigurationWizardView(
            kind: kind,
            onInsertTable: { [weak self] config in
                self?.dismissBlockWizardAndRestoreFocus()
                self?.handleInsertTable(config, at: location)
            },
            onInsertCallout: { [weak self] config in
                self?.dismissBlockWizardAndRestoreFocus()
                self?.handleInsertCallout(config, at: location)
            },
            onInsertCodeBlock: { [weak self] config in
                self?.dismissBlockWizardAndRestoreFocus()
                self?.handleInsertCodeBlock(config, at: location)
            },
            onCancel: { [weak self] in
                self?.dismissBlockWizardAndRestoreFocus()
            }
        )

        let host = UIHostingController(rootView: wizard)
        if traitCollection.horizontalSizeClass == .regular, let caretEnd = selectedTextRange?.end {
            host.modalPresentationStyle = .popover
            host.preferredContentSize = CGSize(width: 360, height: kind == .table ? 460 : 420)
            if let popover = host.popoverPresentationController {
                popover.sourceView = self
                popover.sourceRect = caretRect(for: caretEnd)
                popover.permittedArrowDirections = [.up, .down]
            }
        } else {
            host.modalPresentationStyle = .pageSheet
            if let sheet = host.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
        }

        activeBlockWizardController = host
        presenter.present(host, animated: true)
    }

    private func dismissBlockWizardAndRestoreFocus() {
        if let wizard = activeBlockWizardController {
            wizard.dismiss(animated: true)
            activeBlockWizardController = nil
        }
        if !isFirstResponder {
            becomeFirstResponder()
        }
    }

    /// Handles block insertion selection from the Insert panel.
    func handleInsertBlock(_ kind: BlockInsertKind) {
        let location = targetedInsertLocation ?? markdownSelection.location
        if kind == .image {
            handleInsertImageSource(.photoLibrary, at: location)
            return
        }
        dismissInsertPanel(restoreFocus: true)
        let edit = MarkdownEditingCommands.insertBlock(kind, text: markdownText, at: location)
        applyMarkdownEdit(edit, actionName: "Insert \(kind.title)")
    }

    /// Inserts a configured table at `explicitLocation` (or the current selection).
    func handleInsertTable(_ config: TableConfiguration, at explicitLocation: Int? = nil) {
        let location = explicitLocation ?? targetedInsertLocation ?? markdownSelection.location
        dismissInsertPanel(restoreFocus: true)
        let edit = MarkdownEditingCommands.insertConfiguredTable(config, text: markdownText, at: location)
        applyMarkdownEdit(edit, actionName: "Insert Table")
    }

    /// Inserts a configured callout at `explicitLocation` (or the current selection).
    func handleInsertCallout(_ config: CalloutConfiguration, at explicitLocation: Int? = nil) {
        let location = explicitLocation ?? targetedInsertLocation ?? markdownSelection.location
        dismissInsertPanel(restoreFocus: true)
        let edit = MarkdownEditingCommands.insertConfiguredCallout(config, text: markdownText, at: location)
        let actionName = config.alertType == .note ? "Insert Callout" : "Insert \(config.alertType.title) Callout"
        applyMarkdownEdit(edit, actionName: actionName)
    }

    /// Inserts a configured fenced code block at `explicitLocation` (or the current selection).
    func handleInsertCodeBlock(_ config: CodeBlockConfiguration, at explicitLocation: Int? = nil) {
        let location = explicitLocation ?? targetedInsertLocation ?? markdownSelection.location
        dismissInsertPanel(restoreFocus: true)
        let edit = MarkdownEditingCommands.insertConfiguredCodeBlock(config, text: markdownText, at: location)
        applyMarkdownEdit(edit, actionName: "Insert Code Block")
    }

    /// Inserts a callout block with an explicit GitHub alert type.
    func handleInsertCallout(_ alertType: AlertType) {
        let location = targetedInsertLocation ?? markdownSelection.location
        dismissInsertPanel(restoreFocus: true)
        let edit = MarkdownEditingCommands.insertBlock(.callout, calloutType: alertType, text: markdownText, at: location)
        let actionName = alertType == .note ? "Insert Callout" : "Insert \(alertType.title) Callout"
        applyMarkdownEdit(edit, actionName: actionName)
    }

    /// Handles image insertion from the photo library, file picker, or markdown template fallback.
    func handleInsertImageSource(_ source: ImageInsertSource, at explicitLocation: Int? = nil) {
        let location = explicitLocation ?? targetedInsertLocation ?? markdownSelection.location
        dismissInsertPanel(restoreFocus: source == .markdownTemplate)

        switch source {
        case .markdownTemplate:
            insertImageTemplate(at: location)
        case .photoLibrary, .file:
            guard presentsImagePickerOnInsert, let presenter = nearestPresentingViewController() else {
                insertImageTemplate(at: location)
                return
            }
            let coordinator = IOSImagePickerCoordinator(
                baseURL: baseURL,
                onInsert: { [weak self] alt, url in
                    guard let self else { return }
                    self.activeImagePicker = nil
                    self.insertImageMarkdown(alt: alt, url: url, at: location)
                    if !self.isFirstResponder { self.becomeFirstResponder() }
                },
                onFallback: { [weak self] in
                    guard let self else { return }
                    self.activeImagePicker = nil
                    self.insertImageTemplate(at: location)
                },
                onCancel: { [weak self] in
                    guard let self else { return }
                    self.activeImagePicker = nil
                    if !self.isFirstResponder { self.becomeFirstResponder() }
                }
            )
            activeImagePicker = coordinator
            if source == .photoLibrary {
                coordinator.presentPhotoPicker(from: presenter)
            } else {
                coordinator.presentFilePicker(from: presenter)
            }
        }
    }

    /// Inserts the fallback `![Image]()` template at `location` and restores focus.
    func insertImageTemplate(at location: Int) {
        let edit = MarkdownEditingCommands.insertBlock(.image, text: markdownText, at: location)
        applyMarkdownEdit(edit, actionName: "Insert Image")
        if !isFirstResponder { becomeFirstResponder() }
    }

    /// Inserts a resolved image link `![alt](url)` at `location` using block-boundary padding.
    func insertImageMarkdown(alt: String, url: String, at location: Int) {
        let edit = MarkdownEditingCommands.insertBlock(.image, imageAlt: alt, imageURL: url, text: markdownText, at: location)
        applyMarkdownEdit(edit, actionName: "Insert Image")
    }

    /// Whether a sheet or other presentation is up over this text view: one presented from its
    /// view controller or any of that controller's parents.
    var isCoveredByPresentation: Bool {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let viewController = next as? UIViewController {
                var controller: UIViewController? = viewController
                while let current = controller {
                    if let presented = current.presentedViewController, !presented.isBeingDismissed { return true }
                    controller = current.parent
                }
                return false
            }
            responder = next
        }
        return false
    }

    private func nearestPresentingViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if var vc = next as? UIViewController {
                while let presented = vc.presentedViewController {
                    vc = presented
                }
                return vc
            }
            responder = next
        }
        return nil
    }

    /// A panel shown in place of the keyboard.
    enum KeyboardPanel: Equatable {
        case format
        case insert(target: Int?)
    }

    /// The panel that was showing when the text view last lost the keyboard. Moving the kept text
    /// view into a new host (an iPhone Duo folding or unfolding, GOTCHAS #115) takes the keyboard
    /// away; `restoreFocusAfterMove` gives it back with this panel rather than the keyboard. It's
    /// remembered until then or until editing starts anew (`becomeFirstResponder`), not for a fixed
    /// time: on a busy device the restore can run seconds after the move (GOTCHAS #128).
    private var panelAtResign: KeyboardPanel?

    /// The panel showing in place of the keyboard, if any.
    var shownKeyboardPanel: KeyboardPanel? {
        if isShowingInsertPanel { return .insert(target: targetedInsertLocation) }
        if isShowingFormatPanel { return .format }
        return nil
    }

    /// Takes the keyboard back after the text view moved into a new host, with the panel it showed
    /// when it lost the keyboard a moment ago (so a fold doesn't swap the Insert or format panel for
    /// the keyboard).
    @discardableResult
    func restoreFocusAfterMove() -> Bool {
        let saved = panelAtResign
        let kept = saved
        panelAtResign = nil
        // The panel goes in before the keyboard comes up, so the keyboard doesn't flash in between
        switch kept {
        case .insert(let target)?:
            presentInsertPanel(targeting: target)
        case .format?:
            if !isShowingFormatPanel { toggleFormatPanel() }
        case nil:
            becomeFirstResponder()
        }
        guard isFirstResponder else {
            // Not in the new window yet: take the panel down again and keep it for the next try
            if isShowingInsertPanel { dismissInsertPanel() }
            if isShowingFormatPanel {
                inputView = nil
                formatPanelButton?.isSelected = false
            }
            panelAtResign = saved
            return false
        }
        return true
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        // Editing started anew: an earlier panel isn't to be brought back
        if became { panelAtResign = nil }
        return became
    }

    /// The keyboard comes back the next time editing starts.
    override func resignFirstResponder() -> Bool {
        let panel = shownKeyboardPanel
        let resigned = super.resignFirstResponder()
        if resigned {
            // A fold can resign twice (the move, then SwiftUI's viewWillDisappear on the old
            // host): the second finds the panel already gone and mustn't forget it
            if let panel { panelAtResign = panel }
            if isShowingFormatPanel {
                inputView = nil
                formatPanelButton?.isSelected = false
            }
            if isShowingInsertPanel {
                dismissInsertPanel()
            }
        }
        return resigned
    }

    private weak var formatPanelButton: UIButton?
    private(set) weak var insertButton: UIButton?
    private weak var formattingBar: GlassAccessoryBar?
    /// The recent format buttons currently shown in the keyboard bar, in order.
    private(set) var recentFormatButtons: [UIButton] = []
    private var recentBarEntries: [(entry: FormatMenuEntry, button: UIButton)] = []
    private var recentButtonsByCommand: [FormatCommand: UIButton] = [:]
    private var displayedCommandByButton: [ObjectIdentifier: FormatCommand] = [:]
    private var displayedSymbolByButton: [ObjectIdentifier: String] = [:]
    /// The active list type or heading level each list/heading button's long-press menu was
    /// built for (`.some(nil)` when none was active), so the menu is rebuilt only when it changes.
    private var variantMenuStateByButton: [ObjectIdentifier: FormatCommand?] = [:]

    /// The keyboard bar button for a recent command, if it is currently in the bar.
    func recentButton(for command: FormatCommand) -> UIButton? {
        recentButtonsByCommand[command]
    }

    /// The format command currently displayed by `button` in the keyboard bar.
    func displayedCommand(for button: UIButton) -> FormatCommand? {
        displayedCommandByButton[ObjectIdentifier(button)]
    }

    /// The SF Symbol name currently displayed by `button` in the keyboard bar.
    func displayedSymbolName(for button: UIButton) -> String? {
        displayedSymbolByButton[ObjectIdentifier(button)]
    }

    /// The last parse behind `activeFormats`: the bar refreshes on every edit and selection
    /// change, and re-parsing the whole document each time lags on long documents.
    private var cachedFormatting: (text: String, flavor: MarkdownFlavor, formatting: MarkdownFormatting)?

    /// Returns the cached parse if `cachedFormatting` already holds `text` for `flavor`.
    func cachedDocument(for text: String, flavor: MarkdownFlavor) -> MarkdownDocument? {
        guard let cached = cachedFormatting, cached.flavor == flavor, cached.text == text else { return nil }
        return cached.formatting.document
    }

    /// List indentation state at `markdownSelection`.
    var listIndentationState: ListIndentationState {
        let text = markdownText
        let currentFlavor = controller?.flavor ?? flavor
        let document = cachedDocument(for: text, flavor: currentFlavor)
        return ListIndentationState.evaluate(text: text, selection: markdownSelection, document: document)
    }

    /// Formats currently active at `markdownSelection`.
    var activeFormats: Set<FormatCommand> {
        let text = markdownText
        let flavor = controller?.flavor ?? flavor
        let formatting: MarkdownFormatting
        if let cached = cachedFormatting, cached.flavor == flavor, cached.text == text {
            formatting = cached.formatting
        } else {
            formatting = MarkdownFormatting(text: text, flavor: flavor)
            cachedFormatting = (text, flavor, formatting)
        }
        return FormatManifestLayout.activeFormats(formatting: formatting, text: text, selection: markdownSelection, flavor: flavor)
    }

    /// Whether the editor is in Markdown source mode. In Source mode, character buttons appear
    /// first on the keyboard bar (#191).
    open var isSourceMode: Bool {
        get {
            if let custom = objc_getAssociatedObject(self, &isSourceModeKey) as? Bool {
                return custom
            }
            return !(self is StyledUITextView)
        }
        set {
            objc_setAssociatedObject(self, &isSourceModeKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if formattingBarEnabled == true {
                restoreFormattingBar()
            }
        }
    }

    /// Puts the formatting bar back after another accessory (the "/" block menu) replaced it.
    func restoreFormattingBar() {
        inputAccessoryView = formattingBarEnabled == true ? makeFormattingBar() : nil
        reloadInputViews()
    }

    /// Forwards `command` to the controller and counts it as used (adding it to the bar the first time).
    func invokeFormatCommand(_ command: FormatCommand) {
        controller?.onFormatCommand?(command)
        // Only here: the document screen records menu and shortcut uses, not these
        recentFormats.record(command)
        refreshFormattingBarState()
    }

    private func action(_ entry: FormatMenuEntry, active: Set<FormatCommand> = []) -> UIAction {
        let action = UIAction(
            title: entry.label,
            image: UIImage(systemName: entry.command.symbolName),
            state: active.contains(entry.command) ? .on : .off
        ) { [weak self] _ in
            self?.invokeFormatCommand(entry.command)
        }
        if let shortcut = entry.shortcut {
            action.discoverabilityTitle = "\(entry.label) (\(shortcut.displayString))"
        }
        return action
    }

    /// A group's menu items: a command's variants become a submenu named after the command
    /// (Heading › Heading 1–3); other commands are plain actions.
    private func menuElements(for group: [FormatMenuEntry], active: Set<FormatCommand> = []) -> [UIMenuElement] {
        FormatManifestLayout.commandRuns(group).map { run -> UIMenuElement in
            guard run.count > 1 else { return action(run[0], active: active) }
            let title = run[0].command.definition?.label ?? run[0].label
            return UIMenu(title: title, image: UIImage(systemName: run[0].command.variantsSymbolName), children: run.map { action($0, active: active) })
        }
    }

    /// Long-press menu for a manifest-variant or list button on the keyboard bar, with the active item checked.
    /// A bar button's long-press menu: its variants or list types, if it has any, then
    /// Remove from Bar.
    private func barItemMenu(for command: FormatCommand, active: Set<FormatCommand>) -> UIMenu {
        let remove = UIMenu(options: .displayInline, children: [removeFromBarAction(command)])
        let variantEntries = FormatManifestLayout.manifestVariantEntries(for: command)
        if !variantEntries.isEmpty {
            let title = command.definition?.label ?? ""
            return UIMenu(title: title, children: variantEntries.map { action($0, active: active) } + [remove])
        }
        if command.isListFormat {
            let entries = FormatManifestLayout.formatPanelEntries.filter(\.command.isListFormat)
            if !entries.isEmpty {
                return UIMenu(title: "List", children: entries.map { action($0, active: active) } + [remove])
            }
        }
        return UIMenu(children: [remove])
    }

    private func removeFromBarAction(_ command: FormatCommand) -> UIAction {
        UIAction(title: String(localized: "Remove from Bar"), image: UIImage(systemName: "minus.circle"),
                 attributes: .destructive) { [weak self] _ in
            self?.recentFormats.remove(command)
        }
    }

    /// Updates the selected state and active variant/list icon of the recent format buttons and the open format panel.
    func refreshFormattingBarState() {
        guard formattingBarEnabled == true else { return }
        let active = activeFormats
        applyActiveFormatsToBarButtons(active)
        if let panel = inputView as? FormatPanelInputView {
            panel.update(activeFormats: active, listIndentation: listIndentationState)
        }
    }

    private func applyActiveFormatsToBarButtons(_ active: Set<FormatCommand>) {
        let activeList = [FormatCommand.bulletList, .numberedList, .taskList].first { active.contains($0) }
        let hasExplicitActiveList = activeList.map { target in recentBarEntries.contains { $0.entry.command == target } } ?? false

        var activeVariantByManifestID: [String: FormatCommand] = [:]
        var hasExplicitActiveVariantByManifestID: [String: Bool] = [:]
        for (entry, _) in recentBarEntries {
            guard !FormatManifestLayout.manifestVariantEntries(for: entry.command).isEmpty,
                  let manifestID = entry.command.definition?.id else { continue }
            if activeVariantByManifestID[manifestID] == nil,
               let activeVariant = active.first(where: { $0.manifestInvocation?.id == manifestID }) {
                activeVariantByManifestID[manifestID] = activeVariant
                hasExplicitActiveVariantByManifestID[manifestID] = recentBarEntries.contains { $0.entry.command == activeVariant }
            }
        }

        var adaptedList = false
        var adaptedManifestIDs: Set<String> = []
        recentButtonsByCommand.removeAll(keepingCapacity: true)

        for (entry, button) in recentBarEntries {
            let manifestID = FormatManifestLayout.manifestVariantEntries(for: entry.command).isEmpty
                ? nil
                : entry.command.definition?.id
            let activeVariant = manifestID.flatMap { activeVariantByManifestID[$0] }

            var displayedCommand = entry.command
            if let manifestID,
               let activeVariant,
               hasExplicitActiveVariantByManifestID[manifestID] == false,
               !adaptedManifestIDs.contains(manifestID) {
                displayedCommand = activeVariant
                adaptedManifestIDs.insert(manifestID)
            } else if entry.command.isListFormat, !hasExplicitActiveList, !adaptedList, let activeList {
                displayedCommand = activeList
                adaptedList = true
            }

            let id = ObjectIdentifier(button)
            displayedCommandByButton[id] = displayedCommand
            recentButtonsByCommand[entry.command] = button
            recentButtonsByCommand[displayedCommand] = button

            let symbol = displayedCommand.symbolName
            let isSelected = active.contains(displayedCommand)
            if displayedSymbolByButton[id] != symbol || button.isSelected != isSelected {
                displayedSymbolByButton[id] = symbol
                button.isSelected = isSelected
                var configuration = button.configuration
                configuration?.image = UIImage(systemName: symbol)
                configuration?.baseForegroundColor = isSelected ? .tintColor : .label
                button.configuration = configuration
            }

            // Rebuild the secondary long-press menu only when the active variant or list type changes
            if manifestID != nil || entry.command.isListFormat {
                let menuState: FormatCommand? = manifestID != nil ? activeVariant : activeList
                if variantMenuStateByButton[id] != .some(menuState) {
                    button.menu = barItemMenu(for: entry.command, active: active)
                    button.showsMenuAsPrimaryAction = false
                    variantMenuStateByButton[id] = .some(menuState)
                }
            } else if button.menu == nil {
                // Every bar item can be removed with a long press
                button.menu = barItemMenu(for: entry.command, active: active)
                button.showsMenuAsPrimaryAction = false
            }
        }
    }

    /// Rebuilds the formatting bar's items when recents change, without animating while typing.
    func rebuildFormattingBarItems() {
        guard let bar = formattingBar else { return }
        UIView.performWithoutAnimation {
            bar.setItems(makeFormattingBarItems())
            bar.layoutIfNeeded()
        }
    }

    private func makeFormattingBarItems() -> [UIView] {
        var items: [UIView] = []
        let panel = GlassAccessoryBar.iconButton(symbol: "textformat", label: "Format",
                                                 action: UIAction(title: "Format") { [weak self] _ in self?.toggleFormatPanel() })
        panel.isSelected = isShowingFormatPanel
        formatPanelButton = panel
        items.append(panel)

        if offersInsertPanel {
            let insert = GlassAccessoryBar.iconButton(symbol: "plus", label: "Insert",
                                                      action: UIAction(title: "Insert") { [weak self] _ in self?.toggleInsertPanel() })
            insert.isSelected = isShowingInsertPanel
            insertButton = insert
            items.append(insert)
        }

        recentFormatButtons.removeAll()
        recentBarEntries.removeAll()
        recentButtonsByCommand.removeAll()
        displayedCommandByButton.removeAll()
        displayedSymbolByButton.removeAll()
        variantMenuStateByButton.removeAll()
        let active = activeFormats
        var formatButtons: [UIView] = []
        for entry in FormatManifestLayout.keyboardBarEntries(from: recentFormats) {
            let label = entry.label.replacingOccurrences(of: "…", with: "")
            let baseCommand = entry.command
            // Weak: the button owns this action, so a strong capture would leak every bar button
            weak var buttonRef: UIButton?
            let primaryAction = UIAction(title: entry.label) { [weak self] _ in
                guard let self else { return }
                let command = buttonRef.flatMap { self.displayedCommandByButton[ObjectIdentifier($0)] } ?? baseCommand
                self.invokeFormatCommand(command)
            }
            if let shortcut = entry.shortcut {
                primaryAction.discoverabilityTitle = "\(entry.label) (\(shortcut.displayString))"
            }
            let button = GlassAccessoryBar.iconButton(
                symbol: entry.command.symbolName,
                label: label,
                action: primaryAction
            )
            buttonRef = button
            displayedCommandByButton[ObjectIdentifier(button)] = entry.command
            displayedSymbolByButton[ObjectIdentifier(button)] = entry.command.symbolName
            recentFormatButtons.append(button)
            recentBarEntries.append((entry, button))
            recentButtonsByCommand[entry.command] = button
            formatButtons.append(button)
        }
        applyActiveFormatsToBarButtons(active)

        // In Source mode, character buttons come first; in Formatted mode, format commands (#191)
        let characterButtons = makeCharacterButtons()
        if isSourceMode {
            items.append(contentsOf: characterButtons)
            if !formatButtons.isEmpty {
                items.append(GlassAccessoryBar.separatorView())
                items.append(contentsOf: formatButtons)
            }
        } else {
            items.append(contentsOf: formatButtons)
            if !characterButtons.isEmpty {
                items.append(GlassAccessoryBar.separatorView())
                items.append(contentsOf: characterButtons)
            }
        }
        return items
    }

    /// Aa opens the format panel; next to it sit the most recently used format commands as icon
    /// buttons (a command with variants shows the variant used, such as "Heading 2") and the
    /// Markdown character buttons (#191), followed by Hide Keyboard at the trailing edge. The
    /// items scroll in a glass capsule (`GlassAccessoryBar`).
    private func makeFormattingBar() -> UIView {
        let items = makeFormattingBarItems()
        let dismiss = GlassAccessoryBar.trailingButton(symbol: "keyboard.chevron.compact.down", label: "Hide Keyboard",
                                                       action: UIAction(title: "Hide Keyboard") { [weak self] _ in
            _ = self?.resignFirstResponder()
        })
        let bar = GlassAccessoryBar(items: items, trailing: dismiss, groupedInCapsule: true)
        formattingBar = bar
        return bar
    }

    /// Types `string` from the keyboard bar as a keystroke would: the delegate is asked first, so
    /// structural editing, the "/" menu and the writing partner see it, and the change is an undo
    /// step. A plain `insertText` from code does neither, and wipes the undo history (GOTCHAS #68).
    /// Opening brackets (`[` and `(`) automatically pair with their closing counterpart, placing
    /// the caret inside or wrapping any active selection.
    func typeFromBar(_ string: String) {
        if let closing = MarkdownCharacterBar.pairs[string] {
            pairFromBar(open: string, close: closing)
            return
        }
        let range = selectedRange
        guard delegate?.textView?(self, shouldChangeTextIn: range, replacementText: string) ?? true else { return }
        // Edit Text restyles on the next turn of the run loop, which clears an undo step made
        // outside its own edits: go through the coordinator, which restyles in the same step
        if let styled = self as? StyledUITextView, let coordinator = styled.coordinator {
            coordinator.replaceSelection(with: string, in: styled, actionName: "Typing")
            return
        }
        replaceUndoably(range, with: string, actionName: "Typing")
    }

    private func pairFromBar(open: String, close: String) {
        if let styled = self as? StyledUITextView, let coordinator = styled.coordinator {
            coordinator.pairSelection(open: open, close: close, in: styled, actionName: "Typing")
            return
        }
        let range = selectedRange
        let current = (text as NSString?) ?? ""
        guard NSMaxRange(range) <= current.length else { return }
        let selected = range.length > 0 ? current.substring(with: range) : ""
        let replacement = open + selected + close
        guard delegate?.textView?(self, shouldChangeTextIn: range, replacementText: replacement) ?? true else { return }
        replaceUndoably(range, with: replacement, actionName: "Typing")
        let openLength = (open as NSString).length
        let length = ((text as NSString?) ?? "").length
        let location = min(range.location + openLength, length)
        selectedRange = NSRange(location: location, length: min(range.length, length - location))
        scrollRangeToVisible(selectedRange)
    }

    /// Generates character buttons for the accessory bar (#191).
    func makeCharacterButtons() -> [UIButton] {
        MarkdownCharacterBar.entries.map { entry in
            GlassAccessoryBar.characterButton(
                character: entry.character,
                label: entry.accessibilityLabel,
                action: UIAction(title: entry.character) { [weak self] _ in
                    self?.typeFromBar(entry.character)
                },
                variants: entry.variants,
                onVariant: { [weak self] variant in
                    self?.typeFromBar(variant)
                }
            )
        }
    }
}

/// The format commands on the iOS keyboard bar, persisted in `UserDefaults`. The bar is stable:
/// a command is added at the end the first time it's used and then keeps its place, so items
/// don't move or vanish as the person formats. When the bar is full (`maxCount`), adding one
/// evicts the least-used item (the newest of those tied). Long-pressing an item removes it.
/// Seeded with `defaultCommands` so the bar isn't empty on first launch.
///
/// Until 1.80 this was a most-recently-used list under the same key; that saved list is read as
/// the bar's order, so an existing bar stays as it was last shown.
struct RecentFormatCommands {
    /// Ten icons fit an iPad's bar beside Aa, + and the character buttons; on an iPhone the bar
    /// scrolls (GOTCHAS #75, #145).
    static let maxCount = 10
    static let defaultsKey = "swash.recentFormatCommands"
    /// How often each command was used from any format surface, for choosing what to evict.
    static let usesKey = "swash.recentFormatCommandUses"
    static let didChangeNotification = Notification.Name("SwashRecentFormatCommandsDidChange")

    /// Initial commands shown before the user has applied any formatting.
    static let defaultCommands: [FormatCommand] = [
        .bold, .italic, .link, .bulletList, .heading(1)
    ]

    static let shared = RecentFormatCommands()

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The bar's commands in their order, capped at `maxCount` with no duplicates.
    /// `defaultCommands` until the bar has been changed; empty if every item was removed.
    var commands: [FormatCommand] {
        let rawValues: [String]?
        if let array = defaults.stringArray(forKey: Self.defaultsKey) {
            rawValues = array
        } else if let string = defaults.string(forKey: Self.defaultsKey) {
            rawValues = string.split(separator: ",").map(String.init)
        } else {
            rawValues = nil
        }
        guard let rawValues else { return Self.defaultCommands }
        var result: [FormatCommand] = []
        for raw in rawValues {
            guard let command = FormatCommand(rawValue: raw), command.isAvailableOnIOS,
                  !result.contains(command) else { continue }
            result.append(command)
            if result.count == Self.maxCount { break }
        }
        // A saved list with nothing usable left (commands dropped from iOS) isn't a choice to empty the bar
        return result.isEmpty && !rawValues.isEmpty ? Self.defaultCommands : result
    }

    /// How often `command` has been used.
    func uses(of command: FormatCommand) -> Int {
        (defaults.dictionary(forKey: Self.usesKey)?[command.rawValue] as? Int) ?? 0
    }

    /// Counts a use of `command` and, the first time, adds it at the end of the bar, evicting the
    /// least-used item if the bar is full. Commands already on the bar don't move.
    func record(_ command: FormatCommand) {
        guard command.isAvailableOnIOS else { return }
        var uses = defaults.dictionary(forKey: Self.usesKey) as? [String: Int] ?? [:]
        uses[command.rawValue, default: 0] += 1
        defaults.set(uses, forKey: Self.usesKey)

        var updated = commands
        guard !updated.contains(command) else { return }
        if updated.count >= Self.maxCount {
            // Least used; among ties, the one added last, so the established items stay put
            let counts = updated.map { uses[$0.rawValue] ?? 0 }
            let fewest = counts.min() ?? 0
            if let index = counts.lastIndex(of: fewest) { updated.remove(at: index) }
        }
        updated.append(command)
        save(updated)
    }

    /// Takes `command` off the bar. Using it again later puts it back at the end.
    func remove(_ command: FormatCommand) {
        var updated = commands
        guard let index = updated.firstIndex(of: command) else { return }
        updated.remove(at: index)
        var uses = defaults.dictionary(forKey: Self.usesKey) as? [String: Int] ?? [:]
        if uses.removeValue(forKey: command.rawValue) != nil { defaults.set(uses, forKey: Self.usesKey) }
        save(updated)
    }

    private func save(_ updated: [FormatCommand]) {
        let rawValues = updated.map(\.rawValue)
        guard defaults.stringArray(forKey: Self.defaultsKey) != rawValues else { return }
        defaults.set(rawValues, forKey: Self.defaultsKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: defaults)
    }

    /// Clears the saved bar and use counts, restoring `defaultCommands`.
    func reset() {
        defaults.removeObject(forKey: Self.defaultsKey)
        defaults.removeObject(forKey: Self.usesKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: defaults)
    }
}

/// How the iOS surfaces lay out the generated format manifest (`FormatManifest`, from
/// PixerateMarkdown): which commands they offer and how they group them. Labels, order, groups
/// and shortcuts come from the manifest; only the icons are Swash's.
enum FormatManifestLayout {
    /// Every format command available on iOS, for the Aa format panel: the manifest's Format menu
    /// commands plus any additional iOS-available manifest commands (such as insert commands), in
    /// manifest order.
    static var formatPanelEntries: [FormatMenuEntry] {
        let menu = FormatManifest.entries(for: .menu).filter(\.command.isAvailableOnIOS)
        let extra = FormatManifest.commands.flatMap { definition -> [FormatMenuEntry] in
            guard !definition.surfaces.contains(.menu) else { return [] }
            var result = definition.variants.compactMap { variant -> FormatMenuEntry? in
                FormatCommand(manifestID: definition.id, params: variant.params).map {
                    FormatMenuEntry(command: $0, label: variant.label, group: definition.group, shortcut: variant.shortcut)
                }
            }
            if let command = FormatCommand(manifestID: definition.id) {
                result.append(FormatMenuEntry(command: command, label: definition.label, group: definition.group, shortcut: definition.shortcut))
            }
            return result
        }.filter { entry in
            entry.command.isAvailableOnIOS && !menu.contains { $0.command == entry.command }
        }
        return menu + extra
    }

    /// All iOS-available variant entries for `command`'s manifest definition, or `[]` when the
    /// command has fewer than two iOS-available variants.
    static func manifestVariantEntries(for command: FormatCommand) -> [FormatMenuEntry] {
        guard let definition = command.definition else { return [] }
        let entries = definition.variants.compactMap { variant -> FormatMenuEntry? in
            guard let variantCommand = FormatCommand(manifestID: definition.id, params: variant.params),
                  variantCommand.isAvailableOnIOS else {
                return nil
            }
            return FormatMenuEntry(
                command: variantCommand,
                label: variant.label,
                group: definition.group,
                shortcut: variant.shortcut
            )
        }
        return entries.count >= 2 ? entries : []
    }

    /// The manifest entry for a single `FormatCommand`.
    static func entry(for command: FormatCommand) -> FormatMenuEntry {
        if let existing = formatPanelEntries.first(where: { $0.command == command }) {
            return existing
        }
        return FormatMenuEntry(
            command: command,
            label: command.label ?? "Format",
            group: command.definition?.group ?? "Format",
            shortcut: command.shortcut
        )
    }

    /// The formatting bar's commands from `recents`, in their stable bar order.
    static func keyboardBarEntries(from recents: RecentFormatCommands = .shared) -> [FormatMenuEntry] {
        recents.commands.map { entry(for: $0) }
    }

    /// The formatting bar's commands from the shared `RecentFormatCommands` store.
    static var keyboardBarEntries: [FormatMenuEntry] {
        keyboardBarEntries(from: .shared)
    }

    /// Formats active at `selection` (raw-Markdown UTF-16 offsets) in `text`.
    static func activeFormats(text: String, selection: NSRange, flavor: MarkdownFlavor = .github) -> Set<FormatCommand> {
        FormatCommandEdits.activeFormats(text: text, selection: selection, flavor: flavor)
    }

    /// `activeFormats` with an existing parse of `text`.
    static func activeFormats(formatting: MarkdownFormatting, text: String, selection: NSRange, flavor: MarkdownFlavor = .github) -> Set<FormatCommand> {
        FormatCommandEdits.activeFormats(formatting: formatting, selection: selection, flavor: flavor)
    }

    /// Splits entries into the manifest's groups (consecutive entries with the same group).
    static func groups(_ entries: [FormatMenuEntry]) -> [[FormatMenuEntry]] {
        split(entries) { $0.group == $1.group }
    }

    /// Splits entries into runs from the same manifest command, so a command's variants
    /// (Heading 1–3) stay together.
    static func commandRuns(_ entries: [FormatMenuEntry]) -> [[FormatMenuEntry]] {
        split(entries) { $0.command.manifestInvocation?.id == $1.command.manifestInvocation?.id }
    }

    private static func split(_ entries: [FormatMenuEntry], together: (FormatMenuEntry, FormatMenuEntry) -> Bool) -> [[FormatMenuEntry]] {
        var result: [[FormatMenuEntry]] = []
        for entry in entries {
            if let last = result.last?.last, together(last, entry) {
                result[result.count - 1].append(entry)
            } else {
                result.append([entry])
            }
        }
        return result
    }

    /// The icon for a group's menu on the formatting bar.
    static func symbolName(forGroup group: String) -> String {
        switch group {
        case "Block": return "list.bullet"
        case "Insert": return "plus.circle"
        default: return "ellipsis.circle"
        }
    }
}

extension FormatCommand {
    /// Whether the iOS editors can apply the command. Table conversion, callouts, footnotes and
    /// the table of contents are macOS editor features (`FormatCommandEdits` has no edit for them).
    var isAvailableOnIOS: Bool {
        switch self {
        case .table, .callout, .footnote, .tableOfContents: return false
        default: return true
        }
    }

    /// Inline formats, which the formatting bar shows as buttons.
    var isInlineFormat: Bool {
        switch self {
        case .bold, .italic, .strikethrough, .code, .link: return true
        default: return false
        }
    }

    /// List formats (bulleted, numbered, to-do).
    var isListFormat: Bool {
        switch self {
        case .bulletList, .numberedList, .taskList: return true
        default: return false
        }
    }

    /// Heading formats (levels 1–6).
    var isHeadingFormat: Bool {
        if case .heading = self { return true }
        return false
    }

    /// The command's icon on iOS (the manifest has labels and shortcuts, not icons).
    var symbolName: String {
        switch self {
        case .bold: return "bold"
        case .italic: return "italic"
        case .strikethrough: return "strikethrough"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .link: return "link"
        case .heading(let level): return (1...6).contains(level) ? "\(level).square" : "textformat.size"
        case .paragraph: return "text.alignleft"
        case .bulletList: return "list.bullet"
        case .numberedList: return "list.number"
        case .taskList: return "checklist"
        case .quote: return "text.quote"
        case .codeBlock: return "curlybraces"
        case .table: return "tablecells"
        case .callout: return "exclamationmark.bubble"
        case .footnote: return "textformat.superscript"
        case .tableOfContents: return "list.bullet.indent"
        }
    }

    /// The icon for a menu of the command's variants (Heading 1–3).
    var variantsSymbolName: String {
        if case .heading = self { return "textformat.size" }
        return symbolName
    }
}

private var isSourceModeKey: UInt8 = 0

// MARK: - Markdown character bar

/// An entry in the Markdown character strip on the keyboard bar (#191).
struct MarkdownCharacterEntry: Equatable {
    let character: String
    let accessibilityLabel: String
    let variants: [String]

    init(_ character: String, label: String, variants: [String] = []) {
        self.character = character
        self.accessibilityLabel = label
        self.variants = variants
    }
}

/// The Markdown characters that are awkward to reach on the iOS keyboard (#191).
enum MarkdownCharacterBar {
    /// Opening characters that automatically pair with a closing counterpart when tapped from the bar.
    static let pairs: [String: String] = [
        "[": "]",
        "(": ")",
    ]

    static let entries: [MarkdownCharacterEntry] = [
        MarkdownCharacterEntry("#", label: "Number sign", variants: ["##", "###"]),
        MarkdownCharacterEntry("*", label: "Asterisk", variants: ["**"]),
        MarkdownCharacterEntry("_", label: "Underscore", variants: ["__"]),
        MarkdownCharacterEntry("`", label: "Backtick", variants: ["```"]),
        MarkdownCharacterEntry(">", label: "Greater than"),
        MarkdownCharacterEntry("-", label: "Hyphen", variants: ["---"]),
        MarkdownCharacterEntry("[", label: "Left bracket", variants: ["[ ]"]),
        MarkdownCharacterEntry("]", label: "Right bracket"),
        MarkdownCharacterEntry("(", label: "Left parenthesis"),
        MarkdownCharacterEntry(")", label: "Right parenthesis"),
        MarkdownCharacterEntry("|", label: "Vertical bar"),
        MarkdownCharacterEntry("!", label: "Exclamation mark"),
        MarkdownCharacterEntry("~", label: "Tilde", variants: ["~~"]),
    ]
}

/// Presents the iOS photo library or file picker for the Insert panel's Image action, copies
/// picked images into the document's `assets/` folder when `baseURL` is available, and falls
/// back to the markdown template if the document is untitled or writing fails.
@MainActor
final class IOSImagePickerCoordinator: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private let baseURL: URL?
    private let onInsert: (String, String) -> Void
    private let onFallback: () -> Void
    private let onCancel: () -> Void

    init(
        baseURL: URL?,
        onInsert: @escaping (String, String) -> Void,
        onFallback: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.baseURL = baseURL
        self.onInsert = onInsert
        self.onFallback = onFallback
        self.onCancel = onCancel
    }

    nonisolated deinit {}

    func presentPhotoPicker(from presenter: UIViewController) {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        picker.presentationController?.delegate = self
        presenter.present(picker, animated: true)
    }

    func presentFilePicker(from presenter: UIViewController) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.presentationController?.delegate = self
        presenter.present(picker, animated: true)
    }

    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        Task { @MainActor in
            self.onCancel()
        }
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        Task { @MainActor in
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider else {
                self.onCancel()
                return
            }
            let items = await IOSImageInsertion.loadItems(from: [provider])
            if case .data(let data, let ext, let name) = items.first {
                self.insertData(data, suggestedName: name, preferredExtension: ext)
            } else {
                self.onFallback()
            }
        }
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Task { @MainActor in
            guard let url = urls.first else {
                self.onCancel()
                return
            }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let rawData = try Data(contentsOf: url)
                let name = url.deletingPathExtension().lastPathComponent
                let sourceType = UTType(filenameExtension: url.pathExtension)
                let normalized = await Task.detached(priority: .userInitiated) {
                    IOSImageInsertion.normalizeImageData(rawData, sourceType: sourceType)
                }.value
                if let normalized {
                    self.insertData(normalized.data, suggestedName: name, preferredExtension: normalized.extension)
                } else {
                    let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
                    self.insertData(rawData, suggestedName: name, preferredExtension: ext)
                }
            } catch {
                self.onFallback()
            }
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in
            self.onCancel()
        }
    }

    private func insertData(_ data: Data, suggestedName: String?, preferredExtension: String) {
        guard let documentURL = baseURL else {
            onFallback()
            return
        }
        FolderAccessManager.shared.ensureAccess(for: documentURL.deletingLastPathComponent())
        do {
            let savedURL = try Self.writeImageData(
                data,
                besides: documentURL,
                name: suggestedName,
                extension: preferredExtension
            )
            let alt = savedURL.deletingPathExtension().lastPathComponent
            let source = MarkdownImageSource.source(for: savedURL, relativeTo: documentURL)
            onInsert(alt, source)
        } catch {
            onFallback()
        }
    }

    /// Writes `data` into the document's assets folder beside `documentURL` with a unique filename.
    static func writeImageData(_ data: Data, besides documentURL: URL, name: String?, extension ext: String, date: Date = Date()) throws -> URL {
        try ImageAssetStore.writeImageData(
            data,
            besides: documentURL,
            name: name,
            defaultNamePrefix: "Image-",
            dateFormat: "yyyyMMdd-HHmmss",
            extension: ext,
            separator: "-",
            date: date
        )
    }
}
/// The partner tap's delegate: only taps on a mark, alongside UIKit's own taps.
private final class PartnerTapFilter: NSObject, UIGestureRecognizerDelegate {
    weak var textView: MarkdownEditingTextView?

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let textView, touch.view === textView else { return false }
        return textView.isOnPartnerMark(touch.location(in: textView))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// The reading tap's delegate and the editors' drop delegate (a scroll view is already the
/// delegate of its own gestures, GOTCHAS on `TaskTapFilter`).
private final class ReadingTapFilter: NSObject, UIGestureRecognizerDelegate, UITextDropDelegate {
    weak var textView: MarkdownEditingTextView?

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Only while reading, and only on the text itself (not a hosted table or a code badge)
        guard let textView, textView.isReading, touch.view === textView else { return false }
        textView.readingTapBeganWithSelection = textView.selectedRange.length > 0
        textView.readingTapTouch = touch
        textView.readingTapBeganAt = touch.timestamp
        return textView.readingTapShouldBegin(at: touch.location(in: textView))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    /// A double tap selects a word and stays in reading, so the single tap waits for it to fail.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        guard let textView, let tap = other as? UITapGestureRecognizer, other.view?.isDescendant(of: textView) == true else { return false }
        return tap.numberOfTapsRequired > 1
    }

    // MARK: Drops

    /// A read-only text view takes drops only if it says so; it's editable for the drop, which
    /// enters writing as it lands (`willPerformDrop`).
    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           willBecomeEditableForDrop drop: UITextDropRequest) -> UITextDropEditability {
        guard let textView, textView.isReading else { return .no }
        return textView.controller?.activity?.canWrite == true ? .temporary : .no
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           proposalForDrop drop: UITextDropRequest) -> UITextDropProposal {
        guard IOSImageInsertion.isImageDrop(drop.dropSession) else {
            let operation: UIDropOperation = drop.isSameView ? .move : .copy
            let proposal = UITextDropProposal(operation: operation)
            proposal.dropPerformer = .view
            return proposal
        }
        guard let textView, textView.isEditable || textView.controller?.activity?.canWrite == true else {
            return UITextDropProposal(operation: .forbidden)
        }
        let proposal = UITextDropProposal(operation: .copy)
        proposal.dropAction = .insert
        proposal.dropPerformer = .delegate
        return proposal
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable, willPerformDrop drop: UITextDropRequest) {
        textView?.enterWriting(.drop, focus: false)
        guard let textView, IOSImageInsertion.isImageDrop(drop.dropSession) else { return }
        let storageOffset = textView.offset(from: textView.beginningOfDocument, to: drop.dropPosition)
        let rawOffset = textView.rawOffset(forStorageOffset: storageOffset)
        let providers = drop.dropSession.items.map(\.itemProvider)
        textView.handleImageDrop(providers: providers, atRawOffset: rawOffset)
    }

    /// `.temporary` puts the view back to read-only after the drop: it's being written now.
    func textDroppableView(_ textDroppableView: UIView & UITextDroppable, dropSessionDidEnd session: UIDropSession) {
        guard let textView else { return }
        textView.applyActivity()
        DispatchQueue.main.async { [weak textView] in textView?.applyActivity() }
    }
}

private extension UIView {
    /// The first responder among this view and its subviews, if any.
    var firstResponderView: UIView? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let found = subview.firstResponderView { return found }
        }
        return nil
    }
}

// MARK: - Find in the toolbar (#394)

extension MarkdownEditingTextView: InlineFindTarget {
    var inlineFindString: NSString { textStorage.string as NSString }
    var inlineFindSelection: NSRange { selectedRange }
    var inlineFindHasFocus: Bool { isFirstResponder }

    func showInlineFindMatches(_ matches: [NSRange], current: Int?, reveal: Bool) {
        let highlights = inlineFindHighlights ?? InlineFindHighlights(in: self)
        inlineFindHighlights = highlights
        highlights.show(matches, current: current, in: self)
        if reveal, let current, current < matches.count, NSMaxRange(matches[current]) <= textStorage.length {
            scrollRangeToVisible(matches[current])
        }
    }

    func finishInlineFind(selecting range: NSRange?, focus: Bool) {
        inlineFindHighlights?.remove()
        inlineFindHighlights = nil
        if let range, NSMaxRange(range) <= textStorage.length {
            selectedRange = range
        }
        if focus { becomeFirstResponder() }
    }
}

/// Highlights for the toolbar search, drawn beneath the text. Not UITextView's found-text
/// decorations, which draw only while a find session (the find bar) is up, and not the layout
/// manager's temporary attributes, which iOS doesn't have (GOTCHAS #171). Shape layers in the
/// text view's content coordinates, so they scroll with the text.
@MainActor
final class InlineFindHighlights {
    private let others = CAShapeLayer()
    private let current = CAShapeLayer()
    private var matches: [NSRange] = []
    private var currentIndex: Int?
    private var laidOutWidth: CGFloat = 0

    init(in textView: UITextView) {
        others.fillColor = UIColor.systemYellow.withAlphaComponent(0.35).cgColor
        current.fillColor = UIColor.systemYellow.cgColor
        // Beneath the text container view, which draws the text
        textView.layer.insertSublayer(current, at: 0)
        textView.layer.insertSublayer(others, at: 0)
    }

    nonisolated deinit {}

    func show(_ matches: [NSRange], current index: Int?, in textView: UITextView) {
        self.matches = matches
        currentIndex = index
        layout(in: textView)
    }

    /// The text reflowed (a rotation, a fold, the sidebar): the highlights follow.
    func layoutIfWidthChanged(in textView: UITextView) {
        guard textView.bounds.width != laidOutWidth else { return }
        layout(in: textView)
    }

    func remove() {
        others.removeFromSuperlayer()
        current.removeFromSuperlayer()
    }

    private func layout(in textView: UITextView) {
        laidOutWidth = textView.bounds.width
        let layoutManager = textView.layoutManager
        let container = textView.textContainer
        let length = textView.textStorage.length
        let inset = textView.textContainerInset
        let otherPath = UIBezierPath()
        let currentPath = UIBezierPath()
        for (index, range) in matches.enumerated() where NSMaxRange(range) <= length {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                                  in: container) { rect, _ in
                let box = UIBezierPath(roundedRect: rect.offsetBy(dx: inset.left, dy: inset.top).insetBy(dx: -1, dy: 0), cornerRadius: 3)
                (index == self.currentIndex ? currentPath : otherPath).append(box)
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        others.path = otherPath.cgPath
        current.path = currentPath.cgPath
        CATransaction.commit()
    }
}

#endif
