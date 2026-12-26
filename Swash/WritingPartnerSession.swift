//
//  WritingPartnerSession.swift
//  Swash
//
//  Connects the writing partner's Punctuate voice (WritingPartner.swift, #61) to an editor: the Mac's
//  NSTextView or the iOS editors, through `WritingPartnerHost` (WritingPartnerHost.swift, #109).
//  When the person types a space, punctuation or a blank line, the session asks the voice for
//  fixes to what they just finished. The partner's cursor plays each fix out through the editor
//  package's `AgentTextDirector` (#878): it selects the word, types the new one, and the edit lands
//  as its own undo step ("Undo Punctuation"). Undoing a step straight away counts against the rules
//  it applied; typing on keeps it.
//

import Foundation
import CoreGraphics
import NaturalLanguage
import Observation
import PixerateCore
import PixerateMarkdown

/// Tracks the most recently active document's flavour and language so Settings › Writing can show
/// which voice is playing and any language reason even when the Settings window is key (#105, #111).
@MainActor
@Observable
final class WritingPartnerActiveVoice {
    static let shared = WritingPartnerActiveVoice()

    var documentFlavor: MarkdownFlavor?
    var documentLanguage: NLLanguage = .english

    func currentFlavor(default defaultFlavor: MarkdownFlavor) -> MarkdownFlavor {
        documentFlavor ?? defaultFlavor
    }

    func updateLanguage(for text: String) {
        documentLanguage = GrammarLanguageSupport.detectLanguage(in: text)
    }

    func unsupportedLanguageReason(for provider: WritingPartnerProvider) -> String? {
        GrammarLanguageSupport.unsupportedReason(for: documentLanguage, provider: provider)
    }
}

/// The editor as the partner's director sees it: the raw Markdown, with the word the partner is
/// typing shown in place of the word it replaces. The frames of typing are never written into the
/// editor (that would leave the person's own typing with undo ranges that no longer fit, and
/// publish half-typed words): `ghost` holds them and the host's canvas draws them. Only the
/// commit edits the text, as one undoable `applyPartnerEdit`.
@MainActor
final class WritingPartnerTarget: AgentTextTarget {
    weak var host: (any WritingPartnerHost)?
    /// What the partner is typing: `range` of the raw text shows as `text`.
    private(set) var ghost: (range: NSRange, text: String)?
    /// Called when `ghost` changes, to redraw it.
    var onGhostChange: (() -> Void)?
    /// Called after a commit: the raw range replaced, its new text, and where the person's caret was.
    var onCommit: ((NSRange, String, Int) -> Void)?
    /// Called after a commit with the raw range of the new text, for the canvas to keep drawing
    /// what was typed while the editor applies and draws the edit.
    var onCanvasCommit: ((NSRange) -> Void)?
    /// Optional caret offset override for the next commit when the selection hasn't moved.
    var pendingCaretOverride: (before: Int, after: Int)?
    /// Set when a commit couldn't be made (the person is composing with an input method).
    private(set) var commitSkipped = false

    init(host: any WritingPartnerHost) {
        self.host = host
    }

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {}

    /// The raw Markdown as it is in the editor.
    var realText: String {
        host?.partnerRawText ?? ""
    }

    var agentText: String {
        let real = realText as NSString
        guard let ghost, NSMaxRange(ghost.range) <= real.length else { return real as String }
        return real.replacingCharacters(in: ghost.range, with: ghost.text)
    }

    var agentReadOnlyReason: String? {
        guard let host else { return "The editor was closed." }
        return host.partnerCanEdit ? nil : "The document can't be edited."
    }

    func previewAgentTyping(in range: NSRange, with text: String) {
        let real = realRange(forAgent: range)
        let current = realText as NSString
        guard NSMaxRange(real) <= current.length else { clearGhost(); return }
        ghost = current.substring(with: real) == text ? nil : (real, text)
        onGhostChange?()
    }

    func commitAgentEdit(in range: NSRange, with text: String, actionName: String) {
        let real = realRange(forAgent: range)
        let caretOverride = pendingCaretOverride
        clearGhost()
        commitSkipped = false
        guard let host, !host.partnerHasMarkedText else { commitSkipped = true; return }
        let current = realText as NSString
        guard NSMaxRange(real) <= current.length else { commitSkipped = true; return }
        let selection = host.partnerRawSelection
        let length = (text as NSString).length
        let caret: Int
        if let override = caretOverride, selection.length == 0, selection.location == override.before {
            let postLength = current.length - real.length + length
            caret = min(max(0, override.after), postLength)
        } else if selection.location >= NSMaxRange(real) {
            caret = selection.location + length - real.length
        } else if NSMaxRange(selection) > real.location {
            caret = real.location + length
        } else {
            caret = selection.location
        }
        pendingCaretOverride = nil
        host.applyPartnerEdit(newRawText: current.replacingCharacters(in: real, with: text),
                              rawSelection: NSRange(location: caret, length: 0), actionName: actionName)
        onCanvasCommit?(NSRange(location: real.location, length: length))
        onCommit?(real, text, selection.location)
    }

    func clearGhost() {
        pendingCaretOverride = nil
        guard ghost != nil else { return }
        ghost = nil
        onGhostChange?()
    }

    /// A raw offset for an offset in `agentText`. One inside the word being typed goes to its start.
    func realPosition(forAgent position: Int) -> Int {
        guard let ghost else { return position }
        let typedEnd = ghost.range.location + (ghost.text as NSString).length
        if position <= ghost.range.location { return position }
        if position >= typedEnd { return position - typedEnd + NSMaxRange(ghost.range) }
        return ghost.range.location
    }

    func realRange(forAgent range: NSRange) -> NSRange {
        let start = realPosition(forAgent: range.location)
        return NSRange(location: start, length: max(0, realPosition(forAgent: NSMaxRange(range)) - start))
    }

    /// The person is about to replace `range` (raw) with `replacement`: moves the word being typed
    /// with it and returns the same change in `agentText`'s offsets. A change to the word itself
    /// takes the ghost away (the director then stops: the text changed where it was typing).
    func personWillEdit(_ range: NSRange, replacement: String) -> NSRange {
        guard let ghost else { return range }
        let typed = (ghost.text as NSString).length
        let shift = typed - ghost.range.length
        if NSMaxRange(range) <= ghost.range.location {
            self.ghost?.range.location += (replacement as NSString).length - range.length
            return range
        }
        if range.location >= NSMaxRange(ghost.range) {
            return NSRange(location: range.location + shift, length: range.length)
        }
        let start = min(range.location, ghost.range.location)
        let end = NSMaxRange(range) > NSMaxRange(ghost.range) ? NSMaxRange(range) + shift : ghost.range.location + typed
        clearGhost()
        return NSRange(location: start, length: end - start)
    }
}

/// Not isolated itself (the swiftc runners compile the editor in Swift 5 mode, where the Mac's
/// coordinator isn't on the main actor); everything that touches the director runs on the main actor.
final class WritingPartnerSession {
    /// Who the partner is, for its cursor.
    static let agent = AgentCaretInfo(id: "writing-partner", name: "Writing partner", color: "#C800DE")
    /// How long the partner's cursor takes to select a word before typing over it.
    static let selectMs: Double = 180

    /// Word boundaries the person typed (raw-Markdown offsets) that haven't been looked at yet. More
    /// than one when they type faster than the run loop turns, or while the partner is busy.
    /// `enterEndedLine` records whether an Enter was at the end of its line when it was pressed:
    /// by the time it's looked at, the person may have typed the next line.
    private var pendingBoundaries: [(location: Int, enterEndedLine: Bool?)] = []
    private var isScheduled = false
    /// What the person changed (raw offsets) that the Formatting voice (#113) hasn't tidied yet:
    /// it tidies a block once the caret has left it, and never touches text nobody edited.
    private(set) var formattingDirty: [NSRange] = []
    /// Ranges edited by the person that may contain short sentences awaiting pause punctuation (#263).
    private(set) var shortSentenceDirty: [NSRange] = []
    /// Set around paste calls so `willType` records pasted ranges for immediate continuation cleanup.
    var isPasting = false
    private var pendingPasteRanges: [NSRange] = []
    private var isTidyScheduled = false
    /// The partner's undo steps since the person last typed, oldest first: typing keeps them all,
    /// undo takes back the newest.
    private var applied: [Step] = []
    /// The editor the partner last worked in.
    private weak var currentHost: (any WritingPartnerHost)?
    /// Read by the nonisolated deinit (GOTCHAS #103); set and cleared on the main thread only.
    nonisolated(unsafe) private var undoObserver: NSObjectProtocol?
    nonisolated(unsafe) private var redoObserver: NSObjectProtocol?
    private weak var observedUndoManager: UndoManager?
    /// Undos and redos of the partner's steps: the pause reminder waits for several in a short
    /// time, not the first (#112). Tests set a lower threshold.
    var undoChurn = PartnerUndoChurn()
    private let defaults: UserDefaults

    /// The director playing fixes in `target`, made for the text view it's in.
    private var director: AgentTextDirector?
    private var target: WritingPartnerTarget?
    /// The fix being played, and the task playing it.
    private var fixInFlight: Fix?
    private var player: Task<Void, Never>?

    /// A fix offered as an underline (#103; since #229 only a mark being settled), waiting for the person to accept or dismiss it.
    struct Suggestion: Equatable {
        var edit: PartnerEdit
        /// Raw-Markdown offset just after the boundary that offered this fix.
        var triggerEnd: Int
        /// The mark this shows a candidate for (#128): settled, not dismissed, and never by typing past.
        var markID: Int? = nil
        /// Optional highlight range when the underline sits on a different span than `edit.range`
        /// (e.g., an unclosed opening quote/bracket while `edit.range` is at sentence end).
        var highlightRange: NSRange? = nil
    }

    /// How far (UTF-16 units) the person can type past a suggestion before ignoring it counts as dismissing it.
    static let suggestionReach = 40

    /// Active suggestions, in document order.
    private(set) var suggestions: [Suggestion] = [] {
        didSet { if suggestions.isEmpty != oldValue.isEmpty { onMenuStateChange?() } }
    }
    /// Called when what the Edit menu's writing partner items can act on may have changed (#318):
    /// suggestions appear or go, or the active mark changes.
    var onMenuStateChange: (() -> Void)?
    /// Most recent VoiceOver announcement for a suggestion.
    private(set) var lastAnnouncement: String?
    /// Whether the first-run introduction note is currently visible (#112).
    private(set) var hasActiveIntroduction = false
    /// Whether the quiet reminder on the first undone fix is currently visible (#112).
    private(set) var hasActiveUndoReminder = false
    /// Whether the writing partner is paused for this document (#112).
    private(set) var isPaused = false
    /// Called when `isPaused` changes so the document window can update its status bar and menu item.
    var onPauseChange: ((Bool) -> Void)?

    // MARK: - Marks (#128)
    /// What the partner isn't sure about, in document order. Never written into the Markdown.
    private(set) var marks: [PartnerUncertainMark] = []
    private var nextMarkID = 1
    /// Words and phrases the person kept as written: not marked again in this document.
    private var keptMarks: Set<String> = []
    /// The mark whose candidate is shown in place (review, or the caret in it), and which candidate.
    private(set) var activeMarkID: Int? {
        didSet { if activeMarkID != oldValue { onMenuStateChange?() } }
    }
    private var activeCandidate = 0
    /// Whether the person is stepping through the marks.
    private(set) var isReviewing = false
    /// Called with the number of marks, for the status bar.
    var onMarksChange: ((Int) -> Void)?

    // MARK: - Edit Layers (#229)

    /// The partner's edits this session, on their Copyedit and Ghostwrite layers. Never saved.
    private(set) var layers = EditLayerStack()
    /// Called when the layers may have changed, for the edit layers list.
    var onLayersChange: (() -> Void)?
    /// Called when the user selects a Pro-gated mode (e.g. Ghostwrite) from the first-run
    /// introduction without an active Swash Pro subscription (#268, #269).
    var onRequestProPaywall: (() -> Void)?

    // MARK: - Bandleader & Pause Tier (#101, #120)
    private var testingBandleader: (any WritingBandleader)?
    /// Whether a test bandleader comes with Swash Pro (`setBandleaderForTesting(_:hasPro:)`).
    private var testingBandleaderHasPro = true
    private var activeBandleader: (any WritingBandleader)?
    private var activeOnDeviceBandleader: (any WritingBandleader)?
    private var pauseDetector: WritingPauseDetector = WritingPauseDetector()
    private let sessionMemory: BandleaderSessionMemory = BandleaderSessionMemory()
    private var paragraphVoiceSettings: ParagraphVoiceSettings?
    private var pauseTask: Task<Void, Never>?
    private var isWaitingForPauseDelay = false
    private var localPauseTask: Task<Void, Never>?
    private var leadTask: Task<Void, Never>?
    var properCapitalsNameTaggerForTesting: ProperCapitals.NameTagger?
    private var pendingFeedbackCount = 0
    private(set) var activeSuggestion: (suggestion: JazzTextSuggestion, paragraph: String, paragraphRange: NSRange)?
    private var lastKnownParagraphRange: NSRange?
    /// The word the caret was in or touching at the last selection change, to check once it leaves.
    private var caretWord: NSRange?
    /// The text changed since the last selection change: the caret moved by typing, not on its own.
    private var textChangedSinceSelection = false
    private var lastKnownParagraphText: String?

    private var hasPauseProvider: Bool {
        testingBandleader != nil
            || MainActor.assumeIsolated { WritingBandleaderFactory.overrideBandleader != nil }
            || WritingPartnerDefaults.provider(defaults) != .none
    }

    private var effectiveMode: WritingPartnerMode {
        let hasPro = (testingBandleader != nil && testingBandleaderHasPro)
            || MainActor.assumeIsolated { WritingBandleaderFactory.overrideBandleader != nil }
            || WritingBandleaderFactory.isPixerateAvailable()
        let stored = MainActor.assumeIsolated { document?()?.storedPartnerMode } ?? WritingPartnerDefaults.storedMode(defaults)
        return stored.effective(isSubscribed: hasPro, canCopyedit: WritingBandleaderFactory.isCopyeditAvailable())
    }

    /// The open document this session's editor shows, whose own mode it follows (GOTCHAS #208).
    /// Set by the editor's coordinator; nil (tests, previews) follows the app-wide default.
    var document: (@MainActor () -> DocumentActivityModel?)?

    private struct Step {
        var voice: WritingPartnerVoice
        var rules: [PunctuationRule]
        var spellingWords: [String]
        /// Where the person's caret was (raw) before it, to put it back if it's undone.
        var caretBefore: Int
        var rangeAfter: NSRange? = nil
        var original: String = ""
        var replacement: String = ""
        var bandleaderSuggestionId: String? = nil
        var bandleaderSuggestionKind: JazzTextSuggestionKind? = nil
        var bandleaderCheckId: String? = nil
    }

    /// A fix the partner's cursor is playing, one word at a time.
    private struct Fix {
        /// The edits still to play, in raw offsets as the text is now, left to right.
        var remaining: [PartnerEdit]
        /// The boundaries it was worked out for, to work it out again if the text changed under it.
        var boundaries: [(location: Int, enterEndedLine: Bool?)]
        var isRetry: Bool
        /// Stopped by undo, redo or the partner being turned off: don't work it out again.
        var isCancelled = false
    }

    var partner: any WritingPartner
    private nonisolated(unsafe) var defaultsObserver: NSObjectProtocol?
    private nonisolated(unsafe) var availabilityObserver: NSObjectProtocol?
    private nonisolated(unsafe) var documentModeObserver: NSObjectProtocol?
    private var lastEffectiveMode: WritingPartnerMode
    private var lastGhostwriteStyle: JazzGhostwriteStyle
    /// Where a mark was just accepted: its paragraph is reviewed again once the fix has played.
    private var reviewAfterFix: Int?

    init(partner: any WritingPartner = PunctuateVoice(), defaults: UserDefaults = .standard) {
        self.partner = partner
        self.defaults = defaults
        self.lastEffectiveMode = WritingPartnerDefaults.effectiveMode(defaults)
        self.lastGhostwriteStyle = WritingPartnerDefaults.ghostwriteStyle(defaults)
        self.defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.handleDefaultsDidChange() }
            } else {
                DispatchQueue.main.async { [weak self] in self?.handleDefaultsDidChange() }
            }
        }
        // Apple Intelligence turned on or off in Settings switches Copyedit with it
        self.availabilityObserver = NotificationCenter.default.addObserver(
            forName: WritingBandleaderFactory.availabilityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDefaultsDidChange() }
        }
        // A mode chosen in a document: its own sessions catch up, other documents' see no change
        self.documentModeObserver = NotificationCenter.default.addObserver(
            forName: WritingPartnerDocumentModes.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDefaultsDidChange() }
        }
    }

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {
        if let undoObserver { NotificationCenter.default.removeObserver(undoObserver) }
        if let redoObserver { NotificationCenter.default.removeObserver(redoObserver) }
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        if let availabilityObserver { NotificationCenter.default.removeObserver(availabilityObserver) }
        if let documentModeObserver { NotificationCenter.default.removeObserver(documentModeObserver) }
    }

    private func handleDefaultsDidChange() {
        let style = WritingPartnerDefaults.ghostwriteStyle(defaults)
        if style != lastGhostwriteStyle {
            lastGhostwriteStyle = style
            pauseDetector.resetRevisions()
        }
        let effective = effectiveMode
        guard effective != lastEffectiveMode else {
            // Suggestions switched on or off in Settings: the system's underlines follow (#315)
            currentHost?.setSystemTextAssistsSuppressed(effective != .off && !isPaused && !hasActiveIntroduction)
            return
        }
        modeDidChange(in: currentHost)
    }

    /// Synchronises this session when the app-wide mode changes in another window, menu, or toolbar:
    /// switching to `.off` cancels any waiting pause/bandleader request immediately and restores
    /// system text assists; switching to an active mode updates text assists.
    func modeDidChange(in host: (any WritingPartnerHost)? = nil) {
        let targetHost = host ?? currentHost
        let effective = effectiveMode
        let wasOff = lastEffectiveMode == .off
        if effective != lastEffectiveMode {
            pauseDetector.resetRevisions()
        }
        lastEffectiveMode = effective
        if effective == .off {
            pendingBoundaries = []
            pendingPasteRanges = []
            formattingDirty = []
            cancelFix()
            resetBandleaderSession()
            if let targetHost {
                clearSuggestions(in: targetHost)
                if hasActiveSuggestion {
                    activeSuggestion = nil
                    targetHost.partnerCanvas?.hideSuggestionPrompt()
                }
                hideIntroduction(in: targetHost)
                dismissUndoReminder(in: targetHost)
                targetHost.setSystemTextAssistsSuppressed(false)
            } else {
                activeSuggestion = nil
                hasActiveIntroduction = false
                hasActiveUndoReminder = false
            }
        } else {
            let isOn = !isPaused && !hasActiveIntroduction
            targetHost?.setSystemTextAssistsSuppressed(isOn)
            // What was typed while it was off is offered, not changed
            if wasOff, isOn, let targetHost { reviewDocument(in: targetHost) }
        }
    }

    /// True while the partner has nothing to do (for tests).
    var isIdle: Bool {
        fixInFlight == nil
            && pendingBoundaries.isEmpty
            && pendingPasteRanges.isEmpty
            && !isScheduled
            && !isTidyScheduled
            && (pauseTask == nil || isWaitingForPauseDelay)
            && leadTask == nil
            && pendingFeedbackCount == 0
    }

    /// Whether an inline structural suggestion prompt is currently active.
    var hasActiveSuggestion: Bool { activeSuggestion != nil }

    /// The active suggestion item, if any.
    var activeSuggestionItem: JazzTextSuggestion? { activeSuggestion?.suggestion }

    // MARK: - First-Run Introduction, Undo Reminder & Per-Document Pause (#112)

    /// Chooses a level (Copyedit or Ghostwrite) from the first-run introduction and hides it.
    /// Ghostwrite requires Swash Pro (#268); without Pro it is never written to `defaults` and
    /// opens the paywall instead.
    func chooseIntroductionMode(_ chosenMode: WritingPartnerMode, in host: (any WritingPartnerHost)? = nil) {
        if chosenMode == .ghostwrite, !WritingBandleaderFactory.isPixerateAvailable() {
            requestGhostwriteFromIntroduction(in: host)
            return
        }
        WritingPartnerDefaults.setIntroShown(true, defaults)
        // First-run setup: the choice is the default for every document (GOTCHAS #208), and this
        // document's too if it had one of its own
        defaults.set(chosenMode.rawValue, forKey: WritingPartnerDefaults.mode)
        MainActor.assumeIsolated {
            if let document = document?(), document.chosenPartnerMode != nil { document.choosePartnerMode(chosenMode) }
        }
        hideIntroduction(in: host)
        if chosenMode != .off {
            prewarmBandleaderIfNeeded(in: host)
        }
    }

    /// Presents the Swash Pro paywall from the first-run introduction when Ghostwrite is chosen
    /// without Pro, and enables Ghostwrite if Pro is unlocked (#268).
    func requestGhostwriteFromIntroduction(in host: (any WritingPartnerHost)? = nil) {
        hideIntroduction(in: host)
        guard let presentPaywall = WritingBandleaderFactory.presentPaywall else { return }
        presentPaywall { [weak self, weak host] in
            guard let self, WritingBandleaderFactory.isPixerateAvailable() else { return }
            self.chooseIntroductionMode(.ghostwrite, in: host)
        }
    }

    /// Dismisses the first-run introduction ("Not now" / Escape), turning the partner off in this
    /// document only (GOTCHAS #208); without a document (tests), off becomes the default.
    @discardableResult
    func dismissIntroduction(in host: (any WritingPartnerHost)? = nil) -> Bool {
        guard hasActiveIntroduction else { return false }
        WritingPartnerDefaults.setIntroShown(true, defaults)
        let document = MainActor.assumeIsolated { self.document?() }
        if let document {
            MainActor.assumeIsolated { document.choosePartnerMode(.off) }
        } else {
            defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        }
        pendingBoundaries = []
        pendingPasteRanges = []
        cancelFix()
        clearSuggestions(in: host)
        hideIntroduction(in: host)
        (host ?? currentHost)?.setSystemTextAssistsSuppressed(false)
        return true
    }

    private func hideIntroduction(in host: (any WritingPartnerHost)? = nil) {
        guard hasActiveIntroduction else { return }
        hasActiveIntroduction = false
        (host ?? currentHost)?.partnerCanvas?.hideIntroduction()
    }

    /// Dismisses the quiet reminder shown after the first undone fix.
    @discardableResult
    func dismissUndoReminder(in host: (any WritingPartnerHost)? = nil) -> Bool {
        guard hasActiveUndoReminder else { return false }
        hasActiveUndoReminder = false
        (host ?? currentHost)?.partnerCanvas?.hideUndoReminder()
        return true
    }

    /// Pauses or resumes the writing partner for this document only, without changing `UserDefaults`.
    func setPaused(_ paused: Bool, in host: (any WritingPartnerHost)? = nil) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused {
            pendingBoundaries = []
            pendingPasteRanges = []
            cancelFix()
            resetBandleaderSession()
            clearSuggestions(in: host)
            if hasActiveSuggestion {
                activeSuggestion = nil
                (host ?? currentHost)?.partnerCanvas?.hideSuggestionPrompt()
            }
            hideIntroduction(in: host)
            dismissUndoReminder(in: host)
            (host ?? currentHost)?.setSystemTextAssistsSuppressed(false)
        } else {
            prewarmBandleaderIfNeeded(in: host)
        }
        onPauseChange?(paused)
    }

    /// Toggles the per-document pause state and returns the new `isPaused` value.
    @discardableResult
    func togglePaused(in host: (any WritingPartnerHost)? = nil) -> Bool {
        setPaused(!isPaused, in: host)
        return isPaused
    }

    /// Accepts the active structural suggestion, applying it as one undo step through the partner's cursor.
    func acceptActiveSuggestion(layer: PartnerEditLayer = .copyedit) {
        guard let active = activeSuggestion, let host = currentHost else { return }
        let (suggestion, _, paragraphRange) = active
        activeSuggestion = nil
        host.partnerCanvas?.hideSuggestionPrompt()

        let rawStart = paragraphRange.location + suggestion.range.start
        let rawEnd = paragraphRange.location + suggestion.range.end
        let rawLength = max(0, rawEnd - rawStart)
        let rawRange = NSRange(location: rawStart, length: rawLength)
        let rawText = host.partnerRawText as NSString
        guard NSMaxRange(rawRange) <= rawText.length else { return }
        let original = rawText.substring(with: rawRange)

        let edit = PartnerEdit(
            range: rawRange,
            original: original,
            replacement: suggestion.replacement,
            rules: [],
            spellingWords: [],
            actionName: WritingPartnerDefaults.suggestionActionName,
            bandleaderSuggestionId: suggestion.effectiveId,
            bandleaderSuggestionKind: suggestion.kind,
            bandleaderCheckId: suggestion.checkId,
            playsInstantly: original.contains("\n") || suggestion.replacement.contains("\n") || suggestion.replacement.isEmpty,
            layer: layer
        )
        play(Fix(remaining: [edit], boundaries: [], isRetry: false), in: host)
    }

    /// Dismisses the active structural suggestion and teaches the bandleader for the session.
    func dismissActiveSuggestion() {
        guard let active = activeSuggestion else { return }
        let (suggestion, paragraph, _) = active
        activeSuggestion = nil
        sessionMemory.dismiss(suggestion: suggestion, in: paragraph)
        let ns = paragraph as NSString
        let range = suggestion.range.nsRange
        let original = (range.location >= 0 && NSMaxRange(range) <= ns.length) ? ns.substring(with: range) : nil
        reportBandleaderFeedback(JazzTextFeedbackItem(
            suggestionId: suggestion.effectiveId,
            kind: suggestion.kind,
            outcome: .dismissed,
            original: original,
            replacement: suggestion.replacement,
            checkId: suggestion.checkId
        ))
        currentHost?.partnerCanvas?.hideSuggestionPrompt()
    }

    /// The person is about to type `string` over `raw` (raw-Markdown offsets). Call only for their own
    /// typing: not for Swash's edits, restyling, SwiftUI updates or Writing Tools.
    func willType(_ string: String?, inRaw raw: NSRange, host: any WritingPartnerHost) {
        currentHost = host
        textChangedSinceSelection = true
        // The person's typing (and undo) moves the partner's layers; what it rewrites becomes theirs (#229)
        if !layers.isEmpty {
            layers.move(through: raw, replacement: string ?? "")
            onLayersChange?()
        }
        if !marks.isEmpty {
            let isUndo = host.partnerUndoManager.map { $0.isUndoing || $0.isRedoing } ?? false
            moveMarks(through: raw, replacement: string ?? "", byPerson: !isUndo, in: host)
        }
        if hasActiveUndoReminder {
            dismissUndoReminder(in: host)
        }
        if hasActiveSuggestion {
            host.partnerCanvas?.hideSuggestionPrompt()
            activeSuggestion = nil
        }
        if let undoManager = host.partnerUndoManager, undoManager.isUndoing || undoManager.isRedoing {
            pendingBoundaries = []
            formattingDirty = []
            shortSentenceDirty = []
            pendingPasteRanges = []
            cancelFix()
            clearSuggestions(in: host)
            return
        }
        // First run (#112): the first time a document is edited, introduce the partner in place and
        // play a sample fix before touching the person's words. It counts as shown only once they
        // answer it (Automatically, Suggest or Not now): until then the partner does nothing, so
        // closing the window without answering never leaves it on unchosen. Someone whose partner is
        // Off (an explicit choice, or an upgrade that kept it off) isn't asked again.
        if hasActiveIntroduction {
            return
        }
        // Reading: the partner does nothing visible (READING_AND_WRITING.md, principle 6). Edits
        // reach here only from the person, after a trigger has moved the document into writing, so
        // this is a backstop: nothing while reading counts as the first edit for the introduction.
        guard host.partnerIsWriting else { return }
        if !isPaused, !WritingPartnerDefaults.introShown(defaults), effectiveMode != .off {
            hasActiveIntroduction = true
            let privacy = WritingPartnerCopy.privacy(signedIn: WritingPartnerDefaults.provider(defaults) == .pixerate)
            let announcement = "\(WritingPartnerCopy.introduction). \(privacy)"
            lastAnnouncement = announcement
            let targetRect = host.partnerCaretRect(atRaw: raw.location) ?? CGRect(x: 0, y: 0, width: 2, height: 20)
            host.partnerCanvas?.showIntroduction(
                at: targetRect,
                onChooseMode: { [weak self, weak host] chosenMode in
                    self?.chooseIntroductionMode(chosenMode, in: host)
                },
                onRequirePro: { [weak self, weak host] in
                    self?.requestGhostwriteFromIntroduction(in: host)
                },
                onDismiss: { [weak self, weak host] in
                    self?.dismissIntroduction(in: host)
                }
            )
            host.partnerAnnounce(announcement)
            return
        }
        let replacement = string ?? ""
        if fixInFlight != nil { MainActor.assumeIsolated { personWillEdit(raw, replacement: replacement) } }
        if !suggestions.isEmpty {
            let delta = (replacement as NSString).length - raw.length
            suggestions = suggestions.compactMap { suggestion in
                var suggestion = suggestion
                if NSMaxRange(raw) <= suggestion.edit.range.location {
                    suggestion.edit.range.location += delta
                    suggestion.triggerEnd += delta
                    return suggestion
                }
                if suggestion.markID != nil {
                    // A mark's candidate stays shown only while the caret is in the mark or a review
                    // is on; typing elsewhere hides it and leaves the mark (#128)
                    return nil
                }
                if raw.location >= NSMaxRange(suggestion.edit.range) {
                    // Typing on after a suggestion keeps it on offer. Finishing the line, or typing
                    // well past it, without accepting it dismisses it and counts against its rules
                    // A tidy offered for a block the person has left waits for them: typing elsewhere is
                    // what they're meant to be doing (#113)
                    if suggestion.edit.rules.allSatisfy(\.isFormatting) { return suggestion }
                    if replacement.contains("\n") || raw.location - suggestion.triggerEnd > Self.suggestionReach {
                        penalize(suggestion.edit, in: host)
                        return nil
                    }
                    return suggestion
                }
                // Editing the suggested word itself removes the suggestion without penalty
                // and reports an "edited" outcome when it came from the bandleader (#120).
                if let suggestionId = suggestion.edit.bandleaderSuggestionId,
                   let kind = suggestion.edit.bandleaderSuggestionKind {
                    reportBandleaderFeedback(JazzTextFeedbackItem(
                        suggestionId: suggestionId,
                        kind: kind,
                        outcome: .edited,
                        original: suggestion.edit.original,
                        replacement: suggestion.edit.replacement,
                        finalText: replacement,
                        checkId: suggestion.edit.bandleaderCheckId
                    ))
                }
                return nil
            }
            if activeMarkID != nil, !suggestions.contains(where: { $0.markID != nil }) {
                activeMarkID = nil
                isReviewing = false
            }
            refreshSuggestions(in: host)
        }
        if !applied.isEmpty {
            // Typing on after a fix keeps it in the voice that made it; editing over an applied
            // bandleader replacement reports an "edited" outcome (#120).
            for step in applied {
                if let stepRange = step.rangeAfter,
                   let suggestionId = step.bandleaderSuggestionId,
                   let kind = step.bandleaderSuggestionKind,
                   (NSIntersectionRange(raw, stepRange).length > 0 || (raw.length == 0 && raw.location > stepRange.location && raw.location < NSMaxRange(stepRange))) {
                    reportBandleaderFeedback(JazzTextFeedbackItem(
                        suggestionId: suggestionId,
                        kind: kind,
                        outcome: .edited,
                        original: step.original,
                        replacement: step.replacement,
                        finalText: replacement,
                        checkId: step.bandleaderCheckId
                    ))
                    continue
                }
                var stats = WritingPartnerStats.load(defaults, voice: step.voice)
                for rule in step.rules where rule != .spelling { stats.kept(rule) }
                stats.save(defaults, voice: step.voice)
            }
            applied = []
        }
        let mode = effectiveMode
        let isOn = mode != .off && !isPaused && !hasActiveIntroduction
        if !isOn {
            cancelFix()
            clearSuggestions(in: host)
        } else if !suggestions.isEmpty {
            // Keep lower-confidence bandleader suggestions that were offered as underlined
            // suggestions (#120) until accepted, edited, or dismissed.
            suggestions.removeAll { $0.edit.bandleaderSuggestionId == nil && $0.markID == nil }
            refreshSuggestions(in: host)
        }
        // The system's inline predictions and autocorrect also write at the caret, and the two
        // together lose or corrupt fixes: while the partner is on it does the autocorrecting itself
        host.setSystemTextAssistsSuppressed(isOn)

        if isOn {
            let replacementLength = (replacement as NSString).length
            // What's typed is dirty in its own right, so a range it follows doesn't grow over it: typed
            // on from one block into the next (`dont \n\n- `), the block left behind would wait with the
            // caret's. Each keystroke usually gets its tidy first, but not while a fix plays word by word.
            formattingDirty = Self.move(ranges: formattingDirty, through: raw, replacement: replacement, growsAtEnd: false)
            formattingDirty.append(NSRange(location: raw.location, length: replacementLength))
            shortSentenceDirty = Self.move(ranges: shortSentenceDirty, through: raw, replacement: replacement)
            shortSentenceDirty.append(NSRange(location: raw.location, length: replacementLength))
            pendingPasteRanges = Self.movePasteRanges(pendingPasteRanges, through: raw, replacement: replacement)
            if isPasting, replacementLength > 0 {
                pendingPasteRanges.append(NSRange(location: raw.location, length: replacementLength))
            }
        } else {
            formattingDirty = []
            shortSentenceDirty = []
            pendingPasteRanges = []
        }

        let replacementNS = replacement as NSString
        let replacementLength = replacementNS.length
        let charCode: unichar = replacementLength > 0 ? replacementNS.character(at: replacementLength - 1) : 0
        var enterEndedLine: Bool?
        if charCode == 0x0A {
            let text = host.partnerRawText as NSString
            let afterRaw = NSMaxRange(raw)
            enterEndedLine = afterRaw >= text.length || text.character(at: afterRaw) == 0x0A
        }

        // Pause detection: record typing and back off while editing continues
        if isOn {
            if host.partnerFlavor != .slack { scheduleLocalPauseCheck(in: host) }
            let rawText = host.partnerRawText
            if let extracted = BandleaderContextExtractor.extract(from: rawText, caret: raw.location, flavor: host.partnerFlavor) {
                lastKnownParagraphRange = extracted.range
                lastKnownParagraphText = extracted.paragraph
                pauseDetector.noteTyping(
                    character: charCode,
                    paragraph: extracted.paragraph,
                    range: extracted.range,
                    caret: raw.location,
                    enterEndedSentence: enterEndedLine ?? false,
                    triggersOnAnyPause: mode == .ghostwrite
                )
                if hasPauseProvider || host.partnerFlavor != .slack || pauseDetector.isScheduled {
                    schedulePauseCheck(in: host)
                }
            } else {
                let paraRange = PartnerMarks.paragraph(at: raw.location, in: rawText as NSString)
                lastKnownParagraphRange = paraRange
                lastKnownParagraphText = (rawText as NSString).substring(with: paraRange)
            }
        }

        pendingBoundaries = Self.move(pendingBoundaries, through: raw, replacement: replacement)
        guard isOn, !isPasting, !host.partnerIsDictating,
              replacementLength > 0, replacementLength <= 48,
              host.partnerRawSelection.length == 0, !host.partnerHasMarkedText else {
            return
        }
        // Single-character boundary typing, or a short single-word replacement (QuickType /
        // autocorrection on space) that ends in a word boundary. Multi-word replacements (pastes,
        // snippets) contain internal whitespace and are skipped.
        guard PunctuateVoice.isWordBoundary(charCode) || charCode == 0x0A else { return }
        if replacementLength > 1 {
            for index in 0 ..< (replacementLength - 1) {
                let ch = replacementNS.character(at: index)
                if ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D || ch == 0xA0 {
                    return
                }
            }
        }
        pendingBoundaries.append((raw.location + replacementLength - 1, enterEndedLine))
    }

    /// The person's change landed. Fixes run on the next turn of the run loop, after the editor has
    /// published and styled the change, and one at a time: while the partner's cursor is playing a
    /// fix, new boundaries wait for it.
    func didChange(in host: any WritingPartnerHost) {
        // No sweeps, marks or prompts while the document is being read
        guard host.partnerIsWriting else { return }
        if !marks.isEmpty && marks.contains(where: { $0.edit.rules.contains(.properCapitals) }) {
            let rawText = host.partnerRawText
            let docNS = rawText as NSString
            let document = host.partnerDocument(for: rawText)
            let beforeCount = marks.count
            marks.removeAll { mark in
                mark.edit.rules.contains(.properCapitals)
                    && ProperCapitals.isRepeatedLowercase(word: mark.original, in: docNS, document: document)
            }
            if marks.count != beforeCount {
                refreshMarks(in: host)
            }
        }
        if effectiveMode != .off && !isPaused && !hasActiveIntroduction {
            let rawText = host.partnerRawText
            let rawSelection = host.partnerRawSelection
            if let current = BandleaderContextExtractor.extract(from: rawText, caret: rawSelection.location, flavor: host.partnerFlavor) {
                if let lastRange = lastKnownParagraphRange,
                   let lastText = lastKnownParagraphText,
                   lastRange.location != current.range.location,
                   NSIntersectionRange(lastRange, current.range).length == 0 {
                    if host.partnerFlavor != .slack { triggerImmediateLocalPause(at: lastRange.location, in: host) }
                    pauseDetector.noteLeftParagraph(oldParagraph: lastText, oldRange: lastRange)
                    triggerImmediatePause(in: host)
                } else {
                    pauseDetector.updatePendingParagraph(current.paragraph, range: current.range, caret: rawSelection.location)
                }
                lastKnownParagraphRange = current.range
                lastKnownParagraphText = current.paragraph
            } else {
                let paraRange = PartnerMarks.paragraph(at: rawSelection.location, in: rawText as NSString)
                if let lastRange = lastKnownParagraphRange,
                   let lastText = lastKnownParagraphText,
                   !lastText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   lastRange.location != paraRange.location,
                   NSIntersectionRange(lastRange, paraRange).length == 0 {
                    if host.partnerFlavor != .slack {
                        triggerImmediateLocalPause(at: lastRange.location, in: host)
                    }
                    pauseDetector.noteLeftParagraph(oldParagraph: lastText, oldRange: lastRange)
                    triggerImmediatePause(in: host)
                }
                lastKnownParagraphRange = paraRange
                lastKnownParagraphText = (rawText as NSString).substring(with: paraRange)
            }
        }
        guard !pendingBoundaries.isEmpty, !isScheduled, fixInFlight == nil else {
            scheduleTidy(in: host)
            return
        }
        isScheduled = true
        DispatchQueue.main.async { [weak self, weak host] in
            guard let self else { return }
            self.isScheduled = false
            guard let host else { self.pendingBoundaries = []; return }
            self.punctuate(in: host)
        }
    }

    private func punctuate(in host: any WritingPartnerHost, isRetry: Bool = false) {
        let boundaries = pendingBoundaries
        pendingBoundaries = []
        let mode = effectiveMode
        guard mode != .off, !isPaused, !hasActiveIntroduction, !host.partnerHasMarkedText,
              host.partnerCanEdit else { return }
        let raw = host.partnerRawText
        let selection = host.partnerRawSelection
        guard selection.length == 0 else { return }
        let flavor = host.partnerFlavor
        let voice = WritingPartnerVoice(flavor: flavor)
        let stats = WritingPartnerStats.load(defaults, voice: voice)
        let spellingOn = WritingPartnerDefaults.spelling(defaults)
        /// The rule's switch and what the partner has learned; the pause tier may hold rules back per paragraph below.
        let ruleIsOn: (PunctuationRule) -> Bool = { rule in
            if rule == .spelling { return spellingOn }
            return WritingPartnerDefaults.isRuleEnabled(rule, self.defaults) && stats.isActive(rule)
        }
        let spellingCorrection: (String, NSRange, String) -> String? = { [weak self, weak host] word, range, text in
            if self?.sessionMemory.isKnownWord(word) == true || self?.sessionMemory.isAutoFixDeclined(word) == true { return nil }
            return host?.partnerSpellingCorrection(forWordRange: range, in: text)
        }
        let overlay = host.partnerCanvas

        // Each boundary in order, on the text as the earlier ones left it
        var working = raw as NSString
        var caret = selection.location
        var shift = 0
        var marks: [PartnerMark] = []
        var checked: [NSRange] = []
        for pending in boundaries.sorted(by: { $0.location < $1.location }) {
            let boundary = pending.location + shift
            guard boundary >= 0, boundary < working.length, boundary < caret else { continue }
            let c = working.character(at: boundary)
            guard PunctuateVoice.isWordBoundary(c) || c == 0x0A else { continue }

            // Voice settings per paragraph: disable punctuation for genre (e.g. poem)
            if let settings = paragraphVoiceSettings,
               boundary >= settings.paragraphRange.location && boundary <= NSMaxRange(settings.paragraphRange),
               settings.isPunctuateDisabled {
                continue
            }

            let text = working as String
            let document = working == raw as NSString ? host.partnerDocument(for: text) : MarkdownDocument.parse(text, flavor: flavor)
            if shift == 0, let range = partner.checkedRange(text: text, boundary: boundary, document: document) {
                checked.append(range)
            }
            let isActive: (PunctuationRule) -> Bool = { [weak self] rule in
                if let settings = self?.paragraphVoiceSettings,
                   boundary >= settings.paragraphRange.location && boundary <= NSMaxRange(settings.paragraphRange),
                   settings.disabledRules.contains(rule) {
                    return false
                }
                return ruleIsOn(rule)
            }
            let edits = partner.edits(text: text, boundary: boundary, document: document, flavor: flavor,
                                      enterEndedLine: pending.enterEndedLine, isActive: isActive,
                                      spellingCorrection: spellingCorrection)
            for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
                let spellingWord = edit.rules.contains(.spelling) ? working.substring(with: edit.range) : nil
                working = working.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
                let length = (edit.replacement as NSString).length
                let delta = length - edit.range.length
                marks = marks.map { mark in
                    var mark = mark
                    if mark.range.location >= NSMaxRange(edit.range) { mark.range.location += delta }
                    return mark
                }
                marks.append(PartnerMark(range: NSRange(location: edit.range.location, length: length), rules: edit.rules,
                                         spellingWord: spellingWord))
                if edit.range.location < caret { caret += delta }
                if edit.range.location <= boundary { shift += delta }
            }
        }
        let edits = PunctuateVoice.partnerEdits(from: raw as NSString, to: working, marks: marks)
        // A finished word the voice couldn't correct for sure (`fasdfe`) is marked at once: the
        // system's red underline is hidden while Suggestions are on (#315), so this is the only sign
        markUnknownWords(before: boundaries.map(\.location), in: raw, excluding: edits.map(\.range), host: host)
        guard !edits.isEmpty else {
            // The sweep is for what it looked at and left alone. A word it is about to fix goes
            // straight to the selection: a sweep and then a selection over the same word reads as
            // the same thing drawn twice (#100).
            overlay?.sweep(checked.flatMap { host.partnerRects(forRaw: $0) })
            scheduleTidy(in: host)
            return
        }
        play(Fix(remaining: edits, boundaries: boundaries, isRetry: isRetry), in: host)
    }

    // MARK: Formatting (#113)

    /// The caret moved: a block it left may be ready to tidy or punctuate.
    func selectionDidChange(in host: any WritingPartnerHost) {
        guard host.partnerIsWriting else { return }
        // A caret in one of the partner's marks shows its candidate (#128)
        caretMovedForMarks(in: host)
        checkWordLeft(in: host)
        if !shortSentenceDirty.isEmpty {
            DispatchQueue.main.async { [weak self, weak host] in
                guard let self, let host else { return }
                self.evaluateShortSentences(in: host)
            }
        }
        guard !formattingDirty.isEmpty else { return }
        scheduleTidy(in: host)
    }

    /// The caret moved on its own (a click, an arrow key) out of the word it was in: that word is
    /// checked now. Typing moves the caret too, but the word it finishes is checked as it's typed.
    private func checkWordLeft(in host: any WritingPartnerHost) {
        let ns = host.partnerRawText as NSString
        let selection = host.partnerRawSelection
        var current: NSRange?
        if selection.length == 0, selection.location <= ns.length {
            let word = PunctuateVoice.word(around: NSRange(location: selection.location, length: 0), in: ns)
            current = word.length > 0 ? word : nil
        }
        let left = caretWord
        let movedByTyping = textChangedSinceSelection
        caretWord = current
        textChangedSinceSelection = false
        guard !movedByTyping, fixInFlight == nil, !isMovingCaretToMark, let left,
              NSMaxRange(left) <= ns.length, current.map({ !NSEqualRanges($0, left) }) ?? true else { return }
        // Still that word: nothing has moved the text since
        let word = PunctuateVoice.word(around: NSRange(location: left.location, length: 0), in: ns)
        guard word.length > 1, NSEqualRanges(word, left) else { return }
        DispatchQueue.main.async { [weak self, weak host] in
            guard let self, let host else { return }
            self.markUnknownWords(in: word, host: host)
        }
    }

    /// Tidies on the next turn of the run loop, after punctuation has had its turn.
    private func scheduleTidy(in host: any WritingPartnerHost) {
        guard !formattingDirty.isEmpty || !pendingPasteRanges.isEmpty, !isTidyScheduled else { return }
        isTidyScheduled = true
        DispatchQueue.main.async { [weak self, weak host] in
            guard let self else { return }
            self.isTidyScheduled = false
            guard let host else {
                self.pendingPasteRanges = []
                return
            }
            self.tidy(in: host)
        }
    }

    /// Whether the Formatting voice plays in this editor: not for Slack (the Chat voice's). Since
    /// #229 it tidies in Source view too, like the Formatted view.
    private func isFormattingOn(_ host: any WritingPartnerHost) -> Bool {
        host.partnerFlavor != .slack
    }

    /// Tidies the blocks the person changed and has since left. The block the caret is in waits,
    /// except for paste-continuation ranges which tidy immediately on the next run-loop turn.
    private func tidy(in host: any WritingPartnerHost) {
        let mode = effectiveMode
        guard (!formattingDirty.isEmpty || !pendingPasteRanges.isEmpty),
              fixInFlight == nil, pendingBoundaries.isEmpty, !isScheduled,
              mode != .off, !isPaused, !hasActiveIntroduction, !host.partnerHasMarkedText,
              host.partnerCanEdit else { return }
        guard isFormattingOn(host) else {
            formattingDirty = []
            pendingPasteRanges = []
            return
        }
        let raw = host.partnerRawText
        let selection = host.partnerRawSelection
        guard selection.length == 0 else { return }
        let document = host.partnerDocument(for: raw)
        let stats = WritingPartnerStats.load(defaults, voice: .punctuate)
        let isActive: (PunctuationRule) -> Bool = { rule in
            WritingPartnerDefaults.isRuleEnabled(rule, self.defaults) && stats.isActive(rule)
        }

        while !pendingPasteRanges.isEmpty {
            let pasteRange = pendingPasteRanges.removeFirst()
            let pasteFixes = FormattingVoice.pasteEdits(
                text: raw,
                document: document,
                flavor: host.partnerFlavor,
                pastedRange: pasteRange,
                isActive: isActive
            )
            guard !pasteFixes.isEmpty else { continue }
            let edit = Self.coalescePasteEdits(pasteFixes, in: raw as NSString, caret: selection.location)
            play(Fix(remaining: [edit], boundaries: [], isRetry: false), in: host)
            return
        }

        // What touches the caret's block waits; the rest is tidied now
        let caretSpan = FormattingVoice.caretSpan(text: raw, document: document, caret: selection.location)
        let waiting = formattingDirty.filter { dirty in
            guard let caretSpan else { return false }
            return dirty.location <= NSMaxRange(caretSpan) && NSMaxRange(dirty) >= caretSpan.location
        }
        let ready = formattingDirty.filter { dirty in !waiting.contains { NSEqualRanges($0, dirty) } }
        formattingDirty = waiting
        guard !ready.isEmpty else { return }
        let fixes = FormattingVoice.edits(text: raw, document: document, flavor: host.partnerFlavor,
                                          regions: ready, caret: selection.location, isActive: isActive)
        guard !fixes.isEmpty else { return }
        let ns = raw as NSString
        let edits = fixes.map { fix -> PartnerEdit in
            let original = ns.substring(with: fix.range)
            return PartnerEdit(range: fix.range, original: original, replacement: fix.replacement, rules: fix.rules,
                               spellingWords: [], actionName: WritingPartnerDefaults.formattingActionName,
                               playsInstantly: original.contains("\n") || fix.replacement.contains("\n") || fix.replacement.isEmpty)
        }
        play(Fix(remaining: edits, boundaries: [], isRetry: false), in: host)
    }

    private static func coalescePasteEdits(_ fixes: [PunctuationEdit], in ns: NSString, caret: Int) -> PartnerEdit {
        let sorted = fixes.sorted { $0.range.location < $1.range.location }
        let firstStart = sorted.first!.range.location
        let lastEnd = sorted.map { NSMaxRange($0.range) }.max()!
        let span = NSRange(location: firstStart, length: lastEnd - firstStart)
        let original = ns.substring(with: span)
        var working = original as NSString
        for fix in sorted.reversed() {
            let local = NSRange(location: fix.range.location - firstStart, length: fix.range.length)
            working = working.replacingCharacters(in: local, with: fix.replacement) as NSString
        }
        var rules: [PunctuationRule] = []
        for rule in sorted.flatMap(\.rules) where !rules.contains(rule) {
            rules.append(rule)
        }
        var mappedCaret = caret
        for fix in sorted {
            let fixLen = (fix.replacement as NSString).length
            if caret >= NSMaxRange(fix.range) {
                mappedCaret += fixLen - fix.range.length
            } else if caret > fix.range.location {
                mappedCaret += (fix.range.location + fixLen) - caret
            }
        }
        return PartnerEdit(
            range: span,
            original: original,
            replacement: working as String,
            rules: rules,
            spellingWords: [],
            actionName: WritingPartnerDefaults.formattingActionName,
            playsInstantly: true,
            layer: .copyedit,
            caretAfter: mappedCaret
        )
    }

    // MARK: Marks (#128)

    /// Marks `edits` (fixes the partner isn't sure of) instead of making or offering them.
    private func addMarks(_ edits: [PartnerEdit], in host: any WritingPartnerHost) {
        let new = edits.map { edit -> PartnerUncertainMark in
            defer { nextMarkID += 1 }
            // A misspelling with no guess is offered as itself: marked, with nothing to accept
            let candidates = edit.replacement == edit.original ? edit.alternatives : [edit.replacement] + edit.alternatives
            return PartnerUncertainMark(id: nextMarkID, edit: edit, candidates: candidates)
        }
        addUncertainMarks(new, in: host)
    }

    private func addUncertainMarks(_ new: [PartnerUncertainMark], in host: any WritingPartnerHost) {
        let text = host.partnerRawText as NSString
        let before = marks.count
        marks = PartnerMarks.adding(new, to: marks, kept: keptMarks, in: text)
        refreshMarks(in: host)
        if marks.count > before, WritingPartnerDefaults.announceMarks(defaults) {
            announce("\(marks.count) to check", in: host)
        }
    }

    /// Moves the marks through an edit. A mark the person edits is settled their way: it goes, and
    /// isn't made again here. One the partner's own edit replaced (an accepted candidate) just goes.
    private func moveMarks(through range: NSRange, replacement: String, byPerson: Bool,
                           in host: any WritingPartnerHost) {
        let (moved, edited) = PartnerMarks.moved(marks, through: range, replacement: replacement)
        marks = moved
        if byPerson { for mark in edited { keptMarks.insert(PartnerMarks.key(for: mark)) } }
        if let active = activeMarkID, edited.contains(where: { $0.id == active }) {
            activeMarkID = nil
            suggestions.removeAll { $0.markID == active }
        }
        // A shown candidate moves with its mark
        suggestions = suggestions.compactMap { suggestion in
            guard let id = suggestion.markID else { return suggestion }
            guard let mark = marks.first(where: { $0.id == id }) else { return nil }
            var moved = suggestion
            moved.edit.range = mark.edit.range
            moved.highlightRange = mark.markRange
            moved.triggerEnd = NSMaxRange(mark.range)
            return moved
        }
        if marks.isEmpty { isReviewing = false }
        DispatchQueue.main.async { [weak self, weak host] in
            guard let self, let host else { return }
            self.refreshMarks(in: host)
        }
    }

    /// Redraws the marks (not the one shown as a candidate) and reports their number.
    func refreshMarks(in host: any WritingPartnerHost) {
        let overlay = host.partnerCanvas
        let rects = marks.filter { $0.id != activeMarkID }.flatMap {
            host.partnerRects(forRaw: $0.range)
        }
        overlay?.showMarks(rects)
        onMarksChange?(marks.count)
    }

    /// Shows the mark at `index` with its candidate in place, as an underlined suggestion, and puts
    /// the caret just after it, so Tab or ⌥⏎ accepts and Esc keeps the text as written.
    private func showMark(at index: Int?, candidate: Int = 0, moveCaret: Bool = true,
                          in host: any WritingPartnerHost) {
        suggestions.removeAll { $0.markID != nil }
        guard let index, marks.indices.contains(index) else {
            activeMarkID = nil
            if isReviewing { announce("Nothing left to check", in: host) }
            isReviewing = false
            refreshSuggestions(in: host)
            refreshMarks(in: host)
            return
        }
        let mark = marks[index]
        activeMarkID = mark.id
        activeCandidate = max(0, min(candidate, mark.candidates.count - 1))
        suggestions.append(Suggestion(edit: mark.edit(choosing: activeCandidate), triggerEnd: NSMaxRange(mark.range), markID: mark.id, highlightRange: mark.markRange))
        suggestions.sort { $0.edit.range.location < $1.edit.range.location }
        if moveCaret {
            isMovingCaretToMark = true
            host.setPartnerRawSelection(NSRange(location: NSMaxRange(mark.range), length: 0), scrollToVisible: true)
            isMovingCaretToMark = false
        }
        refreshSuggestions(in: host)
        refreshMarks(in: host)
        let position = isReviewing ? "\(index + 1) of \(marks.count): " : ""
        let choice = mark.candidates.count > 1 ? " Showing “\(mark.candidates[activeCandidate])”." : ""
        let keys = mark.hasCandidates ? "Tab to accept, Escape to keep as written." : "Escape to keep as written."
        announce("To check \(position)\(mark.label).\(choice) \(keys)", in: host)
    }

    private var isMovingCaretToMark = false

    /// Starts stepping through the marks from the first, in document order.
    @discardableResult
    func reviewMarks(in host: any WritingPartnerHost) -> Bool {
        guard !marks.isEmpty, fixInFlight == nil else { return false }
        isReviewing = true
        showMark(at: 0, in: host)
        return true
    }

    /// Moves the review to the next (or previous) mark.
    @discardableResult
    func stepMarks(by offset: Int, in host: any WritingPartnerHost) -> Bool {
        guard !marks.isEmpty, fixInFlight == nil else { return false }
        isReviewing = true
        let current = activeMarkID.flatMap { id in marks.firstIndex { $0.id == id } }
        showMark(at: PartnerMarks.step(from: current, by: offset, count: marks.count), in: host)
        return true
    }

    /// Shows the shown mark's next candidate.
    @discardableResult
    func nextCandidate(in host: any WritingPartnerHost) -> Bool {
        guard let id = activeMarkID, let index = marks.firstIndex(where: { $0.id == id }), marks[index].candidates.count > 1 else { return false }
        showMark(at: index, candidate: (activeCandidate + 1) % marks[index].candidates.count, moveCaret: false,
                 in: host)
        return true
    }

    /// Accepts `candidate` for the mark with `id` (from the context menu).
    @discardableResult
    func acceptMark(id: Int, candidate: Int, in host: any WritingPartnerHost) -> Bool {
        guard let index = marks.firstIndex(where: { $0.id == id }), marks[index].hasCandidates, fixInFlight == nil else { return false }
        showMark(at: index, candidate: candidate, moveCaret: false, in: host)
        guard let shown = suggestions.first(where: { $0.markID == id }) else { return false }
        suggestions.removeAll { $0.markID == id }
        refreshSuggestions(in: host)
        activeMarkID = nil
        reviewAfterFix = shown.edit.range.location
        play(Fix(remaining: [shown.edit], boundaries: [], isRetry: false), in: host)
        return true
    }

    /// Keeps the text as written for the mark with `id`: it goes, the same word or phrase isn't
    /// marked again in this document, and the rule that made it is less eager (as an undo is).
    func keep(markID id: Int, alreadyPenalized: Bool = false, in host: any WritingPartnerHost) {
        guard let mark = marks.first(where: { $0.id == id }) else { return }
        suggestions.removeAll { $0.markID == id }
        if !alreadyPenalized { penalize(mark.edit, in: host) }
        keptMarks.insert(PartnerMarks.key(for: mark))
        marks.removeAll { $0.id == id }
        let wasActive = activeMarkID == id
        if wasActive { activeMarkID = nil }
        // The paragraph's next issue, held back by the per-paragraph cap, can show now
        reviewParagraph(at: mark.range.location, in: host)
        if isReviewing, wasActive {
            let next = marks.firstIndex { $0.range.location >= mark.range.location }
            showMark(at: next ?? (marks.isEmpty ? nil : 0), in: host)
        } else {
            refreshSuggestions(in: host)
            refreshMarks(in: host)
        }
    }

    /// The mark under `point` (text view coordinates).
    func mark(at point: CGPoint, in host: any WritingPartnerHost) -> PartnerUncertainMark? {
        marks.first { mark in
            host.partnerRects(forRaw: mark.range)
                .contains { $0.insetBy(dx: -2, dy: -3).contains(point) }
        }
    }

    // MARK: Choices (a click or tap on a mark)

    /// The choices a click or tap opened, while they're shown.
    private(set) var shownChoices: PartnerChoices?
    /// Set by the editor while a click is placing the caret, so arriving in a mark that way doesn't
    /// show its candidate in place before the choices open.
    var isPlacingCaretByPointer = false

    /// Opens the choices for the mark or offered fix under `point` (canvas coordinates), showing
    /// its candidate in place. Called once a click or tap has placed the caret; nothing changes
    /// until a choice is made, or Tab, ⌥⏎ or Esc is pressed. False if there's nothing there.
    @discardableResult
    func showChoices(at point: CGPoint, in host: any WritingPartnerHost) -> Bool {
        guard host.partnerIsWriting, fixInFlight == nil, host.partnerRawSelection.length == 0 else { return false }
        if let mark = mark(at: point, in: host), let index = marks.firstIndex(where: { $0.id == mark.id }) {
            let candidate = activeMarkID == mark.id ? activeCandidate : 0
            showMark(at: index, candidate: candidate, moveCaret: false, in: host)
            presentChoices(.forMark(marks[index], shown: activeCandidate), in: host)
            return true
        }
        if let offer = suggestion(at: point, in: host), offer.markID == nil {
            presentChoices(.forOffer(offer.edit, range: offer.highlightRange ?? offer.edit.range), in: host)
            return true
        }
        return false
    }

    private func presentChoices(_ choices: PartnerChoices, in host: any WritingPartnerHost) {
        shownChoices = choices
        guard placeChoices(choices, in: host) else { return }
        announce("\(choices.label). " + choices.items.map(\.title).joined(separator: ", "), in: host)
    }

    /// Puts the open choices back beside their word once the text has moved under them (the
    /// iPhone Duo folding or unfolding, a rotation, a window resize).
    func relayoutChoices(in host: any WritingPartnerHost) {
        guard let choices = shownChoices else { return }
        placeChoices(choices, in: host)
    }

    @discardableResult
    private func placeChoices(_ choices: PartnerChoices, in host: any WritingPartnerHost) -> Bool {
        let rects = host.partnerRects(forRaw: choices.range)
        guard let anchor = rects.first ?? host.partnerCaretRect(atRaw: choices.range.location) else { return false }
        host.partnerCanvas?.showChoices(choices, at: anchor) { [weak self, weak host] action in
            guard let self, let host else { return }
            self.choose(action, in: host)
        }
        return true
    }

    /// Closes the choices, leaving the mark (or offer) as it was.
    func hideChoices(in host: (any WritingPartnerHost)?) {
        guard shownChoices != nil else { return }
        shownChoices = nil
        (host ?? currentHost)?.partnerCanvas?.hideChoices()
    }

    /// Does what the person chose in the open choices.
    func choose(_ action: PartnerChoices.Action, in host: any WritingPartnerHost) {
        guard let choices = shownChoices else { return }
        hideChoices(in: host)
        if let id = choices.markID {
            guard let mark = marks.first(where: { $0.id == id }) else { return }
            switch action {
            case .use(let candidate): acceptMark(id: id, candidate: candidate, in: host)
            case .keep: keep(markID: id, in: host)
            case .learnSpelling:
                host.partnerLearnSpelling(mark.original)
                keep(markID: id, in: host)
            }
            return
        }
        guard let offer = suggestions.first(where: { $0.markID == nil && ($0.highlightRange ?? $0.edit.range) == choices.range }) else { return }
        switch action {
        case .use: _ = accept([offer], in: host)
        case .keep, .learnSpelling:
            if action == .learnSpelling { host.partnerLearnSpelling(offer.edit.original) }
            suggestions.removeAll { $0 == offer }
            penalize(offer.edit, in: host)
            refreshSuggestions(in: host)
        }
    }

    /// The caret moved: in a mark, its candidate is shown to settle on its own; out of it, hidden.
    private func caretMovedForMarks(in host: any WritingPartnerHost) {
        if let choices = shownChoices, !isMovingCaretToMark {
            let selection = host.partnerRawSelection
            let onWord = selection.length == 0 && selection.location >= choices.range.location
                && selection.location <= NSMaxRange(choices.range)
            if !onWord { hideChoices(in: host) }
        }
        guard !marks.isEmpty, !isMovingCaretToMark, fixInFlight == nil else { return }
        let selection = host.partnerRawSelection
        // A click or tap puts the caret in a mark without showing its candidate: the choices open
        // when the click ends (`showChoices(at:)`). Arrowing in shows it in place, for Tab or Esc.
        let inside = selection.length == 0 && !isPlacingCaretByPointer
            ? PartnerMarks.index(at: selection.location, in: marks) : nil
        if let inside {
            if marks[inside].id != activeMarkID { showMark(at: inside, moveCaret: false, in: host) }
        } else if activeMarkID != nil {
            activeMarkID = nil
            isReviewing = false
            suggestions.removeAll { $0.markID != nil }
            refreshSuggestions(in: host)
            refreshMarks(in: host)
        }
    }

    private func announce(_ text: String, in host: any WritingPartnerHost) {
        lastAnnouncement = text
        host.partnerAnnounce(text)
    }

    // MARK: Suggestions (#103)

    /// Redraws active suggestion underlines on the host's canvas.
    func refreshSuggestions(in host: any WritingPartnerHost) {
        if let choices = shownChoices {
            let stillThere = choices.markID.map { $0 == activeMarkID }
                ?? suggestions.contains { $0.markID == nil && ($0.highlightRange ?? $0.edit.range) == choices.range }
            if !stillThere { hideChoices(in: host) }
        }
        let overlay = host.partnerCanvas
        let rects = suggestions.flatMap {
            host.partnerRects(forRaw: $0.highlightRange ?? $0.edit.range)
        }
        overlay?.showSuggestions(rects)
    }

    /// Removes all active suggestions without counting them against their rules.
    func clearSuggestions(in host: (any WritingPartnerHost)?) {
        hideChoices(in: host)
        guard !suggestions.isEmpty else { return }
        suggestions = []
        (host ?? currentHost)?.partnerCanvas?.showSuggestions([])
    }

    /// The suggestion drawn under `point` (text view coordinates), if any.
    func suggestion(at point: CGPoint, in host: any WritingPartnerHost) -> Suggestion? {
        suggestions.first { suggestion in
            return host.partnerRects(forRaw: suggestion.highlightRange ?? suggestion.edit.range).contains { $0.insetBy(dx: -2, dy: -2).contains(point) }
        }
    }

    /// Suggestions that the current selection or caret is on or just after.
    func suggestionsForCaret(in host: any WritingPartnerHost) -> [Suggestion] {
        guard !suggestions.isEmpty else { return [] }
        let selection = host.partnerRawSelection
        if selection.length > 0 {
            return suggestions.filter {
                NSIntersectionRange(selection, $0.highlightRange ?? $0.edit.range).length > 0
                    || NSIntersectionRange(selection, $0.edit.range).length > 0
            }
        }
        let caret = selection.location
        let onWord = suggestions.filter { suggestion in
            if let highlight = suggestion.highlightRange,
               caret >= highlight.location && caret <= NSMaxRange(highlight) + 1 {
                return true
            }
            return caret >= suggestion.edit.range.location && caret <= NSMaxRange(suggestion.edit.range) + 1
        }
        if !onWord.isEmpty { return onWord }
        return suggestions.filter { caret >= $0.edit.range.location && caret <= $0.triggerEnd }
    }

    /// Accepts the suggestion under `point` at once. A click no longer does this: it opens the
    /// choices (`showChoices(at:)`); kept for VoiceOver's and the tests' direct accept.
    @discardableResult
    func acceptSuggestion(at point: CGPoint, in host: any WritingPartnerHost) -> Bool {
        guard let chosen = suggestion(at: point, in: host) else { return false }
        return accept([chosen], in: host)
    }

    /// Accepts the suggestion(s) at or just before the caret (Tab or ⌥⏎).
    @discardableResult
    func acceptSuggestionAtCaret(in host: any WritingPartnerHost) -> Bool {
        let matching = suggestionsForCaret(in: host)
        guard !matching.isEmpty else { return false }
        return accept(matching, in: host)
    }

    /// Accepts the suggestion at the caret/selection, or the latest active suggestion (Edit menu / VoiceOver).
    @discardableResult
    func acceptSuggestion(in host: any WritingPartnerHost) -> Bool {
        let matching = suggestionsForCaret(in: host)
        let chosen = matching.isEmpty ? (suggestions.last.map { [$0] } ?? []) : matching
        guard !chosen.isEmpty else { return false }
        return accept(chosen, in: host)
    }

    private func accept(_ chosen: [Suggestion], in host: any WritingPartnerHost) -> Bool {
        // A misspelling with no guess has nothing to accept: it stays marked until fixed by hand
        let chosen = chosen.filter { $0.edit.replacement != $0.edit.original }
        guard !chosen.isEmpty, fixInFlight == nil else { return false }
        suggestions.removeAll { chosen.contains($0) }
        if let active = activeMarkID, chosen.contains(where: { $0.markID == active }) { activeMarkID = nil }
        refreshSuggestions(in: host)
        play(Fix(remaining: chosen.map(\.edit), boundaries: [], isRetry: false), in: host)
        return true
    }

    /// Dismisses the suggestion at the caret (or all active suggestions) and counts it against its rules.
    @discardableResult
    func dismissSuggestion(in host: any WritingPartnerHost) -> Bool {
        guard !suggestions.isEmpty else { return false }
        let matching = suggestionsForCaret(in: host)
        let toDismiss = matching.isEmpty ? suggestions : matching
        suggestions.removeAll { toDismiss.contains($0) }
        for item in toDismiss { penalize(item.edit, in: host) }
        refreshSuggestions(in: host)
        // Keeping a mark's text as written settles it, teaches the partner, and moves the review on
        for item in toDismiss { if let id = item.markID { keep(markID: id, alreadyPenalized: true, in: host) } }
        return true
    }

    // MARK: Playing a fix

    /// The director for `host`, made on first use and again if the editor changed.
    @MainActor
    private func director(for host: any WritingPartnerHost) -> (AgentTextDirector, WritingPartnerTarget) {
        if let director, let target, target.host === host { return (director, target) }
        let target = WritingPartnerTarget(host: host)
        let director = AgentTextDirector(target: target, linger: 300)
        let overlay = host.partnerCanvas
        overlay?.attach(carets: director.carets, target: target)
        target.onGhostChange = { [weak overlay, weak target] in
            // The director takes the typed word away just before it commits the edit, in the same
            // turn. Drawn at once, that frame showed the words being replaced until the editor had
            // drawn the edit; a turn later the canvas holds what was typed instead (or, if no
            // edit came, clears it).
            if target?.ghost == nil {
                DispatchQueue.main.async { overlay?.renderPartner() }
            } else {
                overlay?.renderPartner()
            }
        }
        target.onCommit = { [weak self] range, text, caret in self?.committed(range, text: text, caretBefore: caret) }
        self.director = director
        self.target = target
        return (director, target)
    }

    private func play(_ fix: Fix, in host: any WritingPartnerHost) {
        MainActor.assumeIsolated {
            let (director, target) = director(for: host)
            fixInFlight = fix
            currentHost = host
            player = Task { @MainActor [weak self] in
                await self?.run(director: director, target: target)
            }
        }
    }

    @MainActor
    private func run(director: AgentTextDirector, target: WritingPartnerTarget) async {
        while var fix = fixInFlight, !fix.isCancelled, let edit = fix.remaining.first {
            fix.remaining.removeFirst()
            fixInFlight = fix
            // The word it replaces is still where it was: the person may have changed it meanwhile
            let text = target.realText as NSString
            guard effectiveMode != .off, !isPaused, let host = target.host,
                  !host.partnerHasMarkedText, NSMaxRange(edit.range) <= text.length,
                  text.substring(with: edit.range) == edit.original else {
                retry(fix)
                return
            }
            pendingStep = edit
            target.pendingCaretOverride = edit.caretAfter.map { (before: host.partnerRawSelection.location, after: $0) }
            let animate = !host.partnerReducesMotion && host.partnerIsOnScreen && !edit.playsInstantly
            let actionName = edit.actionName ?? WritingPartnerDefaults.actionName
            do {
                try await director.perform(AgentTextEdit(from: edit.range.location, to: NSMaxRange(edit.range), text: edit.replacement),
                                           by: Self.agent, actionName: actionName,
                                           options: AgentTypingOptions(selectMs: Self.selectMs, animate: animate))
            } catch {
                pendingStep = nil
                target.clearGhost()
                if let fix = fixInFlight { retry(fix) }
                return
            }
            pendingStep = nil
            target.pendingCaretOverride = nil
            if target.commitSkipped, let fix = fixInFlight {
                retry(fix)
                return
            }
        }
        finish()
    }

    /// The edit being played, for `committed` to record.
    private var pendingStep: PartnerEdit?

    /// The director committed an edit: it's an undo step of the partner's, and what comes after it moved.
    private func committed(_ range: NSRange, text: String, caretBefore: Int) {
        let delta = (text as NSString).length - range.length
        let closedSentence = pendingStep?.rules.contains(.terminalPunctuation) == true
        let rangeAfter = NSRange(location: range.location, length: (text as NSString).length)
        if let edit = pendingStep {
            let voice = currentHost.map { WritingPartnerVoice(flavor: $0.partnerFlavor) } ?? .punctuate
            applied.append(Step(
                voice: voice,
                rules: edit.rules,
                spellingWords: edit.spellingWords,
                caretBefore: caretBefore,
                rangeAfter: rangeAfter,
                original: edit.original,
                replacement: edit.replacement,
                bandleaderSuggestionId: edit.bandleaderSuggestionId,
                bandleaderSuggestionKind: edit.bandleaderSuggestionKind,
                bandleaderCheckId: edit.bandleaderCheckId
            ))
            if let suggestionId = edit.bandleaderSuggestionId,
               let kind = edit.bandleaderSuggestionKind {
                reportBandleaderFeedback(JazzTextFeedbackItem(
                    suggestionId: suggestionId,
                    kind: kind,
                    outcome: .accepted,
                    original: edit.original,
                    replacement: edit.replacement,
                    finalText: text,
                    checkId: edit.bandleaderCheckId
                ))
            }
        }
        if !marks.isEmpty, let host = currentHost {
            moveMarks(through: range, replacement: text, byPerson: false, in: host)
        }
        let move = { (location: Int) -> Int in location >= NSMaxRange(range) ? location + delta : location }
        pendingBoundaries = pendingBoundaries.map { (move($0.location), $0.enterEndedLine) }
        formattingDirty = Self.move(ranges: formattingDirty, through: range, replacement: text)
        shortSentenceDirty = Self.move(ranges: shortSentenceDirty, through: range, replacement: text)
        pendingPasteRanges = Self.movePasteRanges(pendingPasteRanges, through: range, replacement: text)
        // The edit goes on its layer (#229); the others move with it
        let layerCount = layers.edits.count
        if let edit = pendingStep {
            layers.recordPartnerEdit(replacing: range, original: edit.original, replacement: text,
                                     layer: edit.layer, rules: edit.rules)
        } else {
            layers.move(through: range, replacement: text)
        }
        if layers.edits.count != layerCount || pendingStep != nil { onLayersChange?() }
        if var fix = fixInFlight {
            fix.boundaries = fix.boundaries.map { (move($0.location), $0.enterEndedLine) }
            fix.remaining = fix.remaining.map { var edit = $0; edit.range.location = move(edit.range.location); return edit }
            fixInFlight = fix
        }
        // When the partner itself just closed a sentence, check any finished word immediately after it
        // so its first word gets a capital (#111).
        if closedSentence, let host = currentHost {
            let current = host.partnerRawText as NSString
            let selection = host.partnerRawSelection
            var scan = range.location + (text as NSString).length
            while scan < current.length, scan < selection.location {
                let c = current.character(at: scan)
                if c == 0x20 || c == 0x0A || c == 0x09 { scan += 1 } else { break }
            }
            if scan < current.length, scan < selection.location, PunctuateVoice.isWordCharacter(current.character(at: scan)) {
                var wordEnd = scan
                while wordEnd < current.length, PunctuateVoice.isWordCharacter(current.character(at: wordEnd)) {
                    wordEnd += 1
                }
                if wordEnd < current.length, wordEnd < selection.location,
                   (PunctuateVoice.isWordBoundary(current.character(at: wordEnd)) || current.character(at: wordEnd) == 0x0A),
                   !pendingBoundaries.contains(where: { $0.location == wordEnd }) {
                    pendingBoundaries.append((wordEnd, nil))
                }
            }
        }
        if !suggestions.isEmpty {
            suggestions = suggestions.compactMap { suggestion in
                var suggestion = suggestion
                if suggestion.edit.range.location >= NSMaxRange(range) {
                    suggestion.edit.range.location += delta
                    suggestion.triggerEnd += delta
                    return suggestion
                }
                return NSMaxRange(suggestion.edit.range) <= range.location ? suggestion : nil
            }
            if let host = currentHost { refreshSuggestions(in: host) }
        }
        if let host = currentHost, hasPauseProvider {
            let rawText = host.partnerRawText
            let rawSelection = host.partnerRawSelection
            if let current = BandleaderContextExtractor.extract(from: rawText, caret: rawSelection.location, flavor: host.partnerFlavor) {
                lastKnownParagraphRange = current.range
                lastKnownParagraphText = current.paragraph
                pauseDetector.updatePendingParagraph(current.paragraph, range: current.range, caret: rawSelection.location)
            }
        }
        observeUndo(currentHost?.partnerUndoManager)
    }

    /// The person is about to change the text while a fix plays: move the fix with it.
    @MainActor
    private func personWillEdit(_ range: NSRange, replacement: String) {
        if let target, let director {
            director.noteEdit(in: target.personWillEdit(range, replacement: replacement), replacement: replacement)
        }
        guard var fix = fixInFlight else { return }
        let delta = (replacement as NSString).length - range.length
        fix.boundaries = Self.move(fix.boundaries, through: range, replacement: replacement)
        // An edit whose word the person changed is dropped (the fix is worked out again when it's reached)
        fix.remaining = fix.remaining.compactMap { edit in
            var edit = edit
            if NSMaxRange(range) <= edit.range.location {
                edit.range.location += delta
                return edit
            }
            return range.location >= NSMaxRange(edit.range) ? edit : nil
        }
        fixInFlight = fix
    }

    /// The text changed under the fix (macOS's text replacement turns "teh" into "the" while the
    /// cursor is on its way): work it out again, once, on the text as it is now.
    private func retry(_ fix: Fix) {
        fixInFlight = nil
        guard !fix.isCancelled, !fix.isRetry, !fix.boundaries.isEmpty,
              effectiveMode.isOn, !isPaused,
              let host = currentHost, !host.partnerHasMarkedText else {
            finish()
            return
        }
        pendingBoundaries = fix.boundaries + pendingBoundaries
        punctuate(in: host, isRetry: true)
        if fixInFlight == nil { finish() }
    }

    /// The fix is done: boundaries typed while it played get their turn.
    private func finish() {
        fixInFlight = nil
        player = nil
        if let location = reviewAfterFix, let host = currentHost {
            reviewAfterFix = nil
            reviewParagraph(at: location, in: host)
        }
        if isReviewing, activeMarkID == nil, let host = currentHost {
            showMark(at: PartnerMarks.step(from: nil, by: 1, count: marks.count), in: host)
        }
        if let host = currentHost {
            if !pendingBoundaries.isEmpty {
                didChange(in: host)
            } else {
                scheduleTidy(in: host)
            }
        }
    }

    /// Stops the fix being played (undo, redo, the partner turned off); nothing partial is left.
    private func cancelFix() {
        reviewAfterFix = nil
        pauseTask?.cancel()
        isWaitingForPauseDelay = false
        pauseTask = nil
        localPauseTask?.cancel()
        localPauseTask = nil
        leadTask?.cancel()
        leadTask = nil
        guard fixInFlight != nil else { return }
        fixInFlight?.isCancelled = true
        MainActor.assumeIsolated { target?.clearGhost() }
        player?.cancel()
    }

    private static func move(_ boundaries: [(location: Int, enterEndedLine: Bool?)], through range: NSRange,
                             replacement: String) -> [(location: Int, enterEndedLine: Bool?)] {
        let delta = (replacement as NSString).length - range.length
        return boundaries.compactMap { pending in
            if pending.location >= NSMaxRange(range) { return (pending.location + delta, pending.enterEndedLine) }
            return pending.location < range.location ? pending : nil
        }
    }

    /// `ranges` after `range` was replaced by `replacement`: later ones move, overlapping ones grow
    /// to cover what replaced them.
    static func move(ranges: [NSRange], through range: NSRange, replacement: String, growsAtEnd: Bool = true) -> [NSRange] {
        let length = (replacement as NSString).length
        let delta = length - range.length
        return ranges.map { r in
            if r.location >= NSMaxRange(range), range.length > 0 || r.location > range.location {
                return NSRange(location: r.location + delta, length: r.length)
            }
            if NSMaxRange(r) < range.location { return r }
            // An insertion just after the range (with `growsAtEnd` off) leaves it as it was
            if !growsAtEnd, range.length == 0, r.length > 0, NSMaxRange(r) == range.location { return r }
            let start = min(r.location, range.location)
            let end = max(NSMaxRange(r) >= NSMaxRange(range) ? NSMaxRange(r) + delta : 0, range.location + length)
            return NSRange(location: start, length: max(0, end - start))
        }
    }

    /// Shifts pending paste ranges through a subsequent edit; overlapped paste ranges are dropped.
    static func movePasteRanges(_ ranges: [NSRange], through range: NSRange, replacement: String) -> [NSRange] {
        let delta = (replacement as NSString).length - range.length
        return ranges.compactMap { r in
            if NSMaxRange(range) <= r.location {
                return NSRange(location: r.location + delta, length: r.length)
            }
            if range.location >= NSMaxRange(r) {
                return r
            }
            return nil
        }
    }

    // MARK: Undo & Learning

    /// Counts an undone or dismissed fix against its rules, tells the spell checker and session
    /// memory to leave any spelling words in it alone, and reports bandleader feedback (#120).
    private func penalize(_ edit: PartnerEdit, in host: (any WritingPartnerHost)?) {
        penalize(rules: edit.rules, spellingWords: edit.spellingWords, in: host)
        if let suggestionId = edit.bandleaderSuggestionId,
           let kind = edit.bandleaderSuggestionKind {
            sessionMemory.dismissWord(edit.original, replacement: edit.replacement, suggestionId: suggestionId)
            reportBandleaderFeedback(JazzTextFeedbackItem(
                suggestionId: suggestionId,
                kind: kind,
                outcome: .dismissed,
                original: edit.original,
                replacement: edit.replacement,
                checkId: edit.bandleaderCheckId
            ))
        }
    }

    private func penalize(rules: [PunctuationRule], spellingWords: [String], in host: (any WritingPartnerHost)?) {
        var stats = WritingPartnerStats.load(defaults)
        for rule in rules where rule != .spelling { stats.undone(rule) }
        stats.save(defaults)
        sessionMemory.learnWords(spellingWords)
        (host ?? currentHost)?.partnerIgnoreSpelling(spellingWords)
    }

    private func reportBandleaderFeedback(_ item: JazzTextFeedbackItem) {
        sessionMemory.recordFeedback(item)
        let leader = activeBandleader
            ?? testingBandleader
            ?? MainActor.assumeIsolated {
                WritingBandleaderFactory.overrideBandleader
                    ?? WritingBandleaderFactory.makeBandleader(WritingPartnerDefaults.provider(defaults))
            }
        let request = JazzTextFeedbackRequest(items: [item])
        pendingFeedbackCount += 1
        Task { @MainActor [weak self] in
            defer { self?.pendingFeedbackCount -= 1 }
            await leader.reportFeedback(request)
        }
    }

    // MARK: - Pause Scheduling & Bandleader Evaluation

    private func scheduleLocalPauseCheck(in host: any WritingPartnerHost) {
        localPauseTask?.cancel()
        let delay = pauseDetector.pauseDelay
        localPauseTask = Task { @MainActor [weak self, weak host] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }
            guard let self, let host else { return }
            self.localPauseTask = nil
            let location = host.partnerRawSelection.location
            self.evaluateUnmatchedMarks(at: location, in: host)
            // Idle: every word of the paragraph gets checked, not only the ones a space followed
            self.markUnknownWords(in: PartnerMarks.paragraph(at: location, in: host.partnerRawText as NSString), host: host)
        }
    }

    private func triggerImmediateLocalPause(at location: Int, in host: any WritingPartnerHost) {
        localPauseTask?.cancel()
        localPauseTask = Task { @MainActor [weak self, weak host] in
            guard let self, let host else { return }
            self.localPauseTask = nil
            self.evaluateUnmatchedMarks(at: location, in: host)
        }
    }

    @MainActor
    private func evaluateUnmatchedMarks(at location: Int, in host: any WritingPartnerHost) {
        let mode = effectiveMode
        guard mode != .off, !isPaused, !hasActiveIntroduction, host.partnerFlavor != .slack else { return }
        let flavor = host.partnerFlavor
        let stats = WritingPartnerStats.load(defaults, voice: WritingPartnerVoice(flavor: flavor))
        let isActive = WritingPartnerDefaults.isRuleEnabled(.unmatchedMarks, defaults) && stats.isActive(.unmatchedMarks)
        let strayIsActive = WritingPartnerDefaults.isRuleEnabled(.strayCharacters, defaults) && stats.isActive(.strayCharacters)

        let rawText = host.partnerRawText
        let ns = rawText as NSString
        let currentPara = PartnerMarks.paragraph(at: min(max(0, location), ns.length), in: ns)
        var evaluatedParagraphs = [currentPara]
        if currentPara.location >= 2 {
            let prevLoc = currentPara.location - 2
            let prevPara = PartnerMarks.paragraph(at: prevLoc, in: ns)
            if prevPara.location != currentPara.location {
                evaluatedParagraphs.append(prevPara)
            }
        }

        // Reconcile existing unmatched-mark suggestions in the evaluated paragraphs
        let removedIDs = Set(marks.compactMap { mark -> Int? in
            guard mark.closingMark != nil || mark.edit.rules == [.strayCharacters],
                  evaluatedParagraphs.contains(where: { NSIntersectionRange($0, mark.range).length > 0 || NSLocationInRange(mark.range.location, $0) }) else {
                return nil
            }
            return mark.id
        })
        if !removedIDs.isEmpty {
            marks.removeAll { removedIDs.contains($0.id) }
            if let active = activeMarkID, removedIDs.contains(active) {
                activeMarkID = nil
                suggestions.removeAll { $0.markID == active }
                refreshSuggestions(in: host)
            }
            refreshMarks(in: host)
        }

        guard isActive || strayIsActive, WritingPartnerDefaults.suggestions(defaults) else { return }
        let document = MarkdownDocument.parse(rawText)
        var newMarks: [PartnerUncertainMark] = []
        if isActive {
            for finding in UnmatchedMarks.findings(in: ns, document: document, flavor: flavor, paragraphRanges: evaluatedParagraphs) {
                newMarks.append(finding.toUncertainMark(id: nextMarkID))
                nextMarkID += 1
            }
        }
        if strayIsActive {
            for finding in UnmatchedMarks.strayCharacterFindings(in: ns, document: document, flavor: flavor,
                                                                 paragraphRanges: evaluatedParagraphs) {
                newMarks.append(finding.toUncertainMark(id: nextMarkID))
                nextMarkID += 1
            }
        }
        guard !newMarks.isEmpty else { return }
        addUncertainMarks(newMarks, in: host)
    }

    private func schedulePauseCheck(in host: any WritingPartnerHost) {
        pauseTask?.cancel()
        let delay = pauseDetector.pauseDelay
        isWaitingForPauseDelay = true
        pauseTask = Task { @MainActor [weak self, weak host] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                self?.isWaitingForPauseDelay = false
                return
            }
            self?.isWaitingForPauseDelay = false
            guard let self, let host else { return }
            self.evaluatePause(in: host)
        }
    }

    private func triggerImmediatePause(in host: any WritingPartnerHost) {
        pauseTask?.cancel()
        isWaitingForPauseDelay = false
        pauseTask = Task { @MainActor [weak self, weak host] in
            guard let self, let host else { return }
            self.evaluatePause(in: host)
        }
    }

    /// Warms the on-device model before the partner needs it: as the document enters writing
    /// (`DocumentActivityModel.onEnterWriting`), opens for writing, or comes to the front while it's
    /// being written. Never while it's being read (READING_AND_WRITING_PLAN.md, PR 9).
    func prewarmBandleaderIfNeeded(in host: (any WritingPartnerHost)? = nil) {
        guard let host = host ?? currentHost, host.partnerCanEdit, host.partnerIsWriting else { return }
        currentHost = host
        // A document opening or coming to the front for writing: only one set of hints from the
        // start, not the system's underlines until the first keystroke (#315)
        host.setSystemTextAssistsSuppressed(effectiveMode != .off && !isPaused && !hasActiveIntroduction)
        guard effectiveMode != .off, !isPaused, !hasActiveIntroduction else { return }

        let factoryOverride = MainActor.assumeIsolated { WritingBandleaderFactory.overrideBandleader }
        let override = testingBandleader ?? factoryOverride
        if override == nil, !WritingPartnerDefaults.introShown(defaults) {
            return
        }

        let rawText = host.partnerRawText
        if !rawText.isEmpty {
            let detectedLanguage = GrammarLanguageSupport.detectLanguage(in: rawText)
            guard GrammarLanguageSupport.onDeviceSupportedLanguages.contains(detectedLanguage) else { return }
        }

        if let override {
            if activeBandleader == nil {
                activeBandleader = override
            }
            activeBandleader?.prewarm()
            return
        }

        let provider = WritingPartnerDefaults.provider(defaults)
        if provider == .onDevice {
            if activeBandleader?.provider != .onDevice {
                activeBandleader = MainActor.assumeIsolated { WritingBandleaderFactory.makeBandleader(.onDevice) }
            }
            activeBandleader?.prewarm()
        } else if provider == .pixerate && WritingBandleaderFactory.isOnDeviceAvailable() {
            if activeOnDeviceBandleader?.provider != .onDevice {
                activeOnDeviceBandleader = MainActor.assumeIsolated { WritingBandleaderFactory.makeBandleader(.onDevice) }
            }
            activeOnDeviceBandleader?.prewarm()
        }
    }

    @MainActor
    private func evaluatePause(in host: any WritingPartnerHost) {
        pauseTask = nil
        isWaitingForPauseDelay = false
        localPauseTask = nil
        guard effectiveMode != .off, !isPaused, !hasActiveIntroduction else { return }
        evaluateUnmatchedMarks(at: host.partnerRawSelection.location, in: host)
        let provider = WritingPartnerDefaults.provider(defaults)
        let override = testingBandleader ?? WritingBandleaderFactory.overrideBandleader

        guard let pause = pauseDetector.checkPause() else {
            evaluateShortSentences(in: host)
            return
        }
        let rawText = host.partnerRawText
        let detectedLanguage = GrammarLanguageSupport.detectLanguage(in: rawText)
        WritingPartnerActiveVoice.shared.documentLanguage = detectedLanguage
        guard let extracted = BandleaderContextExtractor.extract(from: rawText, caret: pause.caret, flavor: host.partnerFlavor) else {
            evaluateShortSentences(in: host)
            return
        }
        // An edit in the middle of a sentence: look at the whole sentence again, before the caret too
        var focus: NSRange?
        if let edited = pause.focus {
            let selection = host.partnerRawSelection.location
            let inParagraph = NSRange(location: extracted.range.location, length: extracted.range.length + 1)
            let at = NSLocationInRange(selection, inParagraph)
                ? selection : min(max(edited, extracted.range.location), NSMaxRange(extracted.range))
            let sentence = PunctuateVoice.sentenceRange(around: at, in: rawText as NSString, within: extracted.range)
            if sentence.length > 0 {
                focus = sentence
                reviewParagraph(sentence, in: host, focus: sentence)
            }
        }

        guard override != nil || provider != .none else {
            applyLocalProperCapitalsPauseEdits(for: extracted.paragraph, paragraphRange: extracted.range, in: host)
            evaluateShortSentences(in: host)
            return
        }

        let stats = WritingPartnerStats.load(defaults)
        let spellingOn = WritingPartnerDefaults.spelling(defaults)
        let voices = [stats.toVoiceState(spellingOn: spellingOn)]
        let recentFeedback = sessionMemory.recordedFeedback.isEmpty ? nil : sessionMemory.recordedFeedback
        let request = JazzTextLeadRequest(
            paragraph: extracted.paragraph,
            before: extracted.before,
            after: extracted.after,
            flavor: host.partnerFlavor.jazzTextFlavor,
            voices: voices,
            language: detectedLanguage == .english ? nil : detectedLanguage.rawValue,
            feedback: recentFeedback,
            engagementMode: effectiveMode.engagementMode,
            ghostwriteStyle: effectiveMode == .ghostwrite ? WritingPartnerDefaults.ghostwriteStyle(defaults) : nil,
            acceptsUnchanged: true,
            focus: focus.map {
                JazzTextRange(start: $0.location - extracted.range.location, end: NSMaxRange($0) - extracted.range.location)
            }
        )

        leadTask?.cancel()
        leadTask = Task { @MainActor [weak self, weak host] in
            defer { self?.leadTask = nil }
            guard let self, let host else { return }
            guard let result = await WritingBandleaderFactory.leadWithFallback(
                request: request,
                provider: provider,
                override: override,
                existing: self.activeBandleader,
                existingOnDevice: self.activeOnDeviceBandleader
            ) else {
                self.applyLocalProperCapitalsPauseEdits(
                    for: extracted.paragraph,
                    paragraphRange: extracted.range,
                    in: host
                )
                self.evaluateShortSentences(in: host)
                return
            }
            self.activeBandleader = result.bandleader
            if result.bandleader.provider == .onDevice {
                self.activeOnDeviceBandleader = result.bandleader
            }
            self.applyBandleaderResponse(
                result.response,
                for: extracted.paragraph,
                paragraphRange: extracted.range,
                in: host
            )
        }
    }

    /// `genre` is the genre read for the paragraph at `genreRange`, when the bandleader read one.
    @MainActor
    private func evaluateShortSentences(
        in host: any WritingPartnerHost,
        genre: JazzTextGenre? = nil,
        genreRange: NSRange? = nil
    ) {
        let mode = effectiveMode
        guard mode != .off, !isPaused, !hasActiveIntroduction,
              !host.partnerHasMarkedText, host.partnerCanEdit,
              !shortSentenceDirty.isEmpty else { return }
        let selection = host.partnerRawSelection
        guard selection.length == 0 else { return }
        let rawText = host.partnerRawText
        let result = collectShortSentenceEdits(
            in: host,
            rawText: rawText,
            caret: selection.location,
            bandleaderGenre: genre,
            bandleaderRange: genreRange,
            existingRanges: []
        )
        let marking = WritingPartnerDefaults.suggestions(defaults)
        if !result.automatic.isEmpty, !marks.isEmpty {
            marks.removeAll { mark in result.automatic.contains { NSIntersectionRange($0.range, mark.range).length > 0 } }
            refreshMarks(in: host)
        }
        if !result.suggestions.isEmpty, marking {
            addMarks(result.suggestions, in: host)
        }
        if !result.automatic.isEmpty {
            if var inFlight = fixInFlight, !inFlight.isCancelled {
                inFlight.remaining.append(contentsOf: result.automatic)
                fixInFlight = inFlight
            } else {
                play(Fix(remaining: result.automatic, boundaries: [], isRetry: false), in: host)
            }
        }
    }

    @MainActor
    private func collectShortSentenceEdits(
        in host: any WritingPartnerHost,
        rawText: String,
        caret: Int,
        bandleaderGenre: JazzTextGenre?,
        bandleaderRange: NSRange?,
        existingRanges: [NSRange]
    ) -> (automatic: [PartnerEdit], suggestions: [PartnerEdit]) {
        let flavor = host.partnerFlavor
        guard flavor != .slack, !shortSentenceDirty.isEmpty else { return ([], []) }
        let voice = WritingPartnerVoice(flavor: flavor)
        let stats = WritingPartnerStats.load(defaults, voice: voice)
        let isActive: (PunctuationRule) -> Bool = { [defaults = self.defaults] rule in
            WritingPartnerDefaults.isRuleEnabled(rule, defaults) && stats.isActive(rule)
        }
        guard isActive(.terminalPunctuation) else {
            shortSentenceDirty = []
            return ([], [])
        }

        let document = host.partnerDocument(for: rawText)
        let ns = rawText as NSString
        let caretLine = FormattingVoice.lineSpan(of: NSRange(location: caret, length: 0), in: ns)

        // Keep dirty ranges on the caret's current line so they are evaluated once Enter or a
        // caret move leaves the line (#263).
        let waiting = shortSentenceDirty.filter { dirty in
            dirty.location <= NSMaxRange(caretLine) && NSMaxRange(dirty) >= caretLine.location
        }
        let ready = shortSentenceDirty.filter { dirty in !waiting.contains { NSEqualRanges($0, dirty) } }
        shortSentenceDirty = waiting
        guard !ready.isEmpty else { return ([], []) }

        let (rawAutomatic, rawSuggestions) = PunctuateVoice.shortSentencePauseEdits(
            text: rawText,
            document: document,
            flavor: flavor,
            caret: caret,
            targetRanges: ready,
            isActive: isActive
        )

        func isAllowed(_ edit: PartnerEdit) -> Bool {
            if existingRanges.contains(where: { NSIntersectionRange($0, edit.range).length > 0 }) {
                return false
            }
            if let settings = paragraphVoiceSettings,
               edit.range.location >= settings.paragraphRange.location,
               NSMaxRange(edit.range) <= NSMaxRange(settings.paragraphRange),
               settings.isPunctuateDisabled {
                return false
            }
            let genre: JazzTextGenre
            if let bandleaderGenre, let bandleaderRange,
               edit.range.location >= bandleaderRange.location,
               NSMaxRange(edit.range) <= NSMaxRange(bandleaderRange) {
                genre = bandleaderGenre
                if genre == .chat || genre == .poem || genre == .notes || genre == .heading || genre == .list {
                    return false
                }
            } else {
                genre = .prose
            }
            let blockLine = FormattingVoice.lineSpan(of: edit.range, in: ns)
            let paragraphText = ns.substring(with: blockLine)
            return !GrammarVoice.isVerseDialogueOrQuotation(
                paragraph: paragraphText,
                in: rawText,
                paragraphRange: blockLine,
                genre: genre
            )
        }

        return (rawAutomatic.filter(isAllowed), rawSuggestions.filter(isAllowed))
    }

    @MainActor
    private func applyLocalProperCapitalsPauseEdits(
        for paragraph: String,
        paragraphRange: NSRange,
        in host: any WritingPartnerHost,
        voiceSettings: ParagraphVoiceSettings? = nil,
        excluding occupiedRanges: [NSRange] = []
    ) {
        let mode = effectiveMode
        guard mode != .off, !isPaused, !hasActiveIntroduction else { return }
        let flavor = host.partnerFlavor
        let stats = WritingPartnerStats.load(defaults, voice: WritingPartnerVoice(flavor: flavor))
        let isActive: (PunctuationRule) -> Bool = { [defaults = self.defaults] rule in
            if voiceSettings?.disabledRules.contains(rule) == true { return false }
            return WritingPartnerDefaults.isRuleEnabled(rule, defaults) && stats.isActive(rule)
        }
        let caret = host.partnerRawSelection.location
        let suggestionsEnabled = WritingPartnerDefaults.suggestions(defaults)

        var properEdits: [PartnerEdit] = []
        if suggestionsEnabled {
            properEdits = ProperCapitals.pauseEdits(
                paragraph: paragraph,
                paragraphRange: paragraphRange,
                documentText: host.partnerRawText,
                caret: caret,
                flavor: flavor,
                mode: mode,
                voiceSettings: voiceSettings,
                memory: sessionMemory,
                isActive: isActive,
                nameTagger: properCapitalsNameTaggerForTesting ?? ProperCapitals.defaultNameTagger
            ).filter { edit in
                occupiedRanges.allSatisfy { NSIntersectionRange($0, edit.range).length == 0 }
            }
            if !properEdits.isEmpty {
                addMarks(properEdits, in: host)
            }
        }

        let apostropheTaken = occupiedRanges + properEdits.map(\.range)
        let apostropheEdits = ApostrophePause.pauseEdits(
            paragraph: paragraph,
            paragraphRange: paragraphRange,
            documentText: host.partnerRawText,
            caret: caret,
            flavor: flavor,
            mode: mode,
            voiceSettings: voiceSettings,
            memory: sessionMemory,
            isActive: isActive
        ).filter { edit in
            apostropheTaken.allSatisfy { NSIntersectionRange($0, edit.range).length == 0 }
        }
        let autoApostrophes = apostropheEdits.filter { ($0.confidence ?? 0) >= GrammarVoice.autoConfidenceThreshold }
        let suggestedApostrophes = suggestionsEnabled
            ? apostropheEdits.filter { ($0.confidence ?? 0) < GrammarVoice.autoConfidenceThreshold }
            : []
        if !autoApostrophes.isEmpty {
            if !marks.isEmpty {
                marks.removeAll { mark in autoApostrophes.contains { NSIntersectionRange($0.range, mark.range).length > 0 } }
                refreshMarks(in: host)
            }
            if var inFlight = fixInFlight, !inFlight.isCancelled {
                inFlight.remaining.append(contentsOf: autoApostrophes)
                fixInFlight = inFlight
            } else {
                play(Fix(remaining: autoApostrophes, boundaries: [], isRetry: false), in: host)
            }
        }
        if !suggestedApostrophes.isEmpty {
            addMarks(suggestedApostrophes, in: host)
        }

        // What the as-you-type voice missed or couldn't be sure of, and words the spell checker
        // doesn't know: with no pause provider this is the only paragraph-wide check
        reviewParagraph(paragraphRange, in: host, voiceSettings: voiceSettings,
                        excluding: apostropheTaken + apostropheEdits.map(\.range))
    }

    // MARK: Review (text typed while the partner was off, and typos it couldn't fix)

    /// Marks the words just before `boundaries` (raw offsets into `raw`, the text before this turn's
    /// fixes) that the spell checker doesn't know, with its guesses, unless a fix in `excluding` is
    /// about to change them.
    private func markUnknownWords(before boundaries: [Int], in raw: String, excluding: [NSRange],
                                  host: any WritingPartnerHost) {
        guard WritingPartnerDefaults.suggestions(defaults), WritingPartnerDefaults.spelling(defaults) else { return }
        let ns = raw as NSString
        let document = host.partnerDocument(for: raw)
        var edits: [PartnerEdit] = []
        for boundary in Set(boundaries) where boundary > 0 && boundary <= ns.length {
            let word = PunctuateVoice.word(around: NSRange(location: boundary, length: 0), in: ns)
            guard word.length > 1, NSMaxRange(word) == boundary,
                  excluding.allSatisfy({ NSIntersectionRange($0, word).length == 0 }),
                  !marks.contains(where: { NSIntersectionRange($0.range, word).length > 0 }) else { continue }
            edits += PunctuateVoice.unknownWordEdits(
                text: raw, range: word, document: document,
                misspellings: { [weak self, weak host] text, range in
                    (host?.partnerMisspellings(in: text, range: range) ?? []).filter {
                        self?.sessionMemory.isKnownWord((text as NSString).substring(with: $0.range)) != true
                    }
                })
        }
        if !edits.isEmpty { addMarks(edits, in: host) }
    }

    /// Marks the words in `range` the spell checker doesn't know, besides the one the caret is in
    /// and words already marked: a word the caret left, and the caret's paragraph on a pause. The
    /// as-you-type check only sees a word when a space or stop is typed right after it.
    private func markUnknownWords(in range: NSRange, host: any WritingPartnerHost) {
        guard effectiveMode != .off, !isPaused, !hasActiveIntroduction, host.partnerCanEdit,
              host.partnerFlavor != .slack, !host.partnerHasMarkedText,
              WritingPartnerDefaults.suggestions(defaults), WritingPartnerDefaults.spelling(defaults) else { return }
        let raw = host.partnerRawText
        let ns = raw as NSString
        let range = NSIntersectionRange(range, NSRange(location: 0, length: ns.length))
        guard range.length > 0 else { return }
        let selection = host.partnerRawSelection
        let caretWord = selection.length == 0
            ? PunctuateVoice.word(around: NSRange(location: selection.location, length: 0), in: ns) : nil
        let edits = PunctuateVoice.unknownWordEdits(
            text: raw, range: range, document: host.partnerDocument(for: raw),
            misspellings: { [weak self, weak host] text, range in
                (host?.partnerMisspellings(in: text, range: range) ?? []).filter {
                    self?.sessionMemory.isKnownWord((text as NSString).substring(with: $0.range)) != true
                }
            }
        ).filter { edit in
            if let caretWord, edit.range.location <= NSMaxRange(caretWord), NSMaxRange(edit.range) >= caretWord.location {
                return false
            }
            return !marks.contains { NSIntersectionRange($0.range, edit.range).length > 0 }
        }
        if !edits.isEmpty { addMarks(edits, in: host) }
    }

    /// Reviews the prose paragraphs nearest the caret: when Copyedit is turned on, what was typed
    /// while it was off is marked to accept or dismiss, never changed. At most `limit` paragraphs,
    /// so a long document isn't checked all at once on the main thread.
    func reviewDocument(in host: any WritingPartnerHost, limit: Int = 24) {
        guard host.partnerCanEdit else { return }
        let ns = host.partnerRawText as NSString
        guard ns.length > 0 else { return }
        var paragraphs: [NSRange] = []
        var location = 0
        while location < ns.length {
            let paragraph = PartnerMarks.paragraph(at: location, in: ns)
            if paragraph.length > 0 { paragraphs.append(paragraph) }
            location = max(location + 1, NSMaxRange(paragraph) + 1)
        }
        let caret = host.partnerRawSelection.location
        let nearest = paragraphs.sorted { a, b in
            let da = caret < a.location ? a.location - caret : max(0, caret - NSMaxRange(a))
            let db = caret < b.location ? b.location - caret : max(0, caret - NSMaxRange(b))
            return da < db
        }
        for paragraph in nearest.prefix(limit) {
            reviewParagraph(paragraph, in: host)
        }
    }

    /// Reviews the paragraph around `location`.
    func reviewParagraph(at location: Int, in host: any WritingPartnerHost) {
        let ns = host.partnerRawText as NSString
        reviewParagraph(PartnerMarks.paragraph(at: min(max(0, location), ns.length), in: ns), in: host)
    }

    /// Marks what the Punctuate voice would fix in `paragraphRange`, and words the spell checker
    /// doesn't know, with Suggestions on (`PunctuateVoice.reviewEdits`). Ranges in `occupied`
    /// (what the pause tier already made or offered) and words already marked are left alone.
    private func reviewParagraph(_ paragraphRange: NSRange, in host: any WritingPartnerHost,
                                 voiceSettings: ParagraphVoiceSettings? = nil, excluding occupied: [NSRange] = [],
                                 focus: NSRange? = nil) {
        guard effectiveMode != .off, !isPaused, !hasActiveIntroduction, host.partnerCanEdit,
              WritingPartnerDefaults.suggestions(defaults) else { return }
        if let voiceSettings, voiceSettings.isPunctuateDisabled { return }
        let text = host.partnerRawText
        let flavor = host.partnerFlavor
        let stats = WritingPartnerStats.load(defaults, voice: WritingPartnerVoice(flavor: flavor))
        let spellingOn = WritingPartnerDefaults.spelling(defaults)
        let isActive: (PunctuationRule) -> Bool = { [defaults = self.defaults] rule in
            if voiceSettings?.disabledRules.contains(rule) == true { return false }
            if rule == .spelling { return spellingOn }
            return WritingPartnerDefaults.isRuleEnabled(rule, defaults) && stats.isActive(rule)
        }
        let spellingCorrection: (String, NSRange, String) -> String? = { [weak self, weak host] word, range, text in
            if self?.sessionMemory.isKnownWord(word) == true || self?.sessionMemory.isAutoFixDeclined(word) == true { return nil }
            return host?.partnerSpellingCorrection(forWordRange: range, in: text)
        }
        let misspellings: (String, NSRange) -> [(range: NSRange, guesses: [String])] = { [weak self, weak host] text, range in
            let ns = text as NSString
            return (host?.partnerMisspellings(in: text, range: range) ?? []).filter {
                self?.sessionMemory.isKnownWord(ns.substring(with: $0.range)) != true
            }
        }
        let selection = host.partnerRawSelection
        let taken = occupied + marks.map(\.range)
        let edits = PunctuateVoice.reviewEdits(
            text: text, range: paragraphRange, document: host.partnerDocument(for: text), flavor: flavor,
            caret: selection.length == 0 ? selection.location : nil, focus: focus, isActive: isActive,
            spellingCorrection: spellingCorrection, misspellings: misspellings
        ).filter { edit in
            taken.allSatisfy { NSIntersectionRange($0, edit.range).length == 0 && !NSEqualRanges($0, edit.range) }
        }
        if !edits.isEmpty { addMarks(edits, in: host) }
    }

    /// The bandleader had nothing to change (`JazzTextLeadResponse.unchanged`, Pixerate/pixerate#858):
    /// the paragraph keeps the voice settings it had (a poem stays unpunctuated), nothing new is
    /// offered, and the local voices take the pause as they do when there is no bandleader.
    @MainActor
    private func applyUnchangedBandleaderResponse(
        for paragraph: String,
        paragraphRange: NSRange,
        in host: any WritingPartnerHost
    ) {
        let kept = ParagraphVoiceSettings.keeping(paragraphVoiceSettings, for: paragraphRange)
        if let kept {
            paragraphVoiceSettings = kept
        }
        applyLocalProperCapitalsPauseEdits(
            for: paragraph,
            paragraphRange: paragraphRange,
            in: host,
            voiceSettings: kept
        )
        evaluateShortSentences(in: host, genre: kept?.genre, genreRange: kept?.paragraphRange)
    }

    @MainActor
    private func applyBandleaderResponse(
        _ response: JazzTextLeadResponse,
        for paragraph: String,
        paragraphRange: NSRange,
        in host: any WritingPartnerHost
    ) {
        let mode = effectiveMode
        guard mode != .off, !isPaused, !hasActiveIntroduction else { return }
        if response.unchanged && response.grammar.isEmpty && response.suggestions.isEmpty {
            applyUnchangedBandleaderResponse(for: paragraph, paragraphRange: paragraphRange, in: host)
            return
        }
        // Pixerate had nothing to change but the on-device model did: its edits follow the settings
        // the paragraph already has (a poem stays unpunctuated), not the reply's placeholders
        let kept = response.unchanged ? ParagraphVoiceSettings.keeping(paragraphVoiceSettings, for: paragraphRange) : nil
        let response = kept.map { response.reading($0) } ?? response
        let spellingOn = WritingPartnerDefaults.spelling(defaults)
        let rawText = host.partnerRawText
        let flavor = host.partnerFlavor
        let stats = WritingPartnerStats.load(defaults, voice: WritingPartnerVoice(flavor: flavor))
        let isRuleActive: (PunctuationRule) -> Bool = { [defaults = self.defaults] rule in
            WritingPartnerDefaults.isRuleEnabled(rule, defaults) && stats.isActive(rule)
        }

        let plan = BandleaderSuggestionPlanner.plan(
            response: response,
            paragraph: paragraph,
            paragraphRange: paragraphRange,
            documentText: rawText,
            flavor: flavor,
            mode: mode,
            spellingEnabled: spellingOn,
            isRuleActive: isRuleActive,
            memory: sessionMemory
        )

        let voiceSettings = kept ?? plan.voiceSettings
        self.paragraphVoiceSettings = voiceSettings

        // Register personal and team vocabulary words with the system spell checker so they are
        // neither flagged with red underlines nor "corrected" away in this document (#120).
        if !plan.vocabulary.isEmpty {
            host.partnerIgnoreSpelling(plan.vocabulary)
        }

        // Pause-tier grammar corrections (#111): above the threshold they play through the partner's
        // cursor, below it they're offered. A correction that overlaps one of the plan's is dropped.
        let selection = host.partnerRawSelection
        var grammarAutomatic: [PartnerEdit] = []
        var grammarOffered: [PartnerEdit] = []
        if !response.grammar.isEmpty {
            let grammar = GrammarVoice.pauseEdits(
                from: response,
                paragraph: paragraph,
                paragraphRange: paragraphRange,
                documentText: rawText,
                caret: selection.location,
                flavor: flavor,
                provider: WritingPartnerDefaults.provider(defaults),
                mode: mode,
                languageOverride: WritingPartnerActiveVoice.shared.documentLanguage,
                isActive: isRuleActive
            )
            let planned = plan.automaticEdits.map(\.range) + plan.offeredEdits.map(\.range)
            let isFree = { (edit: PartnerEdit) in planned.allSatisfy { NSIntersectionRange($0, edit.range).length == 0 } }
            grammarAutomatic = grammar.automatic.filter(isFree)
            grammarOffered = grammar.suggestions.filter(isFree)
        }
        let shortEdits = collectShortSentenceEdits(
            in: host,
            rawText: rawText,
            caret: selection.location,
            bandleaderGenre: response.genre,
            bandleaderRange: paragraphRange,
            existingRanges: plan.automaticEdits.map(\.range) + plan.offeredEdits.map(\.range) + grammarAutomatic.map(\.range) + grammarOffered.map(\.range)
        )
        let offeredEdits = (plan.offeredEdits + grammarOffered + shortEdits.suggestions).sorted { $0.range.location < $1.range.location }
        let automaticEdits = (plan.automaticEdits + grammarAutomatic + shortEdits.automatic).sorted { $0.range.location < $1.range.location }

        // With Suggestions on, what the partner isn't sure about is marked, to settle later (#128,
        // #229); with it off, it's left alone.
        let marking = WritingPartnerDefaults.suggestions(defaults)
        if !automaticEdits.isEmpty, !marks.isEmpty {
            // The partner became sure: its fix replaces the mark
            marks.removeAll { mark in automaticEdits.contains { NSIntersectionRange($0.range, mark.range).length > 0 } }
            refreshMarks(in: host)
        }
        if !offeredEdits.isEmpty, marking {
            addMarks(offeredEdits, in: host)
        }
        let occupiedByPlan = (automaticEdits + offeredEdits).map(\.range)
        applyLocalProperCapitalsPauseEdits(
            for: paragraph,
            paragraphRange: paragraphRange,
            in: host,
            voiceSettings: voiceSettings,
            excluding: occupiedByPlan
        )

        // Apply high-confidence inline suggestions at once through the partner's cursor (#120).
        if !automaticEdits.isEmpty {
            if var inFlight = fixInFlight, !inFlight.isCancelled {
                inFlight.remaining.append(contentsOf: automaticEdits)
                fixInFlight = inFlight
            } else {
                play(Fix(remaining: automaticEdits, boundaries: [], isRetry: false), in: host)
            }
        }

        // A Ghostwrite `.tone` rewrite replaces the whole paragraph, so skip any structural prompt.
        if automaticEdits.contains(where: { $0.bandleaderSuggestionKind == .tone }) { return }

        // Show a structural block suggestion prompt if present and no inline cursor edit is running.
        guard let suggestion = plan.structuralSuggestion else { return }

        // A structure change it isn't sure of is marked rather than prompted for (#128), or left
        // alone with Suggestions off (#229)
        if let confidence = suggestion.confidence, confidence < GrammarVoice.autoConfidenceThreshold {
            guard marking else { return }
            let local = NSRange(location: suggestion.range.start, length: max(0, suggestion.range.end - suggestion.range.start))
            let paragraphNS = paragraph as NSString
            if NSMaxRange(local) <= paragraphNS.length {
                let raw = NSRange(location: paragraphRange.location + local.location, length: local.length)
                let originalText = paragraphNS.substring(with: local)
                let edit = PartnerEdit(range: raw, original: originalText, replacement: suggestion.replacement,
                                       rules: [], spellingWords: [], actionName: WritingPartnerDefaults.suggestionActionName,
                                       bandleaderSuggestionId: suggestion.effectiveId, bandleaderSuggestionKind: suggestion.kind,
                                       bandleaderCheckId: suggestion.checkId,
                                       playsInstantly: originalText.contains("\n") || suggestion.replacement.contains("\n") || suggestion.replacement.isEmpty,
                                       confidence: confidence)
                addMarks([edit], in: host)
            }
            return
        }

        self.currentHost = host
        self.activeSuggestion = (suggestion: suggestion, paragraph: paragraph, paragraphRange: paragraphRange)

        // Ghostwrite (#229) rewrites in place: a change it is sure of is made, on its own layer,
        // unless inline edits are in flight, from this answer or the local voices: playing it would
        // replace them, at offsets they are about to move.
        if mode == .ghostwrite, suggestion.alternatives?.isEmpty ?? true {
            guard automaticEdits.isEmpty, fixInFlight == nil else {
                activeSuggestion = nil
                return
            }
            acceptActiveSuggestion(layer: .ghostwrite)
            return
        }
        // Copyedit makes no unsolicited rewrites: the change is only offered, with Suggestions on
        guard marking else {
            activeSuggestion = nil
            return
        }

        let rawStart = paragraphRange.location + suggestion.range.start
        let rawEnd = paragraphRange.location + suggestion.range.end
        let rawRange = NSRange(location: rawStart, length: max(0, rawEnd - rawStart))
        let rawNS = rawText as NSString
        let originalText = NSMaxRange(rawRange) <= rawNS.length ? rawNS.substring(with: rawRange) : nil
        // The callout points at the lines it would change and stays off the caret's line, where the
        // person is still typing (it used to sit just under the paragraph's last line, over the caret)
        let rects = host.partnerRects(forRaw: rawRange)
        let targetRect = rects.dropFirst().reduce(rects.first) { $0?.union($1) }
            ?? host.partnerCaretRect(atRaw: rawStart) ?? CGRect(x: 20, y: 20, width: 100, height: 20)
        let caretLine = host.partnerCaretRect(atRaw: host.partnerRawSelection.location)

        host.partnerCanvas?.showSuggestionPrompt(
            suggestion: suggestion,
            original: originalText,
            at: targetRect,
            avoiding: caretLine,
            onAccept: { [weak self] in self?.acceptActiveSuggestion() },
            onDismiss: { [weak self] in self?.dismissActiveSuggestion() }
        )
    }

    // MARK: - Edit Layers (#229)

    /// The layers as they stand in `host`'s text now: edits whose text changed out of sight leave.
    func currentLayers(in host: any WritingPartnerHost) -> EditLayerStack {
        layers.validate(against: host.partnerRawText as NSString)
        return layers
    }

    /// Reverts every intact edit on `layer`, as one undo step, leaving the person's typing alone.
    @discardableResult
    func revertLayer(_ layer: PartnerEditLayer, in host: any WritingPartnerHost) -> Int {
        revertEdits(layers.ids(on: layer), in: host)
    }

    /// Reverts the partner's edits `ids` (as one undo step), putting back what was there before
    /// each, and counts it against their rules like an undo. Returns how many were reverted.
    @discardableResult
    func revertEdits(_ ids: Set<Int>, in host: any WritingPartnerHost) -> Int {
        let text = host.partnerRawText as NSString
        layers.validate(against: text)
        let changes = layers.reverts(for: ids, in: text)
        guard !changes.isEmpty, host.partnerCanEdit, !host.partnerHasMarkedText else {
            onLayersChange?()
            return 0
        }
        cancelFix()
        let reverted = layers.edits.filter { ids.contains($0.id) }
        let selection = host.partnerRawSelection
        let result = EditLayerStack.apply(changes, to: text, caret: selection.location)
        layers.remove(ids)
        for change in changes {
            layers.move(through: change.range, replacement: change.replacement)
            if !marks.isEmpty { moveMarks(through: change.range, replacement: change.replacement, byPerson: false, in: host) }
            formattingDirty = Self.move(ranges: formattingDirty, through: change.range, replacement: change.replacement)
            shortSentenceDirty = Self.move(ranges: shortSentenceDirty, through: change.range, replacement: change.replacement)
            pendingPasteRanges = Self.movePasteRanges(pendingPasteRanges, through: change.range, replacement: change.replacement)
        }
        let rules = reverted.flatMap(\.rules)
        if !rules.isEmpty {
            let voice = WritingPartnerVoice(flavor: host.partnerFlavor)
            var stats = WritingPartnerStats.load(defaults, voice: voice)
            for rule in rules where rule != .spelling { stats.undone(rule) }
            stats.save(defaults, voice: voice)
        }
        let layersReverted = Set(reverted.map(\.layer))
        let actionName = layersReverted.count == 1 ? layersReverted.first!.revertActionName : "Revert Partner Edits"
        host.applyPartnerEdit(newRawText: result.text, rawSelection: NSRange(location: result.caret, length: 0),
                              actionName: actionName)
        onLayersChange?()
        let count = changes.count
        host.partnerAnnounce(count == 1 ? "Reverted 1 edit" : "Reverted \(count) edits")
        return count
    }

    /// A different document in this editor: the layers and the bandleader session belong to the old one.
    func documentDidChange() {
        resetBandleaderSession()
        undoChurn.reset()
        layers.removeAll()
        formattingDirty = []
        shortSentenceDirty = []
        pendingPasteRanges = []
        onLayersChange?()
    }

    // MARK: - Testing Helpers

    /// Resets the current active bandleader's session and clears the active bandleader reference.
    func resetBandleaderSession() {
        activeBandleader?.resetSession()
        activeBandleader = nil
        activeOnDeviceBandleader?.resetSession()
        activeOnDeviceBandleader = nil
    }

    var activeBandleaderForTesting: (any WritingBandleader)? {
        activeBandleader
    }

    /// Uses `bandleader` instead of the factory's. A test bandleader counts as Swash Pro, so
    /// Ghostwrite runs, unless `hasPro` is false: then a stored Ghostwrite runs as Copyedit, as it
    /// does for someone whose Pro has lapsed (#268, GOTCHAS #178).
    func setBandleaderForTesting(_ bandleader: (any WritingBandleader)?, hasPro: Bool = true) {
        self.testingBandleader = bandleader
        self.testingBandleaderHasPro = hasPro
        self.activeBandleader = bandleader
    }

    func setPauseDetectorForTesting(_ detector: WritingPauseDetector) {
        self.pauseDetector = detector
    }

    var sessionMemoryForTesting: BandleaderSessionMemory {
        sessionMemory
    }

    var paragraphVoiceSettingsForTesting: ParagraphVoiceSettings? {
        paragraphVoiceSettings
    }

    @MainActor
    func triggerPauseCheckForTesting(in host: any WritingPartnerHost) {
        evaluatePause(in: host)
    }

    // MARK: Undo

    /// Undoing the partner's step straight away counts against its rules.
    private func observeUndo(_ undoManager: UndoManager?) {
        guard let undoManager, undoManager !== observedUndoManager else { return }
        if let undoObserver { NotificationCenter.default.removeObserver(undoObserver) }
        if let redoObserver { NotificationCenter.default.removeObserver(redoObserver) }
        // Another undo manager is another document: its churn starts again
        if observedUndoManager != nil { undoChurn.reset() }
        observedUndoManager = undoManager
        undoObserver = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidUndoChange, object: undoManager, queue: .main
        ) { [weak self] notification in
            let redoName = (notification.object as? UndoManager)?.redoActionName
            MainActor.assumeIsolated { self?.didUndo(isPartnerStep: Self.isPartnerStep(redoName)) }
        }
        // Redoing a partner step after undoing it is the same back and forth
        redoObserver = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidRedoChange, object: undoManager, queue: .main
        ) { [weak self] notification in
            let undoName = (notification.object as? UndoManager)?.undoActionName
            MainActor.assumeIsolated {
                guard let self, Self.isPartnerStep(undoName) else { return }
                self.noteUndoChurn(caret: self.currentHost?.partnerRawSelection.location ?? 0)
            }
        }
    }

    private nonisolated static func isPartnerStep(_ name: String?) -> Bool {
        name == WritingPartnerDefaults.actionName || name == WritingPartnerDefaults.suggestionActionName
            || name == WritingPartnerDefaults.formattingActionName
    }

    /// Counts an undo or redo of a partner step, and shows the pause reminder once there have been
    /// enough in a short time (`undoChurn`), if it has never been shown.
    private func noteUndoChurn(caret: Int) {
        guard undoChurn.note(), !hasActiveUndoReminder, !WritingPartnerDefaults.undoReminderShown(defaults),
              let host = currentHost else { return }
        WritingPartnerDefaults.setUndoReminderShown(true, defaults)
        hasActiveUndoReminder = true
        let announcement = host.partnerUndoReminderText
        lastAnnouncement = announcement
        let rawLength = (host.partnerRawText as NSString).length
        let targetRect = host.partnerCaretRect(atRaw: min(caret, rawLength))
            ?? CGRect(x: 0, y: 0, width: 2, height: 20)
        host.partnerCanvas?.showUndoReminder(
            at: targetRect,
            text: announcement,
            onPause: { [weak self, weak host] in
                guard let self else { return }
                self.dismissUndoReminder(in: host)
                self.setPaused(true, in: host)
            },
            onDismiss: { [weak self, weak host] in
                self?.dismissUndoReminder(in: host)
            }
        )
        host.partnerAnnounce(announcement)
    }

    private func didUndo(isPartnerStep: Bool) {
        guard isPartnerStep else { return }
        // Undoing a step again after redoing it has no step left to learn from, but still counts
        guard let step = applied.popLast() else {
            noteUndoChurn(caret: currentHost?.partnerRawSelection.location ?? 0)
            return
        }
        // Undoing a spelling fix says not to make that fix again in this document. It doesn't make the
        // word right: it can still be marked, to keep or learn, and the spell checker still knows
        // it's not a word (Keep and Learn Spelling say it is). Other rules learn to fix less, in the
        // voice that made the fix.
        var stats = WritingPartnerStats.load(defaults, voice: step.voice)
        for rule in step.rules where rule != .spelling { stats.undone(rule) }
        stats.save(defaults, voice: step.voice)
        sessionMemory.declineAutoFix(step.spellingWords)
        if let suggestionId = step.bandleaderSuggestionId,
           let kind = step.bandleaderSuggestionKind {
            sessionMemory.dismissWord(step.original, replacement: step.replacement, suggestionId: suggestionId, learn: false)
            reportBandleaderFeedback(JazzTextFeedbackItem(
                suggestionId: suggestionId,
                kind: kind,
                outcome: .undone,
                original: step.original,
                replacement: step.replacement,
                finalText: step.original,
                checkId: step.bandleaderCheckId
            ))
        }
        // Several fixes undone in a short time (#112): a quiet reminder of how to pause for this
        // document or turn the partner off. A single undo is just a word put back.
        noteUndoChurn(caret: step.caretBefore)
        // Undo selects the restored word; put the caret back where the person was typing, after
        // the editor has restyled the change
        let caret = step.caretBefore
        let restored = step.rangeAfter.map { NSRange(location: $0.location, length: (step.original as NSString).length) }
        let isSpelling = !step.spellingWords.isEmpty || step.bandleaderSuggestionKind == .spelling
        DispatchQueue.main.async { [weak self] in
            guard let self, let host = self.currentHost else { return }
            let length = (host.partnerRawText as NSString).length
            host.setPartnerRawSelection(NSRange(location: min(caret, length), length: 0), scrollToVisible: false)
            // The word is back as it was typed, and still not a word: mark it, with Learn Spelling
            if isSpelling, let restored { self.markRestoredWord(in: restored, original: step.original, host: host) }
        }
    }

    /// Marks the misspelt words in `range` once an undo has put `original` back there: the fix is
    /// declined for the session, but the word still isn't one, so it's marked to fix, keep or learn.
    /// Unlike the as-you-type check, the word the caret is in is marked too.
    func markRestoredWord(in range: NSRange, original: String, host: any WritingPartnerHost) {
        guard effectiveMode != .off, !isPaused, host.partnerCanEdit, host.partnerFlavor != .slack,
              WritingPartnerDefaults.suggestions(defaults), WritingPartnerDefaults.spelling(defaults) else { return }
        let raw = host.partnerRawText
        let ns = raw as NSString
        guard NSMaxRange(range) <= ns.length, ns.substring(with: range) == original else { return }
        let edits = PunctuateVoice.unknownWordEdits(
            text: raw, range: range, document: host.partnerDocument(for: raw),
            misspellings: { [weak self, weak host] text, range in
                (host?.partnerMisspellings(in: text, range: range) ?? []).filter {
                    self?.sessionMemory.isKnownWord((text as NSString).substring(with: $0.range)) != true
                }
            }
        ).filter { edit in !marks.contains { NSIntersectionRange($0.range, edit.range).length > 0 } }
        if !edits.isEmpty { addMarks(edits, in: host) }
    }

    /// Add to Dictionary: the word the caret is in (or the selection), when the spell checker doesn't
    /// know it. Nil otherwise, so the menu doesn't offer it.
    func unknownWord(at selection: NSRange, in host: any WritingPartnerHost) -> (range: NSRange, word: String)? {
        let raw = host.partnerRawText
        let ns = raw as NSString
        guard NSMaxRange(selection) <= ns.length else { return nil }
        let word = selection.length > 0 ? selection : PunctuateVoice.word(around: selection, in: ns)
        guard word.length > 1, NSMaxRange(word) <= ns.length else { return nil }
        let text = ns.substring(with: word)
        guard !text.contains(where: { $0.isWhitespace }),
              let missed = host.partnerMisspellings(in: raw, range: word).first, missed.range == word,
              !sessionMemory.isKnownWord(text) else { return nil }
        return (word, text)
    }

    /// Adds `word` to the person's dictionary and takes away any mark on it.
    func addToDictionary(_ word: String, in host: any WritingPartnerHost) {
        host.partnerLearnSpelling(word)
        sessionMemory.learnWord(word)
        let raw = host.partnerRawText as NSString
        let before = marks.count
        marks.removeAll { mark in
            mark.edit.rules.contains(.spelling) && NSMaxRange(mark.range) <= raw.length
                && raw.substring(with: mark.range).caseInsensitiveCompare(word) == .orderedSame
        }
        if marks.count != before {
            if let active = activeMarkID, !marks.contains(where: { $0.id == active }) {
                activeMarkID = nil
                suggestions.removeAll { $0.markID == active }
            }
            refreshMarks(in: host)
        }
    }
}
