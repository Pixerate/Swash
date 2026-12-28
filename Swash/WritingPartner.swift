//
//  WritingPartner.swift
//  Swash
//
//  The writing partner's local tier (#61): small fixes to punctuation and capitals that Swash makes
//  as you type, each one its own undo step. Nothing here touches the network.
//
//  The Punctuate voice looks only at the word you just finished (when you type a space or a
//  punctuation mark after it) or the paragraph you just ended (with a blank line). It never edits
//  the word the caret is in, and never anything inside code, math, HTML, links' addresses, front
//  matter or tables. Each rule learns from you: undoing its fix straight away halves its weight,
//  keeping it raises it, and a rule whose weight falls too low stops.
//

import Foundation
import NaturalLanguage
import Observation
import PixerateMarkdown
import SwiftUI

/// How much the writing partner does (#229): nothing, tidy up, or write with you.
nonisolated enum WritingPartnerMode: String, CaseIterable, Identifiable, Sendable {
    /// The partner is switched off altogether.
    case off
    /// Tidies up as you type: punctuation, spelling, grammar, and Markdown formatting. The default.
    case copyedit
    /// Copyedit, plus the bandleader synthesizes and rewrites prose in place when you pause.
    case ghostwrite

    var id: String { rawValue }

    /// Reads a stored mode, including the levels before #229: `automatic` and `suggest` were both
    /// the partner fixing as you type, so both become Copyedit (Suggest's offers now come from the
    /// separate Suggestions switch).
    init?(rawValue: String) {
        switch rawValue {
        case "off": self = .off
        case "copyedit", "automatic", "suggest": self = .copyedit
        case "ghostwrite": self = .ghostwrite
        default: return nil
        }
    }

    var rawValue: String {
        switch self {
        case .off: return "off"
        case .copyedit: return "copyedit"
        case .ghostwrite: return "ghostwrite"
        }
    }

    var title: String {
        switch self {
        case .off: return "Off"
        case .copyedit: return "Copyedit"
        case .ghostwrite: return "Ghostwrite"
        }
    }

    /// One line on what the level does, for Settings and the first-run introduction.
    var summary: String {
        switch self {
        case .off: return "The writing partner is switched off."
        case .copyedit: return "Tidies up as you type: punctuation, spelling, grammar, and Markdown formatting."
        case .ghostwrite: return "Copyedits, and when you pause, rewrites and fills out what you've written in place."
        }
    }

    /// Whether the partner is on at all.
    var isOn: Bool { self != .off }

    /// The mode the partner actually runs in (#268): Ghostwrite requires Swash Pro, so when Pro
    /// has lapsed or has not loaded yet, it runs as Copyedit without overwriting the saved choice.
    /// Copyedit itself needs Swash Pro or Apple Intelligence (`canCopyedit`): without either the
    /// partner is off, and the saved choice comes back when one of them does.
    func effective(isSubscribed: Bool, canCopyedit: Bool = true) -> WritingPartnerMode {
        guard self != .off, canCopyedit || isSubscribed else { return .off }
        return self == .ghostwrite && !isSubscribed ? .copyedit : self
    }

    /// Why Copyedit can't be chosen here: neither Swash Pro nor Apple Intelligence.
    static var copyeditUnavailableReason: String {
        #if os(macOS)
        "Copyedit needs Apple Intelligence or Swash Pro. Turn on Apple Intelligence in System Settings, or get Swash Pro."
        #else
        "Copyedit needs Apple Intelligence or Swash Pro. Turn on Apple Intelligence in Settings, or get Swash Pro."
        #endif
    }

    /// True when the person chose Ghostwrite, but Swash Pro is not currently active (#268).
    func hasLapsedGhostwrite(isSubscribed: Bool) -> Bool {
        self == .ghostwrite && !isSubscribed
    }

    /// The custom symbol (in the asset catalog) for this mode in menus and toolbars: the Swash
    /// mark with Apple's modifiers, a slash, a checkmark or a sparkle
    /// (`scripts/make_partner_symbols.swift`). Use with `Image(_:)` / `Label(_:image:)`.
    var symbolName: String {
        switch self {
        case .off: return "SwashPartnerOff"
        case .copyedit: return "SwashPartnerCopyedit"
        case .ghostwrite: return "SwashPartnerGhostwrite"
        }
    }

    /// The custom symbol shown in the toolbar when the writing partner is paused for a document.
    static let pausedSymbolName = "SwashPartnerPaused"

    /// Digit used with `⌃⌥⌘` to switch to this mode from menus and hardware keyboards.
    var shortcutDigit: Character {
        switch self {
        case .off: return "0"
        case .copyedit: return "1"
        case .ghostwrite: return "2"
        }
    }

    /// What the bandleader is asked to do on a pause (#229, Pixerate/schemas#87).
    var engagementMode: JazzTextEngagementMode? {
        switch self {
        case .off: return nil
        case .copyedit: return .copyedit
        case .ghostwrite: return .ghostwrite
        }
    }
}

/// Bridges Swash Pro entitlement state and paywall presentation into shared editor/menu views
/// without importing `PixerateStore` or `PixerateAccount` (which `SwashQuickLookExtension` and
/// headless test harnesses do not link, GOTCHAS #82, #119).
@MainActor
@Observable
final class WritingPartnerProBridge {
    static let shared = WritingPartnerProBridge()

    var isSubscribed: Bool = false
    var hasLoadedEntitlements: Bool = false
    @ObservationIgnored var makePaywallSheet: (() -> AnyView)?

    init(
        isSubscribed: Bool = false,
        hasLoadedEntitlements: Bool = false,
        makePaywallSheet: (() -> AnyView)? = nil
    ) {
        self.isSubscribed = isSubscribed
        self.hasLoadedEntitlements = hasLoadedEntitlements
        self.makePaywallSheet = makePaywallSheet
    }

    static func preview(
        isSubscribed: Bool,
        hasLoadedEntitlements: Bool = true,
        makePaywallSheet: (() -> AnyView)? = nil
    ) -> WritingPartnerProBridge {
        WritingPartnerProBridge(
            isSubscribed: isSubscribed,
            hasLoadedEntitlements: hasLoadedEntitlements,
            makePaywallSheet: makePaywallSheet
        )
    }

    /// Returns the effective mode for `stored`, falling back to `.copyedit` when Ghostwrite is
    /// stored without an active Swash Pro subscription.
    func effectiveMode(for stored: WritingPartnerMode) -> WritingPartnerMode {
        stored.effective(isSubscribed: isSubscribed, canCopyedit: canCopyedit)
    }

    /// Whether Copyedit can run: with Swash Pro, or with Apple Intelligence on this device.
    var canCopyedit: Bool {
        isSubscribed || WritingBandleaderFactory.isCopyeditAvailable()
    }

    /// Whether choosing `mode` needs Swash Pro here: Ghostwrite always does, and Copyedit does
    /// without Apple Intelligence. Menus badge it, and choosing it opens the Swash Pro sheet.
    func needsPro(_ mode: WritingPartnerMode) -> Bool {
        switch mode {
        case .off: return false
        case .copyedit: return !canCopyedit
        case .ghostwrite: return !isSubscribed
        }
    }

    /// Attempts to select `newMode` in `defaults`. If `newMode == .ghostwrite` and `!isSubscribed`,
    /// leaves `defaults` untouched, invokes `onPaywall()`, and returns `false`.
    @discardableResult
    func selectMode(
        _ newMode: WritingPartnerMode,
        defaults: UserDefaults = .standard,
        onPaywall: () -> Void
    ) -> Bool {
        if needsPro(newMode) {
            onPaywall()
            return false
        }
        defaults.set(newMode.rawValue, forKey: WritingPartnerDefaults.mode)
        return true
    }

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {}
}

/// What the Partner style preview plays for each level (#229), on macOS and iOS: Off shows the
/// sentence as typed, Copyedit fixes a misspelt word, Ghostwrite rewrites rough notes as prose.
nonisolated struct WritingPartnerPreviewScript: Equatable, Sendable {
    var before: String
    var wrong: String
    var right: String
    var after: String
    /// Whether the partner plays at all (Off doesn't).
    var plays: Bool

    static func script(for level: WritingPartnerMode) -> WritingPartnerPreviewScript {
        switch level {
        case .off: return WritingPartnerPreviewScript(before: "It leaves the odd ", wrong: "wrod", right: "wrod", after: " as you wrote it.", plays: false)
        case .copyedit: return WritingPartnerPreviewScript(before: "It fixes the odd ", wrong: "wrod", right: "word", after: " as you write.", plays: true)
        case .ghostwrite: return WritingPartnerPreviewScript(before: "", wrong: "met sam, budget ok", right: "We met Sam and agreed the budget.", after: "", plays: true)
        }
    }

    var original: String { before + wrong + after }
    var fixed: String { before + right + after }

    var accessibilityLabel: String {
        plays ? "Sample: \(original) becomes \(fixed)" : "Sample: \(original), left as written"
    }
}

/// Which voice the writing partner plays (#105): Punctuate for documents, Chat for Slack messages.
nonisolated enum WritingPartnerVoice: String, CaseIterable, Identifiable, Sendable {
    case punctuate
    case chat

    var id: String { rawValue }

    /// The voice for `flavor`: Slack messages get the Chat voice; other flavours get Punctuate.
    init(flavor: MarkdownFlavor) {
        self = flavor == .slack ? .chat : .punctuate
    }

    var title: String {
        switch self {
        case .punctuate: return "Punctuate"
        case .chat: return "Chat"
        }
    }

    /// How Settings › Writing names the voice for `flavor`.
    static func summary(for flavor: MarkdownFlavor) -> String {
        "\(WritingPartnerVoice(flavor: flavor).title) (\(flavor.displayName))"
    }

    /// What Settings › Writing says about the voice for the current document, in plain words, or
    /// `nil` when it's the usual one (#321). Not a setting: the voice follows the flavour.
    static func settingsNote(for flavor: MarkdownFlavor) -> String? {
        switch WritingPartnerVoice(flavor: flavor) {
        case .punctuate:
            return nil
        case .chat:
            return "In \(flavor.displayName) documents the partner has a lighter touch: it fixes spelling, “i” and contractions, and leaves capitals, full stops and typography as you typed them."
        }
    }

    /// The rules this voice uses.
    var rules: [PunctuationRule] {
        switch self {
        case .punctuate: return PunctuationRule.allCases
        case .chat: return ChatVoice.rules
        }
    }
}

nonisolated enum WritingPartnerDefaults {
    static let mode = "writingPartnerMode"
    /// Optional writing-craft style brief sent to Pixerate during Ghostwrite (#511).
    static let ghostwriteStyle = "writingPartnerGhostwriteStyle"
    static let stats = "writingPartnerStats"
    static let chatStats = "writingPartnerChatStats"
    /// The switch Spelling had before #229. Spelling is now always on while the partner is, and
    /// learns from undo (it doesn't follow macOS's "Correct spelling automatically", #98); the key
    /// is a hidden override for tests, see `spelling(_:)`.
    static let spelling = "writingPartnerSpelling"
    /// Curly quotes (#104): a switch, off unless turned on, because whether people like curly
    /// quotes at all is a matter of taste. Dashes and ellipses have no switch: like the other
    /// rules they're on, and learn from undo.
    static let curlyQuotes = "writingPartnerCurlyQuotes"
    /// The grammar switches before #229 (#111). The rules are now always on and learn from ⌘Z; the
    /// keys are hidden overrides for tests, see `isRuleEnabled`.
    static let doubledWords = "writingPartnerDoubledWords"
    static let aAndAn = "writingPartnerAAndAn"
    static let agreementAndTense = "writingPartnerAgreementAndTense"
    static let missingWords = "writingPartnerMissingWords"
    static let properCapitals = "writingPartnerProperCapitals"
    /// The undo action name of the partner's edits.
    static let actionName = "Punctuation"
    /// The undo action name of the Formatting voice's tidies (#113).
    static let formattingActionName = "Formatting"
    /// How the partner's fixes look: the id of a Flair text treatment (#100).
    static let style = "writingPartnerStyle"
    /// The tab the Mac's Settings window shows (`SettingsView.Tab`'s raw value), so the mode
    /// introduction can open it on Writing (#314).
    static let settingsTabKey = "settingsSelectedTab"
    /// The modes whose introduction (#314) has been shown, comma-separated raw values.
    static let introducedModes = "writingPartnerIntroducedModes"

    static func hasIntroduced(_ mode: WritingPartnerMode, _ defaults: UserDefaults = .standard) -> Bool {
        (defaults.string(forKey: introducedModes) ?? "").split(separator: ",").contains { $0 == mode.rawValue }
    }

    static func markIntroduced(_ mode: WritingPartnerMode, _ defaults: UserDefaults = .standard) {
        guard !hasIntroduced(mode, defaults) else { return }
        let known = (defaults.string(forKey: introducedModes) ?? "").split(separator: ",").map(String.init)
        defaults.set((known + [mode.rawValue]).joined(separator: ","), forKey: introducedModes)
    }
    /// The style when none is chosen: a ribbon curling away under what changed.
    static let defaultStyle = "ribbon-curl"

    static func style(_ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: style) ?? defaultStyle
    }

    static func ghostwriteStyle(_ defaults: UserDefaults = .standard) -> JazzGhostwriteStyle {
        guard let raw = defaults.string(forKey: ghostwriteStyle),
              let parsed = JazzGhostwriteStyle(rawValue: raw) else {
            return .general
        }
        return parsed
    }

    /// Suggestions (#229, from #128's marks): whether fixes the partner isn't sure of (confidence
    /// between `offerThreshold` and `applyThreshold`, or with more than one candidate) are shown as
    /// faint dotted underlines to settle, rather than left alone. Independent of the level; unset,
    /// it's on. The key is #128's, so an existing choice carries over.
    static let suggestions = "writingPartnerMarkUncertain"

    static func suggestions(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: suggestions) == nil ? true : defaults.bool(forKey: suggestions)
    }

    /// Whether VoiceOver hears how many marks a finished paragraph left (#128). Off unless asked for.
    static let announceMarks = "writingPartnerAnnounceMarks"

    static func announceMarks(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: announceMarks)
    }

    /// The undo action name of the partner's structural suggestions.
    static let suggestionActionName = "Suggestion"
    static func statsKey(for voice: WritingPartnerVoice) -> String {
        switch voice {
        case .punctuate: return stats
        case .chat: return chatStats
        }
    }

    static func statsKey(for flavor: MarkdownFlavor) -> String {
        statsKey(for: WritingPartnerVoice(flavor: flavor))
    }

    static func curlyQuotes(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: curlyQuotes)
    }

    /// Whether spelling runs. Settings has no switch since #229, so this is on unless a test or
    /// automation turns it off (what the system spell checker corrects depends on the Mac);
    /// `adoptLearnedDefaults` clears a person's old choice once.
    static func spelling(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: spelling) == nil ? true : defaults.bool(forKey: spelling)
    }

    /// The old per-rule keys, honoured like `spelling` for tests and cleared once on upgrade.
    private static func hiddenSwitch(_ key: String, _ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }

    /// Whether `rule` runs at all (#229). Everything is on and learns from ⌘Z ("What It Has
    /// Learned"), except curly quotes, a matter of taste with its own switch under Typography.
    static func isRuleEnabled(_ rule: PunctuationRule, _ defaults: UserDefaults = .standard) -> Bool {
        switch rule {
        case .curlyQuotes: return curlyQuotes(defaults)
        case .spelling: return spelling(defaults)
        case .doubledWords: return hiddenSwitch(doubledWords, defaults)
        case .aAndAn: return hiddenSwitch(aAndAn, defaults)
        case .agreementAndTense: return hiddenSwitch(agreementAndTense, defaults)
        case .missingWords: return hiddenSwitch(missingWords, defaults)
        case .properCapitals: return hiddenSwitch(properCapitals, defaults)
        default:
            return rule.isFormatting ? hiddenSwitch(formattingKey(rule), defaults) : true
        }
    }

    /// Marker recorded once the switches removed in #229 have been cleared.
    static let learnedDefaultsAdopted = "writingPartnerLearnedDefaultsAdopted"

    /// Clears, once, the Spelling, Grammar, Formatting and "Also in Source view" switches that
    /// Settings no longer shows (#229), so a rule someone once turned off isn't left off with no
    /// way to see it. From then on every rule is on and learns from ⌘Z.
    static func adoptLearnedDefaults(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: learnedDefaultsAdopted) else { return }
        let keys = [spelling, doubledWords, aAndAn, agreementAndTense, missingWords, formattingInSource]
            + FormattingVoice.rules.map(formattingKey)
        keys.forEach(defaults.removeObject(forKey:))
        defaults.set(true, forKey: learnedDefaultsAdopted)
    }

    /// The Formatting voice's switches before #229 (#113): hidden overrides, see `isRuleEnabled`.
    static func formattingKey(_ rule: PunctuationRule) -> String { "writingPartnerFormat-\(rule.rawValue)" }

    /// The "Also in Source view" switch before #229. The Formatting voice now tidies in Source view
    /// too whenever the partner is on; the key is kept only so `adoptLearnedDefaults` can clear it.
    static let formattingInSource = "writingPartnerFormattingInSource"

    /// Whether Quick Note offers a tidy-up on pause or save (#108), with Pixerate. Unset, it's on.
    static let quickNoteTidy = "writingPartnerQuickNoteTidy"
    /// The undo action name of an accepted Quick Note tidy-up (#108).
    static let tidyActionName = "Tidy"
    /// Whether the first-run introduction note has been shown (#112).
    static let introShown = "writingPartnerIntroShown"
    /// Whether the quiet reminder on the first undone partner fix has been shown (#112).
    static let undoReminderShown = "writingPartnerUndoReminderShown"
    /// Marker recorded once existing-install migration has run (#112).
    static let installMigrated = "writingPartnerInstallMigrated"

    /// Preference keys written by Swash prior to #112. If any is present when `writingPartnerMode`
    /// is unset and `installMigrated` is false, this is an upgrade of an existing install whose
    /// partner was off, so its `.off` setting is preserved.
    private static let existingInstallKeys: [String] = [
        "SUHasLaunchedBefore",
        "suppressDefaultAppPrompt",
        "defaultMarkdownFlavor",
        "markdownFlavor",
        "showOutline",
        "showMenuBarExtra",
        stats,
        chatStats,
        spelling,
        curlyQuotes,
        doubledWords,
        aAndAn,
        agreementAndTense,
        missingWords,
        style,
        quickNoteTidy,
        "writingFocusMode",
        "writingFocusUnit",
        "writingTypewriterScrolling",
        "editorTypographyFont",
        "editorTypographyTextSize",
        "editorTypographyLineWidth",
        "editorTypographyTheme",
        "agentToolsEnabled",
        "agentBridgePort",
    ]

    static func quickNoteTidy(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: quickNoteTidy) == nil ? true : defaults.bool(forKey: quickNoteTidy)
    }

    static func introShown(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: introShown)
    }

    static func setIntroShown(_ shown: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(shown, forKey: introShown)
    }

    static func undoReminderShown(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: undoReminderShown)
    }

    static func setUndoReminderShown(_ shown: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(shown, forKey: undoReminderShown)
    }

    /// Preserves an existing install's setting on upgrade (#112). Before #112, an untouched
    /// install had no `writingPartnerMode` key and defaulted to `.off`; a new install has no
    /// prior Swash keys and defaults to Copyedit. A level stored before #229 (`automatic`,
    /// `suggest`) is rewritten as Copyedit.
    @discardableResult
    static func migrateExistingInstall(_ defaults: UserDefaults = .standard) -> WritingPartnerMode {
        let resolved = migrateMode(defaults)
        adoptLearnedDefaults(defaults)
        return resolved
    }

    private static func migrateMode(_ defaults: UserDefaults) -> WritingPartnerMode {
        if let raw = defaults.string(forKey: mode), let stored = WritingPartnerMode(rawValue: raw) {
            if raw != stored.rawValue { defaults.set(stored.rawValue, forKey: mode) }
            defaults.set(true, forKey: installMigrated)
            return stored
        }
        if defaults.bool(forKey: installMigrated) {
            return .copyedit
        }
        let isUpgrade = existingInstallKeys.contains { defaults.object(forKey: $0) != nil }
        let resolved: WritingPartnerMode = isUpgrade ? .off : .copyedit
        defaults.set(resolved.rawValue, forKey: mode)
        defaults.set(true, forKey: installMigrated)
        return resolved
    }

    /// The raw level stored in `defaults` (defaulting to Copyedit), before Swash Pro gating (#268).
    static func storedMode(_ defaults: UserDefaults = .standard) -> WritingPartnerMode {
        defaults.string(forKey: mode).flatMap(WritingPartnerMode.init(rawValue:)) ?? .copyedit
    }

    /// A new install has the partner on in Copyedit (#112, #229); an explicit choice or migrated
    /// upgrade setting takes precedence. Without Swash Pro, a stored `.ghostwrite` resolves to
    /// `.copyedit` without modifying `defaults` (#268).
    static func mode(_ defaults: UserDefaults = .standard) -> WritingPartnerMode {
        storedMode(defaults).effective(isSubscribed: WritingBandleaderFactory.isPixerateAvailable(),
                                       canCopyedit: WritingBandleaderFactory.isCopyeditAvailable())
    }

    /// Effective mode for runtime behaviour (#268): `.ghostwrite` runs as `.copyedit` without
    /// Swash Pro, without overwriting `UserDefaults`, so Ghostwrite returns once entitlements load
    /// or Pro is renewed.
    static func effectiveMode(
        _ defaults: UserDefaults = .standard,
        hasPro: Bool = WritingBandleaderFactory.isPixerateAvailable()
    ) -> WritingPartnerMode {
        storedMode(defaults).effective(isSubscribed: hasPro, canCopyedit: WritingBandleaderFactory.isCopyeditAvailable())
    }

    /// Who answers when the person pauses (#101). Not a choice: Pixerate when signed in (signing in
    /// is the opt-in, GOTCHAS #77), otherwise the limited on-device tier where Apple Intelligence is
    /// available (#102), otherwise nothing. A subscriber never gets less than a free user.
    static func provider(_ defaults: UserDefaults = .standard) -> WritingPartnerProvider {
        if WritingBandleaderFactory.isPixerateAvailable() { return .pixerate }
        return WritingBandleaderFactory.isOnDeviceAvailable() ? .onDevice : .none
    }
}

/// One thing the Punctuate voice fixes.
nonisolated enum PunctuationRule: String, CaseIterable, Codable, Sendable {
    /// `i` → `I`, `i'm` → `I'm`.
    case pronounI
    /// `dont` → `don't`, `im` → `I'm`.
    case contraction
    /// A capital letter to start a sentence.
    case sentenceCase
    /// A full stop or question mark at the end of a line.
    case terminalPunctuation
    /// A misspelt word, as the system's spell checker would autocorrect it (`becuase` → `because`).
    case spelling
    /// Words always written in capitals: `ok` → `OK`.
    case capitals
    /// Days, months, languages/nationalities, and proper nouns: `monday` → `Monday`, `paris` → `Paris`.
    case properCapitals
    /// A comma before `but` when it joins two clauses: "It works, but it's slow".
    case clauseComma
    /// A comma before `and` when it joins two clauses: "I finished the draft, and I sent it to Sam".
    case clauseCommaAnd
    /// A comma before `or` when it joins two clauses: "You can stay here, or you can come with us".
    case clauseCommaOr
    /// A comma before `so` when it joins two clauses: "It was late, so we went home".
    case clauseCommaSo
    /// A comma before `yet` when it joins two clauses: "He tried hard, yet he missed the train".
    case clauseCommaYet
    /// A comma before `for` when it joins two clauses: "We stayed indoors, for the storm was fierce".
    case clauseCommaFor
    /// A comma after a sentence-opening interjection, conjunctive adverb, or direct address:
    /// "Yes, that's right", "However, we…", "Thanks, John".
    case openingComma
    /// A comma after a greeting before a name: "Hi, Sam".
    case greetingComma
    /// Run-on sentences and comma splices fixed on a pause (#261).
    case runOnSentences
    /// Accidental doubled words (`the the` → `the`), keeping deliberate ones (`had had`, `that that`).
    case doubledWords
    /// `a` and `an` before a vowel or consonant sound (`a apple` → `an apple`, `an user` → `a user`).
    case aAndAn
    /// Subject and verb agreement (`the results shows`) and tense slips (`walked in and says`).
    case agreementAndTense
    /// A missing small word (`went the shop` → `went to the shop`).
    case missingWords
    /// Straight quotes (`"…"`, `'…'`, `don't`) become curly (`“…”`, `‘…’`, `don’t`).
    case curlyQuotes
    /// `--` becomes an en dash (`–`) and `---` an em dash (`—`) in prose.
    case dashes
    /// `...` becomes an ellipsis (`…`).
    case ellipses
    /// Formatting voice (#113): one bullet per list, consistent indentation, ordered lists renumbered.
    case formatLists
    /// Formatting voice: a space after `#`, no closing `#`s or full stop on a heading.
    case formatHeadings
    /// Formatting voice: blank lines around blocks, runs of spaces between words, trailing spaces.
    case formatSpacing
    /// Formatting voice: a code span or emphasis that splits a word wraps the whole word, and spaces
    /// just inside `** … **` that kept it from being bold go.
    case formatSpans
    /// Formatting voice: one emphasis marker (`*` or `_`) per document.
    case formatEmphasis
    /// Formatting voice: `[]`, `[ ]`, `[X]` at the start of a list item become `- [ ]` and `- [x]`.
    case formatTasks
    /// Formatting voice: table columns realigned once the caret leaves the table.
    case formatTables
    /// Formatting voice: a bare URL on its own becomes an autolink.
    case formatLinks
    /// Formatting voice, Copyedit's auto-formatting (#229): a short title line on its own, followed
    /// by the text it introduces, becomes a heading.
    case formatTitleLines
    /// Pause-tier suggestion (#267): unmatched opening quotes or brackets, or mis-curled closing quotes.
    case unmatchedMarks
    /// Pause-tier suggestion: one or two stray characters from a key next to the stop typed after
    /// the end of a sentence (`itself./` → `itself.`).
    case strayCharacters

    /// Curly quotes, dashes and ellipses: style, not correction. The strip-and-restore eval and the
    /// voice tests leave them out; in the app, curly quotes has a switch and the others are learned.
    var isTypography: Bool { self == .curlyQuotes || self == .dashes || self == .ellipses }

    /// The Formatting voice's rules (#113): they tidy Markdown, not words, so the Punctuate voice's
    /// tests and the strip-and-restore eval leave them out.
    var isFormatting: Bool { FormattingVoice.rules.contains(self) }

    /// Pause-only suggestion rules (#267) that are excluded from bandleader voice state and strip-and-restore eval.
    var isSuggestionOnly: Bool { self == .unmatchedMarks || self == .strayCharacters }

    /// The four grammar rules (#111): always on (#229) and learn from ⌘Z.
    var isGrammar: Bool {
        self == .doubledWords || self == .aAndAn || self == .agreementAndTense || self == .missingWords
    }

    /// Grammar rules decided on a pause by the bandleader (#111).
    var isPauseTierGrammar: Bool {
        self == .agreementAndTense || self == .missingWords
    }

    var title: String {
        switch self {
        case .pronounI: return "Capital I"
        case .contraction: return "Apostrophes"
        case .sentenceCase: return "Capitals at the start of sentences"
        case .terminalPunctuation: return "Full stops and question marks"
        case .spelling: return "Spelling"
        case .capitals: return "Capitals in OK"
        case .properCapitals: return "Capitals in names, days and months"
        case .clauseComma: return "Commas before “but”"
        case .clauseCommaAnd: return "Commas before “and”"
        case .clauseCommaOr: return "Commas before “or”"
        case .clauseCommaSo: return "Commas before “so”"
        case .clauseCommaYet: return "Commas before “yet”"
        case .clauseCommaFor: return "Commas before “for”"
        case .openingComma: return "Commas after opening words and names"
        case .greetingComma: return "Commas in greetings"
        case .runOnSentences: return "Run-on sentences"
        case .doubledWords: return "Doubled words"
        case .aAndAn: return "A and an"
        case .agreementAndTense: return "Agreement and tense"
        case .missingWords: return "Missing words"
        case .curlyQuotes: return "Curly quotes"
        case .dashes: return "Dashes"
        case .ellipses: return "Ellipses"
        case .formatLists: return "Lists"
        case .formatHeadings: return "Headings"
        case .formatSpacing: return "Spacing"
        case .formatSpans: return "Emphasis and code markers"
        case .formatEmphasis: return "One emphasis style"
        case .formatTasks: return "Task boxes"
        case .formatTables: return "Table columns"
        case .formatLinks: return "Bare links"
        case .formatTitleLines: return "Title lines as headings"
        case .unmatchedMarks: return "Unmatched quotes and brackets"
        case .strayCharacters: return "Stray characters after a full stop"
        }
    }

    /// An example of the rule's fix, for Settings › Writing.
    var example: String? {
        switch self {
        case .formatLists: return "1.First, 1. 3. 2. → 1. First, 1. 2. 3."
        case .formatHeadings: return "#Heading → # Heading"
        case .formatSpacing: return "hello  world → hello world"
        case .formatSpans: return "`hell`o → `hello`, ** hi ** → **hi**"
        case .formatEmphasis: return "_this_ and *that* → *this* and *that*"
        case .formatTasks: return "- [] → - [ ]"
        case .formatTables: return "Columns lined up"
        case .formatLinks: return "https://… → <https://…>"
        case .formatTitleLines: return "Next steps → ## Next steps"
        case .unmatchedMarks: return "He said “hello. → He said “hello.”"
        case .strayCharacters: return "itself./ → itself."
        default: return nil
        }
    }
}

/// A fix to the raw Markdown: replace `range` with `replacement`. `rules` are the rules it applies
/// (a word can get an apostrophe and a capital at once); undoing it counts against each of them.
nonisolated struct PunctuationEdit: Equatable, Sendable {
    var range: NSRange
    var replacement: String
    var rules: [PunctuationRule]
}

/// What the partner learned: a weight per rule, raised when you keep a fix and halved when you undo it.
nonisolated struct WritingPartnerStats: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var kept = 0
        var undone = 0
        var weight = 1.0
    }

    var rules: [String: Entry] = [:]

    /// Below this, a rule stops (two undos in a row from the start).
    static let minimumWeight = 0.3

    func weight(_ rule: PunctuationRule) -> Double { rules[rule.rawValue]?.weight ?? 1 }
    func isActive(_ rule: PunctuationRule) -> Bool { weight(rule) >= Self.minimumWeight }
    /// Whether the partner has used `rule` in this voice: a fix you kept or undid. Settings lists
    /// only these as learned rules (#313).
    func hasUsed(_ rule: PunctuationRule) -> Bool { rules[rule.rawValue] != nil }

    mutating func kept(_ rule: PunctuationRule) {
        var entry = rules[rule.rawValue] ?? Entry()
        entry.kept += 1
        entry.weight = min(2, entry.weight * 1.1)
        rules[rule.rawValue] = entry
    }

    mutating func undone(_ rule: PunctuationRule) {
        var entry = rules[rule.rawValue] ?? Entry()
        entry.undone += 1
        entry.weight *= 0.5
        rules[rule.rawValue] = entry
    }

    static func load(_ defaults: UserDefaults = .standard, voice: WritingPartnerVoice = .punctuate) -> WritingPartnerStats {
        guard let data = defaults.data(forKey: WritingPartnerDefaults.statsKey(for: voice)),
              let stats = try? JSONDecoder().decode(WritingPartnerStats.self, from: data) else { return WritingPartnerStats() }
        return stats
    }

    static func load(_ defaults: UserDefaults = .standard, flavor: MarkdownFlavor) -> WritingPartnerStats {
        load(defaults, voice: WritingPartnerVoice(flavor: flavor))
    }

    func toVoiceState(spellingOn: Bool = true) -> JazzTextVoiceState {
        var voiceRules: [String: JazzTextVoiceStats] = [:]
        var totalKept = 0
        var totalUndone = 0

        // The bandleader's voice state is the Punctuate voice's: formatting and local suggestion-only
        // rules aren't part of its schema
        for rule in PunctuationRule.allCases where !rule.isFormatting && !rule.isSuggestionOnly {
            let key = Self.schemaRuleKey(for: rule)
            let entry = rules[rule.rawValue]
            let kept = entry?.kept ?? 0
            let undone = entry?.undone ?? 0
            totalKept += kept
            totalUndone += undone
            voiceRules[key] = JazzTextVoiceStats(kept: kept, undone: undone)
        }

        return JazzTextVoiceState(
            voice: .punctuate,
            strength: 1.0,
            kept: totalKept,
            undone: totalUndone,
            rules: voiceRules
        )
    }

    static func schemaRuleKey(for rule: PunctuationRule) -> String {
        switch rule {
        case .pronounI: return "pronoun-i"
        case .contraction: return "contraction"
        case .sentenceCase: return "sentence-case"
        case .terminalPunctuation: return "end-stop"
        case .spelling: return "spelling"
        case .capitals: return "capitals"
        case .properCapitals: return "proper-capitals"
        case .clauseComma: return "clause-comma"
        case .clauseCommaAnd: return "clause-comma-and"
        case .clauseCommaOr: return "clause-comma-or"
        case .clauseCommaSo: return "clause-comma-so"
        case .clauseCommaYet: return "clause-comma-yet"
        case .clauseCommaFor: return "clause-comma-for"
        case .openingComma: return "opening-comma"
        case .greetingComma: return "greeting-comma"
        case .runOnSentences: return "run-on-sentences"
        case .doubledWords: return "doubled-words"
        case .aAndAn: return "a-and-an"
        case .agreementAndTense: return "agreement-and-tense"
        case .missingWords: return "missing-words"
        case .curlyQuotes: return "curly-quotes"
        case .dashes: return "dashes"
        case .ellipses: return "ellipses"
        case .formatLists: return "format-lists"
        case .formatHeadings: return "format-headings"
        case .formatSpacing: return "format-spacing"
        case .formatSpans: return "format-spans"
        case .formatEmphasis: return "format-emphasis"
        case .formatTasks: return "format-tasks"
        case .formatTables: return "format-tables"
        case .formatLinks: return "format-links"
        case .formatTitleLines: return "format-title-lines"
        case .unmatchedMarks: return "unmatched-marks"
        case .strayCharacters: return "stray-characters"
        }
    }
    func save(_ defaults: UserDefaults = .standard, voice: WritingPartnerVoice = .punctuate) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: WritingPartnerDefaults.statsKey(for: voice))
        }
    }

    func save(_ defaults: UserDefaults = .standard, flavor: MarkdownFlavor) {
        save(defaults, voice: WritingPartnerVoice(flavor: flavor))
    }
}

/// The Chat voice (#105): a light touch for Slack messages. Fixes apostrophes (`dont` → `don't`),
/// capital `I` and spelling, while leaving lowercase starts, message ends, `ok`, `lol` and other
/// chat conventions, `:shortcode:` emoji, and Slack syntax (`<@user>`, `<#channel>`, `<!here>`,
/// `<url|label>`, `*bold*`, `_italic_`, `~strike~` markers) alone.
/// The page that says what the writing partner sends and why (#322), built on the site from
/// `docs/writing-partner-privacy.md`.
nonisolated enum WritingPartnerPrivacy {
    static let url = URL(string: "https://swash.pixerate.com/privacy/writing-partner/")!

    /// `sentence` followed by an inline link to the privacy page, for a settings footer.
    static func footer(_ sentence: String, link: String = "What’s sent and why") -> AttributedString {
        var text = AttributedString(sentence + " ")
        var linkText = AttributedString(link)
        linkText.link = url
        text.append(linkText)
        return text
    }
}

nonisolated enum ChatVoice {
    /// The rules the Chat voice plays: the editor's `chat` profile (`TextMechanicsOptions.Profile.chat`)
    /// keeps chat shorthand, Slack syntax and lowercase starts, and runs no typography.
    static let rules: [PunctuationRule] = [.pronounI, .contraction, .spelling]
}

/// The fast-tier text duet protocol (#61): computes local edits and checked ranges at word and
/// sentence boundaries in raw-Markdown UTF-16 offsets, independent of AppKit/UIKit so it can move
/// to a shared package and run on iOS as well as macOS.
nonisolated protocol WritingPartner: Sendable {
    /// The fixes to make after the person typed the character at `boundary` (raw-Markdown UTF-16
    /// offset; the caret is just after it). `document` is `text` parsed in `flavor`.
    func edits(
        text: String,
        boundary: Int,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        enterEndedLine: Bool?,
        isActive: (PunctuationRule) -> Bool,
        spellingCorrection: ((_ word: String, _ range: NSRange, _ text: String) -> String?)?
    ) -> [PunctuationEdit]

    /// What the voice looks at for the boundary at `boundary`: the word before it, or the line it
    /// ends when it's a newline. Nil when that isn't prose, so there's nothing to show as checked.
    func checkedRange(text: String, boundary: Int, document: MarkdownDocument) -> NSRange?
}

/// The Punctuate voice: the editor package's text mechanics checks (`TextMechanics` in
/// PixerateMarkdown, Pixerate/editor#892), with Swash's rules, flavours and spell checker. The
/// rules themselves live in the editor, so every Pixerate editor fixes text the same way.
nonisolated struct PunctuateVoice: WritingPartner, Sendable {
    init() {}

    func edits(
        text: String,
        boundary: Int,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        enterEndedLine: Bool? = nil,
        isActive: (PunctuationRule) -> Bool = { _ in true },
        spellingCorrection: ((_ word: String, _ range: NSRange, _ text: String) -> String?)? = nil
    ) -> [PunctuationEdit] {
        Self.edits(
            text: text,
            boundary: boundary,
            document: document,
            flavor: flavor,
            enterEndedLine: enterEndedLine,
            isActive: isActive,
            spellingCorrection: spellingCorrection
        )
    }

    func checkedRange(text: String, boundary: Int, document: MarkdownDocument) -> NSRange? {
        Self.checkedRange(text: text, boundary: boundary, document: document)
    }

    /// The fixes to make after the person typed the character at `boundary` (raw-Markdown UTF-16
    /// offset; the caret is just after it). `document` is `text` parsed in `flavor`.
    static func edits(
        text: String,
        boundary: Int,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        enterEndedLine: Bool? = nil,
        isActive: (PunctuationRule) -> Bool = { _ in true },
        spellingCorrection: ((_ word: String, _ range: NSRange, _ text: String) -> String?)? = nil,
        tagger: @escaping TextMechanicsTagger = TextMechanics.naturalLanguageTagger
    ) -> [PunctuationEdit] {
        withoutActuallyEscaping(isActive) { isActive in
            let ns = text as NSString
            if flavor != .slack, boundary >= 0, boundary < ns.length,
               GrammarVoice.insideUnclosedHTMLOrImage(before: boundary, ns: ns) {
                return []
            }
            let options = TextMechanicsOptions(
                profile: flavor == .slack ? .chat : .prose,
                enabled: { isActive(PunctuationRule($0)) },
                enterEndedLine: enterEndedLine,
                spelling: spellingCorrection,
                tagger: tagger
            )
            var baseEdits = TextMechanics.edits(at: boundary, in: text, document: document, options: options).map {
                PunctuationEdit(range: $0.range, replacement: $0.replacement, rules: $0.checks.map(PunctuationRule.init))
            }
            if flavor != .slack {
                baseEdits = filterInfinitiveClauseCommaFalsePositives(baseEdits, boundary: boundary, ns: ns)
            }
            if isActive(.contraction), boundary >= 0, boundary < ns.length {
                let typed = ns.character(at: boundary)
                if isWordBoundary(typed) || typed == 0x0A {
                    baseEdits = filterImmediateItsFalsePositives(baseEdits, ns: ns, tagger: tagger)
                    var extraEdits = contextualContractions(
                        ns: ns,
                        boundary: boundary,
                        document: document,
                        flavor: flavor,
                        enterEndedLine: enterEndedLine,
                        priorEdits: baseEdits,
                        tagger: tagger
                    )
                    if isActive(.curlyQuotes) && flavor != .slack {
                        for index in extraEdits.indices {
                            let curled = extraEdits[index].replacement.replacingOccurrences(of: "'", with: "’")
                            if curled != extraEdits[index].replacement {
                                extraEdits[index].replacement = curled
                                if !extraEdits[index].rules.contains(.curlyQuotes) {
                                    extraEdits[index].rules.append(.curlyQuotes)
                                }
                            }
                        }
                    }
                    baseEdits.append(contentsOf: extraEdits)
                }
            }
            let grammarEdits = GrammarVoice.edits(
                text: text,
                boundary: boundary,
                document: document,
                flavor: flavor,
                baseEdits: baseEdits,
                isActive: isActive
            )
            var merged = GrammarVoice.merge(baseEdits: baseEdits, grammarEdits: grammarEdits)
            if flavor != .slack, isActive(.properCapitals), boundary >= 0, boundary < ns.length {
                let properEdits = ProperCapitals.edits(
                    ns: ns,
                    boundary: boundary,
                    document: document,
                    flavor: flavor,
                    priorEdits: merged,
                    curlyQuotes: isActive(.curlyQuotes),
                    tagger: tagger
                )
                if !properEdits.isEmpty {
                    merged = GrammarVoice.merge(baseEdits: merged, grammarEdits: properEdits)
                }
            }
            if flavor != .slack, isActive(.formatSpacing) {
                let isFrench = PunctuationSpacing.isFrench(in: text)
                let spacingEdits = PunctuationSpacing.typingEdits(
                    at: boundary,
                    ns: ns,
                    document: document,
                    isFrench: isFrench
                )
                merged = PunctuationSpacing.merge(spacingEdits, into: merged)
            }
            if flavor != .slack,
               boundary >= 0,
               boundary < ns.length,
               ns.character(at: boundary) == 0x0A,
               isActive(.terminalPunctuation),
               merged.contains(where: { $0.rules.contains(.doubledWords) }),
               merged.contains(where: { $0.rules.contains(.terminalPunctuation) }) {
                var adjustedNS = ns
                var adjustedBoundary = boundary
                let grammarApplied = merged
                    .filter { $0.rules.contains(.doubledWords) }
                    .sorted { $0.range.location > $1.range.location }
                for edit in grammarApplied where NSMaxRange(edit.range) <= adjustedBoundary {
                    adjustedNS = adjustedNS.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
                    adjustedBoundary += (edit.replacement as NSString).length - edit.range.length
                }
                let adjustedText = adjustedNS as String
                let adjustedDoc = MarkdownDocument.parse(adjustedText, flavor: flavor)
                let recheck = TextMechanics.edits(
                    at: adjustedBoundary,
                    in: adjustedText,
                    document: adjustedDoc,
                    options: TextMechanicsOptions(
                        profile: .prose,
                        enabled: { $0 == .terminalPunctuation },
                        enterEndedLine: enterEndedLine,
                        spelling: nil,
                        tagger: tagger
                    )
                )
                if recheck.isEmpty {
                    merged = merged.compactMap { edit in
                        guard edit.rules.contains(.terminalPunctuation) else { return edit }
                        var copy = edit
                        copy.rules.removeAll { $0 == .terminalPunctuation }
                        return copy.rules.isEmpty ? nil : copy
                    }
                }
            }
            return merged
        }
    }

    /// What the voice looks at for the boundary at `boundary`: the word before it, or the line it
    /// ends when it's a newline. Nil when that isn't prose, so there's nothing to show as checked.
    static func checkedRange(text: String, boundary: Int, document: MarkdownDocument) -> NSRange? {
        TextMechanics.checkedRange(at: boundary, in: text, document: document)
    }

    /// Characters that end a word: space, tab and sentence punctuation.
    static func isWordBoundary(_ c: unichar) -> Bool { TextMechanics.isBoundary(c) }

    /// Letters and apostrophes.
    static func isWordCharacter(_ c: unichar) -> Bool { TextMechanics.isWordCharacter(c) }
}

nonisolated extension PunctuationRule {
    /// Swash's rule for one of the editor's checks. The raw values stay Swash's own: they key
    /// the weights people's partners have already learned.
    init(_ check: TextMechanicsCheck) {
        switch check {
        case .pronounI: self = .pronounI
        case .contractions: self = .contraction
        case .sentenceCase: self = .sentenceCase
        case .terminalPunctuation: self = .terminalPunctuation
        case .capitals: self = .capitals
        case .clauseComma: self = .clauseComma
        case .clauseCommaAnd: self = .clauseCommaAnd
        case .clauseCommaOr: self = .clauseCommaOr
        case .clauseCommaSo: self = .clauseCommaSo
        case .clauseCommaYet: self = .clauseCommaYet
        case .clauseCommaFor: self = .clauseCommaFor
        case .openingComma: self = .openingComma
        case .greetingComma: self = .greetingComma
        case .spelling: self = .spelling
        case .curlyQuotes: self = .curlyQuotes
        case .dashes: self = .dashes
        case .ellipses: self = .ellipses
        }
    }
}

/// One edit the partner's cursor plays out (#878): it selects `range` (whole words, in the text
/// before the fix) and types `replacement` over it, as a person would retype a word. Each is its
/// own undo step; undoing it counts against `rules`, and tells the spell checker `spellingWords`
/// are words.
nonisolated struct PartnerEdit: Equatable, Sendable {
    var range: NSRange
    /// The text `range` held when the fix was worked out: the edit is played only if it's still there.
    var original: String
    var replacement: String
    var rules: [PunctuationRule]
    var spellingWords: [String]
    var actionName: String? = nil
    var bandleaderSuggestionId: String? = nil
    var bandleaderSuggestionKind: JazzTextSuggestionKind? = nil
    var bandleaderCheckId: String? = nil
    /// Played at once rather than typed: a tidy across lines (a table, a blank line) isn't a word.
    var playsInstantly = false
    /// Other words it could be, when the partner can't choose (#128): such a fix is never made at
    /// once, only marked or offered.
    var alternatives: [String] = []
    /// How sure the partner is, when it said (the pause tier's corrections).
    var confidence: Double? = nil
    /// Which of the session's edit layers it belongs to once made (#229): Ghostwrite for prose the
    /// bandleader rewrote in place, Copyedit for everything else.
    var layer: PartnerEditLayer = .copyedit
    /// Optional explicit raw-Markdown caret offset after committing a coalesced multi-span edit.
    var caretAfter: Int? = nil
    /// A word the spell checker doesn't know (`PunctuateVoice.unknownWordEdits`): marked in place of
    /// the system's red underline, which is hidden while Suggestions are on (#315).
    var isUnknownWord = false
}

/// Where one of the voice's edits landed in the fixed text, and what it did.
nonisolated struct PartnerMark: Equatable, Sendable {
    var range: NSRange
    var rules: [PunctuationRule]
    /// The word a spelling fix replaced.
    var spellingWord: String?
}

nonisolated extension PunctuateVoice {
    /// The fix that turns `old` into `new`, as whole-word edits from left to right. `marks` say where
    /// the voice's edits landed in `new`, so each edit carries the rules that made it.
    static func partnerEdits(from old: NSString, to new: NSString, marks: [PartnerMark]) -> [PartnerEdit] {
        let (changedBefore, changedAfter) = changedRanges(from: old, to: new)
        // Widen each change to the words it touches, and merge changes in the same word
        var pairs: [(before: NSRange, after: NSRange)] = []
        for (before, after) in zip(changedBefore, changedAfter) {
            let pair = (word(around: before, in: old), word(around: after, in: new))
            if let last = pairs.last, pair.0.location <= NSMaxRange(last.before) {
                pairs[pairs.count - 1] = (NSUnionRange(last.before, pair.0), NSUnionRange(last.after, pair.1))
            } else {
                pairs.append(pair)
            }
        }
        return pairs.map { before, after in
            let touching = marks.filter { $0.range.location <= NSMaxRange(after) && NSMaxRange($0.range) >= after.location }
            var rules: [PunctuationRule] = []
            for rule in touching.flatMap(\.rules) where !rules.contains(rule) { rules.append(rule) }
            let original = old.substring(with: before)
            let spelling = touching.compactMap(\.spellingWord).filter { original.contains($0) }
            return PartnerEdit(range: before, original: original, replacement: new.substring(with: after),
                               rules: rules, spellingWords: spelling)
        }
    }

    /// What the voice would have fixed in `range` of `text` had it been typed with the partner on,
    /// plus words the spell checker doesn't know and couldn't correct, as edits to offer rather than
    /// make: text typed before Copyedit was turned on, or a typo with no sure correction (`fasdfe`).
    /// The word the caret is in or touching is left alone: it's still being typed. Before the caret,
    /// only boundaries in `focus` (a sentence edited in the middle) are looked at again.
    /// `misspellings` gives the words the spell checker doesn't know in a range, with its guesses.
    static func reviewEdits(
        text: String,
        range paragraphRange: NSRange,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        caret: Int?,
        focus: NSRange? = nil,
        isActive: (PunctuationRule) -> Bool,
        spellingCorrection: ((_ word: String, _ range: NSRange, _ text: String) -> String?)?,
        misspellings: ((_ text: String, _ range: NSRange) -> [(range: NSRange, guesses: [String])])?,
        tagger: @escaping TextMechanicsTagger = TextMechanics.naturalLanguageTagger
    ) -> [PartnerEdit] {
        let raw = text as NSString
        let range = NSIntersectionRange(paragraphRange, NSRange(location: 0, length: raw.length))
        guard range.length > 0 else { return [] }
        let activeWord = caret.flatMap { caret -> NSRange? in
            guard caret >= range.location, caret <= NSMaxRange(range) else { return nil }
            return word(around: NSRange(location: caret, length: 0), in: raw)
        }
        let isFree = { (edit: NSRange, taken: [NSRange]) -> Bool in
            if let activeWord, edit.location <= NSMaxRange(activeWord), NSMaxRange(edit) >= activeWord.location { return false }
            return taken.allSatisfy { NSIntersectionRange($0, edit).length == 0 && !NSEqualRanges($0, edit) }
        }

        // The voice at each boundary (the line end after the paragraph included), all on the text as
        // it is: one parse of the document, so a whole document can be reviewed when Copyedit is
        // turned on. Fixes that overlap one found earlier are dropped.
        var fixes: [PunctuationEdit] = []
        let end = min(NSMaxRange(range) + 1, raw.length)
        var boundary = range.location + 1
        while boundary < end {
            defer { boundary += 1 }
            let c = raw.character(at: boundary)
            let before = raw.character(at: boundary - 1)
            // A stop after a closing quote or bracket (`"How its found".`) ends a clause too
            let afterClosingMark = boundary >= 2 && (before == 0x22 || before == 0x201D || before == 0x29 || before == 0x5D)
                && isWordCharacter(raw.character(at: boundary - 2))
            guard isWordBoundary(c) || c == 0x0A, isWordCharacter(before) || afterClosingMark else { continue }
            if let activeWord, boundary <= NSMaxRange(activeWord) {
                // Before the caret only in `focus`, the sentence just edited (the as-you-type voice
                // only looks behind each boundary as it's typed); never in the caret's own word
                let inFocus = focus.map { NSLocationInRange(boundary, $0) } ?? false
                guard inFocus, boundary < activeWord.location else { continue }
            }
            let edits = Self.edits(text: text, boundary: boundary, document: document, flavor: flavor,
                                   enterEndedLine: c == 0x0A ? true : nil, isActive: isActive,
                                   spellingCorrection: spellingCorrection, tagger: tagger)
            for edit in edits where NSMaxRange(edit.range) <= raw.length
                && NSLocationInRange(edit.range.location, NSRange(location: range.location, length: range.length + 1))
                && !fixes.contains(where: { NSIntersectionRange($0.range, edit.range).length > 0 || $0.range.location == edit.range.location }) {
                fixes.append(edit)
            }
        }
        var working = raw
        var marks: [PartnerMark] = []
        for edit in fixes.sorted(by: { $0.range.location > $1.range.location }) {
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
        }
        var found: [PartnerEdit] = []
        for edit in partnerEdits(from: raw, to: working, marks: marks)
        where !edit.rules.isEmpty && isFree(edit.range, found.map(\.range))
            // A misspelling that recurs in the document is the person's word, not a typo (#98)
            && !(edit.rules == [.spelling] && edit.spellingWords.contains {
                ContextSpelling.recursAsOwnWord($0, correction: edit.replacement, in: raw)
            }) {
            // Ranked for the per-paragraph cap (`PartnerMarks.maxPerParagraph`): a misspelling the
            // checker could correct first, then an unknown word, then capitals and apostrophes
            var edit = edit
            edit.confidence = edit.rules.contains(.spelling) ? 0.6 : 0.5
            found.append(edit)
        }

        // Words the spell checker doesn't know and the voice left alone: offered with its guesses
        if isActive(.spelling), let misspellings {
            for edit in unknownWordEdits(text: text, range: range, document: document, misspellings: misspellings)
            where isFree(edit.range, found.map(\.range)) {
                found.append(edit)
            }
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    /// The words in `range` of `text` the spell checker doesn't know, as edits to offer: its first
    /// guess as the replacement and up to two more as alternatives. One it has no guess for
    /// (`qwzxv`) is still offered, with itself as the replacement, so it can be marked. Code,
    /// identifiers and a misspelling that recurs in the document (the person's word, #98) are skipped.
    static func unknownWordEdits(
        text: String,
        range: NSRange,
        document: MarkdownDocument,
        misspellings: (_ text: String, _ range: NSRange) -> [(range: NSRange, guesses: [String])]
    ) -> [PartnerEdit] {
        let raw = text as NSString
        var edits: [PartnerEdit] = []
        for (wordRange, guesses) in misspellings(text, range) {
            guard NSMaxRange(wordRange) <= raw.length, wordRange.length > 1,
                  GrammarVoice.isProseRange(wordRange, in: raw, document: document),
                  !ProperCapitals.isIdentifierOrDomainToken(wordRange: wordRange, in: raw) else { continue }
            let original = raw.substring(with: wordRange)
            guard !ContextSpelling.recursAsOwnWord(original, correction: guesses.first, in: raw) else { continue }
            var candidates: [String] = []
            for guess in guesses where guess != original && !guess.contains(" ") && !candidates.contains(guess) {
                candidates.append(guess)
            }
            edits.append(PartnerEdit(range: wordRange, original: original, replacement: candidates.first ?? original,
                                     rules: [.spelling], spellingWords: [original],
                                     alternatives: Array(candidates.dropFirst().prefix(2)), confidence: 0.55,
                                     isUnknownWord: true))
        }
        return edits
    }

    /// The sentence around `location` in `ns`, within `paragraph`: from after the stop before it
    /// (or the line's start) to its own stop and any closing quotes (or the line's end).
    static func sentenceRange(around location: Int, in ns: NSString, within paragraph: NSRange) -> NSRange {
        let lower = max(0, paragraph.location)
        let upper = min(ns.length, NSMaxRange(paragraph))
        let isStop = { (c: unichar) in c == 0x2E || c == 0x3F || c == 0x21 }
        let isSpace = { (c: unichar) in c == 0x20 || c == 0x09 }
        let isClosing = { (c: unichar) in c == 0x22 || c == 0x201D || c == 0x2019 || c == 0x29 || c == 0x5D }
        var start = min(max(location, lower), upper)
        while start > lower {
            let c = ns.character(at: start - 1)
            if c == 0x0A { break }
            if isSpace(c) {
                var k = start - 2
                if k >= lower, isClosing(ns.character(at: k)) { k -= 1 }
                if k >= lower, isStop(ns.character(at: k)) { break }
            }
            start -= 1
        }
        while start < upper, isSpace(ns.character(at: start)) { start += 1 }
        var end = min(max(location, start), upper)
        while end < upper {
            let c = ns.character(at: end)
            if c == 0x0A { break }
            end += 1
            guard isStop(c) else { continue }
            while end < upper, isClosing(ns.character(at: end)) || isStop(ns.character(at: end)) { end += 1 }
            if end == upper || isSpace(ns.character(at: end)) || ns.character(at: end) == 0x0A { break }
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    /// `range` widened to the whole words it touches (a full stop added after a word takes the word).
    static func word(around range: NSRange, in text: NSString) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        while start > 0, isWordCharacter(text.character(at: start - 1)) { start -= 1 }
        while end < text.length, isWordCharacter(text.character(at: end)) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// Where `new` differs from `old`: each run of changed characters, as ranges in both.
    static func changedRanges(from old: NSString, to new: NSString) -> (before: [NSRange], after: [NSRange]) {
        // Trim the common prefix and suffix, then diff what's left character by character
        let limit = min(old.length, new.length)
        var prefix = 0
        while prefix < limit, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < limit - prefix, old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        // When a duplicate word + space was removed ("the the " → "the "), let suffix claim the trailing space so
        // the change sits adjacent to the surviving word ("the" + " the" → "the") rather than stranding a trailing space.
        while prefix > 0, !isWordCharacter(old.character(at: prefix - 1)),
              old.length - prefix - suffix > 0,
              old.character(at: old.length - 1 - suffix) == old.character(at: prefix - 1) {
            prefix -= 1
            suffix += 1
        }
        let oldMiddle = (0..<(old.length - prefix - suffix)).map { old.character(at: prefix + $0) }
        let newMiddle = (0..<(new.length - prefix - suffix)).map { new.character(at: prefix + $0) }
        let difference = newMiddle.difference(from: oldMiddle)
        var removed = IndexSet()
        var inserted = IndexSet()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        // Pair each run of changes in the old text with the run at the same place in the new one
        var before: [NSRange] = []
        var after: [NSRange] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < oldMiddle.count || newIndex < newMiddle.count {
            if !removed.contains(oldIndex) && !inserted.contains(newIndex), oldIndex < oldMiddle.count, newIndex < newMiddle.count {
                oldIndex += 1
                newIndex += 1
                continue
            }
            let oldStart = oldIndex
            let newStart = newIndex
            while removed.contains(oldIndex) { oldIndex += 1 }
            while inserted.contains(newIndex) { newIndex += 1 }
            if oldIndex == oldStart && newIndex == newStart { break }
            before.append(NSRange(location: prefix + oldStart, length: oldIndex - oldStart))
            after.append(NSRange(location: prefix + newStart, length: newIndex - newStart))
        }
        return (before, after)
    }

    // MARK: Shared Clause Helpers

    struct ClauseToken: Equatable, Sendable {
        var text: String
        var lower: String
        var range: NSRange
    }

    private static let inversionVerbs: Set<String> = [
        "is", "are", "am", "was", "were", "isn't", "aren't", "wasn't", "weren't", "ain't",
        "do", "does", "did", "don't", "doesn't", "didn't",
        "can", "could", "will", "would", "shall", "should", "may", "might", "must",
        "can't", "couldn't", "won't", "wouldn't", "shan't", "shouldn't", "mustn't",
        "have", "has", "had", "haven't", "hasn't", "hadn't",
    ]

    // MARK: - Short-Sentence Pause Punctuation (#263)

    private enum ShortSentenceClassification: Equatable {
        case excluded
        case highConfidence(isQuestion: Bool)
        case lowConfidence(isQuestion: Bool)
    }

    static func endsWithSentencePunctuation(_ text: String) -> Bool {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trailingClosers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "*", "_", "~"]
        while let last = trimmed.last, trailingClosers.contains(last) {
            trimmed.removeLast()
        }
        guard let last = trimmed.last else { return false }
        return last == "." || last == "?" || last == "!" || last == "…"
    }

    static func isGreetingOrSignOff(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",.!"))
            .lowercased()
        let normalized = trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !normalized.isEmpty else { return false }
        if greetingAndSignOffPhrases.contains(normalized) { return true }
        let words = normalized.split(separator: " ")
        guard (1...3).contains(words.count), let first = words.first else { return false }
        return greetingAndSignOffOpeners.contains(String(first))
    }

    static func isShortSentenceCandidate(
        _ text: String,
        taggerOverride: (([ClauseToken], String) -> [NLTag?])? = nil
    ) -> Bool {
        classifyShortSentence(text, taggerOverride: taggerOverride) != .excluded
    }

    /// Evaluates 1–3 word unpunctuated prose paragraphs bounded by blank lines and punctuated
    /// prose paragraphs on both sides (#263). Only runs after Enter or moving the caret off the line.
    static func shortSentencePauseEdits(
        text: String,
        document: MarkdownDocument,
        flavor: MarkdownFlavor = .github,
        caret: Int? = nil,
        targetRanges: [NSRange]? = nil,
        isActive: (PunctuationRule) -> Bool = { _ in true },
        taggerOverride: (([ClauseToken], String) -> [NLTag?])? = nil
    ) -> (automatic: [PartnerEdit], suggestions: [PartnerEdit]) {
        guard flavor != .slack, isActive(.terminalPunctuation) else { return ([], []) }
        let ns = text as NSString
        let blocks = document.root.children
        guard blocks.count >= 3 else { return ([], []) }

        var automatic: [PartnerEdit] = []
        var suggestions: [PartnerEdit] = []

        for index in 1 ..< (blocks.count - 1) {
            let block = blocks[index]
            guard case .paragraph = block.kind else { continue }
            let prev = blocks[index - 1]
            let next = blocks[index + 1]
            guard case .paragraph = prev.kind, case .paragraph = next.kind else { continue }

            let lineRange = FormattingVoice.lineSpan(of: block.range, in: ns)
            if let targetRanges {
                let touched = targetRanges.contains { r in
                    if r.length == 0 {
                        return r.location >= lineRange.location && r.location <= NSMaxRange(lineRange)
                    }
                    return NSIntersectionRange(r, lineRange).length > 0
                }
                guard touched else { continue }
            }

            // Only punctuate after Enter or moving the caret off the candidate line
            if let caret, caret >= lineRange.location && caret <= NSMaxRange(lineRange) {
                continue
            }

            guard FormattingVoice.hasBlankLine(between: prev, and: block, ns: ns),
                  FormattingVoice.hasBlankLine(between: block, and: next, ns: ns) else { continue }

            guard endsWithSentencePunctuation(ns.substring(with: prev.range)),
                  endsWithSentencePunctuation(ns.substring(with: next.range)) else { continue }

            let rawLine = ns.substring(with: lineRange)
            guard !rawLine.contains("\n") else { continue }
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  !FormattingVoice.isBrokenListOrTaskLine(lineRange, in: ns, under: block) else { continue }

            // Find the end of the last non-whitespace character on the line
            var lineEnd = NSMaxRange(lineRange)
            while lineEnd > lineRange.location {
                let c = ns.character(at: lineEnd - 1)
                if c == 0x20 || c == 0x09 { lineEnd -= 1 } else { break }
            }
            guard lineEnd > lineRange.location,
                  let lastScalar = Unicode.Scalar(ns.character(at: lineEnd - 1)),
                  CharacterSet.alphanumerics.contains(lastScalar) else { continue }

            var wordStart = lineEnd
            while wordStart > lineRange.location, isWordCharacter(ns.character(at: wordStart - 1)) {
                wordStart -= 1
            }
            let tailWordRange = NSRange(location: wordStart, length: lineEnd - wordStart)
            guard tailWordRange.length > 0,
                  TextMechanics.isProse(tailWordRange, ns: ns, document: document),
                  !GrammarVoice.insideUnclosedSpan(before: wordStart, ns: ns),
                  GrammarVoice.node(at: lineEnd - 1, in: document).kind == .text else { continue }

            let classification = classifyShortSentence(trimmed, taggerOverride: taggerOverride)
            let isQuestion: Bool
            let confidence: Double
            let isAutomatic: Bool
            switch classification {
            case .excluded:
                continue
            case .highConfidence(let q):
                isQuestion = q
                confidence = 0.90
                isAutomatic = true
            case .lowConfidence(let q):
                isQuestion = q
                confidence = 0.65
                isAutomatic = false
            }

            let mark = isQuestion ? "?" : "."
            let editRange = word(around: NSRange(location: lineEnd, length: 0), in: ns)
            guard editRange.length > 0, NSMaxRange(editRange) <= ns.length else { continue }
            let original = ns.substring(with: editRange)
            let edit = PartnerEdit(
                range: editRange,
                original: original,
                replacement: original + mark,
                rules: [.terminalPunctuation],
                spellingWords: [],
                confidence: confidence
            )
            if isAutomatic {
                automatic.append(edit)
            } else {
                suggestions.append(edit)
            }
        }
        return (automatic, suggestions)
    }

    private static func classifyShortSentence(
        _ text: String,
        taggerOverride: (([ClauseToken], String) -> [NLTag?])? = nil
    ) -> ShortSentenceClassification {
        let trimmed = stripLeadingQuoteMarkers(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("://"),
              !trimmed.hasPrefix("www."),
              !isGreetingOrSignOff(trimmed) else { return .excluded }
        if let first = trimmed.first, first == "#" || first == "`" || first == "$" || first == "<" || first == "-" || first == "*" || first == "+" {
            return .excluded
        }

        let tokens = clauseTokens(in: trimmed)
        guard (1...3).contains(tokens.count) else { return .excluded }

        let phrase = tokens.map(\.lower).joined(separator: " ")
        if shortEllipticalQuestions.contains(phrase) {
            return .highConfidence(isQuestion: true)
        }
        if shortConversationalStatements.contains(phrase) {
            return .highConfidence(isQuestion: false)
        }

        if tokens.count >= 2 {
            let first = tokens[0].lower
            let second = tokens[1].lower
            if inversionVerbs.contains(first), invertedQuestionSubjects.contains(second) {
                return .highConfidence(isQuestion: true)
            }
            if shortWhOpeners.contains(first),
               inversionVerbs.contains(second) || second == "'s" || second == "'re" {
                return .highConfidence(isQuestion: true)
            }
            if shortWhContractions.contains(first) {
                return .highConfidence(isQuestion: true)
            }
            if shortSubjectContractions.contains(first) {
                return .highConfidence(isQuestion: false)
            }
            if shortSentenceSubjects.contains(first),
               isFiniteVerbOrContraction(tokens[1], in: trimmed, tokens: tokens, index: 1, taggerOverride: taggerOverride) {
                return .highConfidence(isQuestion: false)
            }
        }

        if tokens.count == 1, lowConfidenceSingleWordReplies.contains(tokens[0].lower) {
            return .lowConfidence(isQuestion: false)
        }

        if (2...3).contains(tokens.count),
           tokens.dropFirst().contains(where: { $0.text.first?.isLowercase == true }),
           isBareVerbOrParticipleOpener(tokens[0], in: trimmed, tokens: tokens, taggerOverride: taggerOverride) {
            return .lowConfidence(isQuestion: false)
        }

        return .excluded
    }

    private static func isFiniteVerbOrContraction(
        _ token: ClauseToken,
        in clause: String,
        tokens: [ClauseToken],
        index: Int,
        taggerOverride: (([ClauseToken], String) -> [NLTag?])?
    ) -> Bool {
        if shortFiniteVerbs.contains(token.lower) || shortVerbContractions.contains(token.lower) {
            return true
        }
        let tags = lexicalTags(for: tokens, in: clause, taggerOverride: taggerOverride)
        return index < tags.count && tags[index] == .verb
    }

    private static func isBareVerbOrParticipleOpener(
        _ token: ClauseToken,
        in clause: String,
        tokens: [ClauseToken],
        taggerOverride: (([ClauseToken], String) -> [NLTag?])?
    ) -> Bool {
        if shortBareVerbOpeners.contains(token.lower) { return true }
        let tags = lexicalTags(for: tokens, in: clause, taggerOverride: taggerOverride)
        return !tags.isEmpty && tags[0] == .verb
    }

    private static let greetingAndSignOffOpeners: Set<String> = [
        "hi", "hello", "hey", "dear", "thanks", "thank", "cheers",
        "regards", "sincerely", "yours", "love"
    ]

    private static let greetingAndSignOffPhrases: Set<String> = [
        "hi", "hello", "hey", "dear", "good morning", "good afternoon", "good evening",
        "thanks", "thank you", "many thanks", "thanks again", "cheers",
        "best", "best regards", "kind regards", "warm regards", "regards",
        "sincerely", "yours", "yours truly", "yours sincerely", "yours faithfully",
        "love", "take care", "talk soon", "all the best", "warmly", "best wishes",
        "xo", "xoxo", "bye", "goodbye", "see you", "see ya", "later"
    ]

    private static let shortEllipticalQuestions: Set<String> = [
        "why not", "how so", "what now", "what next", "where to", "who else", "what else", "since when", "for what"
    ]

    private static let shortWhOpeners: Set<String> = ["who", "what", "when", "where", "why", "how"]

    private static let shortWhContractions: Set<String> = [
        "who's", "what's", "when's", "where's", "why's", "how's"
    ]

    private static let invertedQuestionSubjects: Set<String> = [
        "i", "you", "we", "they", "he", "she", "it", "that", "this", "there", "these", "those"
    ]

    private static let shortConversationalStatements: Set<String> = [
        "very true", "so true", "quite true", "too true", "how true",
        "fair enough", "good point", "fair point", "good call", "nice catch", "good catch",
        "makes sense", "sounds good", "sounds right", "sounds fair", "looks good", "looks right",
        "seems right", "seems fair",
        "not yet", "not quite", "not really", "not at all", "not anymore",
        "not necessarily", "not always", "not here", "not now", "not today",
        "of course", "no doubt", "no wonder", "no problem", "no worries", "never mind",
        "all good", "all set", "all done",
        "i agree", "i disagree", "i think so", "i hope so", "i suppose so", "i guess so", "i doubt it",
        "me too", "me neither", "same here"
    ]

    private static let shortSentenceSubjects: Set<String> = [
        "i", "you", "we", "they", "he", "she", "it",
        "that", "this", "these", "those", "there", "here",
        "nothing", "everything", "something", "anything",
        "everyone", "everybody", "someone", "somebody", "nobody"
    ]

    private static let shortSubjectContractions: Set<String> = [
        "it's", "that's", "this's", "there's", "here's",
        "i'm", "we're", "you're", "they're", "he's", "she's",
        "i've", "we've", "you've", "they've",
        "i'll", "we'll", "you'll", "they'll", "he'll", "she'll", "it'll",
        "i'd", "we'd", "you'd", "they'd", "he'd", "she'd", "it'd"
    ]

    private static let shortVerbContractions: Set<String> = [
        "don't", "doesn't", "didn't", "won't", "wouldn't", "can't", "couldn't", "shouldn't",
        "isn't", "aren't", "wasn't", "weren't", "hasn't", "haven't", "hadn't"
    ]

    private static let shortFiniteVerbs: Set<String> = [
        "is", "are", "was", "were", "am", "be", "have", "has", "had",
        "do", "does", "did", "can", "could", "will", "would", "shall", "should", "may", "might", "must",
        "agree", "agreed", "works", "worked", "helps", "helped", "changed", "matters", "mattered",
        "seems", "seemed", "looks", "looked", "feels", "felt", "sounds", "sounded",
        "makes", "made", "takes", "took", "goes", "went", "comes", "came",
        "knows", "knew", "thinks", "thought", "wants", "wanted", "needs", "needed",
        "means", "meant", "shows", "showed", "tried", "tries", "failed", "fails",
        "passed", "passes", "ran", "runs", "stopped", "started", "happened", "happens",
        "exists", "exist", "depends", "differs", "varies", "holds", "stands",
        "remains", "stays", "continues", "fits", "counts"
    ]

    private static let lowConfidenceSingleWordReplies: Set<String> = [
        "agreed", "exactly", "indeed", "true", "certainly", "definitely", "absolutely",
        "obviously", "clearly", "probably", "possibly", "hopefully", "fortunately", "unfortunately",
        "surprisingly", "interestingly", "understandably", "apparently", "presumably", "evidently",
        "maybe", "perhaps", "done", "sorted", "fixed", "resolved", "confirmed", "noted",
        "understood", "received", "welcome", "perfect", "great", "brilliant", "wonderful",
        "awesome", "excellent", "fantastic", "amazing", "right", "correct", "wrong", "false",
        "impossible", "unlikely", "doubtful", "wait", "stop", "continue", "proceed"
    ]

    private static let shortBareVerbOpeners: Set<String> = [
        "check", "see", "note", "remember", "consider", "keep", "try", "use", "avoid", "skip",
        "ignore", "watch", "mind", "read", "look", "ask", "tell", "give", "take", "make",
        "let", "leave", "start", "stop", "wait", "hold", "run", "build", "test", "verify",
        "confirm", "update", "fix", "clean", "move", "add", "remove", "delete", "drop",
        "open", "close", "save", "send", "almost", "nearly", "barely", "hardly", "worth",
        "still", "already", "just", "simply", "merely", "only", "mostly", "largely", "partly"
    ]

    private static func stripLeadingQuoteMarkers(_ text: String) -> String {
        var idx = text.startIndex
        while idx < text.endIndex, text[idx] == " " || text[idx] == "\t" || text[idx] == ">" {
            idx = text.index(after: idx)
        }
        return String(text[idx...])
    }

    static func clauseTokens(in text: String) -> [ClauseToken] {
        let ns = text as NSString
        var tokens: [ClauseToken] = []
        var i = 0
        while i < ns.length {
            let c = ns.character(at: i)
            if c == 0x5C, i + 1 < ns.length {
                i += 2
                continue
            }
            // Emit a placeholder token for inline code or inline math so the following word cannot shift into slot 1
            if c == 0x60 {
                let start = i
                var ticks = 0
                while i < ns.length, ns.character(at: i) == 0x60 { ticks += 1; i += 1 }
                while i < ns.length {
                    if ns.character(at: i) == 0x60 {
                        var run = 0
                        while i < ns.length, ns.character(at: i) == 0x60 { run += 1; i += 1 }
                        if run == ticks { break }
                    } else {
                        i += 1
                    }
                }
                tokens.append(ClauseToken(text: "`", lower: "`", range: NSRange(location: start, length: i - start)))
                continue
            }
            if c == 0x24 {
                let start = i
                i += 1
                while i < ns.length {
                    let inner = ns.character(at: i)
                    if inner == 0x5C, i + 1 < ns.length { i += 2; continue }
                    if inner == 0x24 { i += 1; break }
                    i += 1
                }
                tokens.append(ClauseToken(text: "$", lower: "$", range: NSRange(location: start, length: i - start)))
                continue
            }
            if c == 0x5D, i + 1 < ns.length, ns.character(at: i + 1) == 0x28 {
                i += 2
                var depth = 1
                while i < ns.length, depth > 0 {
                    let inner = ns.character(at: i)
                    if inner == 0x5C { i += 2; continue }
                    if inner == 0x28 { depth += 1 } else if inner == 0x29 { depth -= 1 }
                    i += 1
                }
                continue
            }
            if isWordCharacter(c) {
                var start = i
                while i < ns.length, isWordCharacter(ns.character(at: i)) { i += 1 }
                var end = i
                while start < end, ns.character(at: start) == 0x27 || ns.character(at: start) == 0x2019 { start += 1 }
                while end > start, ns.character(at: end - 1) == 0x27 || ns.character(at: end - 1) == 0x2019 { end -= 1 }
                if end > start {
                    let range = NSRange(location: start, length: end - start)
                    let raw = ns.substring(with: range)
                    let lower = raw.replacingOccurrences(of: "’", with: "'").lowercased()
                    tokens.append(ClauseToken(text: raw, lower: lower, range: range))
                }
                continue
            }
            i += 1
        }
        return tokens
    }

    private static func lexicalTags(
        for tokens: [ClauseToken],
        in text: String,
        taggerOverride: (([ClauseToken], String) -> [NLTag?])?
    ) -> [NLTag?] {
        if let taggerOverride {
            let overridden = taggerOverride(tokens, text)
            if overridden.count == tokens.count {
                return overridden
            }
        }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        return tokens.map { token in
            if token.lower == "`" || token.lower == "$" { return nil }
            guard let strRange = Range(token.range, in: text) else { return nil }
            return tagger.tag(at: strRange.lowerBound, unit: .word, scheme: .lexicalClass).0
        }
    }

    // MARK: - Contextual Contractions (itsBefore, won't, let's)

    private struct LineWordToken {
        let range: NSRange
        let text: String
        var lower: String { text.lowercased() }
    }

    private static let purePrepositionsForIts: Set<String> = [
        "in", "on", "at", "of", "for", "with", "by", "from", "to", "into", "onto", "upon",
        "without", "within", "through", "throughout", "over", "under", "between", "among",
        "against", "despite", "during", "per", "via", "toward", "towards", "around", "about",
        "across", "behind", "beside", "besides", "beyond", "inside", "outside", "near", "past",
        "underneath",
    ]

    private static let clauseStartersForIts: Set<String> = [
        "if", "when", "whenever", "where", "wherever", "while", "because", "since", "though",
        "although", "unless", "until", "once", "that", "whether", "and", "but", "or", "so",
        "yet", "as", "than", "how", "why", "after", "before",
        "think", "thinks", "thought", "know", "knows", "knew", "believe", "believes", "believed",
        "feel", "feels", "felt", "hope", "hopes", "hoped", "say", "says", "said",
        "see", "sees", "saw", "find", "finds", "found", "mean", "means", "meant",
        "guess", "guesses", "guessed", "suppose", "supposes", "supposed",
        "assume", "assumes", "assumed", "agree", "agrees", "agreed",
        "ensure", "ensures", "ensured", "realize", "realizes", "realized",
        "realise", "realises", "realised", "notice", "notices", "noticed",
        "sure", "glad", "afraid", "happy", "sorry", "certain", "clear", "obvious", "true",
        "likely", "unlikely", "maybe", "perhaps", "yes", "no", "well", "now", "then",
        "also", "still", "even", "actually", "honestly", "basically", "clearly", "obviously",
        "fortunately", "unfortunately", "hopefully", "apparently", "evidently", "presumably",
        "probably", "possibly", "certainly", "definitely", "surely", "really", "truly",
    ]

    private static let nominalizedOrSuperlativeAdjectives: Set<String> = [
        "own", "best", "worst", "first", "last", "most", "least", "next", "only", "main",
        "whole", "entire", "total", "original", "opposite", "default", "maximum", "minimum",
        "average", "ideal", "prime", "good", "cool",
    ]

    private static let subordinatingConjunctionsForIts: Set<String> = [
        "that", "when", "where", "while", "if", "whether", "because", "since", "though",
        "although", "unless", "until", "once", "than", "how", "why",
    ]

    private static let nominativeSubjectPronouns: Set<String> = [
        "i", "you", "he", "she", "it", "we", "they", "there",
        "we've", "weve", "we’ve", "i'm", "im", "i’m", "i've", "ive", "i’ve",
        "i'd", "id", "i’d", "i'll", "ill", "i’ll", "you're", "youre", "you’re",
        "you've", "youve", "you’ve", "you'd", "youd", "you’d", "you'll", "youll", "you’ll",
        "they're", "theyre", "they’re", "they've", "theyve", "they’ve",
        "they'd", "theyd", "they’d", "they'll", "theyll", "they’ll",
        "he's", "hes", "he’s", "she's", "shes", "she’s", "it's", "there's", "theres", "there’s",
    ]

    private static let postPredicateAdverbs: Set<String> = [
        "now", "already", "enough", "yet", "still", "too", "though", "instead", "here", "there",
    ]

    private static let comparativeAdjectivesForIts: Set<String> = [
        "harder", "easier", "better", "worse", "more", "less", "faster", "slower",
        "simpler", "cleaner", "safer", "clearer", "shorter", "longer", "smaller",
        "bigger", "higher", "lower",
    ]

    private static let wontBlockingPreceders: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "my", "your", "his", "her", "its",
        "our", "their", "whose", "customary", "usual", "old", "common", "habitual", "daily",
        "of", "in", "by", "as", "with", "for", "from", "to",
        "is", "are", "am", "was", "were", "be", "been", "being",
        "he's", "hes", "he’s", "she's", "shes", "she’s", "it's", "it’s",
        "you're", "youre", "you’re", "we're", "we’re", "they're", "theyre", "they’re",
        "i'm", "im", "i’m",
    ]

    private static let letsDiscourseStarters: Set<String> = [
        "ok", "okay", "well", "so", "now", "then", "first", "next", "instead", "otherwise",
        "anyway", "meanwhile", "hey", "alright", "please", "yes", "no",
    ]

    private static let letsInterveningAdverbs: Set<String> = [
        "just", "also", "always", "still", "first", "quickly",
    ]

    private static let nonBareInfinitiveFiniteForms: Set<String> = [
        "is", "are", "am", "was", "were", "has", "had", "does", "did",
    ]

    private static let closedSVerbsOrPronouns: Set<String> = [
        "is", "was", "has", "does", "us", "yes", "this", "his",
    ]

    private static let clauseCommaRules: Set<PunctuationRule> = [
        .clauseComma, .clauseCommaAnd, .clauseCommaOr, .clauseCommaSo, .clauseCommaYet, .clauseCommaFor
    ]

    /// Drops clause-comma edits when the verb at `boundary` is an infinitive (`"to <verb>"`),
    /// such as `"an account or an internet connection to get"`.
    private static func filterInfinitiveClauseCommaFalsePositives(
        _ edits: [PunctuationEdit],
        boundary: Int,
        ns: NSString
    ) -> [PunctuationEdit] {
        guard boundary > 0, boundary <= ns.length else { return edits }
        var wordStart = boundary
        while wordStart > 0, isWordCharacter(ns.character(at: wordStart - 1)) {
            wordStart -= 1
        }
        guard wordStart < boundary else { return edits }
        var prevEnd = wordStart
        while prevEnd > 0, ns.character(at: prevEnd - 1) == 0x20 || ns.character(at: prevEnd - 1) == 0x09 {
            prevEnd -= 1
        }
        var prevStart = prevEnd
        while prevStart > 0, isWordCharacter(ns.character(at: prevStart - 1)) {
            prevStart -= 1
        }
        guard prevStart < prevEnd else { return edits }
        let prevWord = ns.substring(with: NSRange(location: prevStart, length: prevEnd - prevStart)).lowercased()
        guard prevWord == "to" else { return edits }
        return edits.filter { edit in
            edit.rules.allSatisfy { !clauseCommaRules.contains($0) }
        }
    }

    /// Drops false-positive `its` → `it's` edits from `TextMechanics.itsBefore` when `NLTagger`
    /// mis-tags an `-s` plural-noun/3sg-verb homograph (e.g. `"whether its fixes"`) as `.verb`.
    private static func filterImmediateItsFalsePositives(
        _ edits: [PunctuationEdit],
        ns: NSString,
        tagger: TextMechanicsTagger
    ) -> [PunctuationEdit] {
        edits.compactMap { edit in
            guard edit.rules.contains(.contraction) else { return edit }
            let raw = ns.substring(with: edit.range)
            let repLower = edit.replacement.lowercased()
            guard raw.lowercased() == "its", repLower == "it's" || repLower == "it’s" else {
                return edit
            }
            let afterSpace = NSMaxRange(edit.range)
            guard afterSpace + 1 < ns.length, ns.character(at: afterSpace) == 0x20 else {
                return edit
            }
            var wordEnd = afterSpace + 1
            while wordEnd < ns.length, isWordCharacter(ns.character(at: wordEnd)) {
                wordEnd += 1
            }
            guard wordEnd > afterSpace + 1 else { return edit }
            let nextRange = NSRange(location: afterSpace + 1, length: wordEnd - (afterSpace + 1))
            let nextLower = ns.substring(with: nextRange).lowercased()
            guard nextLower.hasSuffix("s"),
                  !nextLower.hasSuffix("ss"),
                  !nextLower.hasSuffix("ous"),
                  !closedSVerbsOrPronouns.contains(nextLower) else {
                return edit
            }
            let lineStart = lineStartLocation(before: edit.range.location, in: ns)
            let line = ns.substring(with: NSRange(location: lineStart, length: wordEnd - lineStart))
            let tags = tagger(line)
            guard let tag = tagAtOffset(nextRange.location - lineStart, in: tags), tag == .verb else {
                return edit
            }
            return withoutContraction(edit, raw: raw)
        }
    }

    /// `edit` without its `its` → `it's` change: only the capital, if it brought one, or nothing.
    private static func withoutContraction(_ edit: PunctuationEdit, raw: String) -> PunctuationEdit? {
        guard edit.rules.contains(.sentenceCase) else { return nil }
        var kept = edit
        kept.replacement = raw.prefix(1).uppercased() + raw.dropFirst()
        kept.rules.removeAll { $0 == .contraction }
        return kept.rules.isEmpty ? nil : kept
    }

    /// Runs `itsBefore`, `wontContraction`, and `letsContraction` at a word boundary or newline.
    private static func contextualContractions(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        enterEndedLine: Bool?,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> [PunctuationEdit] {
        var out: [PunctuationEdit] = []
        if let edit = itsBefore(
            ns: ns,
            boundary: boundary,
            document: document,
            enterEndedLine: enterEndedLine,
            priorEdits: priorEdits,
            tagger: tagger
        ) {
            out.append(edit)
        }
        if let edit = itsFromContraction(
            ns: ns,
            boundary: boundary,
            document: document,
            priorEdits: priorEdits + out,
            tagger: tagger
        ) {
            out.append(edit)
        }
        if let edit = wontContraction(
            ns: ns,
            boundary: boundary,
            document: document,
            enterEndedLine: enterEndedLine,
            priorEdits: priorEdits + out,
            tagger: tagger
        ) {
            out.append(edit)
        }
        if let edit = letsContraction(
            ns: ns,
            boundary: boundary,
            document: document,
            priorEdits: priorEdits + out,
            tagger: tagger
        ) {
            out.append(edit)
        }
        if let edit = wellContraction(
            ns: ns,
            boundary: boundary,
            document: document,
            priorEdits: priorEdits + out,
            tagger: tagger
        ) {
            out.append(edit)
        }
        if let edit = wereContraction(
            ns: ns,
            boundary: boundary,
            document: document,
            enterEndedLine: enterEndedLine,
            priorEdits: priorEdits + out,
            tagger: tagger
        ) {
            out.append(edit)
        }
        if let edit = shellContraction(
            ns: ns,
            boundary: boundary,
            document: document,
            priorEdits: priorEdits + out,
            tagger: tagger
        ) {
            out.append(edit)
        }
        if let edit = hellContraction(
            ns: ns,
            boundary: boundary,
            document: document,
            priorEdits: priorEdits + out,
            tagger: tagger
        ) {
            out.append(edit)
        }
        if let edit = wedContraction(
            ns: ns,
            boundary: boundary,
            document: document,
            priorEdits: priorEdits + out,
            tagger: tagger
        ) {
            out.append(edit)
        }
        return out
    }

    /// Restores `its` → `it's` before predicate adjectives not followed by a noun, either at a
    /// clause-ending stop (`its <adj>.` / `,` / `\n`) or one word further (`its <adj> <non-noun>`).
    private static func itsBefore(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        enterEndedLine: Bool?,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        let typed = ns.character(at: boundary)
        let atClauseStop = isClauseStop(typed, boundary: boundary, ns: ns, enterEndedLine: enterEndedLine)
        guard let wordB = wordEnding(at: boundary, in: ns) else { return nil }

        // 1. Clause-stop predicate adjective: `its <adj><stop>`
        if atClauseStop,
           let wordA = previousWordBefore(wordB.range.location, in: ns),
           let fixed = itsReplacement(for: wordA.text),
           isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
           isClauseStartForIts(before: wordA.range.location, ns: ns),
           !nominalizedOrSuperlativeAdjectives.contains(wordB.lower) {
            let lineStart = lineStartLocation(before: wordA.range.location, in: ns)
            let candidate = candidateLine(
                ns: ns,
                lineStart: lineStart,
                lineEnd: boundary,
                replacing: wordA.range,
                with: fixed
            )
            let tags = tagger(candidate.line)
            if !tags.isEmpty {
                let tagB = tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags)
                if tagB == .adjective || wordB.lower == "ok" || wordB.lower == "okay" {
                    return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
                }
            }
        }

        // 2. Two-word predicate-adjective lookback: `its <adj> <non-noun-follower><boundary>`
        guard let word1 = previousWordBefore(wordB.range.location, in: ns),
              let word0 = previousWordBefore(word1.range.location, in: ns),
              let fixed = itsReplacement(for: word0.text),
              isValidContractionPair(word0.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
              isProseWord(word1.range, in: ns, document: document),
              isClauseStartForIts(before: word0.range.location, ns: ns),
              word1.lower != "own" else {
            return nil
        }

        let lineStart = lineStartLocation(before: word0.range.location, in: ns)
        let candidate = candidateLine(
            ns: ns,
            lineStart: lineStart,
            lineEnd: NSMaxRange(wordB.range),
            replacing: word0.range,
            with: fixed
        )
        let tags = tagger(candidate.line)
        guard !tags.isEmpty else { return nil }

        let tag1 = tagAtOffset(word1.range.location - lineStart + candidate.delta, in: tags)
        let tag2 = tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags)
        let word2Lower = wordB.lower

        // Degree-modifier pair: `its much/far/way <comparative>`
        let isDegreePair = ["much", "far", "way"].contains(word1.lower) &&
            (comparativeAdjectivesForIts.contains(word2Lower) || (tag2 == .adjective && word2Lower.hasSuffix("er")))
        if isDegreePair {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }

        guard tag1 == .adjective || word1.lower == "ok" || word1.lower == "okay" else { return nil }

        // Closed-class followers that prove a predicate adjective even if NLTagger mis-tags
        // an unapostrophized contraction like "weve" as a noun.
        if word2Lower == "to" ||
            subordinatingConjunctionsForIts.contains(word2Lower) ||
            nominativeSubjectPronouns.contains(word2Lower) ||
            postPredicateAdverbs.contains(word2Lower) {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }

        // Reject noun/attributive/coordinate/verb followers
        if ["and", "or", "but"].contains(word2Lower) { return nil }
        if tag2 == .noun || tag2 == .verb || tag2 == .adjective { return nil }

        guard tag2 == .preposition else { return nil }
        return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
    }

    /// Restores `wont` → `won't` using `NLTagger` on the apostrophized candidate line, while
    /// guarding the noun/adjective `wont` ("The wont of it", "is wont to").
    private static func wontContraction(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        enterEndedLine: Bool?,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        guard let wordB = wordEnding(at: boundary, in: ns) else { return nil }
        let typed = ns.character(at: boundary)

        // 1. Clause-stop after pronoun subject: `he wont.`
        if isClauseStop(typed, boundary: boundary, ns: ns, enterEndedLine: enterEndedLine),
           let fixed = wontReplacement(for: wordB.text),
           isProseWord(wordB.range, in: ns, document: document),
           !priorEdits.contains(where: { NSIntersectionRange($0.range, wordB.range).length > 0 }),
           let prev = previousWordBefore(wordB.range.location, in: ns),
           ["i", "you", "he", "she", "it", "we", "they", "there"].contains(prev.lower),
           isProseWord(prev.range, in: ns, document: document) {
            if let beforePrev = previousWordBefore(prev.range.location, in: ns),
               purePrepositionsForIts.contains(beforePrev.lower) {
                return nil
            }
            let lineStart = lineStartLocation(before: prev.range.location, in: ns)
            let line = ns.substring(with: NSRange(location: lineStart, length: boundary - lineStart))
            let tags = tagger(line)
            if !tags.isEmpty, tagAtOffset(prev.range.location - lineStart, in: tags) == .pronoun {
                return PunctuationEdit(range: wordB.range, replacement: fixed, rules: [.contraction])
            }
        }

        // 2. Follower disambiguation: `wont <nextWord>`
        guard let wordA = previousWordBefore(wordB.range.location, in: ns),
              let fixed = wontReplacement(for: wordA.text),
              isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
              wordB.lower != "to", wordB.lower != "of" else {
            return nil
        }

        if let prev = previousWordBefore(wordA.range.location, in: ns),
           wontBlockingPreceders.contains(prev.lower) {
            return nil
        }

        let lineStart = lineStartLocation(before: wordA.range.location, in: ns)
        let candidate = candidateLine(
            ns: ns,
            lineStart: lineStart,
            lineEnd: NSMaxRange(wordB.range),
            replacing: wordA.range,
            with: fixed
        )
        let tags = tagger(candidate.line)
        guard !tags.isEmpty else { return nil }

        let tagB = tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags)
        if tagB == .verb && isBareInfinitiveCandidate(wordB.text, allowAllCaps: wordA.text == "WONT") {
            return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
        }
        if tagB == .adverb {
            return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
        }
        if (tagB == .pronoun || tagB == .determiner) && isClauseStartForIts(before: wordA.range.location, ns: ns) {
            return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
        }
        return nil
    }

    /// Restores `lets` → `let's` when at an imperative clause start and followed by a bare
    /// infinitive (or `not`/`never`, or a single intervening adverb + bare infinitive).
    private static func letsContraction(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        guard let wordB = wordEnding(at: boundary, in: ns) else { return nil }

        // 1. One-word lookback: `lets <wordB>`
        if let wordA = previousWordBefore(wordB.range.location, in: ns),
           let fixed = letsReplacement(for: wordA.text),
           isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
           isImperativeClauseStartForLets(before: wordA.range.location, ns: ns) {
            let lineStart = lineStartLocation(before: wordA.range.location, in: ns)
            let candidate = candidateLine(
                ns: ns,
                lineStart: lineStart,
                lineEnd: NSMaxRange(wordB.range),
                replacing: wordA.range,
                with: fixed
            )
            let tags = tagger(candidate.line)
            guard !tags.isEmpty else { return nil }
            if wordB.lower == "not" || wordB.lower == "never" {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            if isBareInfinitiveCandidate(wordB.text, allowAllCaps: wordA.text == "LETS"),
               tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            return nil
        }

        // 2. Two-word lookback: `lets <adv> <verb>`
        guard let word1 = previousWordBefore(wordB.range.location, in: ns),
              letsInterveningAdverbs.contains(word1.lower),
              let word0 = previousWordBefore(word1.range.location, in: ns),
              let fixed = letsReplacement(for: word0.text),
              isValidContractionPair(word0.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
              isProseWord(word1.range, in: ns, document: document),
              isImperativeClauseStartForLets(before: word0.range.location, ns: ns),
              isBareInfinitiveCandidate(wordB.text, allowAllCaps: word0.text == "LETS") else {
            return nil
        }

        let lineStart = lineStartLocation(before: word0.range.location, in: ns)
        let candidate = candidateLine(
            ns: ns,
            lineStart: lineStart,
            lineEnd: NSMaxRange(wordB.range),
            replacing: word0.range,
            with: fixed
        )
        let tags = tagger(candidate.line)
        guard !tags.isEmpty else { return nil }
        if tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }
        return nil
    }

    private static let wellOpeningFollowers: Set<String> = [
        "i", "i'm", "i've", "i'll", "i'd", "im", "we", "we're", "we'll", "we'd", "we've",
        "you", "you're", "you'll", "you'd", "you've", "he", "he's", "he'll", "he'd",
        "she", "she's", "she'll", "she'd", "it", "it's", "it'll", "it'd", "its",
        "they", "they're", "they'll", "they'd", "they've", "that", "that's", "thats",
        "this", "there", "there's", "theres",
        "actually", "yes", "no", "maybe", "perhaps", "probably", "obviously", "clearly",
        "frankly", "honestly", "let's", "lets", "what", "how", "why", "when", "where",
        "who", "if", "then", "so", "thanks", "thank",
    ]

    private static let wellBlockedFollowers: Set<String> = purePrepositionsForIts.union([
        "up", "enough", "worth", "aware", "that", "as", "like", "before", "after", "since",
        "until", "till", "while", "when", "where", "than", "off", "out", "down", "back",
        "away", "along", "together", "apart", "soon", "then", "now",
    ])

    private static let wellInvariantVerbs: Set<String> = [
        "put", "read", "run", "set", "cut", "hit", "hurt", "shut", "cast", "spread", "beat",
        "come", "become",
    ]

    private static let wellInvariantObjectFollowers: Set<String> = [
        "it", "them", "him", "her", "us", "me", "you", "this", "that", "these", "those",
        "the", "a", "an", "my", "your", "his", "its", "our", "their", "some", "any", "all",
        "more", "most", "up", "down", "out", "in", "on", "back", "off", "over", "through",
        "away", "together",
    ]

    private static let modalInterveningAdverbs: Set<String> = [
        "just", "never", "not", "also", "always", "still", "soon", "definitely", "certainly",
        "likely", "quickly", "gladly", "happily", "barely", "nearly", "almost", "already",
        "probably", "easily",
    ]

    private static let werePostCopulaAdverbs: Set<String> = [
        "not", "never", "still", "just", "already", "almost", "currently", "always", "really",
        "very", "quite", "pretty", "definitely", "probably", "mostly", "basically", "actually",
        "finally", "nearly", "barely", "simply", "actively",
    ]

    private static let werePredicateWords: Set<String> = [
        "ok", "okay", "here", "back", "home", "done", "ready", "stuck",
    ]

    private static let wereInterveningAdverbs: Set<String> = [
        "all", "also", "only", "even", "both", "now", "here", "back", "out", "off",
    ]

    private static let shellNounCollocations: Set<String> = [
        "script", "scripts", "command", "commands", "prompt", "prompts", "access",
        "escape", "escapes", "check", "checks", "shock", "game", "games",
        "company", "companies", "code", "snippet", "snippets", "session", "sessions",
        "history", "output", "input", "pipe", "pipes", "alias", "aliases",
        "profile", "config", "syntax", "wrapper", "tool", "tools", "mode",
        "process", "path", "hook", "hooks", "init", "env", "environment",
        "variable", "variables", "builtin", "extension", "integration", "completion",
        "fish", "out", "peas", "nuts", "eggs", "beans",
    ]

    private static let hellCollocations: Set<String> = [
        "yeah", "yes", "no", "naw", "of", "on", "for", "or", "bent", "hath",
        "hole", "hound", "raiser", "freezes", "broke",
    ]

    private static let wedCalendarCollocations: Set<String> = [
        "morning", "afternoon", "evening", "night", "noon", "midnight",
        "meeting", "standup", "sync", "call", "release", "deploy", "launch",
        "review", "demo", "retro",
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "mon", "tue", "tues", "thu", "thur", "thurs", "fri", "sat", "sun",
    ]

    private static let wedPastParticiples: Set<String> = [
        "been", "had", "done", "seen", "gone", "made", "taken", "given", "known", "gotten",
        "written", "spoken", "broken", "chosen", "driven", "eaten", "fallen", "forgotten",
        "frozen", "hidden", "shown", "stolen", "thrown", "worn", "begun", "drunk", "sung",
        "built", "sent", "spent", "kept", "left", "found", "met", "felt", "meant", "paid",
        "laid", "fed", "led", "lit", "lost", "won", "heard", "held", "told", "sold", "stood",
        "thought", "brought", "bought", "caught", "taught", "said", "read", "put", "run",
        "set", "cut", "hit", "hurt", "shut", "cast", "spread", "beat", "come", "become",
    ]

    private static let irregularPastAndParticipleForms: Set<String> = [
        "done", "said", "made", "known", "built", "written", "gone", "been", "went", "saw",
        "came", "took", "gave", "got", "left", "found", "kept", "sent", "spent", "met",
        "felt", "meant", "paid", "laid", "fed", "led", "lit", "lost", "won", "heard",
        "held", "told", "sold", "stood", "thought", "brought", "bought", "caught", "taught",
        "taken", "given", "seen", "chosen", "broken", "broke", "spoken", "spoke", "driven",
        "drove", "eaten", "ate", "fallen", "fell", "forgotten", "forgot", "frozen", "froze",
        "gotten", "hidden", "hid", "shown", "stolen", "stole", "thrown", "threw", "worn",
        "wore", "begun", "began", "drunk", "drank", "sung", "sang", "bent", "dug", "stuck",
        "struck", "swung", "hung", "sat", "shot", "ran", "blew", "blown", "drew", "drawn",
        "flew", "flown", "grew", "grown", "knew", "rode", "ridden", "rang", "rung", "rose",
        "risen", "shook", "shaken", "sank", "sunk", "slept", "slid", "swam", "swum", "tore",
        "torn", "woke", "woken", "wrote", "bled", "bred", "fled", "sped", "wept", "swept",
        "crept", "knelt", "leapt", "burnt", "dealt", "dreamt", "lent", "fought", "sought",
        "understood",
    ]

    /// Restores `well` → `we'll` at a subject-clause start before a bare infinitive (1-word
    /// lookback), an intervening adverb + bare infinitive, or an invariant verb + object/particle.
    private static func wellContraction(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        guard let wordB = wordEnding(at: boundary, in: ns) else { return nil }

        // 1. One-word lookback: `well <verb>`
        if let wordA = previousWordBefore(wordB.range.location, in: ns),
           let fixed = wellReplacement(for: wordA.text),
           isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
           isSubjectClauseStart(before: wordA.range.location, ns: ns, excludingPreceders: ["as", "how", "well"]),
           !wellOpeningFollowers.contains(wordB.lower),
           !wellBlockedFollowers.contains(wordB.lower),
           !wellInvariantVerbs.contains(wordB.lower),
           isBareInfinitiveCandidate(wordB.text, allowAllCaps: wordA.text == "WELL") {
            let lineStart = lineStartLocation(before: wordA.range.location, in: ns)
            let candidate = candidateLine(
                ns: ns,
                lineStart: lineStart,
                lineEnd: NSMaxRange(wordB.range),
                replacing: wordA.range,
                with: fixed
            )
            let tags = tagger(candidate.line)
            guard !tags.isEmpty else { return nil }
            if tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            return nil
        }

        // 2. Two-word lookback: `well <adv> <verb>` or `well <invariant-verb> <object/particle>`
        guard let word1 = previousWordBefore(wordB.range.location, in: ns),
              let word0 = previousWordBefore(word1.range.location, in: ns),
              let fixed = wellReplacement(for: word0.text),
              isValidContractionPair(word0.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
              isProseWord(word1.range, in: ns, document: document),
              isSubjectClauseStart(before: word0.range.location, ns: ns, excludingPreceders: ["as", "how", "well"]) else {
            return nil
        }

        let allowAllCaps = word0.text == "WELL"
        let isAdverbVerb = modalInterveningAdverbs.contains(word1.lower) &&
            !wellOpeningFollowers.contains(word1.lower) &&
            isBareInfinitiveCandidate(wordB.text, allowAllCaps: allowAllCaps)
        let isInvariantWithFollower = wellInvariantVerbs.contains(word1.lower) &&
            (word1.text == word1.lower || (allowAllCaps && word1.text == word1.text.uppercased())) &&
            wellInvariantObjectFollowers.contains(wordB.lower)

        guard isAdverbVerb || isInvariantWithFollower else { return nil }

        let lineStart = lineStartLocation(before: word0.range.location, in: ns)
        let candidate = candidateLine(
            ns: ns,
            lineStart: lineStart,
            lineEnd: NSMaxRange(wordB.range),
            replacing: word0.range,
            with: fixed
        )
        let tags = tagger(candidate.line)
        guard !tags.isEmpty else { return nil }

        if isAdverbVerb, tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }
        if isInvariantWithFollower, tagAtOffset(word1.range.location - lineStart + candidate.delta, in: tags) == .verb {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }
        return nil
    }

    /// Restores `were` → `we're` at a subject-clause start before `-ing` participles, unambiguous
    /// post-copula adverbs, or predicate adjectives/locatives, while blocking coordinated VPs and
    /// inverted questions.
    private static func wereContraction(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        enterEndedLine: Bool?,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        guard let wordB = wordEnding(at: boundary, in: ns) else { return nil }
        let typed = ns.character(at: boundary)
        let atClauseStop = isClauseStop(typed, boundary: boundary, ns: ns, enterEndedLine: enterEndedLine)
        let excludedLeft: Set<String> = ["and", "but", "or", "yet", "that", "as", "than", "who", "which"]

        // 1. One-word lookback: `were <V-ing>`, `were <post-copula-adv>`, or `were <adj/loc><stop>`
        if let wordA = previousWordBefore(wordB.range.location, in: ns),
           let fixed = wereReplacement(for: wordA.text),
           isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
           isSubjectClauseStart(before: wordA.range.location, ns: ns, excludingPreceders: excludedLeft) {
            let lineStart = lineStartLocation(before: wordA.range.location, in: ns)
            let candidate = candidateLine(
                ns: ns,
                lineStart: lineStart,
                lineEnd: NSMaxRange(wordB.range),
                replacing: wordA.range,
                with: fixed
            )
            let tags = tagger(candidate.line)
            guard !tags.isEmpty else { return nil }
            let tagB = tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags)

            if wordB.lower.hasSuffix("ing") && wordB.lower.count > 4 && tagB == .verb {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            if werePostCopulaAdverbs.contains(wordB.lower) && (tagB == .adverb || wordB.lower == "not") {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            if atClauseStop && (tagB == .adjective || werePredicateWords.contains(wordB.lower)) {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            return nil
        }

        // 2. Two-word lookback: `were <adj/loc> <non-noun>` or `were <intervening-adv> <V-ing>`
        guard let word1 = previousWordBefore(wordB.range.location, in: ns),
              let word0 = previousWordBefore(word1.range.location, in: ns),
              let fixed = wereReplacement(for: word0.text),
              isValidContractionPair(word0.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
              isProseWord(word1.range, in: ns, document: document),
              isSubjectClauseStart(before: word0.range.location, ns: ns, excludingPreceders: excludedLeft) else {
            return nil
        }

        let lineStart = lineStartLocation(before: word0.range.location, in: ns)
        let candidate = candidateLine(
            ns: ns,
            lineStart: lineStart,
            lineEnd: NSMaxRange(wordB.range),
            replacing: word0.range,
            with: fixed
        )
        let tags = tagger(candidate.line)
        guard !tags.isEmpty else { return nil }

        let tag1 = tagAtOffset(word1.range.location - lineStart + candidate.delta, in: tags)
        let tag2 = tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags)
        let word2Lower = wordB.lower

        if wereInterveningAdverbs.contains(word1.lower) &&
            word2Lower.hasSuffix("ing") && word2Lower.count > 4 && tag2 == .verb {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }

        if word1.lower == "about" && word2Lower == "to" {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }

        guard tag1 == .adjective || werePredicateWords.contains(word1.lower) else { return nil }

        if word2Lower == "to" ||
            subordinatingConjunctionsForIts.contains(word2Lower) ||
            nominativeSubjectPronouns.contains(word2Lower) ||
            postPredicateAdverbs.contains(word2Lower) {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }

        if ["and", "or", "but"].contains(word2Lower) { return nil }
        if tag2 == .noun || tag2 == .verb || tag2 == .adjective { return nil }
        guard tag2 == .preposition else { return nil }
        return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
    }

    /// Restores `shell` → `she'll` at a subject-clause start before a bare infinitive (or
    /// intervening adverb + bare infinitive), excluding computing and common-noun compounds.
    private static func shellContraction(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        guard let wordB = wordEnding(at: boundary, in: ns) else { return nil }

        // 1. One-word lookback: `shell <verb>`
        if let wordA = previousWordBefore(wordB.range.location, in: ns),
           let fixed = shellReplacement(for: wordA.text),
           isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
           isSubjectClauseStart(before: wordA.range.location, ns: ns, excludingPreceders: []),
           !shellNounCollocations.contains(wordB.lower),
           isBareInfinitiveCandidate(wordB.text, allowAllCaps: wordA.text == "SHELL") {
            let lineStart = lineStartLocation(before: wordA.range.location, in: ns)
            let candidate = candidateLine(
                ns: ns,
                lineStart: lineStart,
                lineEnd: NSMaxRange(wordB.range),
                replacing: wordA.range,
                with: fixed
            )
            let tags = tagger(candidate.line)
            guard !tags.isEmpty else { return nil }
            if tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            return nil
        }

        // 2. Two-word lookback: `shell <adv> <verb>`
        guard let word1 = previousWordBefore(wordB.range.location, in: ns),
              modalInterveningAdverbs.contains(word1.lower),
              let word0 = previousWordBefore(word1.range.location, in: ns),
              let fixed = shellReplacement(for: word0.text),
              isValidContractionPair(word0.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
              isProseWord(word1.range, in: ns, document: document),
              isSubjectClauseStart(before: word0.range.location, ns: ns, excludingPreceders: []),
              !shellNounCollocations.contains(wordB.lower),
              isBareInfinitiveCandidate(wordB.text, allowAllCaps: word0.text == "SHELL") else {
            return nil
        }

        let lineStart = lineStartLocation(before: word0.range.location, in: ns)
        let candidate = candidateLine(
            ns: ns,
            lineStart: lineStart,
            lineEnd: NSMaxRange(wordB.range),
            replacing: word0.range,
            with: fixed
        )
        let tags = tagger(candidate.line)
        guard !tags.isEmpty else { return nil }
        if tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }
        return nil
    }

    /// Restores `hell` → `he'll` at a subject-clause start before a bare infinitive (or
    /// intervening adverb + bare infinitive), excluding idioms and exclamations.
    private static func hellContraction(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        guard let wordB = wordEnding(at: boundary, in: ns) else { return nil }

        // 1. One-word lookback: `hell <verb>`
        if let wordA = previousWordBefore(wordB.range.location, in: ns),
           let fixed = hellReplacement(for: wordA.text),
           isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
           isSubjectClauseStart(before: wordA.range.location, ns: ns, excludingPreceders: ["oh"]),
           !hellCollocations.contains(wordB.lower),
           isBareInfinitiveCandidate(wordB.text, allowAllCaps: wordA.text == "HELL") {
            let lineStart = lineStartLocation(before: wordA.range.location, in: ns)
            let candidate = candidateLine(
                ns: ns,
                lineStart: lineStart,
                lineEnd: NSMaxRange(wordB.range),
                replacing: wordA.range,
                with: fixed
            )
            let tags = tagger(candidate.line)
            guard !tags.isEmpty else { return nil }
            if tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            return nil
        }

        // 2. Two-word lookback: `hell <adv> <verb>`
        guard let word1 = previousWordBefore(wordB.range.location, in: ns),
              modalInterveningAdverbs.contains(word1.lower),
              let word0 = previousWordBefore(word1.range.location, in: ns),
              let fixed = hellReplacement(for: word0.text),
              isValidContractionPair(word0.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
              isProseWord(word1.range, in: ns, document: document),
              isSubjectClauseStart(before: word0.range.location, ns: ns, excludingPreceders: ["oh"]),
              !hellCollocations.contains(wordB.lower),
              isBareInfinitiveCandidate(wordB.text, allowAllCaps: word0.text == "HELL") else {
            return nil
        }

        let lineStart = lineStartLocation(before: word0.range.location, in: ns)
        let candidate = candidateLine(
            ns: ns,
            lineStart: lineStart,
            lineEnd: NSMaxRange(wordB.range),
            replacing: word0.range,
            with: fixed
        )
        let tags = tagger(candidate.line)
        guard !tags.isEmpty else { return nil }
        if tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }
        return nil
    }

    /// Restores `wed` → `we'd` at a subject-clause start before `better`/`rather`, a bare
    /// infinitive (`we would <V>`), or a past participle (`we had <V-en/-ed>`), while guarding
    /// `Wed` calendar/weekday uses and the verb `to wed`.
    private static func wedContraction(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        guard let wordB = wordEnding(at: boundary, in: ns) else { return nil }

        // 1. One-word lookback: `wed <wordB>`
        if let wordA = previousWordBefore(wordB.range.location, in: ns),
           let fixed = wedReplacement(for: wordA.text),
           isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
           isSubjectClauseStart(before: wordA.range.location, ns: ns, excludingPreceders: []),
           !wedCalendarCollocations.contains(wordB.lower) {
            let allowAllCaps = wordA.text == "WED"
            let isBetterOrRather = (wordB.lower == "better" || wordB.lower == "rather") &&
                (wordB.text == wordB.lower || (allowAllCaps && wordB.text == wordB.text.uppercased()))
            guard isBetterOrRather || isWedVerbFollowerCandidate(wordB.text, allowAllCaps: allowAllCaps) else {
                return nil
            }
            let lineStart = lineStartLocation(before: wordA.range.location, in: ns)
            let candidate = candidateLine(
                ns: ns,
                lineStart: lineStart,
                lineEnd: NSMaxRange(wordB.range),
                replacing: wordA.range,
                with: fixed
            )
            let tags = tagger(candidate.line)
            guard !tags.isEmpty else { return nil }
            if isBetterOrRather || tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
                return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
            }
            return nil
        }

        // 2. Two-word lookback: `wed <adv> <verb>` or `wed like to`
        guard let word1 = previousWordBefore(wordB.range.location, in: ns),
              let word0 = previousWordBefore(word1.range.location, in: ns),
              let fixed = wedReplacement(for: word0.text),
              isValidContractionPair(word0.range, wordB.range, in: ns, document: document, priorEdits: priorEdits),
              isProseWord(word1.range, in: ns, document: document),
              isSubjectClauseStart(before: word0.range.location, ns: ns, excludingPreceders: []) else {
            return nil
        }

        let isLikeTo = word1.lower == "like" && wordB.lower == "to" &&
            (word1.text == word1.lower || (word0.text == "WED" && word1.text == word1.text.uppercased())) &&
            (wordB.text == wordB.lower || (word0.text == "WED" && wordB.text == wordB.text.uppercased()))
        let isAdverbVerb = (modalInterveningAdverbs.contains(word1.lower) || word1.lower == "only") &&
            !wedCalendarCollocations.contains(wordB.lower) &&
            isWedVerbFollowerCandidate(wordB.text, allowAllCaps: word0.text == "WED")
        guard isLikeTo || isAdverbVerb else { return nil }

        let lineStart = lineStartLocation(before: word0.range.location, in: ns)
        let candidate = candidateLine(
            ns: ns,
            lineStart: lineStart,
            lineEnd: NSMaxRange(wordB.range),
            replacing: word0.range,
            with: fixed
        )
        let tags = tagger(candidate.line)
        guard !tags.isEmpty else { return nil }
        if isLikeTo || tagAtOffset(wordB.range.location - lineStart + candidate.delta, in: tags) == .verb {
            return PunctuationEdit(range: word0.range, replacement: fixed, rules: [.contraction])
        }
        return nil
    }

    // MARK: Shared Contraction Helpers

    private static let itsPredicateNouns: Set<String> = [
        "time", "fun", "magic", "chaos", "luck", "fate", "nonsense", "rubbish", "trouble",
        "morning", "afternoon", "evening", "night", "midnight", "noon", "dawn", "dusk",
        "spring", "summer", "autumn", "fall", "winter", "today", "tomorrow", "yesterday",
        "now", "here", "there", "home", "work", "life", "art", "love", "war", "peace",
        "history", "progress", "news", "proof", "evidence", "music", "noise", "silence",
        "darkness", "light", "rain", "snow", "weather", "worth", "fine", "ok", "okay",
        "nothing", "something", "everything", "anything", "none", "mine", "yours",
        "hers", "ours", "theirs", "part", "kind", "sort", "way", "day", "week", "month", "year",
    ]

    /// Verbs that take a clause rather than an object: `I think it's lunch`, `she said it's
    /// money that matters`. After these `it's` starts a clause, so it stays.
    private static let clauseTakingVerbsBeforeIts: Set<String> = [
        "think", "thinks", "thought", "know", "knows", "knew", "guess", "guessed", "say", "says",
        "said", "believe", "believes", "believed", "hope", "hopes", "hoped", "suppose", "supposed",
        "feel", "feels", "felt", "figure", "figured", "bet", "mean", "means", "meant", "reckon",
        "realize", "realized", "realise", "realised", "notice", "noticed", "see", "sees", "saw",
        "hear", "hears", "heard", "find", "finds", "found", "swear", "wish", "imagine", "assume",
        "assumed", "insist", "insisted", "claim", "claimed", "admit", "admitted", "agree", "agreed",
        "promise", "promised", "worry", "worried", "doubt", "forget", "forgot", "remember",
        "remembered", "understand", "understood", "explain", "explained", "argue", "argued",
        "suggest", "suggested", "confirm", "confirmed", "decide", "decided", "learn", "learned",
        "discover", "discovered", "warn", "warned", "show", "showed", "seem", "seems", "seemed",
        "is", "was", "are", "were", "be", "been", "am", "do", "does", "did", "will", "would",
        "can", "could", "should", "might", "must", "shall", "may", "tell", "told", "ask", "asked",
        "wonder", "wondered", "expect", "expected", "pretend", "pretended", "act", "acts", "acted",
    ]

    /// Words NLTagger may call prepositions that also join clauses: `acts like it's nothing`,
    /// `wait until it's dinner time`.
    private static let subordinatorsBeforeIts: Set<String> = [
        "like", "as", "than", "until", "till", "since", "before", "after", "because", "cause",
        "if", "though", "although", "unless", "whether", "that", "once", "while", "whereas",
        "so", "but", "for", "when", "where", "now", "except", "and", "or",
    ]

    /// Fixes `it's` / `it’s` → `its` only where a possessive is required: before `own`
    /// (`in it's own way`), or directly after a transitive verb or a preposition and before a
    /// noun (`the dog wagged it's tail`, `on it's side`). The tags come from the line as written,
    /// so a cleft or idiom (`it's lunch`, `it's game over`) is never changed: `it's` that starts a
    /// sentence or clause, or follows a clause-taking verb (`I think it's bedtime`), stays.
    private static func itsFromContraction(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        priorEdits: [PunctuationEdit],
        tagger: TextMechanicsTagger
    ) -> PunctuationEdit? {
        guard let wordB = wordEnding(at: boundary, in: ns),
              let wordA = previousWordBefore(wordB.range.location, in: ns),
              let fixed = itsPossessiveReplacement(for: wordA.text),
              isValidContractionPair(wordA.range, wordB.range, in: ns, document: document, priorEdits: priorEdits) else {
            return nil
        }

        if wordB.lower == "own" {
            return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
        }

        // A word directly before `it's` (only a space between) is required: at the start of a
        // line, or after punctuation, `it's` begins a clause.
        guard let wordBefore = previousWordBefore(wordA.range.location, in: ns),
              !wordBefore.text.contains("'"), !wordBefore.text.contains("’"),
              !clauseTakingVerbsBeforeIts.contains(wordBefore.lower),
              !subordinatorsBeforeIts.contains(wordBefore.lower) else {
            return nil
        }

        let isAllCaps = wordA.text == "IT'S" || wordA.text == "IT’S"
        if !isAllCaps, let first = wordB.text.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first) {
            return nil
        }
        guard !itsPredicateNouns.contains(wordB.lower),
              !wordB.lower.hasSuffix("ing"),
              !wordB.text.contains("'"),
              !wordB.text.contains("’") else {
            return nil
        }

        let lineStart = lineStartLocation(before: wordBefore.range.location, in: ns)
        let line = ns.substring(with: NSRange(location: lineStart, length: NSMaxRange(wordB.range) - lineStart))
        let tags = tagger(line)
        guard !tags.isEmpty else { return nil }
        let beforeTag = tagAtOffset(wordBefore.range.location - lineStart, in: tags)
        guard beforeTag == .verb || beforeTag == .preposition,
              tagAtOffset(wordB.range.location - lineStart, in: tags) == .noun else {
            return nil
        }
        return PunctuationEdit(range: wordA.range, replacement: fixed, rules: [.contraction])
    }

    private static func itsPossessiveReplacement(for raw: String) -> String? {
        switch raw {
        case "it's", "it’s": return "its"
        case "It's", "It’s": return "Its"
        case "IT'S", "IT’S": return "ITS"
        default: return nil
        }
    }

    private static func homographReplacement(for raw: String, lower: String, title: String, upper: String) -> String? {
        let lowerRaw = raw.lowercased()
        let expectedLower = lower.replacingOccurrences(of: "'", with: "")
        guard lowerRaw == expectedLower else { return nil }
        if raw == lowerRaw { return lower }
        if raw == expectedLower.prefix(1).uppercased() + expectedLower.dropFirst() { return title }
        if raw == expectedLower.uppercased() { return upper }
        return nil
    }

    private static func wellReplacement(for raw: String) -> String? {
        homographReplacement(for: raw, lower: "we'll", title: "We'll", upper: "WE'LL")
    }

    private static func wereReplacement(for raw: String) -> String? {
        homographReplacement(for: raw, lower: "we're", title: "We're", upper: "WE'RE")
    }

    private static func shellReplacement(for raw: String) -> String? {
        homographReplacement(for: raw, lower: "she'll", title: "She'll", upper: "SHE'LL")
    }

    private static func hellReplacement(for raw: String) -> String? {
        homographReplacement(for: raw, lower: "he'll", title: "He'll", upper: "HE'LL")
    }

    private static func wedReplacement(for raw: String) -> String? {
        homographReplacement(for: raw, lower: "we'd", title: "We'd", upper: "WE'D")
    }

    private static func itsReplacement(for raw: String) -> String? {
        switch raw {
        case "its": return "it's"
        case "Its": return "It's"
        case "ITS": return "IT'S"
        default: return nil
        }
    }

    private static func wontReplacement(for raw: String) -> String? {
        switch raw {
        case "wont": return "won't"
        case "Wont": return "Won't"
        case "WONT": return "WON'T"
        default: return nil
        }
    }

    private static func letsReplacement(for raw: String) -> String? {
        switch raw {
        case "lets": return "let's"
        case "Lets": return "Let's"
        case "LETS": return "LET'S"
        default: return nil
        }
    }

    private static func wordEnding(at boundary: Int, in ns: NSString) -> LineWordToken? {
        guard boundary > 0, boundary <= ns.length else { return nil }
        var start = boundary
        while start > 0, isWordCharacter(ns.character(at: start - 1)) {
            start -= 1
        }
        guard start < boundary else { return nil }
        let range = NSRange(location: start, length: boundary - start)
        return LineWordToken(range: range, text: ns.substring(with: range))
    }

    private static func previousWordBefore(_ location: Int, in ns: NSString) -> LineWordToken? {
        guard location >= 2, ns.character(at: location - 1) == 0x20 else { return nil }
        return wordEnding(at: location - 1, in: ns)
    }

    private static func lineStartLocation(before location: Int, in ns: NSString) -> Int {
        var i = max(0, min(location, ns.length))
        while i > 0, ns.character(at: i - 1) != 0x0A {
            i -= 1
        }
        // Skip leading Markdown block markers (`#`, `>`, `-`, `*`, `+`, `1.`) so NLTagger
        // sees natural prose rather than list/quote punctuation.
        var proseStart = i
        while proseStart < location {
            let c = ns.character(at: proseStart)
            if c == 0x20 || c == 0x09 || c == 0x23 || c == 0x3E {
                proseStart += 1
            } else {
                break
            }
        }
        if proseStart < location {
            let c = ns.character(at: proseStart)
            if (c == 0x2D || c == 0x2A || c == 0x2B),
               proseStart + 1 < location,
               ns.character(at: proseStart + 1) == 0x20 {
                proseStart += 2
                while proseStart < location, ns.character(at: proseStart) == 0x20 { proseStart += 1 }
            }
        }
        return proseStart <= location ? proseStart : i
    }

    private static func tagAtOffset(_ offset: Int, in tags: [(range: NSRange, tag: TextMechanicsWordClass)]) -> TextMechanicsWordClass? {
        tags.first { $0.range.location <= offset && offset < NSMaxRange($0.range) }?.tag
    }

    private static func candidateLine(
        ns: NSString,
        lineStart: Int,
        lineEnd: Int,
        replacing range: NSRange,
        with replacement: String
    ) -> (line: String, delta: Int) {
        let prefix = ns.substring(with: NSRange(location: lineStart, length: range.location - lineStart))
        let suffixStart = NSMaxRange(range)
        let suffix = ns.substring(with: NSRange(location: suffixStart, length: max(0, lineEnd - suffixStart)))
        let delta = (replacement as NSString).length - range.length
        return (prefix + replacement + suffix, delta)
    }

    private static func isProseWord(_ range: NSRange, in ns: NSString, document: MarkdownDocument) -> Bool {
        TextMechanics.isProse(range, ns: ns, document: document) && !GrammarVoice.insideUnclosedSpan(before: range.location, ns: ns)
    }

    private static func isValidContractionPair(
        _ first: NSRange,
        _ last: NSRange,
        in ns: NSString,
        document: MarkdownDocument,
        priorEdits: [PunctuationEdit]
    ) -> Bool {
        guard isProseWord(first, in: ns, document: document),
              isProseWord(last, in: ns, document: document),
              !priorEdits.contains(where: { edit in
                  NSIntersectionRange(edit.range, first).length > 0 ||
                  (edit.range.length == 0 && edit.range.location == NSMaxRange(first))
              }) else {
            return false
        }
        let firstNode = GrammarVoice.node(at: first.location, in: document)
        let lastNode = GrammarVoice.node(at: last.location, in: document)
        return firstNode.kind == .text && lastNode.kind == .text && firstNode.range == lastNode.range
    }

    private static func isClauseStop(_ c: unichar, boundary: Int, ns: NSString, enterEndedLine: Bool?) -> Bool {
        if c == 0x2E || c == 0x3F || c == 0x21 || c == 0x3B || c == 0x3A || c == 0x2C {
            return true
        }
        if c == 0x0A {
            return enterEndedLine ?? (boundary + 1 >= ns.length || ns.character(at: boundary + 1) == 0x0A)
        }
        return false
    }

    private static func isLinePrefixOnlyBlockMarkers(_ prefix: String) -> Bool {
        let trimmed = prefix.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if trimmed.isEmpty { return true }
        if trimmed.allSatisfy({ $0 == "#" || $0 == ">" || $0 == "-" || $0 == "*" || $0 == "+" || $0 == " " || $0 == "\t" }) {
            return true
        }
        return trimmed.range(of: #"^(?:>\s*)*(?:[-*+]|\d+[.)])$"#, options: .regularExpression) != nil
    }

    private static func isClauseStartForIts(before location: Int, ns: NSString) -> Bool {
        isSubjectClauseStart(before: location, ns: ns, excludingPreceders: [])
    }

    private static func isSubjectClauseStart(
        before location: Int,
        ns: NSString,
        excludingPreceders: Set<String>
    ) -> Bool {
        let lineStart = lineStartLocation(before: location, in: ns)
        var i = location
        while i > lineStart, ns.character(at: i - 1) == 0x20 || ns.character(at: i - 1) == 0x09 {
            i -= 1
        }
        if i == lineStart { return true }
        let prefix = ns.substring(with: NSRange(location: lineStart, length: i - lineStart))
        if isLinePrefixOnlyBlockMarkers(prefix) { return true }
        let prevChar = ns.character(at: i - 1)
        if [0x2E, 0x3F, 0x21, 0x3B, 0x3A, 0x2C, 0x2014, 0x2013, 0x28, 0x5B, 0x22, 0x27, 0x201C, 0x2018].contains(prevChar) {
            return true
        }
        guard let prevWord = wordEnding(at: i, in: ns) else { return false }
        if excludingPreceders.contains(prevWord.lower) { return false }
        if purePrepositionsForIts.contains(prevWord.lower) { return false }
        return clauseStartersForIts.contains(prevWord.lower)
    }

    private static func isImperativeClauseStartForLets(before location: Int, ns: NSString) -> Bool {
        let lineStart = lineStartLocation(before: location, in: ns)
        var i = location
        while i > lineStart, ns.character(at: i - 1) == 0x20 || ns.character(at: i - 1) == 0x09 {
            i -= 1
        }
        if i == lineStart { return true }
        let prefix = ns.substring(with: NSRange(location: lineStart, length: i - lineStart))
        if isLinePrefixOnlyBlockMarkers(prefix) { return true }
        let prevChar = ns.character(at: i - 1)
        if [0x2E, 0x3F, 0x21, 0x3B, 0x3A, 0x2014, 0x2013, 0x28, 0x5B, 0x22, 0x27, 0x201C, 0x2018].contains(prevChar) {
            return true
        }
        if prevChar == 0x2C {
            var beforeComma = i - 1
            while beforeComma > lineStart, ns.character(at: beforeComma - 1) == 0x20 || ns.character(at: beforeComma - 1) == 0x09 {
                beforeComma -= 1
            }
            if let word = wordEnding(at: beforeComma, in: ns) {
                return letsDiscourseStarters.contains(word.lower)
            }
            return false
        }
        guard let prevWord = wordEnding(at: i, in: ns) else { return false }
        if ["and", "but", "or", "so"].contains(prevWord.lower) {
            var beforeConj = prevWord.range.location
            while beforeConj > lineStart, ns.character(at: beforeConj - 1) == 0x20 || ns.character(at: beforeConj - 1) == 0x09 {
                beforeConj -= 1
            }
            return beforeConj > lineStart && ns.character(at: beforeConj - 1) == 0x2C
        }
        return letsDiscourseStarters.contains(prevWord.lower)
    }

    private static func isBareInfinitiveCandidate(_ word: String, allowAllCaps: Bool) -> Bool {
        guard !word.isEmpty else { return false }
        let isLower = word == word.lowercased()
        let isUpper = allowAllCaps && word == word.uppercased()
        guard isLower || isUpper else { return false }
        guard word.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) else { return false }
        let lower = word.lowercased()
        if nonBareInfinitiveFiniteForms.contains(lower) { return false }
        if irregularPastAndParticipleForms.contains(lower) { return false }
        if lower.hasSuffix("ing") && lower.count > 4 && !["bring", "sing", "ring", "wing", "king", "ping", "fling", "sling", "sting", "swing", "wring", "cling", "spring", "string"].contains(lower) {
            return false
        }
        if lower.hasSuffix("ed") && lower.count > 3 && !lower.hasSuffix("eed") {
            return false
        }
        if lower.hasSuffix("s") && !lower.hasSuffix("ss") && lower != "focus" {
            return false
        }
        return true
    }

    private static func isWedVerbFollowerCandidate(_ word: String, allowAllCaps: Bool) -> Bool {
        guard !word.isEmpty else { return false }
        let isLower = word == word.lowercased()
        let isUpper = allowAllCaps && word == word.uppercased()
        guard isLower || isUpper else { return false }
        guard word.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) else { return false }
        let lower = word.lowercased()
        if ["is", "are", "am", "was", "were", "has", "does", "did"].contains(lower) { return false }
        if lower.hasSuffix("ing") && lower.count > 4 && !["bring", "sing", "ring", "wing", "king", "ping", "fling", "sling", "sting", "swing", "wring", "cling", "spring", "string"].contains(lower) {
            return false
        }
        if lower.hasSuffix("s") && !lower.hasSuffix("ss") && lower != "focus" {
            return false
        }
        if wedPastParticiples.contains(lower) || (lower.hasSuffix("ed") && lower.count > 3) {
            return true
        }
        return !irregularPastAndParticipleForms.contains(lower)
    }
}

// MARK: - Grammar Voice (#111)

/// The Grammar voice (#111):
/// - Typing tier, on device (`NLTagger`):
///   - doubled words (`the the` → `the`), keeping deliberate ones (`had had`, `that that`);
///   - `a`/`an` before a vowel or consonant sound (`a apple` → `an apple`, `an user` → `a user`);
///   - a capital after a sentence that the partner itself just closed.
/// - Pause tier, through the bandleader:
///   - subject and verb agreement (`the results shows` → `the results show`);
///   - tense that slips mid-sentence (`she walked in and says` → `she walked in and said`);
///   - a missing small word (`went the shop` → `went to the shop`);
///   - wrong word form (`should of` → `should have`, `more better` → `better`).
nonisolated enum GrammarVoice {
    /// Above this confidence, a pause-tier grammar correction plays through the partner's cursor
    /// as its own undo step in Automatic mode.
    static let autoConfidenceThreshold = 0.80

    /// Below `autoConfidenceThreshold` and at or above this threshold, a correction is offered as
    /// a suggestion (#103). Below this threshold it is dropped.
    static let suggestConfidenceThreshold = 0.50

    /// Maximum words a single pause-tier correction may span or produce ("it corrects, it doesn't rewrite").
    static let maxCorrectionWords = 4

    /// Deliberate doubled words in English prose that must be kept (`had had`, `that that`, `do do`, etc.).
    static let deliberateDoubledWords: Set<String> = [
        "had", "that", "do", "is", "in", "out", "on", "up", "off", "over", "by",
        "so", "no", "yes", "ha", "hehe", "rah", "hip", "tut", "tsk", "shh",
        "there", "now", "well", "hear", "my", "oh", "bye", "blah", "knock",
        "beep", "tap", "tick", "drip", "chop", "win", "fifty", "twenty",
        "very", "many", "long", "far", "old", "little", "big", "great", "more",
        "again", "each", "one", "who", "what", "can", "will", "may", "her",
    ]

    /// Words starting with silent `h` that take `an` (vowel sound).
    private static let silentHPrefixes: [String] = [
        "hour", "honest", "honor", "honour", "heir",
    ]

    /// Words where both `a` and `an` are accepted in standard English; never alter either.
    private static let ambiguousArticleWords: Set<String> = [
        "herb", "herbs", "herbal", "historic", "historical", "historically",
        "homage", "hotel", "habitual", "humble", "hysterical", "hereditary",
    ]

    /// Words starting with `o` that begin with a `/w/` consonant sound and take `a`.
    private static let consonantOWords: Set<String> = [
        "one", "ones", "once", "onetime",
    ]

    /// Prefixes starting with `u`, `eu` or `ew` that begin with a `/juː/` consonant sound and take `a`.
    private static let consonantUPrefixes: [String] = [
        "unit", "unif", "unio", "uniq", "univ", "unil", "unip", "unis", "unic", "unid", "unanim",
        "use", "user", "used", "using", "usab", "usag", "usual", "usurp", "usur",
        "utensil", "uter", "util", "utop", "ubiquit", "ukulele", "uranium", "urin", "urolog",
        "uruguay", "uganda", "ukrain", "utah", "eu", "ewe", "ewer",
    ]

    /// Function words (conjunctions, prepositions, pronouns, auxiliaries) after `a`/`an` where `a` is
    /// likely a letter name ("either a or b", "where a is positive", "from a to b") rather than an article.
    private static let nonArticleFollowingWords: Set<String> = [
        "a", "an", "and", "or", "nor", "but", "if", "as", "at", "in", "on", "of", "to", "by",
        "for", "with", "from", "up", "out", "off", "into", "onto", "over", "under", "after",
        "before", "between", "through", "without", "within", "about", "around", "against", "among",
        "is", "am", "are", "was", "were", "be", "been", "being", "have", "has", "had",
        "do", "does", "did", "can", "could", "will", "would", "shall", "should", "may", "might", "must",
        "it", "its", "he", "she", "we", "they", "you", "me", "him", "her", "us", "them", "i",
        "then", "than", "so", "yet", "vs", "via", "per",
    ]

    static let abbreviations: Set<String> = [
        "e.g", "i.e", "etc", "vs", "cf", "approx", "mr", "mrs", "ms", "dr", "st", "no", "fig", "ca", "al",
    ]

    private static let newline: unichar = 0x0A

    // MARK: Typing-Tier Edits

    /// Typing-tier grammar fixes at `boundary` (raw-Markdown UTF-16 offset).
    static func edits(
        text: String,
        boundary: Int,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        baseEdits: [PunctuationEdit] = [],
        isActive: (PunctuationRule) -> Bool = { _ in true }
    ) -> [PunctuationEdit] {
        guard flavor != .slack else { return [] }
        let ns = text as NSString
        guard boundary >= 0, boundary < ns.length else { return [] }
        let typed = ns.character(at: boundary)
        guard PunctuateVoice.isWordBoundary(typed) || typed == newline else { return [] }

        var start = boundary
        while start > 0, PunctuateVoice.isWordCharacter(ns.character(at: start - 1)) { start -= 1 }
        let wordRange = NSRange(location: start, length: boundary - start)
        guard wordRange.length > 0,
              isProseRange(wordRange, in: ns, document: document),
              !insideUnclosedSpan(before: start, ns: ns) else {
            return []
        }

        let rawWord = ns.substring(with: wordRange)
        let resolvedWord = baseEdits.first(where: { $0.range == wordRange })?.replacement ?? rawWord
        var out: [PunctuationEdit] = []

        // 1. A capital after a sentence that the partner itself just closed
        if isActive(.sentenceCase),
           !baseEdits.contains(where: { $0.range == wordRange && $0.rules.contains(.sentenceCase) }),
           let first = resolvedWord.unicodeScalars.first,
           CharacterSet.lowercaseLetters.contains(first),
           !resolvedWord.dropFirst().contains(where: { $0.isUppercase }),
           startsSentenceAfterPartnerClose(at: start, ns: ns, document: document) {
            let capitalised = resolvedWord.prefix(1).uppercased() + resolvedWord.dropFirst()
            out.append(PunctuationEdit(range: wordRange, replacement: capitalised, rules: [.sentenceCase]))
        }

        // 2. Doubled words ("the the" → "the"), keeping deliberate ones ("had had", "that that")
        if isActive(.doubledWords),
           let doubled = doubledWordEdit(word: rawWord, wordRange: wordRange, ns: ns, document: document) {
            out.append(doubled)
            return out
        }

        // 3. "a" / "an" before a vowel or consonant sound
        if isActive(.aAndAn),
           let article = articleEdit(word: resolvedWord, wordRange: wordRange, ns: ns, document: document) {
            out.append(article)
        }

        return out
    }

    /// Merges `baseEdits` from `TextMechanics` with `grammarEdits` from `GrammarVoice`.
    static func merge(baseEdits: [PunctuationEdit], grammarEdits: [PunctuationEdit]) -> [PunctuationEdit] {
        guard !grammarEdits.isEmpty else { return baseEdits }
        var merged = baseEdits
        for gEdit in grammarEdits {
            if let idx = merged.firstIndex(where: { $0.range == gEdit.range }) {
                merged[idx].replacement = gEdit.replacement
                for rule in gEdit.rules where !merged[idx].rules.contains(rule) {
                    merged[idx].rules.append(rule)
                }
            } else if let idx = merged.firstIndex(where: { NSIntersectionRange($0.range, gEdit.range).length > 0 && gEdit.rules.contains(.doubledWords) }) {
                // If the first word of a doubled pair was also edited (e.g. capitalised), keep its rules on the collapsed edit
                var combinedRules = merged[idx].rules
                for rule in gEdit.rules where !combinedRules.contains(rule) {
                    combinedRules.append(rule)
                }
                merged[idx] = PunctuationEdit(range: gEdit.range, replacement: gEdit.replacement, rules: combinedRules)
            } else {
                merged.append(gEdit)
            }
        }
        return merged
    }

    // MARK: Doubled Words Rule

    private static func doubledWordEdit(
        word: String,
        wordRange: NSRange,
        ns: NSString,
        document: MarkdownDocument
    ) -> PunctuationEdit? {
        // Only plain alphabetic words (no apostrophes or digits) where the second copy is lowercase
        guard word.count >= 1,
              word == word.lowercased(),
              word.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }),
              let prev = previousWord(before: wordRange.location, word: word, ns: ns),
              isProseRange(prev.range, in: ns, document: document),
              node(at: prev.range.location, in: document) === node(at: wordRange.location, in: document) else {
            return nil
        }

        let lower = word.lowercased()
        guard prev.text.lowercased() == lower,
              !deliberateDoubledWords.contains(lower) else {
            return nil
        }

        // Check that prev is not preceded by a hyphen, slash, or quote that makes it part of a compound
        if prev.range.location > 0 {
            let beforePrev = ns.character(at: prev.range.location - 1)
            if beforePrev == 0x2D || beforePrev == 0x2F || beforePrev == 0x5F || beforePrev == 0x40 || beforePrev == 0x23 {
                return nil
            }
        }

        // Check with NLTagger that the word is not a proper name or interjection
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .nameType])
        tagger.string = prev.line
        if let strRange = Range(NSRange(location: prev.offsetInLine, length: prev.range.length), in: prev.line) {
            let (nameTag, _) = tagger.tag(at: strRange.lowerBound, unit: .word, scheme: .nameType)
            if nameTag == .personalName || nameTag == .placeName || nameTag == .organizationName {
                return nil
            }
            let (lexTag, _) = tagger.tag(at: strRange.lowerBound, unit: .word, scheme: .lexicalClass)
            if lexTag == .interjection {
                return nil
            }
        }

        let combinedRange = NSRange(
            location: prev.range.location,
            length: NSMaxRange(wordRange) - prev.range.location
        )
        return PunctuationEdit(range: combinedRange, replacement: prev.text, rules: [.doubledWords])
    }

    // MARK: A and An Rule

    private static func articleEdit(
        word: String,
        wordRange: NSRange,
        ns: NSString,
        document: MarkdownDocument
    ) -> PunctuationEdit? {
        guard let prev = previousWord(before: wordRange.location, word: word, ns: ns),
              prev.text == "a" || prev.text == "A" || prev.text == "an" || prev.text == "An",
              isProseRange(prev.range, in: ns, document: document),
              node(at: prev.range.location, in: document) === node(at: wordRange.location, in: document) else {
            return nil
        }

        // Check that the article itself is standalone (not preceded by a hyphen, quote, or letter)
        if prev.range.location > 0 {
            let beforePrev = ns.character(at: prev.range.location - 1)
            if PunctuateVoice.isWordCharacter(beforePrev) || beforePrev == 0x2D || beforePrev == 0x22 || beforePrev == 0x201C || beforePrev == 0x60 {
                return nil
            }
        }

        // Strip trailing possessive if any ("user's" → "user")
        let baseWord = word.replacingOccurrences(of: "’", with: "'").split(separator: "'").first.map(String.init) ?? word
        guard baseWord.count >= 2,
              baseWord.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }),
              !baseWord.dropFirst().contains(where: { $0.isUppercase }) else {
            return nil
        }

        let lower = baseWord.lowercased()
        guard !nonArticleFollowingWords.contains(lower),
              !ambiguousArticleWords.contains(lower) else {
            return nil
        }

        // Use NLTagger on the line to confirm the following word is a content/modifier word (not a conjunction/preposition/particle)
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = prev.line
        let wordOffsetInLine = prev.offsetInLine + prev.range.length + 1
        if let strRange = Range(NSRange(location: wordOffsetInLine, length: (baseWord as NSString).length), in: prev.line) {
            let (lexTag, _) = tagger.tag(at: strRange.lowerBound, unit: .word, scheme: .lexicalClass)
            if lexTag == .conjunction || lexTag == .preposition || lexTag == .particle || lexTag == .interjection {
                return nil
            }
        }

        guard let wantsAn = requiresAn(for: lower) else { return nil }
        let replacement: String?
        switch (prev.text, wantsAn) {
        case ("a", true): replacement = "an"
        case ("A", true): replacement = "An"
        case ("an", false): replacement = "a"
        case ("An", false): replacement = "A"
        default: replacement = nil
        }
        guard let replacement else { return nil }
        return PunctuationEdit(range: prev.range, replacement: replacement, rules: [.aAndAn])
    }

    /// Returns `true` if `lower` begins with a vowel sound (`an`), `false` if it begins with a
    /// consonant sound (`a`), or `nil` if ambiguous.
    static func requiresAn(for lower: String) -> Bool? {
        guard !lower.isEmpty, !ambiguousArticleWords.contains(lower) else { return nil }
        if silentHPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if consonantOWords.contains(lower) || lower.hasPrefix("one-") {
            return false
        }
        if consonantUPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        guard let first = lower.first else { return nil }
        return ["a", "e", "i", "o", "u"].contains(first)
    }

    // MARK: Sentence Capital After Partner Close

    /// Detects when the word at `start` begins a new sentence whose preceding sentence was closed by
    /// the partner (e.g. ending in `"I."` where the partner capitalised `"i"` → `"I"`, or after closing
    /// single/curly quotes, emphasis markers, or blockquote line starts).
    static func startsSentenceAfterPartnerClose(at start: Int, ns: NSString, document: MarkdownDocument) -> Bool {
        let textNode = node(at: start, in: document)
        var block = textNode.parent
        while let current = block, !current.kind.isBlock { block = current.parent }
        guard let block else { return false }
        switch block.kind {
        case .paragraph, .heading, .blockQuote: break
        default: return false
        }

        var i = start
        while i > 0 {
            let c = ns.character(at: i - 1)
            if c == 0x20 || c == 0x2A || c == 0x5F || c == 0x7E || c == 0x5B || c == 0x28 || c == 0x22 || c == 0x27 || c == 0x201C || c == 0x2018 {
                i -= 1
            } else {
                break
            }
        }
        guard i > 0 else { return false }

        // Blockquote continuation line ("> second line" after a newline)
        if ns.character(at: i - 1) == 0x3E {
            var q = i - 1
            while q > 0, ns.character(at: q - 1) == 0x20 || ns.character(at: q - 1) == 0x3E { q -= 1 }
            if q == 0 || ns.character(at: q - 1) == newline { return true }
        }

        guard i < start, (i..<start).contains(where: { ns.character(at: $0) == 0x20 }) else { return false }
        var stop = i - 1
        // Step back over closing quotes, brackets, or emphasis markers after terminal punctuation
        while stop > 0 {
            let end = ns.character(at: stop)
            if end == 0x22 || end == 0x27 || end == 0x201D || end == 0x2019 || end == 0x29 || end == 0x5D || end == 0x2A || end == 0x5F {
                stop -= 1
            } else {
                break
            }
        }
        let mark = ns.character(at: stop)
        if mark == 0x3F || mark == 0x21 { return true }
        guard mark == 0x2E else { return false }
        if stop > 0 {
            let before = ns.character(at: stop - 1)
            if before == 0x2E { return false } // ellipsis
            if before >= 0x30, before <= 0x39 { return false } // decimal
        }
        var wordStart = stop
        while wordStart > 0, PunctuateVoice.isWordCharacter(ns.character(at: wordStart - 1)) || ns.character(at: wordStart - 1) == 0x2E {
            wordStart -= 1
        }
        let previous = ns.substring(with: NSRange(location: wordStart, length: stop - wordStart))
        let prevLower = previous.lowercased()
        if abbreviations.contains(prevLower) { return false }
        if prevLower.count == 1 {
            // Single-letter "I" at the end of a clause ("It was I. Next") is the pronoun I, not an initial like "J. Smith"
            return prevLower == "i" && wordStart >= 2
        }
        return true
    }

    // MARK: Context & AST Helpers

    private static func previousWord(
        before start: Int,
        word: String,
        ns: NSString
    ) -> (range: NSRange, text: String, line: String, offsetInLine: Int)? {
        guard start >= 2, ns.character(at: start - 1) == 0x20 else { return nil }
        var previousStart = start - 1
        while previousStart > 0, PunctuateVoice.isWordCharacter(ns.character(at: previousStart - 1)) {
            previousStart -= 1
        }
        let range = NSRange(location: previousStart, length: start - 1 - previousStart)
        guard range.length > 0 else { return nil }
        var lineStart = previousStart
        while lineStart > 0, ns.character(at: lineStart - 1) != newline { lineStart -= 1 }
        let line = ns.substring(with: NSRange(location: lineStart, length: start + (word as NSString).length - lineStart))
        return (range, ns.substring(with: range), line, previousStart - lineStart)
    }

    static func node(at location: Int, in document: MarkdownDocument) -> MarkdownNode {
        var node = document.root
        descend: while true {
            for child in node.children where NSLocationInRange(location, child.range) {
                node = child
                continue descend
            }
            return node
        }
    }

    /// True when the entire `range` is ordinary prose outside code, math, HTML, front matter,
    /// link destinations, images, reference definitions, autolinks, and tables.
    static func isProseRange(_ range: NSRange, in ns: NSString, document: MarkdownDocument) -> Bool {
        guard range.location >= 0, NSMaxRange(range) <= ns.length else { return false }
        let checkLocations = range.length <= 1
            ? [range.location]
            : [range.location, NSMaxRange(range) - 1]
        for loc in checkLocations {
            guard TextMechanics.isProse(NSRange(location: loc, length: 1), ns: ns, document: document) else {
                return false
            }
            // Also verify no inline code/math/html/link-marker inside the range
            var current: MarkdownNode? = node(at: loc, in: document)
            while let n = current {
                switch n.kind {
                case .code, .codeBlock, .math, .htmlInline, .htmlBlock, .frontMatter, .image, .table, .tableCell, .tableRow, .linkReferenceDefinition:
                    return false
                case .link(_, _, let kind):
                    switch kind {
                    case .autolink, .extendedAutolink:
                        return false
                    case .inline, .reference:
                        if n.markers.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
                            return false
                        }
                    }
                default:
                    break
                }
                current = n.parent
            }
        }
        if insideUnclosedSpan(before: range.location, ns: ns) {
            return false
        }
        return true
    }

    /// Checks for unclosed inline code, math, table rows, reference definitions, link destinations,
    /// HTML tags, or front matter before `location`.
    static func insideUnclosedSpan(before location: Int, ns: NSString) -> Bool {
        var backticks = 0
        var dollars = 0
        var i = location
        while i > 0 {
            let c = ns.character(at: i - 1)
            if c == newline { break }
            if c == 0x60 { backticks += 1 }
            if c == 0x24, i < 2 || ns.character(at: i - 2) != 0x5C { dollars += 1 }
            i -= 1
        }
        if backticks % 2 == 1 || dollars % 2 == 1 { return true }
        let linePrefix = ns.substring(with: NSRange(location: i, length: location - i))
        if linePrefix.range(of: "^[ \\t]*\\|", options: .regularExpression) != nil { return true }
        if linePrefix.range(of: "^ {0,3}\\[[^\\[\\]]+\\]:", options: .regularExpression) != nil { return true }
        if linePrefix.range(of: "<[A-Za-z!/][^>]*$", options: .regularExpression) != nil { return true }
        if insideUnclosedHTMLOrImage(inLinePrefix: linePrefix) { return true }
        if insideUnclosedLinkDestination(linePrefix as NSString) { return true }
        return insideUnclosedFrontMatter(before: location, ns: ns)
    }

    static func insideUnclosedHTMLOrImage(before location: Int, ns: NSString) -> Bool {
        var i = location
        while i > 0, ns.character(at: i - 1) != newline { i -= 1 }
        let linePrefix = ns.substring(with: NSRange(location: i, length: max(0, location - i)))
        return insideUnclosedHTMLOrImage(inLinePrefix: linePrefix)
    }

    private static func insideUnclosedHTMLOrImage(inLinePrefix linePrefix: String) -> Bool {
        // Unclosed image alt `![...` without matching `]`
        if let bangBracket = linePrefix.range(of: "![", options: .backwards) {
            let after = linePrefix[bangBracket.upperBound...]
            if !after.contains("]") { return true }
        }
        // Unclosed inline HTML tag `<tag...>` without matching `</tag>` on the line
        if let regex = try? NSRegularExpression(pattern: "<([A-Za-z][A-Za-z0-9-]*)(?:\\s[^>/]*)?>", options: []) {
            let nsLine = linePrefix as NSString
            let matches = regex.matches(in: linePrefix, options: [], range: NSRange(location: 0, length: nsLine.length))
            for match in matches {
                let tagRange = match.range(at: 1)
                guard tagRange.location != NSNotFound else { continue }
                let tagName = nsLine.substring(with: tagRange).lowercased()
                if ["br", "hr", "img", "input", "meta", "link"].contains(tagName) { continue }
                let afterStart = NSMaxRange(match.range)
                let rest = nsLine.substring(from: afterStart).lowercased()
                if !rest.contains("</\(tagName)>") {
                    return true
                }
            }
        }
        return false
    }

    private static func insideUnclosedLinkDestination(_ line: NSString) -> Bool {
        var inCode = false
        var depth = 0
        var i = 0
        while i < line.length {
            let c = line.character(at: i)
            if c == 0x5C { i += 2; continue }
            if c == 0x60 { inCode.toggle(); i += 1; continue }
            if !inCode {
                if depth == 0, c == 0x5D, i + 1 < line.length, line.character(at: i + 1) == 0x28 {
                    depth = 1
                    i += 2
                    continue
                } else if depth > 0 {
                    if c == 0x28 { depth += 1 } else if c == 0x29 { depth -= 1 }
                }
            }
            i += 1
        }
        return depth > 0
    }

    private static func insideUnclosedFrontMatter(before location: Int, ns: NSString) -> Bool {
        let first: Int
        if ns.hasPrefix("---\n") { first = 4 } else if ns.hasPrefix("---\r\n") { first = 5 } else { return false }
        guard location >= first else { return false }
        var end = min(ns.length, location + 1)
        while end < ns.length, ns.character(at: end - 1) != newline { end += 1 }
        let lines = ns.substring(with: NSRange(location: first, length: end - first)).components(separatedBy: "\n")
        guard let firstLine = lines.first, firstLine.range(of: "^[A-Za-z0-9_-]+[ \\t]*:", options: .regularExpression) != nil else { return false }
        return !lines.dropFirst().contains { $0.trimmingCharacters(in: .whitespaces) == "---" || $0.trimmingCharacters(in: .whitespaces) == "..." }
    }
}

// MARK: - Proper Capitals (Days, Months, Languages, Names)

/// Typing-tier capitalization for days, months, and languages/nationalities, plus shared
/// document-wide lowercase-recurrence and identifier-token guards (#266).
nonisolated enum ProperCapitals {
    private static let englishDays: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mondays", "tuesdays", "wednesdays", "thursdays", "fridays", "saturdays", "sundays",
    ]

    private static let englishMonthsUnambiguous: Set<String> = [
        "january", "february", "april", "june", "july",
        "september", "october", "november", "december",
    ]

    private static let englishLanguagesUnambiguous: Set<String> = [
        "english", "french", "german", "spanish", "italian", "portuguese", "dutch",
        "japanese", "chinese", "korean", "arabic", "russian", "hindi", "greek",
        "turkish", "swedish", "norwegian", "finnish", "irish", "scottish", "welsh",
        "british", "american", "canadian", "australian", "european", "asian", "african",
        "latin", "hebrew", "ukrainian", "czech", "hungarian", "vietnamese", "thai",
        "icelandic", "flemish", "catalan", "basque", "persian", "farsi", "urdu",
        "bengali", "tamil", "swahili", "brazilian", "mexican", "argentinian", "swiss",
        "austrian", "belgian", "egyptian", "israeli", "saudi", "iranian", "iraqi",
        "pakistani", "indian", "indonesian", "malaysian", "filipino", "taiwanese",
        "nigerian", "kenyan", "ethiopian", "moroccan",
    ]

    private static let germanDays: Set<String> = [
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonnabend", "sonntag",
    ]

    private static let germanMonthsUnambiguous: Set<String> = [
        "januar", "jänner", "februar", "märz", "april", "mai", "juni", "juli",
        "september", "oktober", "november", "dezember",
    ]

    private static let dutchLanguages: Set<String> = [
        "nederlands", "engels", "frans", "duits", "spaans", "italiaans", "portugees",
        "russisch", "chinees", "japans", "arabisch", "turks", "grieks", "zweeds",
        "noors", "deens", "fins", "pools", "hongaars", "tsjechisch", "oekraïens",
        "hebreeuws", "hindi", "koreaans", "vietnamees", "thais", "indonesisch",
    ]

    private static let englishCalendarPrepositions: Set<String> = [
        "in", "since", "until", "till", "during", "through", "by", "before", "after",
        "early", "mid", "late", "last", "next", "this", "every", "come",
    ]

    private static let englishMonthsAll: Set<String> = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
    ]

    private static let englishPolishVerbs: Set<String> = [
        "speak", "speaks", "spoke", "spoken", "speaking",
        "learn", "learns", "learned", "learnt", "learning",
        "study", "studies", "studied", "studying",
        "read", "reads", "reading",
        "write", "writes", "wrote", "written", "writing",
        "translate", "translates", "translated", "translating",
        "understand", "understands", "understood", "understanding",
    ]

    private static let englishPolishCivicNouns: Set<String> = [
        "language", "languages", "speaker", "speakers", "translation", "translations",
        "government", "parliament", "citizen", "citizens", "embassy", "border",
        "city", "cities", "town", "village", "history", "culture", "literature",
        "music", "cinema", "cuisine", "author", "writer", "poet", "teacher",
    ]

    private static let englishChinaCountryMarkers: Set<String> = [
        "in", "from", "to", "visit", "visited", "visiting", "across", "around",
        "mainland", "northern", "southern", "eastern", "western", "central",
        "rural", "modern", "ancient",
    ]

    private static let englishChinaMaterialBefore: Set<String> = [
        "fine", "bone", "broken", "old", "antique", "delicate", "white", "blue",
        "painted", "chipped", "the", "some", "real", "good", "best",
    ]

    private static let englishChinaMaterialAfter: Set<String> = [
        "cup", "cups", "plate", "plates", "bowl", "bowls", "tea", "teapot", "teapots",
        "set", "sets", "cabinet", "cabinets", "shop", "shops", "clay", "doll", "dolls",
        "vase", "vases", "dish", "dishes", "ware", "saucer", "saucers", "mug", "mugs",
    ]

    private static let englishPolishMaterialBefore: Set<String> = [
        "nail", "shoe", "floor", "furniture", "silver", "metal", "brass", "car",
        "wax", "high", "more", "some", "fresh", "clear", "red", "black", "white",
    ]

    private static let englishNonCalendarBeforeIn: Set<String> = [
        "logging", "log", "logs", "logged", "sign", "signs", "signed", "signing",
        "check", "checks", "checked", "checking", "step", "steps", "stepped", "stepping",
        "walk", "walks", "walked", "walking", "come", "comes", "came", "coming",
        "go", "goes", "went", "going", "drop", "drops", "dropped", "dropping",
        "jump", "jumps", "jumped", "jumping", "move", "moves", "moved", "moving",
        "plug", "plugs", "plugged", "plugging", "tune", "tunes", "tuned", "tuning",
        "join", "joins", "joined", "joining", "break", "breaks", "broke", "breaking",
        "let", "lets", "letting", "stay", "stays", "stayed", "staying",
        "opt", "opts", "opted", "opting", "trade", "trades", "traded", "trading",
        "fill", "fills", "filled", "filling", "turn", "turns", "turned", "turning",
        "bring", "brings", "brought", "bringing", "put", "puts", "putting",
    ]

    private static let englishOrdinalWords: Set<String> = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth",
        "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth",
        "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth",
        "twenty-first", "twenty-second", "twenty-third", "twenty-fourth", "twenty-fifth",
        "twenty-sixth", "twenty-seventh", "twenty-eighth", "twenty-ninth", "thirtieth", "thirty-first",
    ]

    private static let englishAdjacentCountries: Set<String> = [
        "japan", "korea", "india", "russia", "vietnam", "taiwan", "france",
        "germany", "america", "britain", "europe", "asia", "thailand", "mongolia",
    ]

    private struct WordToken {
        var range: NSRange
        var text: String
    }

    /// Typing-tier capitalization at `boundary` (raw-Markdown UTF-16 offset).
    static func edits(
        ns: NSString,
        boundary: Int,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        priorEdits: [PunctuationEdit],
        curlyQuotes: Bool,
        tagger: TextMechanicsTagger
    ) -> [PunctuationEdit] {
        guard flavor != .slack, boundary >= 0, boundary < ns.length else { return [] }
        let typed = ns.character(at: boundary)
        // Defer `.` boundaries so domain/file tokens like `monday.com` aren't capitalized before `com` is typed.
        guard typed != 0x2E, PunctuateVoice.isWordBoundary(typed) || typed == 0x0A else { return [] }

        let current: WordToken
        if let direct = tokenBefore(boundary, in: ns) {
            current = direct
        } else if (typed == 0x20 || typed == 0x09 || typed == 0x0A),
                  boundary > 0,
                  ns.character(at: boundary - 1) == 0x2E,
                  let beforePeriod = tokenBefore(boundary - 1, in: ns) {
            // Sentence-ending `.` followed by whitespace/newline: check the word before `.` now that we know it isn't `.com`.
            current = beforePeriod
        } else if let numericOrWord = previousToken(before: boundary, in: ns) {
            current = numericOrWord
        } else {
            return []
        }
        let language = GrammarLanguageSupport.detectLanguage(in: ns as String)

        // Only run fixed typing-tier lists for English, German, and Dutch.
        guard language == .english || language == .german || language == .dutch else {
            return []
        }

        var results: [PunctuationEdit] = []

        // 1. Check the immediate word at the boundary.
        if let edit = checkToken(
            current,
            ns: ns,
            document: document,
            language: language,
            priorEdits: priorEdits,
            curlyQuotes: curlyQuotes,
            tagger: tagger,
            nextToken: nil
        ) {
            results.append(edit)
        }

        // 2. One-word lookback for ambiguous words resolved by the following word
        // (e.g. "may 2026", "march 15", "august 12", "danish language", "mandarin chinese").
        if let prev = previousToken(before: current.range.location, in: ns),
           results.allSatisfy({ NSIntersectionRange($0.range, prev.range).length == 0 }) {
            if let lookbackEdit = checkToken(
                prev,
                ns: ns,
                document: document,
                language: language,
                priorEdits: priorEdits,
                curlyQuotes: curlyQuotes,
                tagger: tagger,
                nextToken: current
            ) {
                results.append(lookbackEdit)
            } else if ["and", "or", "to"].contains(prev.text.lowercased()),
                      englishMonthsAll.contains(current.text.lowercased()),
                      let prev2 = previousToken(before: prev.range.location, in: ns),
                      ["may", "march", "august"].contains(prev2.text.lowercased()),
                      results.allSatisfy({ NSIntersectionRange($0.range, prev2.range).length == 0 }),
                      let conjEdit = checkToken(
                        prev2,
                        ns: ns,
                        document: document,
                        language: language,
                        priorEdits: priorEdits,
                        curlyQuotes: curlyQuotes,
                        tagger: tagger,
                        nextToken: current
                      ) {
                results.append(conjEdit)
            }
        }

        return results.sorted { $0.range.location < $1.range.location }
    }

    private static func checkToken(
        _ token: WordToken,
        ns: NSString,
        document: MarkdownDocument,
        language: NLLanguage,
        priorEdits: [PunctuationEdit],
        curlyQuotes: Bool,
        tagger: TextMechanicsTagger,
        nextToken: WordToken?
    ) -> PunctuationEdit? {
        guard priorEdits.allSatisfy({ NSIntersectionRange($0.range, token.range).length == 0 }) else {
            return nil
        }
        guard token.text == token.text.lowercased() else { return nil }
        guard GrammarVoice.isProseRange(token.range, in: ns, document: document) else { return nil }
        guard !isIdentifierOrDomainToken(wordRange: token.range, in: ns) else { return nil }

        let (base, suffix) = splitPossessiveSuffix(token.text)
        guard !base.isEmpty else { return nil }
        guard !isRepeatedLowercase(word: base, in: ns, document: document) else { return nil }

        let shouldCapitalize: Bool
        switch language {
        case .english:
            shouldCapitalize = shouldCapitalizeEnglish(
                base: base,
                hasPossessive: !suffix.isEmpty,
                token: token,
                nextToken: nextToken,
                ns: ns,
                tagger: tagger
            )
        case .german:
            shouldCapitalize = shouldCapitalizeGerman(
                base: base,
                hasPossessive: !suffix.isEmpty,
                token: token,
                nextToken: nextToken,
                ns: ns
            )
        case .dutch:
            shouldCapitalize = suffix.isEmpty && dutchLanguages.contains(base)
        default:
            shouldCapitalize = false
        }

        guard shouldCapitalize else { return nil }

        var replacement = capitalizedWord(base) + suffix
        var rules: [PunctuationRule] = [.properCapitals]
        if curlyQuotes, replacement.contains("'") {
            replacement = replacement.replacingOccurrences(of: "'", with: "’")
            rules.append(.curlyQuotes)
        }
        guard replacement != token.text else { return nil }
        return PunctuationEdit(range: token.range, replacement: replacement, rules: rules)
    }

    // MARK: - Language Rules

    private static func shouldCapitalizeEnglish(
        base: String,
        hasPossessive: Bool,
        token: WordToken,
        nextToken: WordToken?,
        ns: NSString,
        tagger: TextMechanicsTagger
    ) -> Bool {
        if englishDays.contains(base) || englishMonthsUnambiguous.contains(base) {
            return true
        }
        if !hasPossessive, englishLanguagesUnambiguous.contains(base) {
            if base == "english",
               let prev = previousToken(before: token.range.location, in: ns),
               prev.text.lowercased() == "some",
               let prev2 = previousToken(before: prev.range.location, in: ns),
               ["put", "puts", "putting", "with"].contains(prev2.text.lowercased()) {
                return false
            }
            return true
        }

        guard !hasPossessive else { return false }

        switch base {
        case "may":
            return isEnglishCalendarMonth(
                token: token,
                nextToken: nextToken,
                prevMonth: "april",
                nextMonth: "june",
                ns: ns,
                tagger: tagger
            )
        case "march":
            return isEnglishCalendarMonth(
                token: token,
                nextToken: nextToken,
                prevMonth: "february",
                nextMonth: "april",
                ns: ns,
                tagger: tagger
            )
        case "august":
            return isEnglishCalendarMonth(
                token: token,
                nextToken: nextToken,
                prevMonth: "july",
                nextMonth: "september",
                ns: ns,
                tagger: tagger
            )
        case "polish":
            return isEnglishPolishLanguageOrNationality(
                token: token,
                nextToken: nextToken,
                ns: ns,
                tagger: tagger
            )
        case "china":
            return isEnglishChinaCountry(
                token: token,
                nextToken: nextToken,
                ns: ns
            )
        case "danish":
            return isEnglishDanishLanguageOrNationality(token: token, nextToken: nextToken, ns: ns)
        case "mandarin":
            return isEnglishMandarinLanguage(token: token, nextToken: nextToken, ns: ns)
        default:
            return false
        }
    }

    private static func isEnglishCalendarMonth(
        token: WordToken,
        nextToken: WordToken?,
        prevMonth: String,
        nextMonth: String,
        ns: NSString,
        tagger: TextMechanicsTagger
    ) -> Bool {
        let prev = previousToken(before: token.range.location, in: ns)
        let prevLower = prev?.text.lowercased()

        // Following token disambiguation (lookback path): "may 15", "may 15th", "may 2026", "may and june"
        if let nextToken {
            let nextLower = nextToken.text.lowercased()
            if isCalendarDayOrYear(nextLower) {
                // Guard against modal + number if any, though "may 15" / "march 2026" is calendar.
                if let prevLower, ["a", "the", "to", "will", "would", "can", "could", "should", "must", "we", "they", "you", "it", "she", "he"].contains(prevLower) {
                    return false
                }
                return true
            }
            if nextLower == "and" || nextLower == "or" {
                // Wait for the token after "and" or check if there is a month after it already
                return false
            }
            if englishMonthsAll.contains(nextLower) {
                return nextLower == nextMonth || nextLower == prevMonth
            }
            // "an august gathering", "his august presence" -> adjective modifying noun, never capitalize
            if token.text == "august", let prevLower, ["an", "most", "very", "his", "her", "their", "its", "this", "that"].contains(prevLower) {
                return false
            }
            return false
        }

        // Immediate boundary path (no nextToken yet):
        guard let prev, let prevLower else { return false }

        // "<day/ordinal> [of] <month>"
        if prevLower == "of", let beforeOf = previousToken(before: prev.range.location, in: ns),
           isCalendarDayOrOrdinal(beforeOf.text.lowercased()) {
            return true
        }
        if isCalendarDayOrOrdinal(prevLower) {
            return true
        }

        // "<prevMonth> and <month>" or "<month> and <nextMonth>"
        if prevLower == "and" || prevLower == "or" || prevLower == "to",
           let beforeConj = previousToken(before: prev.range.location, in: ns) {
            let bLower = beforeConj.text.lowercased()
            if englishMonthsAll.contains(bLower) || bLower == prevMonth || bLower == nextMonth {
                return true
            }
        }

        // Calendar preposition: "in/since/until/during/early/late/last/next/every <month>"
        if englishCalendarPrepositions.contains(prevLower) {
            if prevLower == "in" {
                if let beforeIn = previousToken(before: prev.range.location, in: ns) {
                    let bLower = beforeIn.text.lowercased()
                    if englishNonCalendarBeforeIn.contains(bLower) {
                        return false
                    }
                }
                return true
            }
            // "a march", "the march" -> common noun, not calendar; "last/next/early/late/every march" -> calendar
            if prevLower == "this" && token.text == "march" {
                return false
            }
            return true
        }

        return false
    }

    private static func isEnglishPolishLanguageOrNationality(
        token: WordToken,
        nextToken: WordToken?,
        ns: NSString,
        tagger: TextMechanicsTagger
    ) -> Bool {
        let prev = previousToken(before: token.range.location, in: ns)
        let prevLower = prev?.text.lowercased()

        if let nextToken {
            let nextLower = nextToken.text.lowercased()
            if englishPolishCivicNouns.contains(nextLower) {
                if let prevLower, englishPolishMaterialBefore.contains(prevLower) {
                    return false
                }
                return true
            }
            // Tag-confirmed noun/proper context when NLTagger is available (fails closed on Simulator)
            if let prevLower, ["a", "the", "of", "with"].contains(prevLower) {
                return false
            }
            let tags = tagTokens(in: ns, range: NSUnionRange(token.range, nextToken.range), tagger: tagger)
            if let nextTag = tags.last?.tag, nextTag == .noun {
                if let prevLower, ["to", "will", "must", "can", "could", "would", "should", "and"].contains(prevLower) {
                    return false
                }
                if ["the", "a", "an", "it", "off", "up", "my", "your", "his", "her", "their", "this", "that"].contains(nextLower) {
                    return false
                }
                return englishPolishCivicNouns.contains(nextLower)
            }
            return false
        }

        guard let prev, let prevLower else { return false }
        if englishPolishMaterialBefore.contains(prevLower) { return false }
        if ["to", "will", "must", "can", "could", "would", "should", "dont", "don't"].contains(prevLower) {
            return false
        }
        if englishPolishVerbs.contains(prevLower) {
            return true
        }
        if ["in", "into", "from"].contains(prevLower) {
            if let beforePrep = previousToken(before: prev.range.location, in: ns),
               ["covered", "coated", "dipped", "painted", "stained"].contains(beforePrep.text.lowercased()) {
                return false
            }
            return true
        }
        return false
    }

    private static func isEnglishChinaCountry(
        token: WordToken,
        nextToken: WordToken?,
        ns: NSString
    ) -> Bool {
        let prev = previousToken(before: token.range.location, in: ns)
        let prevLower = prev?.text.lowercased()

        if let nextToken {
            let nextLower = nextToken.text.lowercased()
            if englishChinaMaterialAfter.contains(nextLower) {
                return false
            }
            if ["government", "economy", "trade", "policy", "border", "history"].contains(nextLower) {
                return true
            }
            return false
        }

        guard let prev, let prevLower else { return false }
        if englishChinaMaterialBefore.contains(prevLower) {
            return false
        }
        if prevLower == "of",
           let beforeOf = previousToken(before: prev.range.location, in: ns),
           ["piece", "pieces", "set", "sets", "cup", "cups", "bowl", "bowls", "plate", "plates", "shard", "shards"].contains(beforeOf.text.lowercased()) {
            return false
        }
        if prevLower == "and",
           let beforeAnd = previousToken(before: prev.range.location, in: ns),
           englishAdjacentCountries.contains(beforeAnd.text.lowercased()) {
            return true
        }
        if englishChinaCountryMarkers.contains(prevLower) {
            return true
        }
        return false
    }

    private static func isEnglishDanishLanguageOrNationality(
        token: WordToken,
        nextToken: WordToken?,
        ns: NSString
    ) -> Bool {
        let prevLower = previousToken(before: token.range.location, in: ns)?.text.lowercased()
        if let nextToken {
            let nextLower = nextToken.text.lowercased()
            if ["pastry", "pastries", "roll", "rolls"].contains(nextLower) { return false }
            if ["language", "speaker", "speakers", "author", "writer", "government", "design"].contains(nextLower) {
                return prevLower != "a" && prevLower != "an"
            }
            return false
        }
        guard let prevLower else { return false }
        if ["a", "an", "cheese", "apple", "cherry", "cinnamon", "the", "eat", "ate", "eating"].contains(prevLower) {
            return false
        }
        return englishPolishVerbs.contains(prevLower) || ["in", "into", "from"].contains(prevLower)
    }

    private static func isEnglishMandarinLanguage(
        token: WordToken,
        nextToken: WordToken?,
        ns: NSString
    ) -> Bool {
        let prevLower = previousToken(before: token.range.location, in: ns)?.text.lowercased()
        if let nextToken {
            let nextLower = nextToken.text.lowercased()
            if ["orange", "oranges", "collar", "collars", "duck", "ducks"].contains(nextLower) { return false }
            if ["chinese", "language", "speaker", "speakers"].contains(nextLower) {
                return prevLower != "a" && prevLower != "an"
            }
            return false
        }
        guard let prevLower else { return false }
        if ["a", "an", "the", "eat", "ate", "eating", "peel", "peeled", "peeling", "sweet"].contains(prevLower) {
            return false
        }
        return englishPolishVerbs.contains(prevLower) || ["in", "into", "from"].contains(prevLower)
    }

    private static func shouldCapitalizeGerman(
        base: String,
        hasPossessive: Bool,
        token: WordToken,
        nextToken: WordToken?,
        ns: NSString
    ) -> Bool {
        guard !hasPossessive else { return false }
        if germanDays.contains(base) || germanMonthsUnambiguous.contains(base) {
            return true
        }
        if base == "august" {
            if let nextToken, isCalendarDayOrYear(nextToken.text.lowercased()) {
                return true
            }
            if let prev = previousToken(before: token.range.location, in: ns) {
                let p = prev.text.lowercased()
                if ["im", "am", "seit", "bis", "ab", "ende", "anfang", "mitte", "letzten", "nächsten"].contains(p) {
                    return true
                }
                if isCalendarDayOrOrdinal(p) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Shared Guards & Scanning Helpers

    /// True when `word` appears all-lowercase more than once (`count > 1`) in prose outside
    /// code, math, HTML, front matter, tables, and link destinations/autolinks.
    static func isRepeatedLowercase(word: String, in ns: NSString, document: MarkdownDocument) -> Bool {
        let target = splitPossessiveSuffix(word.lowercased()).base
        guard !target.isEmpty else { return false }
        var count = 0
        var i = 0
        let length = ns.length
        while i < length {
            let c = ns.character(at: i)
            if !PunctuateVoice.isWordCharacter(c) {
                i += 1
                continue
            }
            let start = i
            while i < length && PunctuateVoice.isWordCharacter(ns.character(at: i)) {
                i += 1
            }
            let range = NSRange(location: start, length: i - start)
            let token = ns.substring(with: range)
            guard token == token.lowercased() else { continue }
            let tokenBase = splitPossessiveSuffix(token).base
            guard tokenBase == target else { continue }
            guard !isIdentifierOrDomainToken(wordRange: range, in: ns) else { continue }
            guard GrammarVoice.isProseRange(range, in: ns, document: document) else { continue }
            count += 1
            if count > 1 { return true }
        }
        return false
    }

    /// True when `wordRange` is part of a domain name, file path, or identifier (`monday.com`, `paris.md`).
    static func isIdentifierOrDomainToken(wordRange: NSRange, in ns: NSString) -> Bool {
        let end = NSMaxRange(wordRange)
        if end < ns.length {
            let after = ns.character(at: end)
            if after == 0x2E, end + 1 < ns.length, isASCIIAlphaNumeric(ns.character(at: end + 1)) {
                return true
            }
            if after == 0x40 || after == 0x2F || after == 0x5F {
                return true
            }
        }
        if wordRange.location > 0 {
            let before = ns.character(at: wordRange.location - 1)
            if before == 0x40 || before == 0x2F || before == 0x5F {
                return true
            }
            if before == 0x2E, wordRange.location >= 2, isASCIIAlphaNumeric(ns.character(at: wordRange.location - 2)) {
                return true
            }
        }
        return false
    }

    private static func tokenBefore(_ boundary: Int, in ns: NSString) -> WordToken? {
        var end = boundary
        guard end > 0 else { return nil }
        // Trim trailing apostrophe if any
        if !PunctuateVoice.isWordCharacter(ns.character(at: end - 1)) {
            return nil
        }
        var start = end
        while start > 0 && PunctuateVoice.isWordCharacter(ns.character(at: start - 1)) {
            start -= 1
        }
        // Trim leading apostrophes
        while start < end && isApostrophe(ns.character(at: start)) { start += 1 }
        while end > start && isApostrophe(ns.character(at: end - 1)) { end -= 1 }
        guard end > start else { return nil }
        let range = NSRange(location: start, length: end - start)
        return WordToken(range: range, text: ns.substring(with: range))
    }

    private static func previousToken(before location: Int, in ns: NSString) -> WordToken? {
        var i = location
        while i > 0 {
            let c = ns.character(at: i - 1)
            if c == 0x0A || c == 0x0D { return nil }
            if c == 0x2E {
                // Allow German ordinal dots like "5." before a space, otherwise treat as sentence boundary.
                if i >= 2, isASCIIDigit(ns.character(at: i - 2)) {
                    i -= 1
                    continue
                }
                return nil
            }
            if c == 0x21 || c == 0x3F || c == 0x3B || c == 0x3A {
                // Sentence boundary punctuation
                return nil
            }
            if PunctuateVoice.isWordCharacter(c) || isASCIIDigit(c) {
                break
            }
            i -= 1
        }
        guard i > 0 else { return nil }
        let end = i
        var start = end
        while start > 0 {
            let c = ns.character(at: start - 1)
            if PunctuateVoice.isWordCharacter(c) || isASCIIDigit(c) || c == 0x2D {
                start -= 1
            } else {
                break
            }
        }
        guard end > start else { return nil }
        let range = NSRange(location: start, length: end - start)
        return WordToken(range: range, text: ns.substring(with: range))
    }

    private static func splitPossessiveSuffix(_ word: String) -> (base: String, suffix: String) {
        if word.hasSuffix("'s") {
            return (String(word.dropLast(2)), "'s")
        }
        if word.hasSuffix("’s") {
            return (String(word.dropLast(2)), "’s")
        }
        return (word, "")
    }

    private static func capitalizedWord(_ word: String) -> String {
        guard let first = word.first else { return word }
        return String(first).uppercased() + word.dropFirst()
    }

    private static func isCalendarDayOrYear(_ token: String) -> Bool {
        if let n = Int(token), (1...31).contains(n) || (1900...2100).contains(n) {
            return true
        }
        return isCalendarDayOrOrdinal(token)
    }

    private static func isCalendarDayOrOrdinal(_ token: String) -> Bool {
        if let n = Int(token), (1...31).contains(n) {
            return true
        }
        if englishOrdinalWords.contains(token) {
            return true
        }
        for suffix in ["st", "nd", "rd", "th"] where token.hasSuffix(suffix) {
            let prefix = String(token.dropLast(2))
            if let n = Int(prefix), (1...31).contains(n) {
                return true
            }
        }
        return false
    }

    private static func isVerbTag(at token: WordToken, in ns: NSString, tagger: TextMechanicsTagger) -> Bool {
        // Check a short sentence window around the token
        let start = max(0, token.range.location - 40)
        let end = min(ns.length, NSMaxRange(token.range) + 20)
        let window = NSRange(location: start, length: end - start)
        let tags = tagTokens(in: ns, range: window, tagger: tagger)
        return tags.contains { NSIntersectionRange($0.range, token.range).length > 0 && $0.tag == .verb }
    }

    private static func tagTokens(
        in ns: NSString,
        range: NSRange,
        tagger: TextMechanicsTagger
    ) -> [(range: NSRange, tag: TextMechanicsWordClass)] {
        guard range.location >= 0, NSMaxRange(range) <= ns.length, range.length > 0 else { return [] }
        let substring = ns.substring(with: range)
        return tagger(substring).map { item in
            (NSRange(location: range.location + item.range.location, length: item.range.length), item.tag)
        }
    }

    private static func isASCIIAlphaNumeric(_ c: unichar) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
    }

    private static func isASCIIDigit(_ c: unichar) -> Bool {
        c >= 0x30 && c <= 0x39
    }

    private static func isApostrophe(_ c: unichar) -> Bool {
        c == 0x27 || c == 0x2019
    }
}

/// Spacing around punctuation and doubled punctuation (#264): shared by `PunctuateVoice` (as you
/// type) and `FormattingVoice` (`.formatSpacing` when leaving a block).
nonisolated enum PunctuationSpacing {
    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09
    private static let newline: unichar = 0x0A
    private static let comma: unichar = 0x2C
    private static let period: unichar = 0x2E
    private static let semicolon: unichar = 0x3B
    private static let colon: unichar = 0x3A
    private static let question: unichar = 0x3F
    private static let exclamation: unichar = 0x21

    private static let knownTLDs: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "co", "uk", "de", "fr", "jp", "au", "ca",
        "dev", "app", "ai", "me", "tv", "cc", "info", "biz", "xyz", "tech", "cloud", "site",
        "online", "store", "blog", "news", "page", "link", "click", "top", "pro", "club",
        "gg", "fm", "sh", "rs", "to", "ly", "it", "nl", "es", "se", "no", "fi", "dk", "ch",
        "at", "be", "pl", "cz", "ru", "cn", "kr", "in", "br", "mx", "ar", "za", "nz", "ie",
        "pt", "gr", "tr", "il", "ae", "sg", "hk", "tw", "id", "th", "vn", "ph", "my",
    ]

    private static let knownExtensions: Set<String> = [
        "txt", "md", "markdown", "swift", "json", "html", "htm", "css", "scss", "js", "jsx",
        "ts", "tsx", "mjs", "cjs", "py", "rb", "go", "rs", "java", "kt", "kts", "c", "h",
        "cpp", "hpp", "cc", "m", "mm", "cs", "php", "pl", "sh", "bash", "zsh", "fish", "ps1",
        "sql", "xml", "yml", "yaml", "toml", "ini", "cfg", "conf", "env", "log", "lock",
        "csv", "tsv", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "png", "jpg",
        "jpeg", "gif", "webp", "svg", "ico", "bmp", "tiff", "heic", "mp3", "mp4", "mov",
        "avi", "mkv", "wav", "flac", "aac", "ogg", "webm", "zip", "tar", "gz", "bz2", "xz",
        "7z", "rar", "dmg", "pkg", "app", "ipa", "apk", "deb", "rpm", "exe", "dll", "so",
        "dylib", "framework", "xcodeproj", "xcworkspace", "pbxproj", "plist", "entitlements",
        "storyboard", "xib", "wasm", "vue", "svelte", "astro", "mdx", "tex", "bib", "rtf",
        "epub", "otf", "ttf", "woff", "woff2", "gitignore", "gitattributes", "eslintrc",
        "prettierrc", "editorconfig", "dockerignore", "npmignore", "ds_store",
    ]

    private static let knownAbbreviations: Set<String> = [
        "etc", "vs", "fig", "no", "approx", "est", "inc", "corp", "ltd", "jr", "sr",
        "prof", "rev", "gen", "col", "lt", "sgt", "capt", "gov", "pres", "dept", "vol",
        "ch", "sec", "pp", "ed", "trans", "jan", "feb", "mar", "apr", "aug", "sept",
        "sep", "oct", "nov", "dec", "mon", "tue", "wed", "thu", "fri", "sat", "sun",
        "st", "ave", "blvd", "rd",
    ]

    static func isFrench(in text: String) -> Bool {
        if GrammarLanguageSupport.detectLanguage(in: text) == .french { return true }
        guard text.count < 12 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage == .french
    }

    private static func isTargetPunctuation(_ c: unichar) -> Bool {
        c == comma || c == period || c == semicolon || c == colon || c == question || c == exclamation
    }

    private static func isCollapsibleDoubled(_ c: unichar) -> Bool {
        c == comma || c == period || c == semicolon
    }

    private static func isFrenchSpacedPunctuation(_ c: unichar) -> Bool {
        c == question || c == exclamation || c == colon || c == semicolon
    }

    private static func isLetter(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.letters.contains(scalar)
    }

    private static func isLowercaseLetter(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.lowercaseLetters.contains(scalar)
    }

    private static func isDigit(_ c: unichar) -> Bool {
        c >= 0x30 && c <= 0x39
    }

    private static func isWordOrDigit(_ c: unichar) -> Bool {
        isLetter(c) || isDigit(c) || c == 0x27 || c == 0x2019
    }

    private static func isPrecedingProseChar(_ c: unichar) -> Bool {
        if isLetter(c) || isDigit(c) { return true }
        switch c {
        case 0x22, 0x201D, 0x27, 0x2019, 0x29, 0x5D, 0x2A, 0x5F, 0x7E, 0x60: // " ” ' ’ ) ] * _ ~ `
            return true
        default:
            return false
        }
    }

    /// Typing-tier fixes at `boundary` (raw-Markdown UTF-16 offset).
    static func typingEdits(
        at boundary: Int,
        ns: NSString,
        document: MarkdownDocument,
        isFrench: Bool
    ) -> [PunctuationEdit] {
        guard boundary > 0, boundary < ns.length else { return [] }
        let typed = ns.character(at: boundary)
        guard PunctuateVoice.isWordBoundary(typed) || typed == newline else { return [] }

        var cursor = boundary
        while cursor > 0, isWordOrDigit(ns.character(at: cursor - 1)) { cursor -= 1 }
        guard cursor > 0 else { return [] }
        let punctEnd = cursor
        let punctChar = ns.character(at: punctEnd - 1)
        guard isTargetPunctuation(punctChar) else { return [] }
        // Wait for a non-matching boundary so `..` can still become `...`.
        if punctEnd == boundary && typed == punctChar { return [] }

        var punctStart = punctEnd - 1
        while punctStart > 0, ns.character(at: punctStart - 1) == punctChar { punctStart -= 1 }

        let probe = NSRange(location: punctStart, length: punctEnd - punctStart)
        guard isProseLocation(punctStart, ns: ns, document: document) else { return [] }
        return edits(in: probe, ns: ns, isFrench: isFrench)
    }

    /// Merges spacing edits into `base`, combining adjacent zero-length space insertions with
    /// word replacements at the same offset so right-to-left application stays unambiguous.
    static func merge(_ spacingEdits: [PunctuationEdit], into base: [PunctuationEdit]) -> [PunctuationEdit] {
        guard !spacingEdits.isEmpty else { return base }
        var result = base
        for edit in spacingEdits {
            if edit.range.length == 0,
               let index = result.firstIndex(where: { $0.range.location == edit.range.location && $0.range.length > 0 }) {
                result[index].replacement = edit.replacement + result[index].replacement
                for rule in edit.rules where !result[index].rules.contains(rule) {
                    result[index].rules.append(rule)
                }
                continue
            }
            let overlaps = result.contains { existing in
                let maxExisting = NSMaxRange(existing.range)
                let maxEdit = NSMaxRange(edit.range)
                return edit.range.location < maxExisting && existing.range.location < maxEdit
                    || (edit.range.length == 0 && existing.range.length == 0 && edit.range.location == existing.range.location)
            }
            if !overlaps {
                result.append(edit)
            }
        }
        return result
    }

    private static func isProseLocation(_ location: Int, ns: NSString, document: MarkdownDocument) -> Bool {
        guard !GrammarVoice.insideUnclosedSpan(before: location, ns: ns) else { return false }
        var current: MarkdownNode? = FormattingVoice.node(at: location, under: document.root)
        guard current?.kind == .text else { return false }
        while let node = current {
            switch node.kind {
            case .code, .codeBlock, .math, .htmlInline, .htmlBlock, .frontMatter, .image, .link, .table, .linkReferenceDefinition:
                return false
            default:
                current = node.parent
            }
        }
        return true
    }

    /// Scans `range` (within a plain-text prose node) for punctuation spacing and doubled
    /// punctuation fixes.
    static func edits(in range: NSRange, ns: NSString, isFrench: Bool) -> [PunctuationEdit] {
        var out: [PunctuationEdit] = []
        var i = range.location
        let limit = min(NSMaxRange(range), ns.length)

        while i < limit {
            let c = ns.character(at: i)
            guard isTargetPunctuation(c) else {
                i += 1
                continue
            }
            // Only process each punctuation run from its first character.
            if i > 0 && ns.character(at: i - 1) == c {
                i += 1
                continue
            }
            var runEnd = i + 1
            while runEnd < ns.length, ns.character(at: runEnd) == c { runEnd += 1 }
            let runLen = runEnd - i

            // Skip if part of a URL, path, email, query string, hashtag, or snake_case token.
            if isSpecialToken(around: i, runEnd: runEnd, ns: ns) {
                i = runEnd
                continue
            }
            // Skip `:shortcode:` emoji (`:smile:`).
            if c == colon && runLen == 1 && isShortcodeAfter(runEnd, ns: ns) {
                i = runEnd
                continue
            }

            // 1. Space before punctuation.
            var spaceStart = i
            while spaceStart > 0, ns.character(at: spaceStart - 1) == space { spaceStart -= 1 }
            var removeSpaceBefore = spaceStart < i
            if removeSpaceBefore {
                if spaceStart == 0 || !isPrecedingProseChar(ns.character(at: spaceStart - 1)) {
                    removeSpaceBefore = false
                } else if isFrench && isFrenchSpacedPunctuation(c) {
                    removeSpaceBefore = false
                } else if c == period && runLen >= 3 {
                    removeSpaceBefore = false
                } else if c == exclamation && runEnd < ns.length && ns.character(at: runEnd) == 0x5B { // ![
                    removeSpaceBefore = false
                } else if (c == colon || c == semicolon) && isEmoticonAfter(runEnd, ns: ns) {
                    removeSpaceBefore = false
                } else if c == period && runLen == 1 && isDotfileOrExtensionAfter(runEnd, ns: ns) {
                    removeSpaceBefore = false
                }
            }

            // 2. Doubled punctuation (`,,`, `..`, `;;`).
            let collapseDoubled = runLen == 2 && isCollapsibleDoubled(c)
                && (spaceStart > 0 && isPrecedingProseChar(ns.character(at: spaceStart - 1)))

            // 3. Space after punctuation when a letter follows.
            var insertSpaceAfter = false
            if runLen == 1 || collapseDoubled {
                if runEnd < ns.length, isLetter(ns.character(at: runEnd)) {
                    if spaceStart > 0 && isPrecedingProseChar(ns.character(at: spaceStart - 1)) {
                        insertSpaceAfter = shouldInsertSpaceAfter(
                            punct: c,
                            punctStart: i,
                            runEnd: runEnd,
                            ns: ns
                        )
                    }
                }
            }

            if removeSpaceBefore || collapseDoubled || insertSpaceAfter {
                let editStart = removeSpaceBefore ? spaceStart : i
                let editRange = NSRange(location: editStart, length: runEnd - editStart)
                let punctStr = String(UnicodeScalar(c)!)
                let replacementBase = (collapseDoubled || runLen == 1)
                    ? punctStr
                    : String(repeating: punctStr, count: runLen)
                let replacement = insertSpaceAfter ? replacementBase + " " : replacementBase
                if replacement != ns.substring(with: editRange) {
                    out.append(PunctuationEdit(range: editRange, replacement: replacement, rules: [.formatSpacing]))
                }
            }

            i = runEnd
        }

        return out
    }

    private static func isEmoticonAfter(_ pos: Int, ns: NSString) -> Bool {
        guard pos < ns.length else { return false }
        switch ns.character(at: pos) {
        case 0x29, 0x28, 0x2D, 0x33, 0x2F, 0x7C: // ) ( - 3 / |
            return true
        case 0x44, 0x50, 0x70, 0x4F, 0x6F: // D P p O o (only when not starting a word)
            return pos + 1 >= ns.length || !isLetter(ns.character(at: pos + 1))
        default:
            return false
        }
    }

    private static func isShortcodeAfter(_ pos: Int, ns: NSString) -> Bool {
        var end = pos
        while end < ns.length {
            let ch = ns.character(at: end)
            if isLetter(ch) || isDigit(ch) || ch == 0x5F || ch == 0x2D || ch == 0x2B { // _ - +
                end += 1
            } else {
                break
            }
        }
        return end > pos && end < ns.length && ns.character(at: end) == colon
    }

    private static func isDotfileOrExtensionAfter(_ pos: Int, ns: NSString) -> Bool {
        guard pos < ns.length, isLowercaseLetter(ns.character(at: pos)) else { return false }
        var end = pos
        while end < ns.length, isLetter(ns.character(at: end)) || isDigit(ns.character(at: end)) { end += 1 }
        let word = ns.substring(with: NSRange(location: pos, length: end - pos)).lowercased()
        return knownExtensions.contains(word)
    }

    private static func isSpecialToken(around punctStart: Int, runEnd: Int, ns: NSString) -> Bool {
        var tokenStart = punctStart
        while tokenStart > 0 {
            let c = ns.character(at: tokenStart - 1)
            if c == space || c == tab || c == newline { break }
            tokenStart -= 1
        }
        var tokenEnd = runEnd
        while tokenEnd < ns.length {
            let c = ns.character(at: tokenEnd)
            if c == space || c == tab || c == newline { break }
            tokenEnd += 1
        }
        let token = ns.substring(with: NSRange(location: tokenStart, length: tokenEnd - tokenStart))
        if token.contains("://") || token.lowercased().hasPrefix("www.") { return true }
        if token.contains("/") || token.contains("\\") || token.contains("@") || token.contains("=")
            || token.contains("&") || token.contains("_") || token.contains("#")
            || token.contains("<") || token.contains(">") {
            return true
        }
        // Inside an unclosed `<tag ...>` spanning multiple lines/tokens (e.g. `<foo bar=baz\nbim!bop />`).
        var scan = tokenStart
        while scan > 0 {
            let ch = ns.character(at: scan - 1)
            if ch == 0x3E { break } // '>'
            if ch == 0x3C { // '<'
                if scan < ns.length && isLetter(ns.character(at: scan)) {
                    return true
                }
                break
            }
            if ch == newline && scan >= 2 && ns.character(at: scan - 2) == newline { break }
            scan -= 1
        }
        return false
    }

    private static func shouldInsertSpaceAfter(
        punct: unichar,
        punctStart: Int,
        runEnd: Int,
        ns: NSString
    ) -> Bool {
        if punct == exclamation && ns.character(at: runEnd) == 0x5B { return false }
        if (punct == colon || punct == semicolon) && isEmoticonAfter(runEnd, ns: ns) { return false }
        // Keep `:shortcode:` emoji intact.
        if punct == colon && punctStart > 0 && isLetter(ns.character(at: punctStart - 1)) {
            var afterEnd = runEnd
            while afterEnd < ns.length, isLetter(ns.character(at: afterEnd)) || isDigit(ns.character(at: afterEnd)) {
                afterEnd += 1
            }
            if afterEnd < ns.length && ns.character(at: afterEnd) == colon { return false }
        }
        guard punct == period else { return true }

        // Digit before `.` followed by lowercase letter (e.g. `v1.a` or `3.a`) is a version/section, not prose.
        if punctStart > 0 && isDigit(ns.character(at: punctStart - 1)) && isLowercaseLetter(ns.character(at: runEnd)) {
            return false
        }

        // Inspect contiguous word/dot segments around the period.
        var leftStart = punctStart
        while leftStart > 0 {
            let ch = ns.character(at: leftStart - 1)
            if isLetter(ch) || isDigit(ch) || ch == period { leftStart -= 1 } else { break }
        }
        let left = ns.substring(with: NSRange(location: leftStart, length: punctStart - leftStart))

        // Broken ordered list marker at line start (`1.First`), handled by `.formatLists`.
        if !left.isEmpty && left.allSatisfy({ $0.isASCII && $0.isNumber }) {
            var linePos = leftStart
            while linePos > 0 {
                let ch = ns.character(at: linePos - 1)
                if ch == newline { break }
                if ch != space && ch != tab && ch != 0x3E { break } // space, tab, >
                linePos -= 1
            }
            if linePos == 0 || ns.character(at: linePos - 1) == newline {
                return false
            }
        }

        var rightEnd = runEnd
        while rightEnd < ns.length {
            let ch = ns.character(at: rightEnd)
            if isLetter(ch) || isDigit(ch) || ch == period { rightEnd += 1 } else { break }
        }
        let right = ns.substring(with: NSRange(location: runEnd, length: rightEnd - runEnd))

        // Multi-dot tokens (`e.g.`, `i.e.`, `U.S.`, `a.m.`, `sub.domain.com`) stay intact.
        if left.contains(".") || right.contains(".") { return false }

        // Known abbreviations (`etc.next`, `vs.other`) followed by lowercase stay intact.
        if isLowercaseLetter(ns.character(at: runEnd)) && knownAbbreviations.contains(left.lowercased()) {
            return false
        }

        // Domains and file names (`example.com`, `README.md`, `Package.swift`, `EXAMPLE.COM`).
        let isUniformCase = right == right.lowercased() || right == right.uppercased()
        if isUniformCase {
            let lowerRight = right.lowercased()
            if knownTLDs.contains(lowerRight) || knownExtensions.contains(lowerRight) {
                return false
            }
        }

        return true
    }
}
