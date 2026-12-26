//
//  SwashTextView.swift
//  Swash
//
//  Created by Jack James on 13/07/2026.
//

#if os(macOS)
import SwiftUI
import MacAppKitExtras
import AppKit
import PixerateCore
import PixerateMarkdown

func logDebug(_ message: String) {
    // No-op in production. Diagnostics disabled.
}

extension NSPasteboard.PasteboardType {
    /// Raw Markdown written by Swash's own copy, so copy/paste between Swash documents is lossless.
    static let swashMarkdown = NSPasteboard.PasteboardType("com.pixerate.swash.markdown")
}

/// Opens a link to another note (a folder window's relative and `[[wiki]]` links). Returns false
/// to let the system open the link as usual.
typealias NoteLinkHandler = @MainActor @Sendable (URL) -> Bool

/// A selection for the editor to show once it has loaded `fileURL`, such as a search result.
/// Shown once: views rebuilt later (switching view modes) don't repeat it.
final class TextRevealRequest {
    let fileURL: URL
    /// In raw-Markdown offsets.
    let range: NSRange
    var isHandled = false

    init(fileURL: URL, range: NSRange) {
        self.fileURL = fileURL.standardizedFileURL
        self.range = range
    }
}

/// Weak registry mapping open document and folder windows to their live `SwashEditorController`
/// so Cocoa Scripting (`NSDocument` / `NSWindow`) can read and move the editor selection without
/// coupling `SwashQuickLookExtension` to `SwashAppleScript.swift`.
@MainActor
enum SwashEditorWindowRegistry {
    private final class Entry {
        weak var window: NSWindow?
        weak var editor: SwashEditorController?

        init(window: NSWindow, editor: SwashEditorController) {
            self.window = window
            self.editor = editor
        }
    }

    private static var entries: [Entry] = []

    private static func prune() {
        entries.removeAll { $0.window == nil || $0.editor == nil }
    }

    static func register(window: NSWindow, editor: SwashEditorController) {
        prune()
        if let existing = entries.first(where: { $0.window === window }) {
            existing.editor = editor
        } else {
            entries.append(Entry(window: window, editor: editor))
        }
    }

    static func unregister(window: NSWindow) {
        entries.removeAll { $0.window == nil || $0.editor == nil || $0.window === window }
    }

    static func editor(for window: NSWindow) -> SwashEditorController? {
        prune()
        return entries.first(where: { $0.window === window })?.editor
    }

    static func editor(for document: NSDocument) -> SwashEditorController? {
        prune()
        let docWindows = document.windowControllers.compactMap(\.window)
        if let match = entries.first(where: { entry in
            guard let win = entry.window else { return false }
            return docWindows.contains(where: { $0 === win })
        }) {
            return match.editor
        }
        return entries.first(where: { entry in
            guard let win = entry.window else { return false }
            return NSDocumentController.shared.document(for: win) === document
        })?.editor
    }
}

nonisolated private struct NoteLinkHandlerKey: EnvironmentKey {
    static let defaultValue: NoteLinkHandler? = nil
}

nonisolated private struct TextRevealRequestKey: EnvironmentKey {
    static let defaultValue: TextRevealRequest? = nil
}

extension EnvironmentValues {
    var noteLinkHandler: NoteLinkHandler? {
        get { self[NoteLinkHandlerKey.self] }
        set { self[NoteLinkHandlerKey.self] = newValue }
    }
    var textRevealRequest: TextRevealRequest? {
        get { self[TextRevealRequestKey.self] }
        set { self[TextRevealRequestKey.self] = newValue }
    }
}

/// `[[wiki]]` links are marked with this scheme; the note name follows, percent-encoded.
let wikiLinkScheme = "swash-note"

/// Lets SwiftUI views apply document edits through the live text view, so they are undoable and
/// keep the editor's selection, scroll position and styling intact.
/// Target for closure-backed menu items.
final class BlockMenuTarget: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func select() { action() }
}

/// What the Edit menu's writing partner items can act on in the focused document (#318).
struct PartnerMenuState: Equatable {
    /// A suggestion the partner is offering (Accept and Dismiss Suggestion).
    var hasSuggestion = false
    /// Marks of what it isn't sure about (Review What to Check, Next and Previous to Check).
    var markCount = 0
    /// The active mark has another candidate (Show Other Choice).
    var hasOtherChoice = false
    /// Edits it made this session (Writing Partner Edits…).
    var editCount = 0
}

final class SwashEditorController {
    weak var textView: NSTextView?
    weak var coordinator: SwashTextView.Coordinator?
    /// The toolbar's search field (#394), kept here so it outlives editor rebuilds.
    @MainActor lazy var inlineFind: InlineFindModel = {
        let model = InlineFindModel()
        model.resolveTarget = { [weak self] in self?.textView as? SwashNSTextView }
        model.presentReplace = { [weak self] query in
            guard let self else { return }
            FindPasteboard.setQuery(query)
            guard self.enterWriting(.command, focus: false) else { return }
            self.presentFind(showingReplace: true)
        }
        model.presentFindBar = { [weak self] query in
            FindPasteboard.setQuery(query)
            self?.presentFind(showingReplace: false)
        }
        return model
    }()
    /// Whether the document is being read or written, set by `ContentView`, which owns it (one
    /// per document). The text view asks it and moves it into writing; nil only before the
    /// document screen first appears.
    @MainActor var activity: DocumentActivityModel? {
        didSet {
            // Editable the moment the document enters writing, so a trigger can go on to edit, and
            // the on-device model warms then rather than when the document opened (PR 9)
            activity?.onEnterWriting(for: self) { [weak self] in
                self?.applyActivity()
                self?.prewarmWritingPartner()
            }
            applyActivity()
            // A document that opens for writing (a new one) warms as it opens
            if activity?.isWriting == true { prewarmWritingPartner() }
        }
    }
    /// Whether the editor takes edits: while the document is being written, or before the document
    /// screen has handed over its model.
    @MainActor var isWriting: Bool { activity?.isWriting ?? true }

    /// Makes the editor on screen read-only while the document is being read (selectable, so
    /// selecting, copying, Look Up and Find still work) and editable while it's being written.
    /// The system's spelling and grammar underlines are off while reading (PR 9).
    @MainActor func applyActivity() {
        guard let textView else { return }
        if activity != nil, let coordinator {
            MacWritingPartnerHost.host(for: textView, coordinator: coordinator)?.setReading(!isWriting)
        }
        guard textView.isEditable != isWriting else { return }
        textView.isEditable = isWriting
        if isWriting { coordinator?.holdCaretCentringForEntry() }
    }

    /// Warms the writing partner's on-device model, if the document is being written and the
    /// partner would use it (`WritingPartnerSession.prewarmBandleaderIfNeeded`).
    @MainActor func prewarmWritingPartner() {
        guard let textView, let coordinator else { return }
        coordinator.writingPartner.prewarmBandleaderIfNeeded(in: textView, coordinator: coordinator)
    }

    /// Moves the document into writing for a command that edits (a format or insert command, from
    /// the Format menu, a shortcut or the editor), and returns whether it can go ahead: false only
    /// for a read-only document. With `focus`, the editor becomes first responder, keeping its
    /// selection; with none to act on, the caret goes to the first fully visible line.
    @MainActor @discardableResult
    func enterWriting(_ trigger: WritingTrigger, focus: Bool) -> Bool {
        if let activity, !activity.enterWriting(trigger) { return false }
        guard focus, let textView else { return true }
        if let window = textView.window, window.firstResponder !== textView { window.makeFirstResponder(textView) }
        (textView as? SwashNSTextView)?.placeCaretInViewIfNeeded()
        return true
    }
    /// Gives a document that just opened for writing the keyboard (READING_AND_WRITING_PLAN.md
    /// section 1.3): once the editor is in its window, it becomes first responder with the caret at
    /// the end of the text. `waitingForText` holds off until a seeded note's text has reached the
    /// text view (SwiftUI hands it over on its next update). Does nothing unless the document's
    /// model `wantsOpeningFocus`, which it clears, so it happens once per document.
    @MainActor func takeOpeningFocusIfNeeded(waitingForText: Bool, attempts: Int = 20) {
        guard let activity, activity.wantsOpeningFocus, activity.isWriting else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let activity = self.activity, activity.wantsOpeningFocus, activity.isWriting else { return }
            if let textView = self.textView, textView.window != nil,
               !waitingForText || !textView.string.isEmpty,
               textView.takeFocusAsNewDocument() {
                activity.openingFocusTaken()
            } else if attempts > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.takeOpeningFocusIfNeeded(waitingForText: waitingForText, attempts: attempts - 1)
                }
            }
        }
    }

    /// Called when the find bar's search has matches it can't show (inside tables and images in
    /// Formatted) or Replace All skipped some; nil when there's nothing to say (#271).
    var onFindHintChange: ((EditorFindHint?) -> Void)?
    /// Whether the next editor shown opens the find bar ("Show in Source"), with Replace.
    private var pendingFind: Bool?

    /// Opens the find bar, on the last search, in the editor shown next.
    func presentFindInNextEditor(showingReplace: Bool) {
        pendingFind = showingReplace
    }

    /// Focuses the live text view (without entering writing) and opens the find or replace bar.
    @MainActor
    func presentFind(showingReplace: Bool) {
        guard let textView = textView as? SwashNSTextView else { return }
        // One search at a time: the toolbar's field closes as the bar opens
        inlineFind.end(focusEditor: false)
        textView.window?.makeFirstResponder(textView)
        textView.textFinder.performAction(showingReplace ? .showReplaceInterface : .showFindInterface)
        textView.refreshFindHint()
    }

    /// Opens the find bar in `textView` if "Show in Source" asked for it and it's a new editor.
    fileprivate func showPendingFind(in textView: SwashNSTextView, isNewEditor: Bool) {
        guard isNewEditor, let showingReplace = pendingFind else { return }
        pendingFind = nil
        DispatchQueue.main.async { [weak textView] in
            guard let textView, let window = textView.window else { return }
            window.makeFirstResponder(textView)
            textView.textFinder.performAction(showingReplace ? .showReplaceInterface : .showFindInterface)
            textView.textFinder.performAction(.nextMatch)
        }
    }
    /// Agents' carets, selections and changed ranges, drawn over the text (#151, #152).
    var agentCarets: AgentCaretStore? {
        didSet { attachAgentCarets() }
    }
    private var cachedFormatting: MarkdownFormatting?
    private var cachedFlavor: MarkdownFlavor?

    /// Where the bubble menu is drawn (overlay coordinates), so the editor shows the arrow over it.
    var bubbleMenuFrame: NSRect? {
        didSet { (textView as? SwashNSTextView)?.bubbleMenuFrame = bubbleMenuFrame }
    }
    
    /// Parsed formatting state for `text`, reused until the text changes. `flavor` defaults to the
    /// editor's (Slack mrkdwn has its own inline syntax, SlackMarkdown.swift).
    func formatting(for text: String, flavor: MarkdownFlavor? = nil) -> MarkdownFormatting {
        // Share the editor's parse when it has one for this text
        if let coordinator = coordinator { return coordinator.formatting(for: text, flavor: flavor) }
        let flavor = flavor ?? .github
        if let cached = cachedFormatting, cached.text == text, cachedFlavor == flavor { return cached }
        let formatting = MarkdownFormatting(text: text, flavor: flavor)
        cachedFormatting = formatting
        cachedFlavor = flavor
        return formatting
    }

    /// The live editor selection in raw-markdown offsets (the published binding omits plain carets).
    var currentRawSelection: NSRange? {
        guard let textView = textView, let coordinator = coordinator else { return nil }
        return coordinator.rawRange(forStorage: textView.selectedRange(), in: textView)
    }
    
    private var cachedOutline: (text: String, outline: MarkdownOutline)?
    private var cachedStatistics: (text: String, statistics: MarkdownStatistics)?

    private var cachedCodeRanges: (text: String, ranges: MarkdownParser.CodeRanges)?
    
    /// Code blocks and spans of `text`, reused until the text changes. The bubble menu asks for
    /// them several times per update (code format, context, code block checks).
    func codeRanges(for text: String) -> MarkdownParser.CodeRanges {
        if let cached = cachedCodeRanges, cached.text == text { return cached.ranges }
        let ranges = MarkdownParser.codeRanges(in: text)
        cachedCodeRanges = (text, ranges)
        return ranges
    }
    
    /// Heading outline of `text`, reused until the text changes.
    func outline(for text: String) -> MarkdownOutline {
        if let cached = cachedOutline, cached.text == text { return cached.outline }
        let outline = MarkdownOutline(document: formatting(for: text).document)
        cachedOutline = (text, outline)
        return outline
    }

    /// Reader-facing statistics of `text`, reused until the text changes.
    func statistics(for text: String) -> MarkdownStatistics {
        if let cached = cachedStatistics, cached.text == text { return cached.statistics }
        let statistics = MarkdownStatistics(document: formatting(for: text).document)
        cachedStatistics = (text, statistics)
        return statistics
    }

    /// Moves the caret to `rawLocation` and scrolls it near the top of the editor.
    func reveal(rawLocation: Int) {
        guard let textView = textView, let coordinator = coordinator else { return }
        let range = coordinator.storageRange(forRaw: NSRange(location: rawLocation, length: 0), in: textView)
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
        if let layoutManager = textView.layoutManager, let container = textView.textContainer,
           let clipView = textView.enclosingScrollView?.contentView {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
            let y = max(0, rect.minY + textView.textContainerOrigin.y - 12)
            clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: min(y, max(0, textView.frame.height - clipView.bounds.height))))
            textView.enclosingScrollView?.reflectScrolledClipView(clipView)
        } else {
            textView.scrollRangeToVisible(range)
        }
    }

    /// Jumps from a footnote reference to its definition, or from the definition to its first reference.
    func revealFootnote(_ footnote: MarkdownFormatting.Footnote) {
        if footnote.isDefinition, let reference = footnote.references.first {
            reveal(rawLocation: reference.location)
        } else if let content = footnote.definitionContent {
            reveal(rawLocation: content.location)
        }
    }

    /// Applies `newText` as a minimal edit to the live editor. Returns false when no editor is attached,
    /// in which case the caller should assign the document text directly.
    @discardableResult
    func apply(newText: String, selection: NSRange?, actionName: String) -> Bool {
        guard let textView = textView, let coordinator = coordinator, textView.window != nil else { return false }
        coordinator.applyEdit(in: textView, newRawText: newText, rawSelection: selection, actionName: actionName)
        return true
    }

    /// The live raw Markdown of the attached editor (styled storage turned back into source), or
    /// nil when no editor is attached.
    var currentRawText: String? {
        guard let textView = textView, let coordinator = coordinator else { return nil }
        return coordinator.rawText(of: textView)
    }

    /// Called when the user edits the document (not during an agent edit), with the replaced
    /// raw-Markdown range, the replacement's UTF-16 length and the new raw Markdown.
    var onUserRawEdit: ((_ replacedRawRange: NSRange, _ replacementLength: Int, _ newRaw: String) -> Void)?

    /// Maps `position` through a sequence of ascending, non-overlapping raw edits.
    static func mapRawPosition(_ position: Int, through edits: [(range: NSRange, replacementLength: Int)]) -> Int {
        var delta = 0
        for edit in edits {
            if position < edit.range.location || (position == edit.range.location && edit.range.length > 0) { break }
            if position < NSMaxRange(edit.range) { return edit.range.location + delta + edit.replacementLength }
            delta += edit.replacementLength - edit.range.length
        }
        return position + delta
    }

    /// Maps `selection` through `edits`, clamping to `newLength`.
    static func mapRawSelection(_ selection: NSRange, through edits: [(range: NSRange, replacementLength: Int)], newLength: Int) -> NSRange {
        let start = mapRawPosition(selection.location, through: edits)
        let end = max(start, mapRawPosition(NSMaxRange(selection), through: edits))
        let clampedStart = min(max(0, start), newLength)
        return NSRange(location: clampedStart, length: min(max(0, end - start), newLength - clampedStart))
    }

    /// Computes the single changed raw-Markdown span between `old` and `new` (common UTF-16 prefix and suffix removed).
    static func rawEditDelta(from old: NSString, to new: NSString) -> (range: NSRange, replacementLength: Int) {
        let minLength = min(old.length, new.length)
        var prefix = 0
        while prefix < minLength && old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        if prefix > 0 && CFStringIsSurrogateHighCharacter(old.character(at: prefix - 1)) { prefix -= 1 }
        var suffix = 0
        while suffix < minLength - prefix &&
              old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        if suffix > 0 && CFStringIsSurrogateLowCharacter(old.character(at: old.length - suffix)) { suffix -= 1 }
        return (NSRange(location: prefix, length: old.length - prefix - suffix), new.length - prefix - suffix)
    }

    /// An agent tool's edit (#49, #151): like `apply`, but never merged into the user's typing, so
    /// each tool call is its own undo step, and the user's selection is mapped through the agent's
    /// raw edits (`edits`, or the changed span when empty) rather than moved to the agent's.
    @discardableResult
    func applyAgentEdit(
        newText: String,
        edits: [(range: NSRange, replacementLength: Int)] = [],
        actionName: String
    ) -> Bool {
        // An edit is writing, even an agent's: the document enters writing, without focusing the
        // editor (READING_AND_WRITING_PLAN.md, open question 4). Agents don't edit read-only documents.
        MainActor.assumeIsolated { _ = enterWriting(.agentEdit, focus: false) }
        guard let textView = textView, let coordinator = coordinator, textView.window != nil else { return false }
        let userSelectionBefore = coordinator.rawRange(forStorage: textView.selectedRange(), in: textView)
        let oldRaw = coordinator.rawText(of: textView) as NSString
        let newRaw = newText as NSString
        let effectiveEdits = edits.isEmpty ? [Self.rawEditDelta(from: oldRaw, to: newRaw)] : edits
        let mappedUserSelection = Self.mapRawSelection(userSelectionBefore, through: effectiveEdits, newLength: newRaw.length)
        textView.breakUndoCoalescing()
        coordinator.isApplyingAgentEdit = true
        defer { coordinator.isApplyingAgentEdit = false }
        coordinator.applyEdit(in: textView, newRawText: newText, rawSelection: mappedUserSelection, actionName: actionName)
        textView.breakUndoCoalescing()
        return true
    }

    /// Draws `agentCarets` in the attached editor's overlay, or stops drawing them when nil.
    func attachAgentCarets() {
        guard let textView = textView else { return }
        if let agentCarets {
            WritingPartnerOverlay.overlay(for: textView).attachExternal(carets: agentCarets, coordinator: coordinator)
        } else {
            WritingPartnerOverlay.existing(in: textView)?.detachExternal()
        }
    }

    /// Selects `range` (raw-Markdown offsets) and scrolls it into view, without taking focus.
    func select(rawRange range: NSRange) {
        guard let textView = textView, let coordinator = coordinator else { return }
        let storage = coordinator.storageRange(forRaw: range, in: textView)
        textView.setSelectedRange(storage)
        textView.scrollRangeToVisible(storage)
    }

    /// Clamps `range` to valid UTF-16 bounds of `rawText` without splitting a grapheme cluster (e.g. emoji).
    static func clampedRawRange(_ range: NSRange, in rawText: String) -> NSRange {
        let ns = rawText as NSString
        let total = ns.length
        var start = min(max(0, range.location), total)
        let maxLen = total - start
        var end = start + min(max(0, range.length), maxLen)

        if start > 0 && start < total {
            let seq = ns.rangeOfComposedCharacterSequence(at: start)
            if seq.location < start { start = seq.location }
        }
        if end < start { end = start }
        if end > start && end < total {
            let seq = ns.rangeOfComposedCharacterSequence(at: end - 1)
            if NSMaxRange(seq) > end { end = min(total, NSMaxRange(seq)) }
        }
        return NSRange(location: start, length: end - start)
    }

    /// Current selection in raw-Markdown UTF-16 offsets, or nil if no editor is attached.
    var scriptingSelection: NSRange? {
        guard let textView = textView, let coordinator = coordinator else { return nil }
        return coordinator.rawRange(forStorage: textView.selectedRange(), in: textView)
    }

    /// Currently selected raw Markdown substring, or nil if no editor is attached.
    var scriptingSelectedText: String? {
        guard let range = scriptingSelection, let rawText = currentRawText else { return nil }
        let clamped = Self.clampedRawRange(range, in: rawText)
        return (rawText as NSString).substring(with: clamped)
    }

    /// Sets the selection in raw-Markdown UTF-16 offsets, scrolls it into view, and makes the
    /// text view first responder in its window without activating the app or entering writing mode.
    @discardableResult
    func setScriptingSelection(rawRange: NSRange) -> NSRange? {
        guard let textView = textView, let coordinator = coordinator else { return nil }
        let rawText = coordinator.rawText(of: textView)
        let clamped = Self.clampedRawRange(rawRange, in: rawText)
        let storage = coordinator.storageRange(forRaw: clamped, in: textView)
        if textView.textStorage?.length == 0 && !rawText.isEmpty {
            coordinator.pendingRawSelection = clamped
        }
        if let window = textView.window, window.firstResponder !== textView {
            window.makeFirstResponder(textView)
        }
        textView.setSelectedRange(storage)
        textView.scrollRangeToVisible(storage)
        return clamped
    }

    /// Accepts the active writing-partner suggestion in the attached editor, if any.
    @discardableResult
    func acceptSuggestion() -> Bool {
        guard let textView = textView, let coordinator = coordinator else { return false }
        return coordinator.writingPartner.acceptSuggestion(in: textView, coordinator: coordinator)
    }

    /// Dismisses the active writing-partner suggestion in the attached editor, if any.
    @discardableResult
    func dismissSuggestion() -> Bool {
        guard let textView = textView, let coordinator = coordinator else { return false }
        return coordinator.writingPartner.dismissSuggestion(in: textView, coordinator: coordinator)
    }

    /// Whether the attached editor currently has a writing-partner suggestion.
    var hasSuggestion: Bool {
        guard let coordinator = coordinator else { return false }
        return !coordinator.writingPartner.suggestions.isEmpty
    }

    // MARK: Marks (#128)

    /// Called with the number of the partner's marks, for the status bar's "3 to check".
    var onPartnerMarksChange: ((Int) -> Void)?
    private(set) var partnerMarkCount = 0

    func partnerMarksDidChange(_ count: Int) {
        partnerMenuStateMayHaveChanged()
        guard count != partnerMarkCount else { return }
        partnerMarkCount = count
        onPartnerMarksChange?(count)
    }

    // MARK: Edit menu state (#318)

    /// Called with what the Edit menu's writing partner items can act on, so each is disabled
    /// when choosing it would do nothing. SwiftUI's menu items don't ask the text view's
    /// `validateUserInterfaceItem`, so the state is published as a focused value instead.
    var onPartnerMenuStateChange: ((PartnerMenuState) -> Void)?
    private(set) var partnerMenuState = PartnerMenuState()
    private var isPartnerMenuStateRefreshQueued = false

    /// Recomputes the menu state on the next turn of the run loop: the partner changes its state
    /// in the middle of edits and view updates, and several changes come together.
    func partnerMenuStateMayHaveChanged() {
        guard !isPartnerMenuStateRefreshQueued else { return }
        isPartnerMenuStateRefreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isPartnerMenuStateRefreshQueued = false
            let state = self.currentPartnerMenuState()
            guard state != self.partnerMenuState else { return }
            self.partnerMenuState = state
            self.onPartnerMenuStateChange?(state)
        }
    }

    private func currentPartnerMenuState() -> PartnerMenuState {
        guard let partner = coordinator?.writingPartner else { return PartnerMenuState() }
        let activeMark = partner.activeMarkID.flatMap { id in partner.marks.first { $0.id == id } }
        return PartnerMenuState(
            hasSuggestion: !partner.suggestions.isEmpty,
            markCount: partner.marks.count,
            hasOtherChoice: (activeMark?.candidates.count ?? 0) > 1,
            editCount: partnerLayerEditCount
        )
    }

    // MARK: Edit layers (#229)

    /// Called when the partner's edit layers may have changed, with how many edits they hold.
    var onPartnerLayersChange: ((Int) -> Void)?
    private(set) var partnerLayerEditCount = 0

    func partnerLayersDidChange(_ count: Int) {
        partnerMenuStateMayHaveChanged()
        guard count != partnerLayerEditCount else { return }
        partnerLayerEditCount = count
        onPartnerLayersChange?(count)
    }

    /// The partner's edits this session, on their Copyedit and Ghostwrite layers.
    func partnerLayerEdits() -> [LayeredEdit] {
        guard let textView = textView, let coordinator = coordinator else { return [] }
        return coordinator.writingPartner.layerEdits(in: textView, coordinator: coordinator)
    }

    /// Reverts the partner's edits `ids` as one undo step, leaving the person's typing alone.
    @discardableResult
    func revertPartnerEdits(_ ids: Set<Int>) -> Int {
        guard let textView = textView, let coordinator = coordinator else { return 0 }
        return coordinator.writingPartner.revertEdits(ids, in: textView, coordinator: coordinator)
    }

    /// Starts stepping through what the partner isn't sure about.
    @discardableResult
    func reviewPartnerMarks() -> Bool {
        guard let textView = textView, let coordinator = coordinator else { return false }
        textView.window?.makeFirstResponder(textView)
        return coordinator.writingPartner.reviewMarks(in: textView, coordinator: coordinator)
    }

    /// Moves the review to the next (1) or previous (-1) mark.
    @discardableResult
    func stepPartnerMarks(by offset: Int) -> Bool {
        guard let textView = textView, let coordinator = coordinator else { return false }
        return coordinator.writingPartner.stepMarks(by: offset, in: textView, coordinator: coordinator)
    }

    /// Whether the writing partner is paused for this document (#112).
    var isPartnerPaused: Bool {
        coordinator?.writingPartner.isPaused ?? false
    }

    /// Pauses or resumes the writing partner for this document (#112).
    func setPartnerPaused(_ paused: Bool) {
        coordinator?.writingPartner.setPaused(paused, in: textView)
    }

    /// Toggles the per-document writing-partner pause (#112).
    @discardableResult
    func togglePartnerPaused() -> Bool {
        coordinator?.writingPartner.togglePaused(in: textView) ?? false
    }
}

final class SwashLayoutManager: NSLayoutManager {
    override func setLineFragmentRect(_ fragmentRect: NSRect, forGlyphRange glyphRange: NSRange, usedRect: NSRect) {
        var rect = fragmentRect
        if let storage = textStorage {
            let characters = characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            rect = RichPreviewInfo.lineFragmentRect(fragmentRect, usedRect: usedRect, characters: characters, in: storage)
        }
        super.setLineFragmentRect(rect, forGlyphRange: glyphRange, usedRect: usedRect)
    }

    override func usedRect(for container: NSTextContainer) -> NSRect {
        RichPreviewInfo.usedRect(super.usedRect(for: container), in: self)
    }

    /// Paints IndentedTextBlock fills from each block's left margin edge, once per block.
    private func fillIndentedTextBlocks(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let textStorage = textStorage else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        var painted = Set<ObjectIdentifier>()
        textStorage.enumerateAttribute(.paragraphStyle, in: charRange, options: []) { value, range, _ in
            guard let style = value as? NSParagraphStyle else { return }
            for case let block as IndentedTextBlock in style.textBlocks {
                guard let color = block.fillColor, !painted.contains(ObjectIdentifier(block)) else { continue }
                painted.insert(ObjectIdentifier(block))
                let blockCharacters = textStorage.range(of: block, at: range.location)
                guard blockCharacters.length > 0 else { continue }
                let blockGlyphs = glyphRange(forCharacterRange: blockCharacters, actualCharacterRange: nil)
                var rect = boundsRect(for: block, glyphRange: blockGlyphs)
                let margin = block.width(for: .margin, edge: .minX)
                rect.origin.x += margin + origin.x
                rect.origin.y += origin.y
                rect.size.width = max(0, rect.size.width - margin)
                color.setFill()
                rect.fill(using: .sourceOver)
            }
        }
    }
    
    /// Draws a rendered formula or diagram centred in the paragraph spacing below its block's last line.
    private func drawRichPreview(_ info: RichPreviewInfo, atCharacter location: Int, origin: NSPoint) {
        let glyph = glyphIndexForCharacter(at: location)
        guard glyph < numberOfGlyphs else { return }
        let lineRect = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        var y = origin.y + used.maxY + RichPreviewInfo.spacing
        if let error = info.error {
            let message = "⚠︎ " + error
            (message as NSString).draw(with: NSRect(x: origin.x + lineRect.minX + 4, y: y, width: max(0, lineRect.width - 8), height: RichPreviewInfo.errorHeight),
                                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: RichPreviewInfo.errorAttributes)
            y += RichPreviewInfo.errorHeight
        }
        guard info.size.width > 0, info.size.height > 0 else { return }
        // Fit the current line width too (the window may have narrowed since the reservation)
        var size = info.size
        let available = max(20, lineRect.width - 8)
        if size.width > available {
            size = NSSize(width: available, height: size.height * available / size.width)
        }
        let rect = NSRect(x: origin.x + lineRect.minX + (lineRect.width - size.width) / 2, y: y, width: size.width, height: size.height)
        info.image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: info.alpha, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
    
    /// The body font, standing in for an empty list item's missing text.
    var defaultBodyFont: NSFont {
        (firstTextView?.delegate as? SwashTextView.Coordinator)?.parent.typography.bodyFont ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
    }

    /// Where a list marker's item text sits, in text-container coordinates.
    func listMarkerGeometry(forMarkerGlyphs markerGlyphs: NSRange, indent: CGFloat) -> ListMarkerGeometry? {
        listMarkerGeometry(forMarkerGlyphs: markerGlyphs, indent: indent, defaultFont: defaultBodyFont)
    }

    /// Draws a list marker as an SF Symbol (#184), matching the iOS editor: a Reminders-style circle for a
    /// task, the system's bullet for its level, or the item's number as text.
    private func drawListMarker(_ marker: ListMarkerInfo, geometry: ListMarkerGeometry, origin: NSPoint, alpha: CGFloat) {
        let rect = ListMarkerSymbols.markerRect(for: marker, geometry: geometry).offsetBy(dx: origin.x, dy: origin.y)
        let view = firstTextView
        let background = view?.backgroundColor ?? .textBackgroundColor
        if let image = ListMarkerSymbols.symbolImage(for: marker, font: geometry.font) {
            let base = marker.isChecked ? (marker.color ?? .controlAccentColor) : ListMarkerSymbols.neutralColor
            let tint = ListMarkerSymbols.accessibleColor(for: base, on: background, in: view)
            ListMarkerSymbols.tinted(image, with: tint)
                .draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        } else {
            let tint = ListMarkerSymbols.accessibleColor(for: marker.color ?? ListMarkerSymbols.neutralColor, on: background, in: view)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: ListMarkerSymbols.numberFont(for: geometry.font),
                .foregroundColor: tint.withAlphaComponent(tint.alphaComponent * alpha)
            ]
            (marker.text as NSString).draw(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width + 4, height: rect.height), withAttributes: attributes)
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        fillIndentedTextBlocks(forGlyphRange: glyphsToShow, at: origin)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        // The writing partner's layers that go behind the text (a ribbon passing under the letters):
        // drawn here, after the background and before the glyphs (#100)
        if let view = firstTextView, let context = NSGraphicsContext.current?.cgContext {
            WritingPartnerOverlay.existing(in: view)?.drawUnderText(in: context)
        }
        
        guard let textStorage = textStorage else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        
        textStorage.enumerateAttribute(.codeBadge, in: charRange, options: []) { value, range, _ in
            guard let badge = value as? CodeBadgeInfo else { return }
            let glyph = glyphIndexForCharacter(at: range.location)
            let lineRect = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let rect = badge.rect(in: lineRect).offsetBy(dx: origin.x, dy: origin.y)
            (badge.title as NSString).draw(at: NSPoint(x: rect.minX + 2, y: rect.minY + 1), withAttributes: CodeBadgeInfo.attributes)
        }
        
        textStorage.enumerateAttribute(.alertIcon, in: charRange, options: []) { value, range, _ in
            guard let icon = value as? AlertIconInfo, let image = icon.image else { return }
            let glyph = glyphIndexForCharacter(at: range.location)
            let lineRect = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let glyphLoc = location(forGlyphAt: glyph)
            let titleX = lineRect.origin.x + glyphLoc.x
            let titleBaseline = origin.y + lineRect.origin.y + glyphLoc.y
            let titleChar = characterIndexForGlyph(at: glyph)
            let titleFont = (titleChar < textStorage.length ? textStorage.attribute(.font, at: titleChar, effectiveRange: nil) as? NSFont : nil) ?? NSFont.systemFont(ofSize: 13, weight: .bold)
            let titleMidY = titleBaseline - titleFont.capHeight / 2
            let size = image.size
            let rect = NSRect(x: origin.x + titleX - size.width - 5, y: round(titleMidY - size.height / 2), width: size.width, height: size.height)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        
        textStorage.enumerateAttribute(.richPreview, in: charRange, options: []) { value, range, _ in
            guard let info = value as? RichPreviewInfo else { return }
            drawRichPreview(info, atCharacter: range.location, origin: origin)
        }
        
        textStorage.enumerateAttribute(.listMarker, in: charRange, options: []) { value, range, _ in
            guard let marker = value as? ListMarkerInfo else { return }
            let markerGlyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard let geometry = listMarkerGeometry(forMarkerGlyphs: markerGlyphs, indent: marker.indent) else { return }
            // Focus Mode dims the item's text with a temporary colour (WritingModes.applyFocus); fade its marker with it
            let itemStart = min(NSMaxRange(range), textStorage.length - 1)
            let isDimmed = temporaryAttribute(.foregroundColor, atCharacterIndex: max(0, itemStart), effectiveRange: nil) != nil
            drawListMarker(marker, geometry: geometry, origin: origin, alpha: isDimmed ? ListMarkerSymbols.unfocusedAlpha : 1)
        }
    }
}

/// AppKit rendering of `ListMarkerStyle`: symbol images, sizes and colours for the Mac editor's list markers.
enum ListMarkerSymbols {
    /// Matches the iOS editor's Focus Mode fade (`StyledLayoutManager.unfocusedAlpha`).
    static let unfocusedAlpha: CGFloat = 0.3

    /// The (untinted) symbol image for a marker, sized from its line's font, or nil for an ordered item.
    static func symbolImage(for marker: ListMarkerInfo, font: NSFont) -> NSImage? {
        guard let name = ListMarkerStyle.symbolName(for: marker) else { return nil }
        let pointSize = ListMarkerStyle.symbolPointSize(for: marker, fontSize: font.pointSize)
        let configuration = marker.isTask
            ? NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular, scale: .medium)
            : NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold, scale: .small)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    static func symbolSize(for marker: ListMarkerInfo, font: NSFont) -> CGSize {
        symbolImage(for: marker, font: font)?.size ?? .zero
    }

    /// The checkbox circle for a task item, just left of the item's text and centred on its first line.
    static func checkboxRect(_ geometry: ListMarkerGeometry) -> CGRect {
        ListMarkerStyle.checkboxRect(size: symbolSize(for: ListMarkerInfo(text: "☐", indent: 0), font: geometry.font), geometry: geometry)
    }

    /// The font an ordered item's number is drawn in, with monospaced digits so numbers line up.
    static func numberFont(for font: NSFont) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: max(11, font.pointSize - 1), weight: .regular)
    }

    /// The rect a marker is drawn in: the checkbox, the bullet, or the number's text box.
    static func markerRect(for marker: ListMarkerInfo, geometry: ListMarkerGeometry) -> CGRect {
        if marker.isTask { return checkboxRect(geometry) }
        if marker.bulletKind != nil {
            return ListMarkerStyle.bulletRect(size: symbolSize(for: marker, font: geometry.font),
                                              checkboxSize: symbolSize(for: ListMarkerInfo(text: "☐", indent: 0), font: geometry.font),
                                              geometry: geometry)
        }
        let font = numberFont(for: geometry.font)
        let size = (marker.text as NSString).size(withAttributes: [.font: font])
        // Just left of where the item's text starts, so it also lines up inside quotes and alerts
        return CGRect(x: geometry.contentX - size.width - 10, y: geometry.baselineY - font.ascender, width: size.width, height: size.height)
    }

    /// Unticked checkboxes, bullets and numbers: `secondaryLabelColor`, or `labelColor` with Increase Contrast.
    static var neutralColor: NSColor {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .labelColor : .secondaryLabelColor
    }

    /// `foreground`, resolved for `view`'s appearance and adjusted if needed to reach 3:1 against `background`.
    static func accessibleColor(for foreground: NSColor, on background: NSColor, in view: NSView?, minContrast: CGFloat = 3.0) -> NSColor {
        var fg = foreground.usingColorSpace(.sRGB)
        var bg = background.usingColorSpace(.sRGB)
        (view?.effectiveAppearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            fg = foreground.usingColorSpace(.sRGB)
            bg = background.usingColorSpace(.sRGB)
        }
        guard let fg, let bg else { return foreground }
        let adjusted = ListMarkerStyle.contrastAdjusted((fg.redComponent, fg.greenComponent, fg.blueComponent),
                                                        on: (bg.redComponent, bg.greenComponent, bg.blueComponent), minContrast: minContrast)
        return NSColor(srgbRed: adjusted.r, green: adjusted.g, blue: adjusted.b, alpha: fg.alphaComponent)
    }

    /// The (monochrome) symbol filled with `color`; a ticked circle's checkmark stays a cut-out.
    static func tinted(_ image: NSImage, with color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            return true
        }
    }
}

class SwashNSTextView: NSTextView {
    var isStyled: Bool = true

    /// False while the document is being read (`SwashEditorController.applyActivity`). The tables
    /// follow, keeping their size so the text doesn't move when writing starts.
    override var isEditable: Bool {
        didSet {
            guard isEditable != oldValue, let storage = textStorage else { return }
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                (value as? TableTextAttachment)?.cell.isTableEditable = isEditable
            }
        }
    }
    // MARK: Reading to writing (READING_AND_WRITING_PLAN.md section 1.2)

    /// The document's reading or writing state, through the editor controller `ContentView` hands
    /// over. Nil for an editor without one (tests, previews), which is always editable.
    @MainActor var documentActivity: DocumentActivityModel? {
        (delegate as? SwashTextView.Coordinator)?.parent.controller?.activity
    }

    /// Whether an edit can go ahead here: the editor is editable, or the document is being read
    /// and can move into writing. False for a read-only document.
    @MainActor var acceptsWritingTriggers: Bool {
        isEditable || documentActivity?.canWrite == true
    }

    /// Moves the document into writing for `trigger`, before the edit it goes on to make, and
    /// returns whether the edit can go ahead. When the trigger has no selection to act on (a key
    /// or command after only scrolling), the caret goes to the start of the first fully visible
    /// line, so nothing scrolls.
    @MainActor @discardableResult
    func enterWriting(_ trigger: WritingTrigger, placingCaret: Bool = true) -> Bool {
        if isEditable { return true }
        guard let activity = documentActivity, activity.enterWriting(trigger) else { return false }
        // The controller makes its own text view editable; this one, should it be another
        if !isEditable { isEditable = true }
        if placingCaret { placeCaretInViewIfNeeded() }
        return true
    }

    /// Puts an empty selection that isn't on a fully visible line at the start of the first fully
    /// visible line. A selection the person made, or a caret already in view, is kept.
    @MainActor func placeCaretInViewIfNeeded() {
        guard selectedRange().length == 0, let layoutManager, let textContainer, let storage = textStorage,
              storage.length > 0 else { return }
        let visible = visibleRect
        let originY = textContainerOrigin.y
        func isFullyVisible(_ rect: NSRect) -> Bool {
            rect.minY + originY >= visible.minY - 0.5 && rect.maxY + originY <= visible.maxY + 0.5
        }
        let location = selectedRange().location
        let caretLine: NSRect
        if location >= storage.length, !layoutManager.extraLineFragmentRect.isEmpty {
            caretLine = layoutManager.extraLineFragmentRect
        } else {
            let glyph = layoutManager.glyphIndexForCharacter(at: min(location, storage.length - 1))
            caretLine = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        if isFullyVisible(caretLine) { return }
        let containerRect = visible.offsetBy(dx: -textContainerOrigin.x, dy: -originY)
        let glyphs = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        var target: Int?
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, lineGlyphs, stop in
            if isFullyVisible(rect) {
                target = layoutManager.characterIndexForGlyph(at: lineGlyphs.location)
                stop.pointee = true
            }
        }
        if let target { setSelectedRange(NSRange(location: target, length: 0)) }
    }

    /// Whether a key typed while reading edits, and so enters writing: printable characters,
    /// Return, Tab and Delete. Arrows, Page Up/Down, Home/End, Escape and ⌘ or ⌃ shortcuts don't.
    static func isEditingKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) { return false }
        switch event.keyCode {
        case 36, 76, 48, 51, 117: return true  // Return, keypad Enter, Tab, Delete, Forward Delete
        default: break
        }
        guard let scalar = event.characters?.unicodeScalars.first else { return false }
        // Function keys (arrows, Page Up/Down, Home/End, F1…) and control characters (Escape)
        if (0xF700...0xF8FF).contains(scalar.value) || scalar.value < 0x20 || scalar.value == 0x7F { return false }
        return true
    }

    /// The link or attachment a click at `point` (view coordinates) lands on, which opens or
    /// selects rather than placing a caret.
    @MainActor func isLinkOrAttachment(at point: NSPoint) -> Bool {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return false }
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(containerPoint) else { return false }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return false }
        return storage.attribute(.link, at: index, effectiveRange: nil) != nil
            || storage.attribute(.attachment, at: index, effectiveRange: nil) != nil
    }

    /// Allows test harnesses to simulate an active system Writing Tools session.
    var writingToolsActiveOverride: Bool? = nil

    @available(macOS 15.0, *)
    override var isWritingToolsActive: Bool {
        if let writingToolsActiveOverride { return writingToolsActiveOverride }
        return super.isWritingToolsActive
    }
    
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        (delegate as? SwashTextView.Coordinator)?.effectiveAppearanceChanged(in: self)
    }

    var flavor: MarkdownFlavor = .github
    /// Formatting shortcuts (⌘B, ⌘I, …), handled here so they take precedence over menu key equivalents.
    var onFormatCommand: ((FormatCommand) -> Void)?

    // MARK: Find and replace (#271)

    /// The find bar. Not NSTextView's own (`usesFindBar`): its client is private, so it couldn't
    /// skip replacements across hidden markers (EditorTextFinder.swift, GOTCHAS #126).
    let textFinder = NSTextFinder()
    private lazy var textFinderClient = EditorTextFinderClient(textView: self)
    /// Set while the find bar replaces matches, so the writing partner doesn't take it for typing.
    var isReplacingFoundText = false
    /// What the find bar can't show for the current search (Formatted's tables and images, and
    /// Replace All's skipped matches); reported to the editor controller.
    private(set) var findHint: EditorFindHint? {
        didSet {
            if oldValue != findHint { (delegate as? SwashTextView.Coordinator)?.parent.controller?.onFindHintChange?(findHint) }
        }
    }
    private var findObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var findStorageObserver: NSObjectProtocol?

    /// Puts the find bar in `scrollView`, with incremental search.
    func installTextFinder(in scrollView: NSScrollView) {
        usesFindBar = false
        isIncrementalSearchingEnabled = false
        textFinder.client = textFinderClient
        textFinder.findBarContainer = scrollView
        textFinder.isIncrementalSearchingEnabled = true
        // Typing in the bar runs an incremental search: count what it can't show
        findObservation = textFinder.observe(\.incrementalMatchRanges) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshFindHint() }
        }
        // Edits move or remove matches: the finder searches again
        if let textStorage, findStorageObserver == nil {
            findStorageObserver = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification, object: textStorage, queue: .main
            ) { [weak self] notification in
                let characters = (notification.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) ?? true
                MainActor.assumeIsolated {
                    if characters {
                        self?.textFinder.noteClientStringWillChange()
                        (self?.delegate as? SwashTextView.Coordinator)?.parent.controller?.inlineFind.textDidChange()
                    }
                }
            }
        }
    }

    /// Edit › Find's items (`TextFinderCommand`, GOTCHAS #123) and the find bar's own buttons.
    override func performTextFinderAction(_ sender: Any?) {
        let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? (sender as? NSControl)?.tag
        guard let tag, let action = NSTextFinder.Action(rawValue: tag) else { return super.performTextFinderAction(sender) }
        textFinder.performAction(action)
        refreshFindHint()
    }

    /// Counts the find bar's matches inside tables and images, which it can't show (Formatted only;
    /// Source has no attachments). Nil once the bar is closed.
    func refreshFindHint() {
        guard isStyled, enclosingScrollView?.isFindBarVisible == true, let storage = textStorage,
              let search = FindPasteboard.search() else {
            findHint = nil
            return
        }
        let inAttachments = EditorFind.attachmentMatches(of: search.query, in: storage, options: search.options, wordMatch: search.wordMatch)
        var hint = EditorFindHint(query: search.query, tables: inAttachments.tables, images: inAttachments.images, blocks: inAttachments.blocks)
        if let old = findHint, old.query == search.query { hint.skipped = old.skipped }
        findHint = hint.isEmpty ? nil : hint
    }

    /// The find bar replaced matches, leaving `skipped` that cross hidden formatting.
    func noteFindReplacement(skipped: Int) {
        guard isStyled else { return }
        refreshFindHint()
        guard let search = FindPasteboard.search() else { return }
        var hint = findHint ?? EditorFindHint(query: search.query)
        hint.skipped = skipped
        findHint = hint.isEmpty ? nil : hint
    }
    
    /// Storage range of the task checkbox marker under `point` (view coordinates), if any.
    func taskMarkerRange(at point: NSPoint) -> NSRange? {
        guard isStyled, let layoutManager = layoutManager, let container = textContainer, let storage = textStorage,
              layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: container)
        var lineGlyphs = NSRange()
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineGlyphs)
        guard containerPoint.y >= lineRect.minY, containerPoint.y <= lineRect.maxY else { return nil }
        let lineCharacters = layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
        var hit: NSRange? = nil
        storage.enumerateAttribute(.listMarker, in: lineCharacters, options: []) { value, range, stop in
            guard let info = value as? ListMarkerInfo, info.isTask,
                  let geometry = (layoutManager as? SwashLayoutManager)?.listMarkerGeometry(
                    forMarkerGlyphs: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), indent: info.indent)
            else { return }
            // The drawn circle, with a few points of slack around it, up to where the item's text starts
            let circle = ListMarkerSymbols.checkboxRect(geometry)
            let target = CGRect(x: circle.minX - 6, y: circle.minY - 6, width: geometry.contentX + 2 - (circle.minX - 6), height: circle.height + 12)
            if target.contains(containerPoint) {
                hit = range
                stop.pointee = true
            }
        }
        return hit
    }
    
    /// Storage location of the code block whose language badge is under `point`, if any.
    func codeBadgeLocation(at point: NSPoint) -> Int? {
        guard isStyled, let layoutManager = layoutManager, let container = textContainer, let storage = textStorage,
              layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: container)
        var lineGlyphs = NSRange()
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineGlyphs)
        let lineCharacters = layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
        var hit: Int? = nil
        storage.enumerateAttribute(.codeBadge, in: lineCharacters, options: []) { value, range, stop in
            guard let badge = value as? CodeBadgeInfo, badge.rect(in: lineRect).insetBy(dx: -4, dy: -3).contains(containerPoint) else { return }
            hit = range.location
            stop.pointee = true
        }
        return hit
    }
    
    // MARK: Cursor

    /// Frame of the bubble menu in the scroll view's visible coordinates (the SwiftUI overlay's
    /// space), or nil when it isn't shown. The I-beam is replaced by the arrow over it.
    var bubbleMenuFrame: NSRect?

    /// The cursor for `point` (view coordinates) when it isn't the text I-beam: the arrow over the
    /// margins and the bubble menu.
    func overrideCursor(at point: NSPoint) -> NSCursor? {
        if let frame = bubbleMenuFrame, let clipView = enclosingScrollView?.contentView {
            let origin = clipView.bounds.origin
            let menu = convert(frame.offsetBy(dx: origin.x, dy: origin.y), from: clipView)
            if menu.contains(point) { return .arrow }
        }
        if let overlay = WritingPartnerOverlay.existing(in: self) {
            let notes: [NSView?] = [overlay.introductionView, overlay.undoReminderView, overlay.suggestionPrompt, overlay.choicesView]
            for case let note? in notes where !note.isHidden {
                if overlay.convert(note.frame, to: self).contains(point) { return .arrow }
            }
        }
        let textMinX = textContainerOrigin.x
        let textMaxX = textMinX + (textContainer?.size.width ?? bounds.width)
        if point.x < textMinX || point.x > textMaxX || point.y < textContainerOrigin.y { return .arrow }
        if footnoteLink(at: point) != nil || taskMarkerRange(at: point) != nil { return .pointingHand }
        if let coordinator = delegate as? SwashTextView.Coordinator,
           coordinator.writingPartner.suggestion(at: point, in: self, coordinator: coordinator) != nil {
            return .pointingHand
        }
        return nil
    }

    /// Storage index of the character drawn under `point` (view coordinates), if the point is on it.
    private func characterIndex(under point: NSPoint) -> Int? {
        guard let layoutManager = layoutManager, let container = textContainer, let storage = textStorage,
              layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: container, fractionOfDistanceThroughGlyph: &fraction)
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
        guard glyphRect.contains(containerPoint) else { return nil }
        let index = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return index < storage.length ? index : nil
    }

    /// The footnote reference or definition marker under `point`, in the Formatted view.
    func footnoteLink(at point: NSPoint) -> FootnoteLink? {
        guard isStyled, let index = characterIndex(under: point) else { return nil }
        return textStorage?.attribute(.footnoteLink, at: index, effectiveRange: nil) as? FootnoteLink
    }

    /// Storage location of the image attachment under `point`, if any.
    func imageAttachmentLocation(at point: NSPoint) -> Int? {
        guard isStyled, let index = characterIndex(under: point),
              textStorage?.attribute(.attachment, at: index, effectiveRange: nil) is ImageTextAttachment else { return nil }
        return index
    }

    override func mouseMoved(with event: NSEvent) {
        if let cursor = overrideCursor(at: convert(event.locationInWindow, from: nil)) {
            cursor.set()
            return
        }
        super.mouseMoved(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        if let cursor = overrideCursor(at: convert(event.locationInWindow, from: nil)) {
            cursor.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let badgeLocation = codeBadgeLocation(at: point), let coordinator = delegate as? SwashTextView.Coordinator {
            coordinator.chooseCodeLanguage(atStorageLocation: badgeLocation, point: point, in: self)
            return
        }
        if let marker = taskMarkerRange(at: point), let coordinator = delegate as? SwashTextView.Coordinator {
            // Ticking a box edits the file: it enters writing, leaving the selection where it is
            guard enterWriting(.checkbox, placingCaret: false) else { return }
            coordinator.toggleTask(markerRange: marker, in: self)
            return
        }
        if event.clickCount == 1, !event.modifierFlags.contains(.shift), let link = footnoteLink(at: point),
           let coordinator = delegate as? SwashTextView.Coordinator {
            coordinator.followFootnote(link, in: self)
            return
        }
        // A click on a mark or an offered fix places the caret as any click does, then opens its
        // choices once the click ends; it never changes the text by itself (Tab, ⌥⏎ or a choice do)
        let partnerCoordinator = delegate as? SwashTextView.Coordinator
        let opensPartnerChoices = event.clickCount == 1
            && event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty
            && partnerCoordinator.map {
                $0.writingPartner.mark(at: point, in: self, coordinator: $0) != nil
                    || $0.writingPartner.suggestion(at: point, in: self, coordinator: $0) != nil
            } == true
        if opensPartnerChoices { partnerCoordinator?.writingPartner.isPlacingCaretByPointer = true }
        defer {
            if opensPartnerChoices, let partnerCoordinator {
                partnerCoordinator.writingPartner.isPlacingCaretByPointer = false
                partnerCoordinator.writingPartner.showChoices(at: point, in: self, coordinator: partnerCoordinator)
            }
        }
        let imageLocation = event.clickCount == 1 ? imageAttachmentLocation(at: point) : nil
        // While reading, a plain click that ends without a drag places a caret, so it enters
        // writing. Drags, double and triple clicks, extending the selection, links and
        // attachments select or open, and stay in reading.
        let placesCaret = !isEditable && acceptsWritingTriggers && event.clickCount == 1
            && event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty
            && !isLinkOrAttachment(at: point)
        super.mouseDown(with: event)
        if placesCaret, selectedRange().length == 0, enterWriting(.caret, placingCaret: false) {
            // AppKit's own tracking loop has ended (mouse up); the caret goes where the click was
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
            window?.makeFirstResponder(self)
        }
        // A click on an image selects it, which shows the image bubble menu; a click on a diagram or
        // formula opens its source for editing. Done after the tracking loop so either can still be dragged.
        if let location = imageLocation, selectedRange().length == 0,
           abs(selectedRange().location - location) <= 1,
           (delegate as? SwashTextView.Coordinator)?.revealRichBlock(atStorage: location, in: self) != true {
            setSelectedRange(NSRange(location: location, length: 1))
        }
    }
    
    // MARK: Paste
    
    /// In Edit Text, pasted rich text (HTML / RTF) is converted to Markdown; Swash's own copies paste
    /// their raw Markdown. "Paste and Match Style" and the source modes paste plain text.
    override func paste(_ sender: Any?) {
        // Pasting while reading enters writing first, so the paste isn't lost
        guard enterWriting(.paste) else { return }
        if insertImages(from: NSPasteboard.general) { return }
        let coordinator = delegate as? SwashTextView.Coordinator
        if isStyled, let markdown = Self.markdownForPaste(from: NSPasteboard.general), let coordinator {
            coordinator.insertMarkdown(markdown, in: self, isPaste: true)
            return
        }
        coordinator?.writingPartner.isPasting = true
        defer { coordinator?.writingPartner.isPasting = false }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        guard enterWriting(.paste) else { return }
        let coordinator = delegate as? SwashTextView.Coordinator
        coordinator?.writingPartner.isPasting = true
        defer { coordinator?.writingPartner.isPasting = false }
        super.pasteAsPlainText(sender)
    }
    
    // MARK: Images (drag and drop, paste)

    /// Copies the images on `pasteboard` beside the document and links them at the selection.
    /// Returns false when the pasteboard holds anything other than images.
    @discardableResult
    func insertImages(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, let items = ImageInsertion.items(on: pasteboard),
              let coordinator = delegate as? SwashTextView.Coordinator else { return false }
        let documentURL = coordinator.parent.baseURL ?? window?.representedURL
        ImageInsertion.insert(items, documentURL: documentURL, in: self) { [weak self, weak coordinator] markdown in
            guard let self, let coordinator else { return }
            coordinator.insertMarkdown(markdown, in: self, actionName: items.count == 1 ? "Add Image" : "Add Images")
        }
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingEntered(sender)
        if ImageInsertion.items(on: sender.draggingPasteboard) != nil { return .copy }
        return operation.isEmpty ? readingDropOperation(for: sender) : operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        if ImageInsertion.items(on: sender.draggingPasteboard) != nil { return .copy }
        return operation.isEmpty ? readingDropOperation(for: sender) : operation
    }

    /// While reading, NSTextView refuses drops. Text the editor could take is accepted, and the
    /// drop itself enters writing (`prepareForDragOperation`); passing over the text doesn't.
    private func readingDropOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        guard !isEditable, acceptsWritingTriggers,
              sender.draggingPasteboard.canReadItem(withDataConformingToTypes: acceptableDragTypes.map(\.rawValue)) else { return [] }
        let mask = sender.draggingSourceOperationMask
        if sender.draggingSource as AnyObject? === self, mask.contains(.move) { return .move }
        return mask.contains(.copy) ? .copy : mask.contains(.generic) ? .generic : []
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if !isEditable {
            guard enterWriting(.drop, placingCaret: false) else { return false }
            // Now editable: let NSTextView work out where the text goes, as it does while writing
            _ = super.draggingUpdated(sender)
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard ImageInsertion.items(on: sender.draggingPasteboard) != nil else {
            return super.performDragOperation(sender)
        }
        let location = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        setSelectedRange(NSRange(location: location, length: 0))
        window?.makeFirstResponder(self)
        return insertImages(from: sender.draggingPasteboard)
    }

    static func markdownForPaste(from pasteboard: NSPasteboard) -> String? {
        if let own = pasteboard.string(forType: .swashMarkdown) { return own }
        let plain = pasteboard.string(forType: .string)
        var html = pasteboard.string(forType: .html) ?? pasteboard.data(forType: .html).flatMap { String(data: $0, encoding: .utf8) }
        if html == nil, let rtf = pasteboard.data(forType: .rtf) ?? pasteboard.data(forType: .rtfd),
           let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) ?? NSAttributedString(rtfd: rtf, documentAttributes: nil),
           let data = try? attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.html]) {
            html = String(data: data, encoding: .utf8)
        }
        guard let source = html else { return nil }
        // Code editors put pre-formatted HTML on the pasteboard: keep their plain text (indentation intact)
        if plain != nil, source.range(of: "white-space:\\s*pre", options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        let sourceURL = pasteboard.string(forType: NSPasteboard.PasteboardType(HTMLToMarkdown.chromiumSourceURLType)).flatMap(URL.init(string:))
        guard let markdown = HTMLToMarkdown.convert(source, sourceURL: sourceURL) else { return nil }
        // No formatting gained over the plain text: paste it as-is rather than backslash-escaped
        if let plain = plain {
            let unescaped = markdown.replacingOccurrences(of: "\\\\([\\\\*_`\\[\\]])", with: "$1", options: .regularExpression)
            func normalized(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
            if normalized(unescaped) == normalized(plain) { return nil }
        }
        return markdown
    }
    
    // MARK: VoiceOver rotors

    private lazy var rotorDelegates: [MarkdownRotorDelegate] = MarkdownRotorDelegate.Kind.allCases.map { MarkdownRotorDelegate(kind: $0, textView: self) }

    /// Headings, links, tables and writing-partner suggestions, so VoiceOver users can jump through the document.
    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        rotorDelegates.map { delegate in
            switch delegate.kind {
            case .headings: return NSAccessibilityCustomRotor(rotorType: .heading, itemSearchDelegate: delegate)
            case .links: return NSAccessibilityCustomRotor(rotorType: .link, itemSearchDelegate: delegate)
            case .tables: return NSAccessibilityCustomRotor(rotorType: .table, itemSearchDelegate: delegate)
            case .suggestions: return NSAccessibilityCustomRotor(label: "Suggestions", itemSearchDelegate: delegate)
            case .marks: return NSAccessibilityCustomRotor(label: "To Check", itemSearchDelegate: delegate)
            }
        }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let base = super.accessibilityCustomActions() ?? []
        guard let coordinator = delegate as? SwashTextView.Coordinator else { return base.isEmpty ? nil : base }
        var actions: [NSAccessibilityCustomAction] = []
        if coordinator.writingPartner.hasActiveIntroduction {
            actions.append(NSAccessibilityCustomAction(name: "Turn on Copyedit") { [weak self, weak coordinator] in
                guard let self, let coordinator else { return false }
                coordinator.writingPartner.chooseIntroductionMode(.copyedit, in: self, coordinator: coordinator)
                return true
            })
            if WritingBandleaderFactory.isPixerateAvailable() {
                actions.append(NSAccessibilityCustomAction(name: "Turn on Ghostwrite") { [weak self, weak coordinator] in
                    guard let self, let coordinator else { return false }
                    coordinator.writingPartner.chooseIntroductionMode(.ghostwrite, in: self, coordinator: coordinator)
                    return true
                })
            } else {
                actions.append(NSAccessibilityCustomAction(name: "Ghostwrite (Swash Pro)") { [weak self, weak coordinator] in
                    guard let self, let coordinator else { return false }
                    coordinator.writingPartner.requestGhostwriteFromIntroduction(in: self, coordinator: coordinator)
                    return true
                })
            }
            actions.append(NSAccessibilityCustomAction(name: "Not now") { [weak self, weak coordinator] in
                guard let self, let coordinator else { return false }
                coordinator.writingPartner.dismissIntroduction(in: self)
                return true
            })
        }
        if coordinator.writingPartner.hasActiveUndoReminder {
            actions.append(NSAccessibilityCustomAction(name: "Pause Writing Partner") { [weak self, weak coordinator] in
                guard let self, let coordinator else { return false }
                coordinator.writingPartner.setPaused(true, in: self)
                return true
            })
            actions.append(NSAccessibilityCustomAction(name: "Dismiss Reminder") { [weak self, weak coordinator] in
                guard let self, let coordinator else { return false }
                coordinator.writingPartner.dismissUndoReminder(in: self)
                return true
            })
        }
        if !coordinator.writingPartner.suggestions.isEmpty {
            actions.append(NSAccessibilityCustomAction(name: "Accept Suggestion") { [weak self, weak coordinator] in
                guard let self, let coordinator else { return false }
                return coordinator.writingPartner.acceptSuggestion(in: self, coordinator: coordinator)
            })
            actions.append(NSAccessibilityCustomAction(name: "Dismiss Suggestion") { [weak self, weak coordinator] in
                guard let self, let coordinator else { return false }
                return coordinator.writingPartner.dismissSuggestion(in: self, coordinator: coordinator)
            })
        }
        let all = actions + base
        return all.isEmpty ? nil : all
    }

    override func accessibilityPerformPress() -> Bool {
        if let coordinator = delegate as? SwashTextView.Coordinator {
            // The introduction's choices are its own buttons and custom actions: pressing the text
            // view mustn't turn the partner on
            if !coordinator.writingPartner.hasActiveIntroduction,
               coordinator.writingPartner.acceptSuggestionAtCaret(in: self, coordinator: coordinator) {
                return true
            }
        }
        return super.accessibilityPerformPress()
    }

    @objc func acceptSuggestion(_ sender: Any?) {
        guard let coordinator = delegate as? SwashTextView.Coordinator else { return }
        _ = coordinator.writingPartner.acceptSuggestion(in: self, coordinator: coordinator)
    }

    @objc func dismissSuggestion(_ sender: Any?) {
        guard let coordinator = delegate as? SwashTextView.Coordinator else { return }
        _ = coordinator.writingPartner.dismissSuggestion(in: self, coordinator: coordinator)
    }

    @objc func toggleWritingPartnerPause(_ sender: Any?) {
        guard let coordinator = delegate as? SwashTextView.Coordinator else { return }
        _ = coordinator.writingPartner.togglePaused(in: self)
    }

    // Marks (#128): review, step, choose another candidate, settle from the context menu
    @objc func reviewPartnerMarks(_ sender: Any?) {
        guard let coordinator = delegate as? SwashTextView.Coordinator else { return }
        if !coordinator.writingPartner.reviewMarks(in: self, coordinator: coordinator) { NSSound.beep() }
    }

    @objc func nextPartnerMark(_ sender: Any?) {
        guard let coordinator = delegate as? SwashTextView.Coordinator else { return }
        if !coordinator.writingPartner.stepMarks(by: 1, in: self, coordinator: coordinator) { NSSound.beep() }
    }

    @objc func previousPartnerMark(_ sender: Any?) {
        guard let coordinator = delegate as? SwashTextView.Coordinator else { return }
        if !coordinator.writingPartner.stepMarks(by: -1, in: self, coordinator: coordinator) { NSSound.beep() }
    }

    @objc func nextMarkCandidate(_ sender: Any?) {
        guard let coordinator = delegate as? SwashTextView.Coordinator else { return }
        if !coordinator.writingPartner.nextCandidate(in: self, coordinator: coordinator) { NSSound.beep() }
    }

    @objc private func acceptMarkCandidate(_ sender: NSMenuItem) {
        guard let coordinator = delegate as? SwashTextView.Coordinator, let choice = sender.representedObject as? [Int] else { return }
        coordinator.writingPartner.acceptMark(id: choice[0], candidate: choice[1], in: self, coordinator: coordinator)
    }

    @objc private func learnMarkSpelling(_ sender: NSMenuItem) {
        guard let coordinator = delegate as? SwashTextView.Coordinator, let id = sender.representedObject as? Int,
              let mark = coordinator.writingPartner.marks.first(where: { $0.id == id }) else { return }
        NSSpellChecker.shared.learnWord(mark.original)
        coordinator.writingPartner.keep(markID: id, in: self, coordinator: coordinator)
    }

    @objc private func learnSuggestionSpelling(_ sender: NSMenuItem) {
        guard let coordinator = delegate as? SwashTextView.Coordinator, let word = sender.representedObject as? String else { return }
        NSSpellChecker.shared.learnWord(word)
        _ = coordinator.writingPartner.dismissSuggestion(in: self, coordinator: coordinator)
    }

    @objc private func keepMarkAsWritten(_ sender: NSMenuItem) {
        guard let coordinator = delegate as? SwashTextView.Coordinator, let id = sender.representedObject as? Int else { return }
        coordinator.writingPartner.keep(markID: id, in: self, coordinator: coordinator)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performTextFinderAction(_:)), let action = NSTextFinder.Action(rawValue: item.tag) {
            return textFinder.validateAction(action)
        }
        if item.action == #selector(acceptSuggestion(_:)) || item.action == #selector(dismissSuggestion(_:)) {
            guard let coordinator = delegate as? SwashTextView.Coordinator else { return false }
            return !coordinator.writingPartner.suggestions.isEmpty
        }
        if item.action == #selector(reviewPartnerMarks(_:)) || item.action == #selector(nextPartnerMark(_:))
            || item.action == #selector(previousPartnerMark(_:)) {
            guard let coordinator = delegate as? SwashTextView.Coordinator else { return false }
            return !coordinator.writingPartner.marks.isEmpty
        }
        // Reading shows no underlines (PR 9): the person's spelling and grammar choices apply, and
        // can be changed, once the document is being written
        if !isEditable, item.action == #selector(toggleContinuousSpellChecking(_:))
            || item.action == #selector(toggleGrammarChecking(_:)) {
            return false
        }
        // NSTextView disables Paste while it isn't editable; pasting while reading enters writing
        if !isEditable, item.action == #selector(paste(_:)) || item.action == #selector(pasteAsPlainText(_:)) {
            guard acceptsWritingTriggers else { return false }
            let pasteboard = NSPasteboard.general
            return pasteboard.availableType(from: readablePasteboardTypes) != nil
                || pasteboard.canReadObject(forClasses: [NSString.self, NSAttributedString.self], options: nil)
                || ImageInsertion.items(on: pasteboard) != nil
        }
        if item.action == #selector(nextMarkCandidate(_:)) {
            guard let coordinator = delegate as? SwashTextView.Coordinator,
                  let id = coordinator.writingPartner.activeMarkID else { return false }
            return (coordinator.writingPartner.marks.first { $0.id == id }?.candidates.count ?? 0) > 1
        }
        return super.validateUserInterfaceItem(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        // A mark: each candidate, and keeping the text as written (#128)
        if let coordinator = delegate as? SwashTextView.Coordinator,
           let mark = coordinator.writingPartner.mark(at: convert(event.locationInWindow, from: nil), in: self, coordinator: coordinator) {
            let keepTitle = mark.markRange != nil ? "Keep as Written" : "Keep “\(mark.original)”"
            let keep = NSMenuItem(title: keepTitle, action: #selector(keepMarkAsWritten(_:)), keyEquivalent: "")
            keep.target = self
            keep.representedObject = mark.id
            menu?.insertItem(.separator(), at: 0)
            // A spelling mark: teach the person's dictionary, so the word is accepted everywhere (#317)
            if mark.edit.rules.contains(.spelling), mark.markRange == nil, !mark.original.contains(" ") {
                let learn = NSMenuItem(title: "Learn Spelling", action: #selector(learnMarkSpelling(_:)), keyEquivalent: "")
                learn.target = self
                learn.representedObject = mark.id
                menu?.insertItem(learn, at: 0)
            }
            menu?.insertItem(keep, at: 0)
            for (index, candidate) in mark.candidates.enumerated().reversed() {
                let item = NSMenuItem(title: "Use “\(candidate)”", action: #selector(acceptMarkCandidate(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [mark.id, index]
                menu?.insertItem(item, at: 0)
            }
            return menu
        }
        if let coordinator = delegate as? SwashTextView.Coordinator,
           let suggestion = coordinator.writingPartner.suggestion(at: convert(event.locationInWindow, from: nil), in: self, coordinator: coordinator)
               ?? coordinator.writingPartner.suggestionsForCaret(in: self, coordinator: coordinator).last
               ?? coordinator.writingPartner.suggestions.last {
            let accept = NSMenuItem(title: "Accept “\(suggestion.edit.replacement)”", action: #selector(acceptSuggestion(_:)), keyEquivalent: "")
            accept.target = self
            let dismiss = NSMenuItem(title: "Dismiss Suggestion", action: #selector(dismissSuggestion(_:)), keyEquivalent: "")
            dismiss.target = self
            menu?.insertItem(.separator(), at: 0)
            if suggestion.edit.rules.contains(.spelling), !suggestion.edit.original.contains(" ") {
                let learn = NSMenuItem(title: "Learn Spelling", action: #selector(learnSuggestionSpelling(_:)), keyEquivalent: "")
                learn.target = self
                learn.representedObject = suggestion.edit.original
                menu?.insertItem(learn, at: 0)
            }
            menu?.insertItem(dismiss, at: 0)
            menu?.insertItem(accept, at: 0)
        }
        return menu
    }

    override func cancelOperation(_ sender: Any?) {
        if let coordinator = delegate as? SwashTextView.Coordinator,
           coordinator.textView(self, doCommandBy: #selector(NSResponder.cancelOperation(_:))) {
            return
        }
        super.cancelOperation(sender)
    }

    override func keyDown(with event: NSEvent) {
        if let coordinator = delegate as? SwashTextView.Coordinator, coordinator.isWritingToolsActive {
            // Only clears hung state AppKit already reports as over; a key press alone never ends a session.
            coordinator.verifyWritingToolsState(in: self)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .option, (event.keyCode == 36 || event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\n"),
           let coordinator = delegate as? SwashTextView.Coordinator {
            if coordinator.writingPartner.hasActiveIntroduction {
                coordinator.writingPartner.chooseIntroductionMode(.copyedit, in: self, coordinator: coordinator)
                return
            }
            if coordinator.writingPartner.acceptSuggestionAtCaret(in: self, coordinator: coordinator) {
                return
            }
        }
        if flags.isEmpty, event.keyCode == 53,
           let coordinator = delegate as? SwashTextView.Coordinator {
            if coordinator.writingPartner.hasActiveIntroduction {
                coordinator.writingPartner.dismissIntroduction(in: self)
                return
            }
            if coordinator.writingPartner.hasActiveUndoReminder {
                coordinator.writingPartner.dismissUndoReminder(in: self)
                return
            }
            if coordinator.writingPartner.dismissSuggestion(in: self, coordinator: coordinator) {
                return
            }
        }
        // While reading, a key that edits enters writing and then goes on as typed; moving and
        // shortcuts behave as in a read-only view
        if !isEditable, Self.isEditingKey(event), acceptsWritingTriggers {
            enterWriting(.typing)
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if window?.firstResponder === self,
           flags == [.command, .option],
           event.charactersIgnoringModifiers?.lowercased() == "p",
           let coordinator = delegate as? SwashTextView.Coordinator {
            _ = coordinator.writingPartner.togglePaused(in: self)
            return true
        }
        if window?.firstResponder === self,
           flags == .option,
           (event.keyCode == 36 || event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\n"),
           let coordinator = delegate as? SwashTextView.Coordinator {
            if coordinator.writingPartner.hasActiveIntroduction {
                coordinator.writingPartner.chooseIntroductionMode(.copyedit, in: self, coordinator: coordinator)
                return true
            }
            if coordinator.writingPartner.acceptSuggestionAtCaret(in: self, coordinator: coordinator) {
                return true
            }
        }
        if window?.firstResponder === self, let handler = onFormatCommand, let command = FormatCommand.command(for: event) {
            handler(command)
            return true
        }
        // View › Bigger is ⌘+; accept the unshifted ⌘= too, as other Mac apps do
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "=" {
            EditorTypography.adjustTextSize(by: 1)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: FolderAccessManager.accessGrantedNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: WidgetTrustManager.trustDidChangeNotification, object: nil)
        guard let window = self.window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(handleWindowUpdated), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(handleFolderAccessGranted), name: FolderAccessManager.accessGrantedNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleFolderAccessGranted), name: WidgetTrustManager.trustDidChangeNotification, object: nil)

        // Opening a document doesn't warm the writing partner's model: entering writing does
        // (`SwashEditorController.activity`), and so does the window becoming key while writing

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.handleWindowUpdated()
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        if let findStorageObserver { NotificationCenter.default.removeObserver(findStorageObserver) }
    }
    
    @objc private func handleFolderAccessGranted() {
        guard let coordinator = self.delegate as? SwashTextView.Coordinator else { return }
        coordinator.forceFullRestyle = true
        if coordinator.parent.isStyled {
            coordinator.highlightMarkdown(in: self)
        }
    }
    
    @objc private func handleWindowUpdated() {
        if self.window?.isKeyWindow == true {
            let flavor = self.flavor
            MainActor.assumeIsolated { WritingPartnerActiveVoice.shared.documentFlavor = flavor }
        }
        guard let coordinator = self.delegate as? SwashTextView.Coordinator else { return }
        if self.window?.isKeyWindow == true {
            coordinator.writingPartner.prewarmBandleaderIfNeeded(in: self, coordinator: coordinator)
        }
        let winURL = self.window?.representedURL ?? (self.window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL })
        if let docURL = winURL, coordinator.lastBaseURL != docURL {
            coordinator.lastBaseURL = docURL
            coordinator.forceFullRestyle = true
            if coordinator.parent.isStyled {
                coordinator.highlightMarkdown(in: self)
            }
        }
    }
    
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        if isStyled {
            return [.rtfd, .rtf, .html, .string]
        }
        return super.writablePasteboardTypes
    }
    
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        if isStyled {
            return copyFormattedWithRawFallback(range: selectedRange(), pasteboard: pboard)
        }
        return super.writeSelection(to: pboard, types: types)
    }
    
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if isStyled {
            return copyFormattedWithRawFallback(range: selectedRange(), pasteboard: pboard)
        }
        return super.writeSelection(to: pboard, type: type)
    }
    
    override func copy(_ sender: Any?) {
        if isStyled {
            _ = copyFormattedWithRawFallback(range: selectedRange(), pasteboard: NSPasteboard.general)
        } else {
            super.copy(sender)
        }
    }
    
    @discardableResult
    private func copyFormattedWithRawFallback(range: NSRange, pasteboard: NSPasteboard) -> Bool {
        guard range.length > 0, let textStorage = textStorage else { return false }
        
        pasteboard.clearContents()
        
        let item = NSPasteboardItem()
        // Plain text and Markdown are exactly the selection; the rich copy widens to whole list
        // items and table rows so they paste as real lists and tables.
        let rawMarkdown = swashRawMarkdown(from: textStorage.attributedSubstring(from: range))
        let richRange = expandedRangeForClipboardCopy(in: textStorage, range: range)
        let richMarkdown = richRange == range ? rawMarkdown : swashRawMarkdown(from: textStorage.attributedSubstring(from: richRange))

        let winURL = self.window?.representedURL ?? (self.window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL })
        let html = DocumentExporter.clipboardHTML(for: DocumentExporter.Source(text: richMarkdown, flavor: flavor, fileURL: winURL, title: ""))

        item.setString(html, forType: .html)
        if let attributed = DocumentExporter.attributedString(fromHTML: html) {
            if let rtfData = DocumentExporter.rtfData(from: attributed) {
                item.setData(rtfData, forType: .rtf)
            }
            if let rtfdData = DocumentExporter.rtfdData(from: attributed) {
                item.setData(rtfdData, forType: .rtfd)
            }
        }

        item.setString(rawMarkdown, forType: .swashMarkdown)
        item.setString(rawMarkdown, forType: .string)
        
        return pasteboard.writeObjects([item])
    }
}

/// Finds the next or previous heading, link, table or writing-partner suggestion for a VoiceOver custom rotor.
final class MarkdownRotorDelegate: NSObject, NSAccessibilityCustomRotorItemSearchDelegate {
    enum Kind: CaseIterable { case headings, links, tables, suggestions, marks }

    let kind: Kind
    weak var textView: NSTextView?

    init(kind: Kind, textView: NSTextView) {
        self.kind = kind
        self.textView = textView
    }

    func rotor(_ rotor: NSAccessibilityCustomRotor, resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let textView = textView, let coordinator = textView.delegate as? SwashTextView.Coordinator else { return nil }
        var items = coordinator.rotorItems(kind, in: textView)
        let filter = searchParameters.filterString.trimmingCharacters(in: .whitespaces)
        if !filter.isEmpty {
            items = items.filter { $0.label.localizedCaseInsensitiveContains(filter) }
        }
        let current = searchParameters.currentItem?.targetRange
        let anchor = current?.location ?? textView.selectedRange().location
        let item: (range: NSRange, label: String)?
        if searchParameters.searchDirection == .previous {
            item = items.last { $0.range.location < anchor }
        } else {
            let forward = items.first { current == nil ? $0.range.location >= anchor : $0.range.location > anchor }
            item = forward ?? (kind == .suggestions && current == nil ? items.last : nil)
        }
        guard let item = item else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: textView)
        result.targetRange = item.range
        result.customLabel = item.label
        return result
    }
}

final class ImageTextAttachment: NSTextAttachment, RawMarkdownAttachment, FadingAttachment {
    static let fileTypeIdentifier = "com.pixerate.swash.image"
    var fadeStart: CFTimeInterval? {
        didSet { if fadeStart == nil { fadedImages = [:] } }
    }
    /// The image at each step of its fade (RichPreviewFade).
    private var fadedImages: [Int: NSImage] = [:]
    let alt: String
    let urlString: String
    let rawMarkdown: String
    
    init(image: NSImage, alt: String, urlString: String, rawMarkdown: String) {
        self.alt = alt
        self.urlString = urlString
        self.rawMarkdown = rawMarkdown
        super.init(data: nil, ofType: Self.fileTypeIdentifier)
        self.image = image
        self.attachmentCell = NSTextAttachmentCell(imageCell: image)
        self.bounds = NSRect(origin: .zero, size: image.size)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> NSImage? {
        let image = super.image(forBounds: imageBounds, textContainer: textContainer, characterIndex: charIndex)
        let alpha = RichPreviewFade.alpha(since: fadeStart)
        guard alpha < 1, let image else { return image }
        return RichPreviewFade.faded(image, alpha: alpha, cache: &fadedImages)
    }
}

struct SwashTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selectedRange: NSRange?
    @Binding var selectionRect: NSRect? // Bounding rect of selection in the local coordinate space of SwashTextView (SwiftUI top-left)
    var scrollSync: ScrollSync?
    var isStyled: Bool
    var flavor: MarkdownFlavor
    var baseURL: URL? = nil
    var onCommit: (() -> Void)? = nil
    var onNextCell: (() -> Void)? = nil
    var onPrevCell: (() -> Void)? = nil
    var controller: SwashEditorController? = nil
    var onFormatCommand: ((FormatCommand) -> Void)? = nil
    /// Reports the caret's raw-markdown location whenever the selection moves.
    var onCaretMove: ((Int) -> Void)? = nil
    var writingOptions = WritingOptions()
    /// Font, text size and theme from Settings; a change restyles the whole document.
    var typography = EditorTypography()
    var isPartnerPaused: Bool = false
    var onPartnerPauseChange: ((Bool) -> Void)? = nil
    var onRequestProPaywall: (() -> Void)? = nil
    
    init(
        text: Binding<String>,
        selectedRange: Binding<NSRange?>,
        selectionRect: Binding<NSRect?>,
        scrollSync: ScrollSync? = nil,
        isStyled: Bool,
        flavor: MarkdownFlavor,
        baseURL: URL? = nil,
        onCommit: (() -> Void)? = nil,
        onNextCell: (() -> Void)? = nil,
        onPrevCell: (() -> Void)? = nil,
        controller: SwashEditorController? = nil,
        onFormatCommand: ((FormatCommand) -> Void)? = nil,
        onCaretMove: ((Int) -> Void)? = nil,
        writingOptions: WritingOptions = WritingOptions(),
        typography: EditorTypography = EditorTypography(),
        isPartnerPaused: Bool = false,
        onPartnerPauseChange: ((Bool) -> Void)? = nil,
        onRequestProPaywall: (() -> Void)? = nil
    ) {
        self._text = text
        self._selectedRange = selectedRange
        self._selectionRect = selectionRect
        self.scrollSync = scrollSync
        self.isStyled = isStyled
        self.flavor = flavor
        self.baseURL = baseURL
        self.onCommit = onCommit
        self.onNextCell = onNextCell
        self.onPrevCell = onPrevCell
        self.controller = controller
        self.onFormatCommand = onFormatCommand
        self.onCaretMove = onCaretMove
        self.writingOptions = writingOptions
        self.typography = typography
        self.isPartnerPaused = isPartnerPaused
        self.onPartnerPauseChange = onPartnerPauseChange
        self.onRequestProPaywall = onRequestProPaywall
    }
    
    func makeNSView(context: Context) -> NSScrollView {
        logDebug("[SwashTextView] makeNSView called")
        
        let textStorage = NSTextStorage()
        let layoutManager = SwashLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        
        let textContainer = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        layoutManager.addTextContainer(textContainer)
        
        let textView = SwashNSTextView(frame: .zero, textContainer: textContainer)
        textView.isStyled = isStyled
        textView.flavor = flavor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: 0)
        
        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autoresizingMask = [.width, .height]
        
        textView.delegate = context.coordinator
        textView.installTextFinder(in: scrollView)
        // Image data (screenshots, images dragged from a browser) as well as files and text
        textView.registerForDraggedTypes(textView.registeredDraggedTypes + [.png, .tiff, .fileURL])
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        // Swash's own find bar (#271), in the scroll view below

        // Premium typography and spacing styling
        textView.textColor = NSColor.textColor
        textView.drawsBackground = true
        textView.backgroundColor = NSColor.textBackgroundColor
        
        // Set standard padding/margins for a clean writing interface
        textView.textContainerInset = NSSize(width: 20, height: 20)
        
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor.textBackgroundColor
        scrollView.borderType = .noBorder
        
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.scrollViewDidScroll(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollSync?.register(scrollView)
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.scrollViewFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView
        )
        
        return scrollView
    }
    
    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? SwashNSTextView else { return }
        context.coordinator.verifyWritingToolsState(in: textView)
        textView.isStyled = isStyled
        textView.flavor = flavor
        if textView.window?.isKeyWindow == true {
            MainActor.assumeIsolated { WritingPartnerActiveVoice.shared.documentFlavor = flavor }
        }
        textView.onFormatCommand = onFormatCommand
        
        context.coordinator.isUpdatingFromSwiftUI = true
        context.coordinator.parent = self
        context.coordinator.currentTextView = textView
        let isNewEditor = controller?.textView !== textView
        controller?.textView = textView
        controller?.coordinator = context.coordinator
        controller?.applyActivity()
        controller?.showPendingFind(in: textView, isNewEditor: isNewEditor)
        if isNewEditor { controller?.inlineFind.targetDidChange() }
        if controller?.agentCarets != nil { controller?.attachAgentCarets() }
        
        // The binding usually just echoes what the editor published from its last edit: skip
        // rebuilding and normalising the whole document in that case
        let textChanged: Bool
        if text == context.coordinator.lastPublishedText || text == context.coordinator.lastStyledText {
            textChanged = false
        } else {
            let currentRawText = isStyled ? context.coordinator.buildRawMarkdown(from: textView.textStorage ?? NSTextStorage()) : textView.string
            if currentRawText == text {
                textChanged = false
            } else {
                let normalizedTextView = currentRawText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                let normalizedBinding = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                // Trim whitespaces and newlines for comparison to ignore trivial formatting differences
                textChanged = normalizedTextView.trimmingCharacters(in: .whitespacesAndNewlines) != normalizedBinding.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        
        let isFirstResponder = textView.window?.firstResponder == textView
        let hasSelection = textView.selectedRange().length > 0
        
        logDebug("[SwashTextView] updateNSView - textChanged: \(textChanged), isFirstResponder: \(isFirstResponder), hasSelection: \(hasSelection)")
        
        var textWasUpdated = false
        if textChanged {
            if let origin = textView.enclosingScrollView?.contentView.bounds.origin {
                context.coordinator.lastKnownScrollOrigin = origin
            }
            textView.string = text
            context.coordinator.lastPublishedText = text
            context.coordinator.invalidateOffsetMap()
            if let origin = context.coordinator.lastKnownScrollOrigin, let clipView = textView.enclosingScrollView?.contentView {
                clipView.scroll(to: origin)
                textView.enclosingScrollView?.reflectScrolledClipView(clipView)
            }
            textWasUpdated = true
        }
        
        let currentBaseURL = baseURL ?? textView.window?.representedURL ?? (textView.window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL })
        let baseChanged = (context.coordinator.lastBaseURL != currentBaseURL)

        // A different document in this editor: drop the on-device session so one document's
        // paragraphs never reach another's prompts (SWA-30). Saving an untitled document
        // (nil -> URL) is the same document and keeps it.
        // The next document warms when it enters writing (`SwashEditorController.activity`), not here.
        if baseChanged && context.coordinator.lastBaseURL != nil {
            context.coordinator.writingPartner.documentDidChange()
        }
        
        // Highlight if the text was updated, if style parameters changed, if baseURL updated, or on first run.
        context.coordinator.applyThemeBackground(typography, in: textView)
        let needsHighlight = textWasUpdated ||
                             context.coordinator.lastStyledText == nil ||
                             context.coordinator.lastTypography != typography ||
                             context.coordinator.lastIsStyled != isStyled ||
                             context.coordinator.lastFlavor != flavor ||
                             (baseChanged && currentBaseURL != nil)
        
        logDebug("[SwashTextView] updateNSView - needsHighlight: \(needsHighlight), lastStyledText is Nil: \(context.coordinator.lastStyledText == nil)")
        
        if needsHighlight {
            context.coordinator.forceFullRestyle = true
            DispatchQueue.main.async { [weak textView] in
                guard let textView = textView else { return }
                if context.coordinator.parent.isStyled {
                    context.coordinator.highlightMarkdown(in: textView)
                } else {
                    context.coordinator.applyPlainStyle(in: textView)
                }
            }
        }
        
        // Update selection if needed, preserving scroll position to prevent alt-tab jumping
        logDebug("[SwashTextView] updateNSView - selectedRange: \(String(describing: selectedRange)), textView.selectedRange(): \(textView.selectedRange())")
        if isFirstResponder, let rawRange = selectedRange,
           case let range = context.coordinator.storageRange(forRaw: rawRange, in: textView),
           textView.selectedRange() != range {
            logDebug("[SwashTextView] updateNSView - Setting selection to: \(range)")
            let savedOrigin = textView.enclosingScrollView?.contentView.bounds.origin
            textView.setSelectedRange(range)
            if let origin = savedOrigin, let clipView = textView.enclosingScrollView?.contentView {
                clipView.scroll(to: origin)
                textView.enclosingScrollView?.reflectScrolledClipView(clipView)
            }
        }

        
        context.coordinator.applyWritingOptions(writingOptions, in: textView)
        context.coordinator.writingPartner.onPauseChange = onPartnerPauseChange
        context.coordinator.writingPartner.onRequestProPaywall = onRequestProPaywall
        context.coordinator.writingPartner.onMarksChange = { [weak controller] count in controller?.partnerMarksDidChange(count) }
        context.coordinator.writingPartner.onMenuStateChange = { [weak controller] in controller?.partnerMenuStateMayHaveChanged() }
        context.coordinator.writingPartner.onLayersChange = { [weak controller, weak partner = context.coordinator.writingPartner] in
            controller?.partnerLayersDidChange(partner?.layers.edits.count ?? 0)
        }
        if context.coordinator.writingPartner.isPaused != isPartnerPaused {
            context.coordinator.writingPartner.setPaused(isPartnerPaused, in: textView)
        }
        context.coordinator.isUpdatingFromSwiftUI = false

        let linkHandler = context.environment.noteLinkHandler
        if (linkHandler == nil) != (context.coordinator.noteLinkHandler == nil), !needsHighlight {
            // Wiki links are marked only while a handler can open them
            context.coordinator.forceFullRestyle = true
            DispatchQueue.main.async { [weak textView] in
                guard let textView, context.coordinator.parent.isStyled else { return }
                context.coordinator.highlightMarkdown(in: textView)
            }
        }
        context.coordinator.noteLinkHandler = linkHandler
        if let request = context.environment.textRevealRequest, !request.isHandled,
           request.fileURL == currentBaseURL?.standardizedFileURL {
            request.isHandled = true
            // After the styling pass queued above, so the selection lands in the styled text
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                context.coordinator.reveal(rawRange: request.range, in: textView)
            }
        }
    }
    
    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.flushWritingToolsChanges(in: nsView.documentView as? NSTextView)
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    // MARK: - Coordinator
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SwashTextView
        var isUpdatingFromSwiftUI = false
        var isHighlighting = false
        /// Punctuation and capitals as you type (#61).
        let writingPartner = WritingPartnerSession()
        var didAutoSelect = false
        
        var lastStyledText: String? = nil
        /// The raw Markdown most recently written to the binding from the editor.
        var lastPublishedText: String? = nil
        var lastIsStyled: Bool? = nil
        var lastFlavor: MarkdownFlavor? = nil
        var lastBaseURL: URL? = nil
        var lastWritingOptions = WritingOptions()
        /// Typewriter scrolling doesn't centre the caret as the document enters writing, so the
        /// text stays where it was read (READING_AND_WRITING_PLAN.md section 3, item 2): centring
        /// waits for the first edit or caret move after entering (`holdCaretCentringForEntry`).
        var isCaretCentringHeld = false
        /// Whether a selection change releases the hold: not until the trigger that entered writing
        /// (a click's tracking loop, a key) has finished placing its caret.
        var isCaretCentringHoldArmed = false
        /// The first centring after the hold is released scrolls smoothly rather than snapping.
        var animatesNextCentring = false
        /// Whether the insets last applied made room for typewriter scrolling; nil before the first.
        var insetsAllowTypewriter: Bool?
        /// Typography of the last styling pass.
        var lastTypography: EditorTypography? = nil
        
        var lastKnownScrollOrigin: NSPoint? = nil
        weak var currentTextView: NSTextView? = nil
        
        /// Storage ↔ raw offset map; invalidated whenever the storage changes.
        private var cachedOffsetMap: AttachmentOffsetMap? = nil
        /// Code-block ranges in storage coordinates, refreshed on every styling pass (used by spellcheck).
        private var cachedStorageCodeBlocks: [NSRange] = []
        /// Raw-markdown selection to restore after the next styling pass.
        fileprivate var pendingRawSelection: NSRange? = nil
        private var editGeneration = 0
        private var highlightedGeneration = -1
        
        /// Opens links to other notes; set in folder windows.
        var noteLinkHandler: NoteLinkHandler? = nil

        /// Selects `rawRange`, scrolls it into view and briefly highlights it.
        func reveal(rawRange: NSRange, in textView: NSTextView) {
            let length = (parent.text as NSString).length
            guard rawRange.location <= length else { return }
            let clamped = NSRange(location: rawRange.location, length: min(rawRange.length, length - rawRange.location))
            let range = storageRange(forRaw: clamped, in: textView)
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            if range.length > 0 { textView.showFindIndicator(for: range) }
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let handler = noteLinkHandler else { return false }
            let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
            guard let url else { return false }
            return handler(url)
        }

        /// Marks `[[wiki]]` links outside code as links, when a folder window can open them.
        private func markWikiLinks(rawText: String, exclusions: [NSRange], map: AttachmentOffsetMap, in textView: NSTextView) {
            guard noteLinkHandler != nil, rawText.contains("[["), let storage = textView.textStorage else { return }
            for link in NoteLinkResolver.wikiLinks(in: rawText) {
                guard !exclusions.contains(where: { NSIntersectionRange($0, link.range).length > 0 }),
                      let encoded = link.target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                      let url = URL(string: "\(wikiLinkScheme):\(encoded)") else { continue }
                let range = map.storageRange(forRaw: link.range)
                guard NSMaxRange(range) <= storage.length else { continue }
                storage.addAttribute(.link, value: url, range: range)
            }
        }

        init(_ parent: SwashTextView) {
            self.parent = parent
            super.init()
            // The partner follows this document's own mode (GOTCHAS #208)
            writingPartner.document = { [weak self] in self?.parent.controller?.activity }
            NotificationCenter.default.addObserver(self, selector: #selector(handleRemoveCurrentTable(_:)), name: .removeCurrentTable, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(handleWindowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(handleAppWillTerminate(_:)), name: NSApplication.willTerminateNotification, object: nil)
            logDebug("[SwashTextView] Coordinator.init called")
        }
        
        @objc private func handleWindowWillClose(_ notification: Notification) {
            if let closingWindow = notification.object as? NSWindow,
               closingWindow === currentTextView?.window {
                flushWritingToolsChanges()
            }
        }
        
        @objc private func handleAppWillTerminate(_ notification: Notification) {
            flushWritingToolsChanges()
        }
        
        private func convertTableToPlainText(_ data: MarkdownTableData) -> String {
            var lines: [String] = []
            
            let cleanHeaders = data.headers.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !cleanHeaders.isEmpty {
                lines.append(cleanHeaders.joined(separator: "    "))
            }
            
            for row in data.rows {
                let cleanCells = row.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if !cleanCells.isEmpty {
                    lines.append(cleanCells.joined(separator: "    "))
                }
            }
            
            return lines.joined(separator: "\n")
        }

        @objc func handleRemoveCurrentTable(_ notification: Notification) {
            guard let textView = currentTextView else { return }
            guard let textStorage = textView.textStorage else { return }
            
            let savedScrollOrigin = textView.enclosingScrollView?.contentView.bounds.origin
            var removed = false
            let fullRange = NSRange(location: 0, length: textStorage.length)
            
            textStorage.beginEditing()
            textStorage.enumerateAttribute(.attachment, in: fullRange, options: []) { value, attachRange, stop in
                if let tableAttachment = value as? TableTextAttachment {
                    let plainText = self.convertTableToPlainText(tableAttachment.tableData)
                    textStorage.replaceCharacters(in: attachRange, with: plainText)
                    removed = true
                    stop.pointee = true
                }
            }
            textStorage.endEditing()
            
            for subview in textView.subviews {
                if NSStringFromClass(type(of: subview)).contains("TableHostingView") {
                    subview.removeFromSuperview()
                }
            }
            
            if removed {
                forceFullRestyle = true
                let updatedText = buildRawMarkdown(from: textStorage)
                lastPublishedText = updatedText
                self.parent.text = updatedText
                highlightMarkdown(in: textView)
                
                if let origin = savedScrollOrigin, let clipView = textView.enclosingScrollView?.contentView {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        clipView.scroll(to: origin)
                        textView.enclosingScrollView?.reflectScrolledClipView(clipView)
                    }
                }
            }
        }
        
        func buildRawMarkdown(from textStorage: NSTextStorage) -> String {
            let result = NSMutableString(string: textStorage.string)
            let fullRange = NSRange(location: 0, length: textStorage.length)
            
            textStorage.enumerateAttribute(.attachment, in: fullRange, options: .reverse) { value, range, _ in
                if let markdown = swashRawMarkdown(for: value) {
                    result.replaceCharacters(in: range, with: markdown)
                }
            }
            return result as String
        }

        /// The raw Markdown the text view shows (as `applyEdit` computes it).
        func rawText(of textView: NSTextView) -> String {
            if parent.isStyled, let storage = textView.textStorage { return buildRawMarkdown(from: storage) }
            return textView.string
        }

        // MARK: - Storage ↔ Raw Offsets
        
        private var sharedFormatting: (formatting: MarkdownFormatting, flavor: MarkdownFlavor)?
        
        /// The parse of `text`, shared by styling, the link under the caret, structural editing and
        /// (through `SwashEditorController`) the bubble menu, so each revision is parsed once. Slack
        /// mrkdwn is parsed onto the same model with its own inline syntax (SlackMarkdown.swift).
        func formatting(for text: String, flavor: MarkdownFlavor? = nil) -> MarkdownFormatting {
            let flavor = flavor ?? parent.flavor
            if let cached = sharedFormatting, cached.formatting.text == text, cached.flavor == flavor { return cached.formatting }
            let formatting = MarkdownFormatting(text: text, flavor: flavor)
            sharedFormatting = (formatting, flavor)
            return formatting
        }
        
        /// Replaces the selection with `markdown` (an undoable edit) and places the caret after it.
        func insertMarkdown(_ markdown: String, in textView: NSTextView, actionName: String = "Paste", isPaste: Bool = false) {
            guard let storage = textView.textStorage else { return }
            let raw = (parent.isStyled ? buildRawMarkdown(from: storage) : textView.string) as NSString
            let selection = rawRange(forStorage: textView.selectedRange(), in: textView)
            guard NSMaxRange(selection) <= raw.length else { return }
            let updated = raw.replacingCharacters(in: selection, with: markdown)
            let caret = NSRange(location: selection.location + (markdown as NSString).length, length: 0)
            let notifyPartner = !isUpdatingFromSwiftUI && !isWritingToolsActive
            if notifyPartner {
                writingPartner.isPasting = isPaste
                defer { writingPartner.isPasting = false }
                writingPartner.willTypeRaw(markdown, inRaw: selection, textView: textView, coordinator: self)
            }
            textView.breakUndoCoalescing()
            applyEdit(in: textView, newRawText: updated, rawSelection: caret, actionName: actionName)
            textView.breakUndoCoalescing()
            if notifyPartner {
                writingPartner.didChange(in: textView, coordinator: self)
            }
        }
        
        /// Toggles `[ ]` ↔ `[x]` for the task marker at `markerRange` (storage offsets), keeping the selection.
        func toggleTask(markerRange: NSRange, in textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let raw = buildRawMarkdown(from: storage) as NSString
            let rawMarker = rawRange(forStorage: markerRange, in: textView)
            guard NSMaxRange(rawMarker) <= raw.length else { return }
            let markerText = raw.substring(with: rawMarker) as NSString
            let box = markerText.range(of: "\\[[ xX]\\]", options: .regularExpression)
            guard box.location != NSNotFound else { return }
            let checked = markerText.substring(with: NSRange(location: box.location + 1, length: 1)) != " "
            let absolute = NSRange(location: rawMarker.location + box.location + 1, length: 1)
            let updated = raw.replacingCharacters(in: absolute, with: checked ? " " : "x")
            let selection = rawRange(forStorage: textView.selectedRange(), in: textView)
            applyEdit(in: textView, newRawText: updated, rawSelection: selection, actionName: checked ? "Uncheck To-do" : "Check To-do")
        }
        
        /// Clicking a footnote reference shows its definition; clicking a definition's label shows
        /// the first reference to it.
        func followFootnote(_ link: FootnoteLink, in textView: NSTextView) {
            let footnote = formatting(for: parent.text).footnote(label: link.label, isDefinition: link.isDefinition)
            let target = link.isDefinition ? footnote.references.first?.location : footnote.definitionContent?.location
            guard let rawLocation = target else { return }
            if let controller = parent.controller, controller.textView === textView {
                controller.reveal(rawLocation: rawLocation)
            } else {
                let range = storageRange(forRaw: NSRange(location: rawLocation, length: 0), in: textView)
                textView.setSelectedRange(range)
                textView.scrollRangeToVisible(range)
            }
        }

        func invalidateOffsetMap() {
            cachedOffsetMap = nil
        }
        
        func offsetMap(for textView: NSTextView) -> AttachmentOffsetMap {
            guard parent.isStyled, let storage = textView.textStorage else { return .identity }
            if let map = cachedOffsetMap { return map }
            let map = AttachmentOffsetMap(storage: storage)
            cachedOffsetMap = map
            return map
        }
        
        func rawRange(forStorage range: NSRange, in textView: NSTextView) -> NSRange {
            offsetMap(for: textView).rawRange(forStorage: range)
        }
        
        func storageRange(forRaw range: NSRange, in textView: NSTextView) -> NSRange {
            let length = textView.textStorage?.length ?? 0
            let mapped = offsetMap(for: textView).storageRange(forRaw: range)
            let start = min(max(0, mapped.location), length)
            return NSRange(location: start, length: min(mapped.length, length - start))
        }
        
        /// Applies a whole-document rewrite as the smallest equivalent edit on the live text view,
        /// registering it with the undo manager and restoring `rawSelection` afterwards.
        /// Set while `applyEdit` changes the text, so its own change isn't treated as typing.
        private var isApplyingEdit = false
        /// Set while `SwashEditorController.applyAgentEdit` is running, so agent edits don't feed back into `onUserRawEdit`.
        var isApplyingAgentEdit = false
        
        func applyEdit(in textView: NSTextView, newRawText: String, rawSelection: NSRange?, actionName: String) {
            guard let storage = textView.textStorage else { return }
            isApplyingEdit = true
            defer { isApplyingEdit = false }
            let oldRaw = (parent.isStyled ? buildRawMarkdown(from: storage) : textView.string) as NSString
            let newRaw = newRawText as NSString
            guard oldRaw != newRaw else {
                if let selection = rawSelection { textView.setSelectedRange(storageRange(forRaw: selection, in: textView)) }
                return
            }
            
            // Common prefix / suffix in UTF-16 units, never splitting a surrogate pair
            let minLength = min(oldRaw.length, newRaw.length)
            var prefix = 0
            while prefix < minLength && oldRaw.character(at: prefix) == newRaw.character(at: prefix) { prefix += 1 }
            if prefix > 0 && CFStringIsSurrogateHighCharacter(oldRaw.character(at: prefix - 1)) { prefix -= 1 }
            var suffix = 0
            while suffix < minLength - prefix &&
                  oldRaw.character(at: oldRaw.length - 1 - suffix) == newRaw.character(at: newRaw.length - 1 - suffix) { suffix += 1 }
            if suffix > 0 && CFStringIsSurrogateLowCharacter(oldRaw.character(at: oldRaw.length - suffix)) { suffix -= 1 }
            
            let changedRaw = NSRange(location: prefix, length: oldRaw.length - prefix - suffix)
            let map = offsetMap(for: textView)
            // Attachments touched by the edit are replaced whole, by their (new) raw source
            let storageTarget = map.storageRange(forRaw: changedRaw)
            let expandedRaw = map.rawRange(forStorage: storageTarget)
            let delta = newRaw.length - oldRaw.length
            let replacement = newRaw.substring(with: NSRange(location: expandedRaw.location, length: expandedRaw.length + delta))
            
            guard textView.shouldChangeText(in: storageTarget, replacementString: replacement) else { return }
            let attributes = textView.typingAttributes
            storage.replaceCharacters(in: storageTarget, with: NSAttributedString(string: replacement, attributes: attributes))
            textView.didChangeText()
            textView.undoManager?.setActionName(actionName)
            
            if parent.isStyled {
                pendingRawSelection = rawSelection
                highlightMarkdown(in: textView)
            } else if let selection = rawSelection {
                let length = storage.length
                let start = min(selection.location, length)
                textView.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
            }
        }

        // MARK: Writing Tools

        /// True while Apple Intelligence Writing Tools is rewriting the text. Styling and document
        /// updates wait until it finishes, so its in-place edits aren't restyled (or autosaved) mid-session.
        private(set) var isWritingToolsActive = false
        private var textChangedDuringWritingTools = false

        /// Flushes any pending Writing Tools edits to the document binding and restores regular styling.
        func flushWritingToolsChanges(in textView: NSTextView? = nil) {
            guard isWritingToolsActive || textChangedDuringWritingTools else { return }
            isWritingToolsActive = false
            guard textChangedDuringWritingTools, let textView = textView ?? currentTextView else { return }
            textChangedDuringWritingTools = false
            forceFullRestyle = true
            textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
        }

        /// Safety net: clears hung Writing Tools state when AppKit reports the session is over but
        /// `textViewWritingToolsDidEnd` never came. Not on a key press: Writing Tools has its own
        /// text fields, and typing in them mid-session must not end it (GOTCHAS #29).
        func verifyWritingToolsState(in textView: NSTextView) {
            guard isWritingToolsActive else { return }
            if #available(macOS 15.0, *), !textView.isWritingToolsActive {
                flushWritingToolsChanges(in: textView)
            }
        }

        @available(macOS 15.0, *)
        func textViewWritingToolsWillBegin(_ textView: NSTextView) {
            isWritingToolsActive = true
        }

        @available(macOS 15.0, *)
        func textViewWritingToolsDidEnd(_ textView: NSTextView) {
            flushWritingToolsChanges(in: textView)
        }

        /// Code, math, HTML, front matter, tables and images are left alone by Writing Tools.
        @available(macOS 15.0, *)
        func textView(_ textView: NSTextView, writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange) -> [NSValue] {
            var ranges = cachedStorageCodeBlocks
            if parent.isStyled, let storage = textView.textStorage {
                let bounded = NSIntersectionRange(enclosingRange, NSRange(location: 0, length: storage.length))
                storage.enumerateAttribute(.attachment, in: bounded, options: []) { value, range, _ in
                    if swashRawMarkdown(for: value) != nil { ranges.append(range) }
                }
            }
            return ranges
                .map { NSIntersectionRange($0, enclosingRange) }
                .filter { $0.length > 0 }
                .sorted { $0.location < $1.location }
                .map { NSValue(range: $0) }
        }

        // MARK: VoiceOver rotor items

        /// Storage ranges and labels of the headings, links, tables or suggestions in the document, in order.
        func rotorItems(_ kind: MarkdownRotorDelegate.Kind, in textView: NSTextView) -> [(range: NSRange, label: String)] {
            if kind == .suggestions {
                return writingPartner.suggestions.map {
                    (storageRange(forRaw: $0.edit.range, in: textView), "\($0.edit.original) → \($0.edit.replacement)")
                }
            }
            if kind == .marks {
                return writingPartner.marks.map { (storageRange(forRaw: $0.range, in: textView), $0.label) }
            }
            let text = parent.text
            let document = parent.controller?.formatting(for: text).document ?? MarkdownDocument.parse(text, flavor: parent.flavor)
            var items: [(NSRange, String)] = []
            switch kind {
            case .headings:
                for heading in MarkdownOutline(document: document).headings {
                    items.append((heading.range, heading.title))
                }
            case .links:
                document.root.walk { node in
                    if case .link(let destination, _, _) = node.kind {
                        let label = node.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                        items.append((node.range, label.isEmpty ? destination : label))
                    }
                }
            case .tables:
                var index = 0
                document.root.walk { node in
                    if case .table = node.kind {
                        index += 1
                        let header = node.firstChild?.plainText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        items.append((node.range, header.isEmpty ? "Table \(index)" : "Table \(index): \(header)"))
                    }
                }
            case .suggestions, .marks:
                break
            }
            return items.map { (storageRange(forRaw: $0.0, in: textView), $0.1) }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            verifyWritingToolsState(in: textView)
            cachedOffsetMap = nil
            if isWritingToolsActive {
                textChangedDuringWritingTools = true
                return
            }
            if !isUpdatingFromSwiftUI {
                let previousRaw = (lastPublishedText ?? parent.text) as NSString
                let updatedRaw: String
                if parent.isStyled, let textStorage = textView.textStorage {
                    let raw = buildRawMarkdown(from: textStorage)
                    updatedRaw = raw
                    lastPublishedText = raw
                    parent.text = raw
                    editGeneration += 1
                    let generation = editGeneration
                    DispatchQueue.main.async { [weak self, weak textView] in
                        guard let self = self, let textView = textView else { return }
                        // Skip if a synchronous pass (e.g. a bubble-menu edit) already styled this revision
                        guard self.highlightedGeneration < generation else { return }
                        self.highlightMarkdown(in: textView)
                    }
                } else {
                    updatedRaw = textView.string
                    lastPublishedText = textView.string
                    parent.text = textView.string
                    // Typed text takes the monospaced typing attributes; restyling the whole
                    // storage per keystroke would invalidate the entire layout
                    schedulePlainCodeBlockRefresh(in: textView)
                }
                if !isApplyingAgentEdit, let onUserRawEdit = parent.controller?.onUserRawEdit {
                    let newRaw = updatedRaw as NSString
                    if previousRaw != newRaw {
                        let delta = SwashEditorController.rawEditDelta(from: previousRaw, to: newRaw)
                        onUserRawEdit(delta.range, delta.replacementLength, updatedRaw)
                    }
                }
                if !isApplyingEdit {
                    writingPartner.didChange(in: textView, coordinator: self)
                }
            }
        }
        
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            verifyWritingToolsState(in: textView)
            if !isHighlighting {
                if !isUpdatingFromSwiftUI { releaseCaretCentringHold() }
                applyFocus(in: textView)
                centerCaret(in: textView)
                if revealedRichBlock != nil {
                    // After the edit that moved it has been styled, and after a click's tracking loop
                    NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(collapseLeftRichBlock(_:)), object: textView)
                    perform(#selector(collapseLeftRichBlock(_:)), with: textView, afterDelay: 0)
                }
            }
            logDebug("[SwashTextView] textViewDidChangeSelection - range: \(textView.selectedRange())")
            
            // Only update selection if it wasn't triggered by SwiftUI itself
            if !isUpdatingFromSwiftUI {
                if !isApplyingEdit, !isHighlighting {
                    // The Formatting voice tidies a block once the caret has left it (#113)
                    writingPartner.selectionDidChange(in: textView, coordinator: self)
                }
                if let onCaretMove = parent.onCaretMove, !isHighlighting {
                    onCaretMove(rawRange(forStorage: textView.selectedRange(), in: textView).location)
                }
                let isMouseDown = NSEvent.pressedMouseButtons & 1 != 0
                // A caret that moved because the text changed means typing: the link lookup behind
                // the bubble menu (a whole-document parse or scan) waits for a pause, and the menu
                // stays hidden meanwhile, instead of running on every keystroke
                let length = textView.textStorage?.length ?? 0
                let typed = length != lengthAtLastSelectionChange && textView.selectedRange().length == 0
                lengthAtLastSelectionChange = length
                if typed && !isMouseDown {
                    selectionTarget = nil
                    if parent.selectedRange != nil { parent.selectedRange = nil }
                    publishSelectionRect(nil)
                    NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(deferredUpdateSelectionRect(_:)), object: textView)
                    self.perform(#selector(deferredUpdateSelectionRect(_:)), with: textView, afterDelay: 0.3)
                } else if isMouseDown {
                    // Defer updating selection rect until mouse is up/selection settles.
                    // This prevents SwiftUI overlays from rendering during an active click/drag gesture,
                    // which interrupts AppKit mouse tracking and causes automatic deselection.
                    NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(deferredUpdateSelectionRect(_:)), object: textView)
                    self.perform(#selector(deferredUpdateSelectionRect(_:)), with: textView, afterDelay: 0.15)
                } else {
                    updateSelectionRect(for: textView)
                }
            }
        }
        
        /// Text length when the selection last changed, to tell typing apart from caret movement.
        private var lengthAtLastSelectionChange = -1

        @objc func deferredUpdateSelectionRect(_ textView: NSTextView) {
            logDebug("[SwashTextView] deferredUpdateSelectionRect (mouse released/settled)")
            updateSelectionRect(for: textView)
        }
        
        @objc func scrollViewFrameDidChange(_ notification: Notification) {
            guard let textView = (notification.object as? NSScrollView)?.documentView as? NSTextView else { return }
            updateWritingInsets(in: textView)
        }
        
        @MainActor @objc func scrollViewDidScroll(_ notification: Notification) {
            // Find current text view to recalculate selection rect during scrolling
            if let clipView = notification.object as? NSClipView,
               let scrollView = clipView.superview as? NSScrollView,
               let textView = scrollView.documentView as? NSTextView {
                lastKnownScrollOrigin = clipView.bounds.origin
                if !isUpdatingFromSwiftUI {
                    parent.scrollSync?.scrollViewDidScroll(scrollView)
                }
                // Scrolling doesn't change what is selected: just move the rectangle
                positionSelectionRect(around: selectionTarget, in: textView)
            }
        }
        
        /// Storage range the bubble menu is anchored to (the selection or the link under the caret),
        /// or nil when there is none.
        private var selectionTarget: NSRange? = nil
        
        private func updateSelectionRect(for textView: NSTextView?) {
            guard let textView = textView, textView.enclosingScrollView != nil else { return }
            
            let range = textView.selectedRange()
            logDebug("[SwashTextView] updateSelectionRect - range: \(range)")
            
            // Published selections and link ranges are in raw-markdown offsets
            let rawSelection = rawRange(forStorage: range, in: textView)
            let activeLink: (fullRange: NSRange, url: String)?
            if let node = formatting(for: parent.text).link(at: rawSelection),
                      case .link(let destination, _, let kind) = node.kind, kind != .extendedAutolink {
                activeLink = (node.range, destination)
            } else {
                activeLink = nil
            }
            
            if range.length > 0 || activeLink != nil {
                if parent.selectedRange != rawSelection { parent.selectedRange = rawSelection }
                
                let targetRange = (range.length > 0) ? range : (activeLink.map { storageRange(forRaw: $0.fullRange, in: textView) } ?? range)
                selectionTarget = targetRange
                positionSelectionRect(around: targetRange, in: textView)
            } else {
                selectionTarget = nil
                if parent.selectedRange != nil { parent.selectedRange = nil }
                publishSelectionRect(nil)
            }
        }
        
        /// Publishes the rectangle around `targetRange` (storage offsets) in the scroll view's
        /// visible coordinates, or nil when there is no target or it is scrolled out of view.
        private func positionSelectionRect(around targetRange: NSRange?, in textView: NSTextView) {
            guard let targetRange = targetRange, let scrollView = textView.enclosingScrollView,
                  let layoutManager = textView.layoutManager, let textContainer = textView.textContainer,
                  NSMaxRange(targetRange) <= (textView.textStorage?.length ?? 0) else {
                publishSelectionRect(nil)
                return
            }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: targetRange, actualCharacterRange: nil)
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            
            // Add origin of the text container (margins)
            let origin = textView.textContainerOrigin
            rect.origin.x += origin.x
            rect.origin.y += origin.y
            
            // Convert from textView local coordinates to NSScrollView contentView (NSClipView) coordinates
            let rectInClipView = textView.convert(rect, to: scrollView.contentView)
            
            let scrollOffset = scrollView.contentView.bounds.origin
            let swiftUIRect = NSRect(
                x: rectInClipView.origin.x - scrollOffset.x,
                y: rectInClipView.origin.y - scrollOffset.y,
                width: rectInClipView.width,
                height: rectInClipView.height
            )
            
            let visibleY = rectInClipView.origin.y - scrollOffset.y
            let viewportHeight = scrollView.contentView.bounds.height
            
            // Only publish selection rect if it is visible inside the scroll view viewport bounds
            if visibleY >= 0 && visibleY + rectInClipView.height <= viewportHeight {
                publishSelectionRect(swiftUIRect)
            } else {
                publishSelectionRect(nil)
            }
        }
        
        /// Writes only real changes, so scrolling with nothing selected doesn't invalidate `ContentView`.
        private func publishSelectionRect(_ rect: NSRect?) {
            if parent.selectionRect != rect { parent.selectionRect = rect }
        }
        
        // MARK: "/" block menu
        
        /// Presents the block menu at a point in the text view and reports the choice (nil when dismissed).
        /// Replaceable so tests can choose an item without a real menu.
        static var blockMenuPresenter: (NSTextView, NSPoint, @escaping (MarkdownEditingCommands.BlockInsert?) -> Void) -> Void = { textView, point, choose in
            let menu = NSMenu(title: "Insert Block")
            menu.autoenablesItems = false
            var chosen: MarkdownEditingCommands.BlockInsert? = nil
            let targets = MarkdownEditingCommands.BlockInsert.allCases.map { kind in BlockMenuTarget { chosen = kind } }
            for (kind, target) in zip(MarkdownEditingCommands.BlockInsert.allCases, targets) {
                if kind == .bulletList || kind == .quote || kind == .divider { menu.addItem(.separator()) }
                let item = NSMenuItem(title: kind.title, action: #selector(BlockMenuTarget.select), keyEquivalent: "")
                item.target = target
                item.image = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)
                menu.addItem(item)
            }
            menu.popUp(positioning: menu.items.first, at: point, in: textView)
            _ = targets
            choose(chosen)
        }
        
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            verifyWritingToolsState(in: textView)
            // The find bar's replacements aren't typing (#271)
            let isFindReplacement = (textView as? SwashNSTextView)?.isReplacingFoundText == true
            if !isApplyingEdit, !isHighlighting, !isUpdatingFromSwiftUI, !isWritingToolsActive, !isFindReplacement {
                writingPartner.willType(replacementString, in: affectedCharRange, textView: textView, coordinator: self)
            }
            if (replacementString == "{" || replacementString == "}"), !isApplyingEdit, !isHighlighting, !isUpdatingFromSwiftUI,
               let storage = textView.textStorage {
                // Brace pairing inside math (in every mode)
                let raw = parent.isStyled ? buildRawMarkdown(from: storage) : textView.string
                let selection = rawRange(forStorage: affectedCharRange, in: textView)
                if let edit = MarkdownEditingCommands.mathBrace(replacementString!, text: raw, selection: selection, document: cachedDocument(for: raw)) {
                    DispatchQueue.main.async { [weak self, weak textView] in
                        guard let self = self, let textView = textView else { return }
                        self.applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: "Typing")
                    }
                    return false
                }
            }
            if parent.isStyled, let typed = replacementString, affectedCharRange.length == 0,
               !isApplyingEdit, !isHighlighting, !isUpdatingFromSwiftUI, !isFindReplacement, !textView.hasMarkedText(),
               let storage = textView.textStorage,
               TypingShortcuts.mayApply(typing: typed, before: affectedCharRange.location, in: storage.string as NSString) {
                // `-[]` + space → `- [ ] `, text after a bare `- [ ]`, and ``` → a closed code block (TypingShortcuts)
                let raw = buildRawMarkdown(from: storage)
                let selection = rawRange(forStorage: affectedCharRange, in: textView)
                if let edit = TypingShortcuts.edit(typing: typed, text: raw, selection: selection) {
                    DispatchQueue.main.async { [weak self, weak textView] in
                        guard let self = self, let textView = textView else { return }
                        self.applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: "Typing")
                    }
                    return false
                }
            }
            guard parent.isStyled, replacementString == "/", affectedCharRange.length == 0, !isHighlighting,
                  let storage = textView.textStorage else { return true }
            let raw = buildRawMarkdown(from: storage)
            let rawLocation = rawRange(forStorage: affectedCharRange, in: textView).location
            if MarkdownEditingCommands.isBlockMenuTrigger(text: raw, location: rawLocation) {
                DispatchQueue.main.async { [weak self, weak textView] in
                    guard let self = self, let textView = textView else { return }
                    self.presentBlockMenu(in: textView, slashLocation: rawLocation)
                }
            }
            return true
        }
        
        /// Whether choosing Table, Callout, or Code Block from the "/" menu presents the interactive
        /// configuration popover before inserting Markdown.
        static var presentsBlockWizardOnInsert = true
        private var activeBlockWizardPopover: NSPopover?

        private func presentBlockMenu(in textView: NSTextView, slashLocation: Int) {
            let caret = textView.selectedRange()
            var point = NSPoint(x: textView.textContainerOrigin.x, y: textView.textContainerOrigin.y)
            var anchorRect = NSRect(origin: point, size: NSSize(width: 1, height: 18))
            if let window = textView.window {
                let screenRect = textView.firstRect(forCharacterRange: NSRange(location: caret.location, length: 0), actualRange: nil)
                let windowRect = window.convertFromScreen(screenRect)
                let local = textView.convert(windowRect, from: nil)
                point = NSPoint(x: local.minX, y: textView.isFlipped ? local.maxY + 4 : local.minY - 4)
                anchorRect = NSRect(x: local.minX, y: local.minY, width: max(1, local.width), height: max(18, local.height))
            }
            Coordinator.blockMenuPresenter(textView, point) { [weak self, weak textView] kind in
                guard let self = self, let textView = textView, let kind = kind, let storage = textView.textStorage else { return }
                if Coordinator.presentsBlockWizardOnInsert,
                   textView.window != nil,
                   let wizardKind = Self.wizardKind(for: kind) {
                    self.presentBlockWizardPopover(for: wizardKind, in: textView, at: anchorRect, slashLocation: slashLocation)
                    return
                }
                let raw = self.buildRawMarkdown(from: storage)
                guard let edit = MarkdownEditingCommands.insertBlock(kind, text: raw, slashLocation: slashLocation) else { return }
                self.applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: kind.title)
            }
        }

        private static func wizardKind(for blockInsert: MarkdownEditingCommands.BlockInsert) -> BlockWizardKind? {
            switch blockInsert {
            case .table: return .table
            case .callout: return .callout
            case .codeBlock: return .codeBlock
            default: return nil
            }
        }

        private func presentBlockWizardPopover(
            for kind: BlockWizardKind,
            in textView: NSTextView,
            at anchorRect: NSRect,
            slashLocation: Int
        ) {
            activeBlockWizardPopover?.close()
            let popover = NSPopover()
            popover.behavior = .transient

            let wizard = BlockConfigurationWizardView(
                kind: kind,
                onInsertTable: { [weak self, weak textView, weak popover] config in
                    popover?.close()
                    guard let self, let textView, let storage = textView.textStorage else { return }
                    let raw = self.buildRawMarkdown(from: storage)
                    guard let edit = MarkdownEditingCommands.insertConfiguredTable(config, text: raw, slashLocation: slashLocation) else { return }
                    self.applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: "Insert Table")
                },
                onInsertCallout: { [weak self, weak textView, weak popover] config in
                    popover?.close()
                    guard let self, let textView, let storage = textView.textStorage else { return }
                    let raw = self.buildRawMarkdown(from: storage)
                    guard let edit = MarkdownEditingCommands.insertConfiguredCallout(config, text: raw, slashLocation: slashLocation) else { return }
                    let actionName = config.alertType == .note ? "Insert Callout" : "Insert \(config.alertType.title) Callout"
                    self.applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: actionName)
                },
                onInsertCodeBlock: { [weak self, weak textView, weak popover] config in
                    popover?.close()
                    guard let self, let textView, let storage = textView.textStorage else { return }
                    let raw = self.buildRawMarkdown(from: storage)
                    guard let edit = MarkdownEditingCommands.insertConfiguredCodeBlock(config, text: raw, slashLocation: slashLocation) else { return }
                    self.applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: "Insert Code Block")
                },
                onCancel: { [weak popover] in
                    popover?.close()
                }
            )

            popover.contentViewController = NSHostingController(rootView: wizard)
            activeBlockWizardPopover = popover
            popover.show(relativeTo: anchorRect, of: textView, preferredEdge: .maxY)
        }
        
        // MARK: Code block language
        
        /// Presents the language menu and reports the choice (`.some(nil)` for plain, nil when dismissed).
        static var languageMenuPresenter: (NSTextView, NSPoint, String?, @escaping (String??) -> Void) -> Void = { textView, point, current, choose in
            let menu = NSMenu(title: "Language")
            var chosen: String?? = nil
            var targets: [BlockMenuTarget] = []
            func add(_ title: String, _ value: String?) {
                let target = BlockMenuTarget { chosen = .some(value) }
                targets.append(target)
                let item = NSMenuItem(title: title, action: #selector(BlockMenuTarget.select), keyEquivalent: "")
                item.target = target
                item.state = (value ?? "") == (current ?? "") ? .on : .off
                menu.addItem(item)
            }
            add("Plain Text", nil)
            menu.addItem(.separator())
            for language in MarkdownEditingCommands.commonLanguages { add(CodeLanguage(name: language)?.displayName ?? language.capitalized, language) }
            if let current = current, !current.isEmpty, !MarkdownEditingCommands.commonLanguages.contains(current.lowercased()) {
                menu.addItem(.separator())
                add(current, current)
            }
            menu.popUp(positioning: nil, at: point, in: textView)
            _ = targets
            choose(chosen)
        }
        
        func chooseCodeLanguage(atStorageLocation location: Int, point: NSPoint, in textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let current = (storage.attribute(.codeBadge, at: location, effectiveRange: nil) as? CodeBadgeInfo)?.language
            let rawLocation = rawRange(forStorage: NSRange(location: location, length: 0), in: textView).location
            Coordinator.languageMenuPresenter(textView, point, current) { [weak self, weak textView] choice in
                guard let self = self, let textView = textView, let choice = choice, let storage = textView.textStorage else { return }
                let raw = self.buildRawMarkdown(from: storage)
                guard let edit = MarkdownEditingCommands.setCodeLanguage(choice, text: raw, location: rawLocation) else { return }
                let selection = self.rawRange(forStorage: textView.selectedRange(), in: textView)
                let delta = (edit.text as NSString).length - (raw as NSString).length
                let kept = selection.location > rawLocation ? NSRange(location: selection.location + delta, length: selection.length) : selection
                self.applyEdit(in: textView, newRawText: edit.text, rawSelection: kept, actionName: "Code Language")
            }
        }
        
        // MARK: Caret atomicity
        
        /// True when the character at `index` is a hidden syntax marker (collapsed font or clear colour).
        private func isHiddenCharacter(_ index: Int, in storage: NSTextStorage) -> Bool {
            guard index >= 0, index < storage.length else { return false }
            if storage.attribute(.attachment, at: index, effectiveRange: nil) != nil { return false }
            if let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont, font.pointSize < 1 { return true }
            if let color = storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, color == .clear { return true }
            return false
        }
        
        /// Keeps the caret from stopping on hidden markers: arrow steps skip a hidden run plus one visible
        /// character, and a caret placed inside (or at the start of a line's) hidden prefix moves to the content.
        func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange oldRange: NSRange, toCharacterRange newRange: NSRange) -> NSRange {
            guard parent.isStyled, !isHighlighting, !isUpdatingFromSwiftUI, newRange.length == 0, oldRange.length == 0,
                  let storage = textView.textStorage else { return newRange }
            let length = storage.length
            let ns = storage.string as NSString
            let old = oldRange.location
            let proposed = newRange.location
            
            /// Moves past hidden characters that start a line or follow other hidden characters
            /// (collapsed fence lines, block prefixes), so the caret rests on visible content.
            func snapForward(_ position: Int) -> Int {
                var i = position
                while i < length && isHiddenCharacter(i, in: storage) &&
                      (i == 0 || ns.character(at: i - 1) == 0x0A || isHiddenCharacter(i - 1, in: storage)) {
                    i += 1
                }
                return i
            }
            
            if proposed == old + 1 {
                var i = old
                if isHiddenCharacter(old, in: storage) {
                    // Step over the hidden run and then one visible character
                    while i < length && isHiddenCharacter(i, in: storage) { i += 1 }
                    if i < length { i += 1 }
                } else {
                    i = proposed
                }
                return NSRange(location: snapForward(min(i, length)), length: 0)
            }
            if proposed == old - 1, old > 0, isHiddenCharacter(old - 1, in: storage) {
                var i = old
                while i > 0 && isHiddenCharacter(i - 1, in: storage) { i -= 1 }
                if i > 0 { i -= 1 }
                return NSRange(location: max(0, i), length: 0)
            }
            if proposed != old - 1 {
                return NSRange(location: snapForward(proposed), length: 0)
            }
            return newRange
        }
        
        // Intercept typing attributes inheritance so typing next to or inside hidden tags resets to normal size/color
        func textView(_ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String : Any] = [:], toAttributes newTypingAttributes: [NSAttributedString.Key : Any] = [:]) -> [NSAttributedString.Key : Any] {
            EditorTypingAttributes.sanitized(newTypingAttributes, fallbackFont: parent.typography.bodyFont, fallbackColor: NSColor.textColor)
        }
        
        /// After a styling pass, text typed at an empty selection takes the restyled font and colour
        /// at the caret. Typing keeps the attributes it started with, so without this each character
        /// went in at the old size and grew on the next pass (a heading typed after its hidden `## `).
        func refreshTypingAttributes(in textView: NSTextView) {
            let selection = textView.selectedRange()
            guard selection.length == 0, !textView.hasMarkedText(), let storage = textView.textStorage else { return }
            let font = parent.typography.bodyFont
            var attributes = EditorTypingAttributes.sanitized(textView.typingAttributes, fallbackFont: font, fallbackColor: NSColor.textColor)
            if let style = EditorTypingAttributes.typingStyle(at: selection.location, in: storage, fallbackFont: font, fallbackColor: NSColor.textColor) {
                attributes[.font] = style.font
                attributes[.foregroundColor] = style.color
            }
            if !NSDictionary(dictionary: attributes).isEqual(to: textView.typingAttributes) {
                textView.typingAttributes = attributes
            }
        }
        
        // Key commands: writing-partner suggestions, table-cell navigation, then Notion-style structural editing
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if writingPartner.hasActiveIntroduction {
                // Only ⌥Return, a deliberate chord, turns it on: Tab indents lists and mustn't opt in
                if commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
                    writingPartner.chooseIntroductionMode(.copyedit, in: textView, coordinator: self)
                    return true
                } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                    writingPartner.dismissIntroduction(in: textView)
                    return true
                }
            }
            if writingPartner.hasActiveUndoReminder, commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                writingPartner.dismissUndoReminder(in: textView)
                return true
            }
            if writingPartner.hasActiveSuggestion {
                if commandSelector == #selector(NSResponder.insertTab(_:)) {
                    writingPartner.acceptActiveSuggestion()
                    return true
                } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                    writingPartner.dismissActiveSuggestion()
                    return true
                }
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if let onCommit = parent.onCommit {
                    onCommit()
                    return true
                }
                // At the start of a line that opens with hidden `**`, split before the marker (HiddenMarkerCaret)
                var storageSelection = textView.selectedRange()
                if parent.isStyled, let storage = textView.textStorage {
                    storageSelection = HiddenMarkerCaret.beforeHiddenInlineOpener(storageSelection, in: storage.string as NSString) {
                        isHiddenCharacter($0, in: storage)
                    }
                }
                let moved = storageSelection != textView.selectedRange()
                return applyStructuralEdit(in: textView, actionName: "New Line", storageSelection: storageSelection) { raw, selection in
                    // A plain line gets no structural edit, so insert the newline here when the caret moved
                    MarkdownEditingCommands.newline(text: raw, selection: selection, document: self.cachedDocument(for: raw))
                        ?? (moved ? HiddenMarkerCaret.newline(in: raw, at: selection) : nil)
                }
            } else if commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
                if writingPartner.acceptSuggestionAtCaret(in: textView, coordinator: self) { return true }
            } else if commandSelector == #selector(NSResponder.insertTab(_:)) {
                if writingPartner.acceptSuggestionAtCaret(in: textView, coordinator: self) { return true }
                if let onNextCell = parent.onNextCell {
                    onNextCell()
                    return true
                }
                return applyStructuralEdit(in: textView, actionName: "Indent") { MarkdownEditingCommands.indent(text: $0, selection: $1, document: self.cachedDocument(for: $0)) }
            } else if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
                if let onPrevCell = parent.onPrevCell {
                    onPrevCell()
                    return true
                }
                return applyStructuralEdit(in: textView, actionName: "Outdent") { MarkdownEditingCommands.outdent(text: $0, selection: $1, document: self.cachedDocument(for: $0)) }
            } else if commandSelector == #selector(NSResponder.deleteBackward(_:)) {
                let hidden = parent.isStyled
                return applyStructuralEdit(in: textView, actionName: "Delete") { MarkdownEditingCommands.backspace(text: $0, selection: $1, markersHidden: hidden, document: self.cachedDocument(for: $0)) }
            } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if writingPartner.dismissSuggestion(in: textView, coordinator: self) { return true }
            }
            return false
        }
        
        /// Runs a structural editing command on the raw Markdown; returns false to fall back to the default key behaviour.
        private func applyStructuralEdit(in textView: NSTextView, actionName: String, storageSelection: NSRange? = nil,
                                         _ command: (String, NSRange) -> MarkdownEdit?) -> Bool {
            guard parent.onCommit == nil, let storage = textView.textStorage else { return false }
            let raw = parent.isStyled ? buildRawMarkdown(from: storage) : textView.string
            let rawSelection = rawRange(forStorage: storageSelection ?? textView.selectedRange(), in: textView)
            guard let edit = command(raw, rawSelection) else { return false }
            applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: actionName)
            return true
        }
        
        /// The shared parse of `text` if it is already available (no parse is started for it).
        private func cachedDocument(for text: String) -> MarkdownDocument? {
            guard let cached = sharedFormatting, cached.formatting.text == text, cached.flavor == parent.flavor else { return nil }
            return cached.formatting.document
        }
        
        // MARK: TeX completion
        
        /// After a backslash inside math, completion (Esc or ⌥Esc) offers KaTeX commands.
        func textView(_ textView: NSTextView, completions words: [String], forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
            guard charRange.location > 0, let storage = textView.textStorage,
                  (storage.string as NSString).character(at: charRange.location - 1) == 0x5C else { return words }
            let raw = parent.isStyled ? buildRawMarkdown(from: storage) : textView.string
            let rawLocation = rawRange(forStorage: NSRange(location: charRange.location, length: 0), in: textView).location
            guard MarkdownMath.isEditingMath(in: formatting(for: raw).document, at: rawLocation) else { return words }
            index?.pointee = 0
            return MarkdownMath.completions(for: (storage.string as NSString).substring(with: charRange))
        }
        
        // Disable spellcheck inside code blocks
        func textView(_ textView: NSTextView, willCheckTextIn range: NSRange, options: [NSSpellChecker.OptionKey : Any], types: UnsafeMutablePointer<NSTextCheckingTypes>) -> [NSSpellChecker.OptionKey : Any] {
            if MarkdownParser.CodeRanges.anyIntersects(cachedStorageCodeBlocks, range) {
                types.pointee = 0
            }
            return options
        }
        
        // Intercept and prevent spelling underlines inside code blocks
        func textView(_ textView: NSTextView, shouldSetSpellingState value: Int, range: NSRange) -> Int {
            if MarkdownParser.CodeRanges.anyIntersects(cachedStorageCodeBlocks, range) {
                return 0
            }
            return value
        }
        
        // Custom interactive high-fidelity Markdown inline styling
        func highlightMarkdown(in textView: NSTextView) {
            logDebug("[SwashTextView] highlightMarkdown called")
            guard let textStorage = textView.textStorage, !isHighlighting, !isWritingToolsActive else { return }
            if highlightIncrementally(in: textView, storage: textStorage) {
                pendingRawSelection = nil
                return
            }
            forceFullRestyle = false
            isHighlighting = true
            
            // Preserve scroll position to prevent jumps on focus loss/revert
            let currentScrollOrigin = textView.enclosingScrollView?.contentView.bounds.origin
            let savedScrollOrigin = currentScrollOrigin ?? lastKnownScrollOrigin
            if let origin = currentScrollOrigin {
                lastKnownScrollOrigin = origin
            }
            
            // Clean up any old table subviews to prevent duplicate stacked views on revert or text update
            for subview in textView.subviews {
                if NSStringFromClass(type(of: subview)).contains("TableHostingView") {
                    subview.removeFromSuperview()
                }
            }
            
            // Remember the selection in raw-markdown offsets so it survives attachment rebuilding
            let savedRawSelection = pendingRawSelection ?? rawRange(forStorage: textView.selectedRange(), in: textView)
            pendingRawSelection = nil
            
            // Reconstruct raw text from any existing attachments so parsing is deterministic
            let rawText = buildRawMarkdown(from: textStorage)
            if textStorage.string != rawText {
                textStorage.replaceCharacters(in: NSRange(location: 0, length: textStorage.length), with: rawText)
            }
            cachedOffsetMap = nil
            
            let text = textStorage.string
            let fullRange = NSRange(location: 0, length: textStorage.length)
            
            textStorage.beginEditing()
            
            // 1. Reset everything to high-texture defaults
            let defaultFont = parent.typography.bodyFont
            let defaultColor = NSColor.textColor
            textStorage.setAttributes([
                .font: defaultFont,
                .foregroundColor: defaultColor
            ], range: fullRange)
            
            // Every flavour styles from the shared Markdown AST; Slack mrkdwn is parsed onto the same
            // model with its own inline syntax (SlackMarkdown.swift)
            let document = formatting(for: text).document
            let styler = MarkdownEditorStyler(storage: textStorage, document: document)
            styler.typography = parent.typography
            styler.editingSelection = textView.isEditable ? savedRawSelection : nil
            configureRichPreviews(styler, for: textView)
            styler.style()
            revealedRichBlock = styler.revealedRichBlock
            collectRichPreviews(from: styler, fullPass: true)
            let pendingAttachments = Coordinator.pending(styler.attachments)
            let exclusions = MarkdownEditorStyler.spellcheckExclusions(in: document)
            lastBlocks = Coordinator.blockSummaries(document, raw: text as NSString)
            lastRawLength = (text as NSString).length
            
            // 4. Collapse tables and images into attachments (raw == storage offsets on this path)
            collapseAttachments(pendingAttachments, in: textView)
            
            textStorage.endEditing()
            isHighlighting = false
            
            finishStyling(in: textView, rawText: text, exclusions: exclusions, savedRawSelection: savedRawSelection, savedScrollOrigin: savedScrollOrigin, fullPass: true)
        }
        
        // MARK: Shared styling steps
        
        enum PendingAttachment {
            case table(range: NSRange, source: String, headers: [String], alignments: [TableAlignment], rows: [[String]])
            case image(range: NSRange, alt: String, urlString: String, rawMarkdown: String, width: CGFloat? = nil)
            case mermaid(range: NSRange, source: String, rawMarkdown: String)
            case math(range: NSRange, source: String, rawMarkdown: String, fontSize: CGFloat)
            case genui(range: NSRange, block: GenUIParsedBlock, rawMarkdown: String)
            
            var location: Int {
                switch self {
                case .table(let range, _, _, _, _): return range.location
                case .image(let range, _, _, _, _): return range.location
                case .mermaid(let range, _, _): return range.location
                case .math(let range, _, _, _): return range.location
                case .genui(let range, _, _): return range.location
                }
            }
            
            func shifted(by delta: Int) -> PendingAttachment {
                switch self {
                case .table(let range, let source, let headers, let alignments, let rows):
                    return .table(range: NSRange(location: range.location - delta, length: range.length), source: source, headers: headers, alignments: alignments, rows: rows)
                case .image(let range, let alt, let urlString, let rawMarkdown, let width):
                    return .image(range: NSRange(location: range.location - delta, length: range.length), alt: alt, urlString: urlString, rawMarkdown: rawMarkdown, width: width)
                case .mermaid(let range, let source, let rawMarkdown):
                    return .mermaid(range: NSRange(location: range.location - delta, length: range.length), source: source, rawMarkdown: rawMarkdown)
                case .math(let range, let source, let rawMarkdown, let fontSize):
                    return .math(range: NSRange(location: range.location - delta, length: range.length), source: source, rawMarkdown: rawMarkdown, fontSize: fontSize)
                case .genui(let range, let block, let rawMarkdown):
                    return .genui(range: NSRange(location: range.location - delta, length: range.length), block: block, rawMarkdown: rawMarkdown)
                }
            }
        }
        
        static func pending(_ requests: [EditorAttachmentRequest]) -> [PendingAttachment] {
            requests.map { request in
                switch request.kind {
                case .table(let source, let headers, let alignments, let rows):
                    return .table(range: request.range, source: source, headers: headers, alignments: alignments, rows: rows)
                case .image(let alt, let urlString, let rawMarkdown, let width):
                    return .image(range: request.range, alt: alt, urlString: urlString, rawMarkdown: rawMarkdown, width: width)
                case .mermaid(let source, let rawMarkdown):
                    return .mermaid(range: request.range, source: source, rawMarkdown: rawMarkdown)
                case .math(let source, let rawMarkdown, let fontSize):
                    return .math(range: request.range, source: source, rawMarkdown: rawMarkdown, fontSize: fontSize)
                case .genui(let block, let rawMarkdown):
                    return .genui(range: request.range, block: block, rawMarkdown: rawMarkdown)
                }
            }
        }
        
        /// Replaces table and image source (storage ranges) with attachments, last first. `rawShift`: raw
        /// offset minus storage offset for the restyled region (0 after a full pass).
        private func collapseAttachments(_ items: [PendingAttachment], rawShift: Int = 0, in textView: NSTextView) {
            guard let textStorage = textView.textStorage else { return }
            for item in items.sorted(by: { $0.location > $1.location }) {
                switch item {
                case .table(let range, let source, let headers, let alignments, let rows):
                    let validRange = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
                    if validRange.length > 0 {
                        let tableData = MarkdownTableData(headers: headers, alignments: alignments, rows: rows)
                        var attachment: TableTextAttachment? = nil
                        attachment = TableTextAttachment(tableData: tableData, flavor: parent.flavor, originalMarkdown: source,
                                                         fontSize: parent.typography.tableFontSize) { [weak self, weak textView] updatedData in
                            guard let self = self, let textView = textView, let textStorage = textView.textStorage, let attachment = attachment else { return }
                            self.tableCellEdited(attachment, data: updatedData, in: textView, storage: textStorage)
                        }
                        if let validAttachment = attachment {
                            let attrAttachment = NSMutableAttributedString(attachment: validAttachment)
                            attrAttachment.addAttributes([
                                .font: NSFont.systemFont(ofSize: 14),
                                .foregroundColor: NSColor.textColor
                            ], range: NSRange(location: 0, length: attrAttachment.length))
                            textStorage.replaceCharacters(in: validRange, with: attrAttachment)
                        }
                    }
                case .image(let range, let alt, let urlString, let rawMarkdown, let width):
                    let validRange = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
                    if validRange.length > 0 {
                        let cleaned = MarkdownParser.cleanImageURLAndTitle(urlString)
                        let winURL = textView.window?.representedURL ?? (textView.window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL })
                        let resolved = MarkdownParser.resolveImageFile(urlString: cleaned.url, baseURL: parent.baseURL, windowURL: winURL)
                        let displayImage: NSImage
                        if let (realImage, path) = resolved {
                            displayImage = ImageCache.shared.editorImage(realImage, path: path, maxWidth: min(550, width ?? 550))
                        } else {
                            displayImage = MarkdownParser.placeholderImage(alt: alt)
                        }
                        let attachment = ImageTextAttachment(image: displayImage, alt: alt, urlString: urlString, rawMarkdown: rawMarkdown)
                        let attrAttachment = NSMutableAttributedString(attachment: attachment)
                        attrAttachment.addAttributes([
                            .font: NSFont.systemFont(ofSize: 14),
                            .foregroundColor: NSColor.textColor
                        ], range: NSRange(location: 0, length: attrAttachment.length))
                        textStorage.replaceCharacters(in: validRange, with: attrAttachment)
                    }
                case .mermaid(let range, let source, let rawMarkdown):
                    collapseRendered(.mermaid, source: source, fontSize: 13, rawMarkdown: rawMarkdown, range: range, rawShift: rawShift, in: textView)
                case .math(let range, let source, let rawMarkdown, let fontSize):
                    collapseRendered(.displayMath, source: source, fontSize: fontSize, rawMarkdown: rawMarkdown, range: range, rawShift: rawShift, in: textView)
                case .genui(let range, let block, let rawMarkdown):
                    let validRange = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
                    if validRange.length > 0 {
                        let documentKey = parent.baseURL?.path ?? textView.window?.representedURL?.path ?? "untitled"
                        let attachment = GenUITextAttachment(block: block, documentKey: documentKey, rawMarkdown: rawMarkdown)
                        let attrAttachment = NSMutableAttributedString(attachment: attachment)
                        attrAttachment.addAttributes([
                            .font: NSFont.systemFont(ofSize: 14),
                            .foregroundColor: NSColor.textColor
                        ], range: NSRange(location: 0, length: attrAttachment.length))
                        textStorage.replaceCharacters(in: validRange, with: attrAttachment)
                    }
                }
            }
        }
        
        /// Replaces a Mermaid or display-maths block (storage range) with its rendering. The last good
        /// render (or a placeholder) stands in until the render lands; a failed one shows its error.
        private func collapseRendered(_ kind: RichContentRenderer.Kind, source: String, fontSize: CGFloat, rawMarkdown: String,
                                      range: NSRange, rawShift: Int, in textView: NSTextView) {
            guard let textStorage = textView.textStorage else { return }
            let validRange = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
            guard validRange.length > 0 else { return }
            let alt = kind.attachmentAlt
            let isDark = textView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let request = RichContentRenderer.Request(kind: kind, source: source, dark: isDark, fontSize: fontSize)
            // Renders are remembered by raw location, as the styler and `refreshRichPreviews` look them up
            let location = range.location + rawShift
            let outcome = RichContentRenderer.cachedOrRequest(request, owner: RichContentRenderer.RichPreviewSlot(owner: ObjectIdentifier(self), location: location))
            var displayImage: NSImage
            switch outcome {
            case .rendered(let rendered):
                displayImage = rendered.image
                richPreviewMemory[location] = rendered
            case .failed(let message):
                displayImage = kind == .mermaid
                    ? richPreviewMemory[location]?.image ?? MarkdownParser.placeholderImage(alt: alt)
                    : MarkdownParser.placeholderImage(alt: kind.failureSummary(message), symbol: "exclamationmark.triangle")
            case nil:
                displayImage = richPreviewMemory[location]?.image ?? MarkdownParser.placeholderImage(alt: alt)
                pendingRichPreviews.append((location, request))
            }
            var maxWidth: CGFloat = 550
            if let container = textView.textContainer, container.size.width > 100 {
                maxWidth = min(550, container.size.width - container.lineFragmentPadding * 2)
            }
            if displayImage.size.width > maxWidth && maxWidth > 0 {
                displayImage = MarkdownParser.scaleImageForEditor(displayImage, maxWidth: maxWidth)
            }
            let attachment = ImageTextAttachment(image: displayImage, alt: alt, urlString: "", rawMarkdown: rawMarkdown)
            let attrAttachment = NSMutableAttributedString(attachment: attachment)
            attrAttachment.addAttributes([
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: NSColor.textColor
            ], range: NSRange(location: 0, length: attrAttachment.length))
            textStorage.replaceCharacters(in: validRange, with: attrAttachment)
        }

        /// Bookkeeping after a styling pass: spellcheck exclusions, selection, scroll position, state.
        /// `fullPass`: the storage was rebuilt, so layout may settle late and the scroll position is
        /// restored again shortly after. Incremental passes skip that, so it can't fight autoscroll.
        private func finishStyling(in textView: NSTextView, rawText: String, exclusions: [NSRange], savedRawSelection: NSRange, savedScrollOrigin: NSPoint?, fullPass: Bool) {
            cachedOffsetMap = nil
            highlightedGeneration = editGeneration
            
            let map = offsetMap(for: textView)
            cachedStorageCodeBlocks = exclusions.map { map.storageRange(forRaw: $0) }
            markWikiLinks(rawText: rawText, exclusions: exclusions, map: map, in: textView)
            let restoredSelection = storageRange(forRaw: savedRawSelection, in: textView)
            if textView.selectedRange() != restoredSelection {
                textView.setSelectedRange(restoredSelection)
            }
            refreshTypingAttributes(in: textView)
            
            applyFocus(in: textView)
            if !writingPartner.suggestions.isEmpty {
                writingPartner.refreshSuggestions(in: textView, coordinator: self)
            }
            if let overlay = WritingPartnerOverlay.existing(in: textView), overlay.hasExternalCarets {
                overlay.render()
            }
            if parent.writingOptions.typewriter, !isCaretCentringHeld {
                centerCaret(in: textView)
            } else if let origin = savedScrollOrigin, let clipView = textView.enclosingScrollView?.contentView {
                clipView.scroll(to: origin)
                textView.enclosingScrollView?.reflectScrolledClipView(clipView)
                
                if fullPass { DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak textView] in
                    guard let clipView = textView?.enclosingScrollView?.contentView else { return }
                    clipView.scroll(to: origin)
                    textView?.enclosingScrollView?.reflectScrolledClipView(clipView)
                } }
            }
            
            lastStyledText = rawText
            lastIsStyled = true
            lastFlavor = parent.flavor
            lastTypography = parent.typography
            lastBaseURL = parent.baseURL ?? textView.window?.representedURL ?? (textView.window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL })
            
            let autoSelectRequested = ProcessInfo.processInfo.arguments.contains("--select-sample") || ProcessInfo.processInfo.environment["SWASH_AUTO_SELECT"] == "1"
            if autoSelectRequested && !didAutoSelect {
                didAutoSelect = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak textView] in
                    guard let self = self, let textView = textView else { return }
                    // Existing documents open for reading, which shows no bubble menu
                    (textView as? SwashNSTextView)?.enterWriting(.command, placingCaret: false)
                    textView.window?.makeKeyAndOrderFront(nil)
                    textView.window?.makeFirstResponder(textView)
                    let str = textView.string
                    if let targetRange = str.range(of: "Native, High-Performance") {
                        let nsRange = NSRange(targetRange, in: str)
                        textView.setSelectedRange(nsRange)
                        self.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: textView))
                    }
                }
            }
        }
        
        // MARK: Incremental restyling
        
        /// Top-level blocks of the last AST styling pass: raw source, range, and whether the block is a
        /// definition (link reference / footnote) that can affect other blocks.
        private var lastBlocks: [(source: String, range: NSRange, isDefinition: Bool)]? = nil
        private var lastRawLength = 0
        /// Set whenever the storage was replaced or styling inputs changed; the next pass is a full one.
        var forceFullRestyle = true
        
        private static func blockSummaries(_ document: MarkdownDocument, raw: NSString) -> [(source: String, range: NSRange, isDefinition: Bool)] {
            document.root.children.map { block in
                let isDefinition: Bool
                switch block.kind {
                case .linkReferenceDefinition, .footnoteDefinition: isDefinition = true
                default: isDefinition = false
                }
                return (raw.substring(with: block.range), block.range, isDefinition)
            }
        }
        
        /// Restyles only the top-level blocks that changed since the last pass. Returns false when a
        /// full pass is required (first pass, definitions changed, or the change cannot be localised).
        private func highlightIncrementally(in textView: NSTextView, storage: NSTextStorage) -> Bool {
            guard !forceFullRestyle, let previous = lastBlocks else { return false }
            let savedScrollOrigin = textView.enclosingScrollView?.contentView.bounds.origin ?? lastKnownScrollOrigin
            let savedRawSelection = pendingRawSelection ?? rawRange(forStorage: textView.selectedRange(), in: textView)
            
            let rawText = buildRawMarkdown(from: storage)
            let raw = rawText as NSString
            let document = formatting(for: rawText).document
            let blocks = document.root.children
            let current = Coordinator.blockSummaries(document, raw: raw)
            
            // Unchanged blocks at the start and end
            var prefix = 0
            while prefix < min(previous.count, current.count),
                  previous[prefix].source == current[prefix].source, previous[prefix].range == current[prefix].range { prefix += 1 }
            var suffix = 0
            while suffix < min(previous.count, current.count) - prefix {
                let old = previous[previous.count - 1 - suffix]
                let new = current[current.count - 1 - suffix]
                guard old.source == new.source, lastRawLength - old.range.location == raw.length - new.range.location else { break }
                suffix += 1
            }
            let changedOld = previous[prefix..<(previous.count - suffix)]
            let changedNew = current[prefix..<(current.count - suffix)]
            if changedOld.contains(where: { $0.isDefinition }) || changedNew.contains(where: { $0.isDefinition }) { return false }
            
            // The last unchanged leading block is restyled too: its trailing line break may have been
            // retyped or be part of its own styling (a collapsed closing fence). The region starts at the
            // beginning of that block's line, whose preceding character is untouched.
            var firstStyled = max(0, prefix - 1)
            var start = prefix > 0 ? raw.lineRange(for: NSRange(location: current[firstStyled].range.location, length: 0)).location : 0
            // An unchanged table just before the edit keeps its attachment: rebuilding it would
            // re-create its view on every keystroke in the paragraph after it, and drop a cell edit
            if prefix > 0, case .table = blocks[firstStyled].kind {
                start = NSMaxRange(current[firstStyled].range)
                firstStyled = prefix
            }
            let end = suffix > 0 ? current[current.count - suffix].range.location : raw.length
            guard end >= start, firstStyled <= blocks.count - suffix else { return false }
            
            let map = offsetMap(for: textView)
            let storageStart = map.storageLocation(forRaw: start, roundUp: false)
            let storageEnd = map.storageLocation(forRaw: end, roundUp: true)
            guard storageEnd >= storageStart, storageEnd <= storage.length else { return false }
            let storageRegion = NSRange(location: storageStart, length: storageEnd - storageStart)
            let shift = start - storageStart
            
            isHighlighting = true
            storage.beginEditing()
            // Expand attachments in the region back to their source (removing their table views)
            storage.enumerateAttribute(.attachment, in: storageRegion, options: []) { value, _, _ in
                (value as? TableTextAttachment)?.cell.hostingView?.removeFromSuperview()
            }
            // Only when the region holds something else (an attachment to expand): replacing the same
            // characters drops the system's spelling underlines in the whole block, and the spell
            // checker only checks again around the caret
            let source = raw.substring(with: NSRange(location: start, length: end - start))
            if (storage.string as NSString).substring(with: storageRegion) != source {
                storage.replaceCharacters(in: storageRegion, with: source)
            }
            let region = NSRange(location: storageStart, length: end - start)
            storage.setAttributes([.font: parent.typography.bodyFont, .foregroundColor: NSColor.textColor], range: region)
            
            let styler = MarkdownEditorStyler(storage: storage, document: document, storageShift: shift)
            styler.typography = parent.typography
            styler.editingSelection = textView.isEditable ? savedRawSelection : nil
            configureRichPreviews(styler, for: textView)
            let changedBlocks = Array(blocks[firstStyled..<(blocks.count - suffix)])
            styler.style(blocks: changedBlocks)
            if let revealed = styler.revealedRichBlock {
                revealedRichBlock = revealed
            } else if let old = revealedRichBlock, old.range.location >= start, old.range.location < end {
                revealedRichBlock = nil
            }
            collectRichPreviews(from: styler, fullPass: false)
            collapseAttachments(Coordinator.pending(styler.attachments).map { $0.shifted(by: shift) }, rawShift: shift, in: textView)
            storage.endEditing()
            isHighlighting = false
            
            lastBlocks = current
            lastRawLength = raw.length
            incrementalPassCount += 1
            finishStyling(in: textView, rawText: rawText, exclusions: MarkdownEditorStyler.spellcheckExclusions(in: document),
                          savedRawSelection: savedRawSelection, savedScrollOrigin: savedScrollOrigin, fullPass: false)
            return true
        }
        
        /// A table cell edit changes only that table's source. Splice it into the published text and
        /// shift the block bookkeeping after it, so the next keystroke stays incremental instead of
        /// rebuilding every table and image. Falls back to a full rebuild when anything doesn't line up.
        func tableCellEdited(_ attachment: TableTextAttachment, data: MarkdownTableData, in textView: NSTextView, storage: NSTextStorage) {
            let oldSource = attachment.rawMarkdown
            let map = offsetMap(for: textView)
            var storageIndex: Int? = nil
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, range, stop in
                if (value as AnyObject?) === attachment { storageIndex = range.location; stop.pointee = true }
            }
            attachment.tableData = data
            let newSource = attachment.rawMarkdown
            cachedOffsetMap = nil

            var spliced: String? = nil
            if let index = storageIndex, let published = lastPublishedText {
                let ns = published as NSString
                let oldRange = NSRange(location: map.rawLocation(forStorage: index), length: (oldSource as NSString).length)
                if NSMaxRange(oldRange) <= ns.length, ns.substring(with: oldRange) == oldSource {
                    spliced = ns.replacingCharacters(in: oldRange, with: newSource)
                    if !shiftBlocks(replacing: oldSource, at: oldRange.location, with: newSource) { forceFullRestyle = true }
                }
            }
            if spliced == nil { forceFullRestyle = true }
            let raw = spliced ?? buildRawMarkdown(from: storage)
            lastPublishedText = raw
            parent.text = raw
        }

        /// Replaces one top-level block's recorded source and moves the blocks after it.
        private func shiftBlocks(replacing oldSource: String, at location: Int, with newSource: String) -> Bool {
            guard var blocks = lastBlocks,
                  let index = blocks.firstIndex(where: { $0.range.location == location && $0.source == oldSource }) else { return false }
            let delta = (newSource as NSString).length - (oldSource as NSString).length
            blocks[index] = (newSource, NSRange(location: location, length: (newSource as NSString).length), false)
            for i in (index + 1)..<blocks.count {
                blocks[i].range.location += delta
            }
            lastBlocks = blocks
            lastRawLength += delta
            if delta != 0 {
                richPreviewMemory = Dictionary(uniqueKeysWithValues: richPreviewMemory.map { ($0.key > location ? $0.key + delta : $0.key, $0.value) })
            }
            return true
        }

        /// Number of incremental passes (diagnostics and tests).
        private(set) var incrementalPassCount = 0
        
        // MARK: Rendered math and Mermaid
        
        /// Last good render per block (raw block location), carried between passes.
        private var richPreviewMemory: [Int: RichContentRenderer.Rendered] = [:]
        /// Renders the styled text is waiting on; their blocks are restyled when they land.
        private(set) var pendingRichPreviews: [(location: Int, request: RichContentRenderer.Request)] = []
        private var richPreviewsDark = false
        private var richPreviewRefreshScheduled = false
        private var observesRichRenders = false
        
        private func configureRichPreviews(_ styler: MarkdownEditorStyler, for textView: NSTextView) {
            guard RichContentRenderer.isAvailable else { return }
            if !observesRichRenders {
                observesRichRenders = true
                NotificationCenter.default.addObserver(self, selector: #selector(handleRichContentRendered(_:)), name: RichContentRenderer.didRender, object: nil)
            }
            styler.richPreviewDark = textView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            var width = textView.bounds.width - textView.textContainerInset.width * 2
            if let container = textView.textContainer {
                width = min(width, container.size.width) - container.lineFragmentPadding * 2
            }
            // Leave room for the code block's padding and border
            styler.richPreviewMaxWidth = max(120, min(900, width - 48))
            styler.richPreviewMemory = richPreviewMemory
            styler.richPreviewOwner = ObjectIdentifier(self)
        }
        
        private func collectRichPreviews(from styler: MarkdownEditorStyler, fullPass: Bool) {
            guard RichContentRenderer.isAvailable else { return }
            richPreviewMemory = styler.richPreviewMemory
            richPreviewsDark = styler.richPreviewDark
            if fullPass {
                pendingRichPreviews = styler.pendingRichPreviews
            } else {
                pendingRichPreviews += styler.pendingRichPreviews
            }
        }
        
        @objc private func handleRichContentRendered(_ notification: Notification) {
            guard !pendingRichPreviews.isEmpty, !richPreviewRefreshScheduled else { return }
            richPreviewRefreshScheduled = true
            DispatchQueue.main.async { [weak self] in self?.refreshRichPreviews() }
        }
        
        /// Restyles just the blocks whose renders have landed (marking them changed for the
        /// incremental pass), so the formula or diagram appears without a full restyle.
        func refreshRichPreviews() {
            richPreviewRefreshScheduled = false
            guard let textView = currentTextView, lastIsStyled == true, !isHighlighting else { return }
            let ready = pendingRichPreviews.filter { RichContentRenderer.cachedOutcome($0.request) != nil }
            guard !ready.isEmpty else { return }
            pendingRichPreviews.removeAll { pending in ready.contains { $0.request == pending.request } }
            // A diagram that only had its badge so far fades in (RichPreviewFade)
            let firstDiagrams = ready.filter { $0.request.kind == .mermaid && richPreviewMemory[$0.location] == nil }.map(\.location)
            if var blocks = lastBlocks {
                for item in ready {
                    if let index = blocks.firstIndex(where: { NSLocationInRange(item.location, $0.range) }) {
                        blocks[index].source = "\u{0}" + blocks[index].source
                    }
                }
                lastBlocks = blocks
            } else {
                forceFullRestyle = true
            }
            highlightMarkdown(in: textView)
            for location in firstDiagrams where richPreviewMemory[location] != nil {
                RichPreviewFade.fadeIn(attachmentAt: storageRange(forRaw: NSRange(location: location, length: 0), in: textView).location, in: textView)
            }
        }
        
        /// The display-maths or Mermaid block showing its source because the caret was in it (see
        /// `MarkdownEditorStyler.editingSelection`).
        private var revealedRichBlock: (range: NSRange, closed: Bool)?

        /// Restyles the display-maths or Mermaid block showing its source once the selection has left
        /// it, so it collapses into its rendering again.
        @objc private func collapseLeftRichBlock(_ textView: NSTextView) {
            guard let revealed = revealedRichBlock, !isHighlighting, lastIsStyled == true else { return }
            let selection = rawRange(forStorage: textView.selectedRange(), in: textView)
            guard !MarkdownEditorStyler.selection(selection, isInsideRichBlock: revealed.range, closed: revealed.closed) else { return }
            revealedRichBlock = nil
            restyleBlock(atRaw: revealed.range.location, in: textView)
        }

        /// Opens the collapsed display-maths or Mermaid block at `location` (storage) for editing: its
        /// source shows, with the caret on its first line and the rendering below. Returns false when
        /// there is no such block there.
        @discardableResult
        func revealRichBlock(atStorage location: Int, in textView: NSTextView) -> Bool {
            guard textView.isEditable, !isHighlighting, lastIsStyled == true, let storage = textView.textStorage, location < storage.length,
                  let attachment = storage.attribute(.attachment, at: location, effectiveRange: nil) as? ImageTextAttachment,
                  let offset = MarkdownEditorStyler.editingCaretOffset(inRichBlock: attachment.rawMarkdown, alt: attachment.alt) else { return false }
            let start = rawRange(forStorage: NSRange(location: location, length: 0), in: textView).location
            pendingRawSelection = NSRange(location: start + offset, length: 0)
            restyleBlock(atRaw: start, in: textView)
            return true
        }

        /// Restyles the top-level block holding raw offset `location`, though its text hasn't changed.
        private func restyleBlock(atRaw location: Int, in textView: NSTextView) {
            if var blocks = lastBlocks, let index = blocks.firstIndex(where: { NSLocationInRange(location, $0.range) }) {
                blocks[index].source = "\u{0}" + blocks[index].source
                lastBlocks = blocks
            } else {
                forceFullRestyle = true
            }
            highlightMarkdown(in: textView)
        }

        /// Rendered previews are drawn for one appearance; switching re-renders them.
        func effectiveAppearanceChanged(in textView: NSTextView) {
            guard lastIsStyled == true, RichContentRenderer.isAvailable, !richPreviewMemory.isEmpty || !pendingRichPreviews.isEmpty else { return }
            let dark = textView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            guard dark != richPreviewsDark else { return }
            forceFullRestyle = true
            highlightMarkdown(in: textView)
        }
        
        func applyPlainStyle(in textView: NSTextView) {
            guard let textStorage = textView.textStorage, !isHighlighting else { return }
            isHighlighting = true
            
            let fullRange = NSRange(location: 0, length: textStorage.length)
            textStorage.beginEditing()
            
            let monospaceFont = parent.typography.sourceFont
            textStorage.setAttributes([
                .font: monospaceFont,
                .foregroundColor: NSColor.textColor
            ], range: fullRange)
            
            textStorage.endEditing()
            textView.typingAttributes = [.font: monospaceFont, .foregroundColor: NSColor.textColor]
            isHighlighting = false
            cachedOffsetMap = nil
            cachedStorageCodeBlocks = MarkdownParser.codeRanges(in: textView.string).blockRanges
            
            applyFocus(in: textView)
            if !writingPartner.suggestions.isEmpty {
                writingPartner.refreshSuggestions(in: textView, coordinator: self)
            }
            if let overlay = WritingPartnerOverlay.existing(in: textView), overlay.hasExternalCarets {
                overlay.render()
            }
            lastStyledText = textView.string
            lastIsStyled = false
            lastFlavor = parent.flavor
            lastTypography = parent.typography
            lastBaseURL = parent.baseURL ?? textView.window?.representedURL ?? (textView.window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL })
        }
        
        /// Source mode: re-finds code blocks (for spellcheck) once typing pauses.
        private func schedulePlainCodeBlockRefresh(in textView: NSTextView) {
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(refreshPlainCodeBlocks(_:)), object: textView)
            perform(#selector(refreshPlainCodeBlocks(_:)), with: textView, afterDelay: 0.3)
        }
        
        @objc private func refreshPlainCodeBlocks(_ textView: NSTextView) {
            guard !parent.isStyled else { return }
            cachedStorageCodeBlocks = MarkdownParser.codeRanges(in: textView.string).blockRanges
        }
        
        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
// MARK: - Find in the toolbar (#394)

extension SwashNSTextView: InlineFindTarget {
    var inlineFindString: NSString { string as NSString }
    var inlineFindSelection: NSRange { selectedRange() }
    var inlineFindHasFocus: Bool { window?.firstResponder === self }

    /// Temporary background colours (the layout manager's, so the storage and undo don't see them)
    /// in the find highlight colour, the current match fully, and the find indicator on it.
    func showInlineFindMatches(_ matches: [NSRange], current: Int?, reveal: Bool) {
        guard let layoutManager else { return }
        let length = (string as NSString).length
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
        let color = NSColor.findHighlightColor
        for (index, range) in matches.enumerated() where NSMaxRange(range) <= length {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: index == current ? color : color.withAlphaComponent(0.35),
                                                forCharacterRange: range)
        }
        if reveal, let current, current < matches.count, NSMaxRange(matches[current]) <= length {
            scrollRangeToVisible(matches[current])
            showFindIndicator(for: matches[current])
        }
    }

    func finishInlineFind(selecting range: NSRange?, focus: Bool) {
        let length = (string as NSString).length
        layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
        if let range, NSMaxRange(range) <= length {
            setSelectedRange(range)
            scrollRangeToVisible(range)
        }
        if focus { window?.makeFirstResponder(self) }
    }
}

#endif
