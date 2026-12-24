//
//  WritingBandleader.swift
//  Swash
//
//  The writing partner's pause tier (#61, #101): when you pause, a "bandleader" reads the
//  paragraph you're writing and decides what should play next.
//
//  Uses the contract in Pixerate/schemas#73. Leaves out code blocks, math and tables, and never
//  sends the whole document, as the privacy text promises.
//

import Foundation
import NaturalLanguage
import Observation
import PixerateMarkdown
#if os(macOS)
import AppKit
#endif

// MARK: - Schema Types (Pixerate/schemas#73)

nonisolated enum JazzTextFlavor: String, Codable, Sendable, CaseIterable {
    case commonmark = "commonmark"
    case gfm = "gfm"
    case slack = "slack"
}

extension MarkdownFlavor {
    var jazzTextFlavor: JazzTextFlavor {
        switch self {
        case .github: return .gfm
        case .commonMark, .original: return .commonmark
        case .slack: return .slack
        }
    }
}

/// How far the bandleader may go on a pause (#229, Pixerate/schemas#87): `copyedit` keeps to
/// corrections and house-style fixes it is sure of, with no unsolicited rewriting; `ghostwrite`
/// also synthesizes and rewrites prose (tone, structure) in place.
nonisolated enum JazzTextEngagementMode: String, Codable, Sendable, CaseIterable {
    case copyedit = "copyedit"
    case ghostwrite = "ghostwrite"
}

/// Optional writing-craft style brief sent to Pixerate's Ghostwrite server loop (`@pixerate/jazz`).
nonisolated enum JazzGhostwriteStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case general = "general"
    case business = "business"
    case technical = "technical"
    case narrative = "narrative"
    case persuasive = "persuasive"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .business: return "Business"
        case .technical: return "Technical"
        case .narrative: return "Narrative"
        case .persuasive: return "Persuasive"
        }
    }

    var summary: String {
        switch self {
        case .general: return "Plain, direct prose that keeps your natural voice."
        case .business: return "Lead with the point, concrete stakes, and one clear ask."
        case .technical: return "Task-focused steps with exact terms, dates, and warnings."
        case .narrative: return "Tight scene beats, active conflict, and fewer filter verbs."
        case .persuasive: return "Clear reader outcomes, honest proof, and one focused CTA."
        }
    }
}

nonisolated enum JazzTextGenre: String, Codable, Sendable, CaseIterable {
    case prose = "prose"
    case notes = "notes"
    case chat = "chat"
    case poem = "poem"
    case dialogue = "dialogue"
    case quote = "quote"
    case list = "list"
    case technical = "technical"
    case heading = "heading"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).lowercased()
        switch raw {
        case "verse", "poetry", "poem": self = .poem
        case "quotation", "quote", "blockquote": self = .quote
        case "dialogue", "dialog": self = .dialogue
        default:
            guard let value = JazzTextGenre(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown genre: \(raw)")
            }
            self = value
        }
    }
}

nonisolated enum JazzTextSuggestionKind: String, Codable, Sendable, CaseIterable {
    case list = "list"
    case heading = "heading"
    case math = "math"
    case title = "title"
    case alert = "alert"
    case quote = "quote"
    case spelling = "spelling"
    case wrongWord = "wrong-word"
    case houseStyle = "house-style"
    case tone = "tone"
    case punctuation = "punctuation"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "list": self = .list
        case "heading": self = .heading
        case "math": self = .math
        case "title": self = .title
        case "alert": self = .alert
        case "quote": self = .quote
        case "spelling": self = .spelling
        case "wrong-word", "wrongWord", "wrong_word": self = .wrongWord
        case "house-style", "houseStyle", "house_style", "terms", "team-terms", "vocabulary": self = .houseStyle
        case "tone": self = .tone
        case "punctuation": self = .punctuation
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown JazzTextSuggestionKind: \(raw)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var title: String {
        switch self {
        case .list: return "Make this a list"
        case .heading: return "Make this a heading"
        case .math: return "Format as math"
        case .title: return "Make this a title"
        case .alert: return "Format as alert"
        case .quote: return "Format as quote"
        case .spelling: return "Fix spelling"
        case .wrongWord: return "Use the right word"
        case .houseStyle: return "Follow house style"
        case .tone: return "Adjust tone"
        case .punctuation: return "Fix punctuation"
        }
    }

    /// True when the suggestion edits words or phrases inline through the partner's cursor or
    /// underline offer (#98, #120), rather than proposing a block-level structural card.
    var isInlineEdit: Bool {
        switch self {
        case .spelling, .wrongWord, .houseStyle, .tone, .punctuation:
            return true
        case .list, .heading, .math, .title, .alert, .quote:
            return false
        }
    }

    /// True when the suggestion is governed by the spelling & vocabulary tier (#98, #120).
    var isSpellingKind: Bool {
        switch self {
        case .spelling, .wrongWord, .houseStyle:
            return true
        default:
            return false
        }
    }
}

nonisolated enum JazzTextVoiceId: String, Codable, Sendable, CaseIterable {
    case punctuate = "punctuate"
    case smartTypography = "smart-typography"
    case chat = "chat"
    case grammar = "grammar"
}

nonisolated enum JazzTextGrammarRule: String, Codable, Sendable, CaseIterable {
    case agreementAndTense = "agreement-and-tense"
    case missingWords = "missing-words"
    case doubledWords = "doubled-words"
    case aAndAn = "a-and-an"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).lowercased()
        switch raw {
        case "agreement-and-tense", "agreementandtense", "agreement", "tense", "word-form", "wordform":
            self = .agreementAndTense
        case "missing-words", "missingwords", "missing-word", "missingword", "missing":
            self = .missingWords
        case "doubled-words", "doubledwords", "doubled-word", "doubledword", "doubled":
            self = .doubledWords
        case "a-and-an", "aandan", "article", "articles":
            self = .aAndAn
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown grammar rule: \(raw)"
            )
        }
    }

    var punctuationRule: PunctuationRule {
        switch self {
        case .agreementAndTense: return .agreementAndTense
        case .missingWords: return .missingWords
        case .doubledWords: return .doubledWords
        case .aAndAn: return .aAndAn
        }
    }
}

nonisolated struct JazzTextGrammarCorrection: Codable, Sendable, Equatable {
    var rule: JazzTextGrammarRule
    var range: JazzTextRange
    var replacement: String
    var confidence: Double
    var why: String?

    init(
        rule: JazzTextGrammarRule,
        range: JazzTextRange,
        replacement: String,
        confidence: Double = 1.0,
        why: String? = nil
    ) {
        self.rule = rule
        self.range = range
        self.replacement = replacement
        self.confidence = confidence
        self.why = why
    }

    enum CodingKeys: String, CodingKey {
        case rule
        case kind
        case range
        case replacement
        case confidence
        case why
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let rule = try container.decodeIfPresent(JazzTextGrammarRule.self, forKey: .rule) {
            self.rule = rule
        } else {
            self.rule = try container.decode(JazzTextGrammarRule.self, forKey: .kind)
        }
        self.range = try container.decode(JazzTextRange.self, forKey: .range)
        self.replacement = try container.decode(String.self, forKey: .replacement)
        self.confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1.0
        self.why = try container.decodeIfPresent(String.self, forKey: .why)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rule, forKey: .rule)
        try container.encode(range, forKey: .range)
        try container.encode(replacement, forKey: .replacement)
        try container.encode(confidence, forKey: .confidence)
        try container.encodeIfPresent(why, forKey: .why)
    }
}

nonisolated struct JazzTextRange: Codable, Sendable, Equatable {
    var start: Int
    var end: Int

    init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

nonisolated struct JazzTextSuggestion: Codable, Sendable, Equatable {
    var id: String?
    var kind: JazzTextSuggestionKind
    var range: JazzTextRange
    var replacement: String
    var why: String
    var confidence: Double?
    var applyAtOnce: Bool?
    var checkId: String?
    /// Other replacements that fit as well (#128). A suggestion with alternatives is never applied
    /// at once: the person chooses.
    var alternatives: [String]?

    init(
        id: String? = nil,
        kind: JazzTextSuggestionKind,
        range: JazzTextRange,
        replacement: String,
        why: String,
        confidence: Double? = nil,
        applyAtOnce: Bool? = nil,
        checkId: String? = nil,
        alternatives: [String]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.range = range
        self.replacement = replacement
        self.why = why
        self.confidence = confidence
        self.applyAtOnce = applyAtOnce
        self.checkId = checkId
        self.alternatives = alternatives
    }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case range
        case replacement
        case why
        case confidence
        case applyAtOnce
        case checkId
        case alternatives
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id)
        self.kind = try container.decode(JazzTextSuggestionKind.self, forKey: .kind)
        self.range = try container.decode(JazzTextRange.self, forKey: .range)
        self.replacement = try container.decode(String.self, forKey: .replacement)
        self.why = try container.decodeIfPresent(String.self, forKey: .why) ?? ""
        self.confidence = try container.decodeIfPresent(Double.self, forKey: .confidence)
        self.applyAtOnce = try container.decodeIfPresent(Bool.self, forKey: .applyAtOnce)
        self.checkId = try container.decodeIfPresent(String.self, forKey: .checkId)
        self.alternatives = try container.decodeIfPresent([String].self, forKey: .alternatives)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(range, forKey: .range)
        try container.encode(replacement, forKey: .replacement)
        try container.encode(why, forKey: .why)
        try container.encodeIfPresent(confidence, forKey: .confidence)
        try container.encodeIfPresent(applyAtOnce, forKey: .applyAtOnce)
        try container.encodeIfPresent(checkId, forKey: .checkId)
        if let alternatives, !alternatives.isEmpty { try container.encode(alternatives, forKey: .alternatives) }
    }

    /// Stable identifier used when reporting feedback (`Pixerate/schemas#87`) even if the server omitted `id`.
    var effectiveId: String {
        id ?? "\(kind.rawValue):\(range.start)-\(range.end):\(replacement)"
    }

    /// Marks the id of a suggestion Apple Intelligence made that was merged into Pixerate's answer:
    /// what the person did with it stays on the device (`PixerateWritingBandleader.reportFeedback`).
    static let onDeviceIdPrefix = "on-device:"

    /// Title shown on the suggestion prompt: `"Fix list"` when repairing an existing or broken list,
    /// `"Make this a list"` when turning plain text into a list.
    func promptTitle(replacing original: String? = nil) -> String {
        if kind == .list, let original, Self.looksLikeExistingOrBrokenList(original) {
            return "Fix list"
        }
        return kind.title
    }

    private static let existingOrBrokenListLinePattern = try! NSRegularExpression(
        pattern: "^[ \\t]{0,3}(?:[-*+][ \\t]+\\S|[•◦▪‣][ \\t]*\\S|\\d{1,3}[.)][ \\t]*[\\p{L}\\[`*_~]|[-*+]?[ \\t]*\\[[ xX]?\\][ \\t]*\\S|\\(\\d{1,3}\\)[ \\t]+\\S|\\([a-zA-Z]\\)[ \\t]+\\S|\\d{1,3}[ \\t]+[-–—][ \\t]+\\S)")
    private static let missingBulletListLinePattern = try! NSRegularExpression(
        pattern: "^[ \\t]{0,3}([-*+])(?=\\p{L})")

    private static func looksLikeExistingOrBrokenList(_ text: String) -> Bool {
        var missingBulletLines = 0
        for lineSub in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(lineSub)
            let nsLine = line as NSString
            let full = NSRange(location: 0, length: nsLine.length)
            if existingOrBrokenListLinePattern.firstMatch(in: line, range: full) != nil {
                return true
            }
            if let m = missingBulletListLinePattern.firstMatch(in: line, range: full) {
                let marker = nsLine.substring(with: m.range(at: 1))
                let tail = nsLine.substring(from: NSMaxRange(m.range(at: 1)))
                if marker != "*" || !tail.contains("*") {
                    missingBulletLines += 1
                    if missingBulletLines >= 2 { return true }
                }
            }
        }
        return false
    }

    /// Certain inline suggestions apply at once through the partner's cursor in Automatic mode;
    /// lower-confidence or ambiguous ones are offered as underlined suggestions (#103, #120).
    var shouldApplyAtOnce: Bool {
        guard kind.isInlineEdit, alternatives?.isEmpty ?? true else { return false }
        if let applyAtOnce { return applyAtOnce }
        if let confidence { return confidence >= 0.85 }
        return true
    }
}

// MARK: - Feedback Schema Types (Pixerate/schemas#87)

nonisolated enum JazzTextFeedbackOutcome: String, Codable, Sendable, CaseIterable {
    case accepted = "accepted"
    case edited = "edited"
    case dismissed = "dismissed"
    case ignored = "ignored"
    case undone = "undone"
}

nonisolated struct JazzTextFeedbackItem: Codable, Sendable, Equatable {
    var suggestionId: String
    var kind: JazzTextSuggestionKind
    var outcome: JazzTextFeedbackOutcome
    var original: String?
    var replacement: String
    var finalText: String?
    var checkId: String?

    init(
        suggestionId: String,
        kind: JazzTextSuggestionKind,
        outcome: JazzTextFeedbackOutcome,
        original: String? = nil,
        replacement: String,
        finalText: String? = nil,
        checkId: String? = nil
    ) {
        self.suggestionId = suggestionId
        self.kind = kind
        self.outcome = outcome
        self.original = original
        self.replacement = replacement
        self.finalText = finalText
        self.checkId = checkId
    }

    enum CodingKeys: String, CodingKey {
        case suggestionId
        case kind
        case outcome
        case original
        case replacement
        case finalText
        case checkId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.suggestionId = try container.decode(String.self, forKey: .suggestionId)
        self.kind = try container.decode(JazzTextSuggestionKind.self, forKey: .kind)
        self.outcome = try container.decode(JazzTextFeedbackOutcome.self, forKey: .outcome)
        self.original = try container.decodeIfPresent(String.self, forKey: .original)
        self.replacement = try container.decode(String.self, forKey: .replacement)
        self.finalText = try container.decodeIfPresent(String.self, forKey: .finalText)
        self.checkId = try container.decodeIfPresent(String.self, forKey: .checkId)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(suggestionId, forKey: .suggestionId)
        try container.encode(kind, forKey: .kind)
        try container.encode(outcome, forKey: .outcome)
        try container.encodeIfPresent(original, forKey: .original)
        try container.encode(replacement, forKey: .replacement)
        try container.encodeIfPresent(finalText, forKey: .finalText)
        try container.encodeIfPresent(checkId, forKey: .checkId)
    }
}

nonisolated struct JazzTextFeedbackRequest: Codable, Sendable, Equatable {
    var items: [JazzTextFeedbackItem]
    var teamId: String?

    init(items: [JazzTextFeedbackItem], teamId: String? = nil) {
        self.items = items
        self.teamId = teamId
    }

    enum CodingKeys: String, CodingKey {
        case items
        case teamId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try container.decodeIfPresent([JazzTextFeedbackItem].self, forKey: .items) ?? []
        self.teamId = try container.decodeIfPresent(String.self, forKey: .teamId)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
        try container.encodeIfPresent(teamId, forKey: .teamId)
    }
}

nonisolated struct JazzTextVoice: Codable, Sendable, Equatable {
    var voice: JazzTextVoiceId
    var strength: Double
    var disabledRules: [String]?

    init(voice: JazzTextVoiceId, strength: Double = 1.0, disabledRules: [String]? = nil) {
        self.voice = voice
        self.strength = strength
        self.disabledRules = disabledRules
    }

    enum CodingKeys: String, CodingKey {
        case voice
        case strength
        case disabledRules
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.voice = try container.decode(JazzTextVoiceId.self, forKey: .voice)
        self.strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 1.0
        self.disabledRules = try container.decodeIfPresent([String].self, forKey: .disabledRules)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(voice, forKey: .voice)
        try container.encode(strength, forKey: .strength)
        try container.encodeIfPresent(disabledRules, forKey: .disabledRules)
    }
}

nonisolated struct JazzTextVoiceStats: Codable, Sendable, Equatable {
    var kept: Int
    var undone: Int

    nonisolated init(kept: Int = 0, undone: Int = 0) {
        self.kept = kept
        self.undone = undone
    }

    enum CodingKeys: String, CodingKey {
        case kept
        case undone
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kept = try container.decodeIfPresent(Int.self, forKey: .kept) ?? 0
        self.undone = try container.decodeIfPresent(Int.self, forKey: .undone) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kept, forKey: .kept)
        try container.encode(undone, forKey: .undone)
    }
}

nonisolated struct JazzTextVoiceState: Codable, Sendable, Equatable {
    var voice: JazzTextVoiceId
    var strength: Double
    var kept: Int
    var undone: Int
    var rules: [String: JazzTextVoiceStats]

    nonisolated init(
        voice: JazzTextVoiceId,
        strength: Double = 1.0,
        kept: Int = 0,
        undone: Int = 0,
        rules: [String: JazzTextVoiceStats] = [:]
    ) {
        self.voice = voice
        self.strength = strength
        self.kept = kept
        self.undone = undone
        self.rules = rules
    }

    enum CodingKeys: String, CodingKey {
        case voice
        case strength
        case kept
        case undone
        case rules
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.voice = try container.decode(JazzTextVoiceId.self, forKey: .voice)
        self.strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 1.0
        self.kept = try container.decodeIfPresent(Int.self, forKey: .kept) ?? 0
        self.undone = try container.decodeIfPresent(Int.self, forKey: .undone) ?? 0
        self.rules = try container.decodeIfPresent([String: JazzTextVoiceStats].self, forKey: .rules) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(voice, forKey: .voice)
        try container.encode(strength, forKey: .strength)
        try container.encode(kept, forKey: .kept)
        try container.encode(undone, forKey: .undone)
        try container.encode(rules, forKey: .rules)
    }
}

nonisolated struct JazzTextLeadRequest: Codable, Sendable, Equatable {
    var paragraph: String
    var before: String?
    var after: String?
    var flavor: JazzTextFlavor
    var voices: [JazzTextVoiceState]
    var teamId: String?
    var language: String?
    var feedback: [JazzTextFeedbackItem]?
    /// How far the partner may go on this pause (#229). Absent means `copyedit`, which is what a server that predates
    /// the field does.
    var engagementMode: JazzTextEngagementMode?
    /// Optional writing-craft style brief for Ghostwrite (`@pixerate/jazz#90`, Swash#511).
    /// Absent or `general` keeps default behavior.
    var ghostwriteStyle: JazzGhostwriteStyle?
    /// Whether this client understands `unchanged` answers (`JazzTextLeadResponse.unchanged`), so the
    /// server may skip its model call when nothing needs changing (Pixerate/pixerate#858). Only the
    /// editor's pause tier sends it, since it keeps the paragraph's voice settings on such an answer;
    /// absent, the server always answers with a full palette.
    var acceptsUnchanged: Bool?
    /// The sentence just edited in the middle (UTF-16 offsets into `paragraph`), to read with the
    /// most care: the as-you-type checks only look behind each word as it's typed. Sent to
    /// Pixerate as `focus` (Pixerate/schemas#120); a server on an older schema drops it.
    var focus: JazzTextRange?

    init(
        paragraph: String,
        before: String? = nil,
        after: String? = nil,
        flavor: JazzTextFlavor = .gfm,
        voices: [JazzTextVoiceState] = [],
        teamId: String? = nil,
        language: String? = nil,
        feedback: [JazzTextFeedbackItem]? = nil,
        engagementMode: JazzTextEngagementMode? = nil,
        ghostwriteStyle: JazzGhostwriteStyle? = nil,
        acceptsUnchanged: Bool? = nil,
        focus: JazzTextRange? = nil
    ) {
        self.paragraph = paragraph
        self.before = before
        self.after = after
        self.flavor = flavor
        self.voices = voices
        self.teamId = teamId
        self.language = language
        self.feedback = feedback
        self.engagementMode = engagementMode
        self.ghostwriteStyle = ghostwriteStyle
        self.acceptsUnchanged = acceptsUnchanged
        self.focus = focus
    }

    enum CodingKeys: String, CodingKey {
        case paragraph
        case before
        case after
        case flavor
        case voices
        case teamId
        case language
        case feedback
        case engagementMode
        case ghostwriteStyle
        case acceptsUnchanged
        case focus
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.paragraph = try container.decode(String.self, forKey: .paragraph)
        self.before = try container.decodeIfPresent(String.self, forKey: .before)
        self.after = try container.decodeIfPresent(String.self, forKey: .after)
        self.flavor = try container.decodeIfPresent(JazzTextFlavor.self, forKey: .flavor) ?? .gfm
        self.voices = try container.decodeIfPresent([JazzTextVoiceState].self, forKey: .voices) ?? []
        self.teamId = try container.decodeIfPresent(String.self, forKey: .teamId)
        self.language = try container.decodeIfPresent(String.self, forKey: .language)
        self.feedback = try container.decodeIfPresent([JazzTextFeedbackItem].self, forKey: .feedback)
        self.engagementMode = try container.decodeIfPresent(JazzTextEngagementMode.self, forKey: .engagementMode)
        self.ghostwriteStyle = try container.decodeIfPresent(JazzGhostwriteStyle.self, forKey: .ghostwriteStyle)
        self.acceptsUnchanged = try container.decodeIfPresent(Bool.self, forKey: .acceptsUnchanged)
        self.focus = try container.decodeIfPresent(JazzTextRange.self, forKey: .focus)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(paragraph, forKey: .paragraph)
        try container.encodeIfPresent(before, forKey: .before)
        try container.encodeIfPresent(after, forKey: .after)
        try container.encode(flavor, forKey: .flavor)
        try container.encode(voices, forKey: .voices)
        try container.encodeIfPresent(teamId, forKey: .teamId)
        try container.encodeIfPresent(language, forKey: .language)
        try container.encodeIfPresent(feedback, forKey: .feedback)
        try container.encodeIfPresent(engagementMode, forKey: .engagementMode)
        try container.encodeIfPresent(ghostwriteStyle, forKey: .ghostwriteStyle)
        try container.encodeIfPresent(acceptsUnchanged, forKey: .acceptsUnchanged)
        try container.encodeIfPresent(focus, forKey: .focus)
    }
}

nonisolated struct JazzTextLeadResponse: Codable, Sendable, Equatable {
    var genre: JazzTextGenre
    var palette: [JazzTextVoice]
    var suggestions: [JazzTextSuggestion]
    var grammar: [JazzTextGrammarCorrection]
    var vocabulary: [String]?
    var why: String
    var fuelBalance: Int?
    /// The bandleader has nothing to change (Pixerate/pixerate#858): keep the paragraph's current
    /// genre, palette and disabled rules and show no suggestions. `genre`, `palette`, `suggestions`
    /// and `why` are placeholders then. Only sent when the request set `acceptsUnchanged`.
    var unchanged: Bool

    init(
        genre: JazzTextGenre,
        palette: [JazzTextVoice],
        suggestions: [JazzTextSuggestion] = [],
        grammar: [JazzTextGrammarCorrection] = [],
        vocabulary: [String]? = nil,
        why: String,
        fuelBalance: Int? = nil,
        unchanged: Bool = false
    ) {
        self.genre = genre
        self.palette = palette
        self.suggestions = suggestions
        self.grammar = grammar
        self.vocabulary = vocabulary
        self.why = why
        self.fuelBalance = fuelBalance
        self.unchanged = unchanged
    }

    enum CodingKeys: String, CodingKey {
        case genre
        case palette
        case suggestions
        case grammar
        case vocabulary
        case why
        case fuelBalance
        case unchanged
    }

    private struct LossySuggestion: Decodable {
        let value: JazzTextSuggestion?
        init(from decoder: Decoder) throws {
            value = try? JazzTextSuggestion(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.genre = try container.decode(JazzTextGenre.self, forKey: .genre)
        self.palette = try container.decode([JazzTextVoice].self, forKey: .palette)
        self.suggestions = try container.decodeIfPresent([LossySuggestion].self, forKey: .suggestions)?.compactMap(\.value) ?? []
        self.grammar = try container.decodeIfPresent([JazzTextGrammarCorrection].self, forKey: .grammar) ?? []
        self.vocabulary = try container.decodeIfPresent([String].self, forKey: .vocabulary)
        self.why = try container.decode(String.self, forKey: .why)
        self.fuelBalance = try container.decodeIfPresent(Int.self, forKey: .fuelBalance)
        self.unchanged = try container.decodeIfPresent(Bool.self, forKey: .unchanged) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(genre, forKey: .genre)
        try container.encode(palette, forKey: .palette)
        try container.encode(suggestions, forKey: .suggestions)
        if !grammar.isEmpty {
            try container.encode(grammar, forKey: .grammar)
        }
        try container.encodeIfPresent(vocabulary, forKey: .vocabulary)
        try container.encode(why, forKey: .why)
        try container.encodeIfPresent(fuelBalance, forKey: .fuelBalance)
        if unchanged {
            try container.encode(true, forKey: .unchanged)
        }
    }

    /// This reply with `settings` in place of its own reading of the paragraph.
    func reading(_ settings: ParagraphVoiceSettings) -> JazzTextLeadResponse {
        var reply = self
        reply.genre = settings.genre
        reply.palette = settings.palette
        return reply
    }

    /// Merges on-device Copyedit findings (grammar, context spelling, wrong words, run-on
    /// punctuation) into a Pixerate v1 response so subscribers never receive less Copyediting
    /// than on-device users. Leaves Ghostwrite whole-paragraph rewrites (`.tone`) untouched.
    func mergingOnDeviceCopyedit(_ onDevice: JazzTextLeadResponse) -> JazzTextLeadResponse {
        if suggestions.contains(where: { $0.kind == .tone }) {
            return self
        }
        var merged = self
        if unchanged {
            // `unchanged` carries placeholders: read the paragraph as the on-device model did, so a
            // poem isn't punctuated as prose when the session has no settings to keep for it
            merged.genre = onDevice.genre
            merged.palette = onDevice.palette
            merged.why = onDevice.why
        }
        if merged.grammar.isEmpty && !onDevice.grammar.isEmpty {
            merged.grammar = onDevice.grammar
        }
        for candidate in onDevice.suggestions where candidate.kind.isInlineEdit && candidate.kind != .tone {
            let overlaps = merged.suggestions.contains { existing in
                existing.range.start < candidate.range.end && candidate.range.start < existing.range.end
            }
            if !overlaps {
                var local = candidate
                local.id = JazzTextSuggestion.onDeviceIdPrefix + candidate.effectiveId
                merged.suggestions.append(local)
            }
        }
        return merged
    }
}

// MARK: - WritingBandleader Protocol & Providers

/// Remembers suggestions dismissed, vocabulary learned, and feedback reported during the editing session.
nonisolated final class BandleaderSessionMemory: @unchecked Sendable {
    private var dismissedSuggestionKeys: Set<String> = []
    private var dismissedSuggestionIds: Set<String> = []
    private var dismissedWordReplacements: Set<String> = []
    private var learnedVocabulary: Set<String> = []
    private var feedbackHistory: [JazzTextFeedbackItem] = []

    init() {}

    func dismiss(suggestion: JazzTextSuggestion, in paragraph: String) {
        let key = makeKey(suggestion: suggestion, paragraph: paragraph)
        dismissedSuggestionKeys.insert(key)
        // Only a server id names the same suggestion across paragraphs; the derived id doesn't
        if let id = suggestion.id { dismissedSuggestionIds.insert(id) }
        let ns = paragraph as NSString
        let range = suggestion.range.nsRange
        if range.location >= 0, NSMaxRange(range) <= ns.length {
            let original = ns.substring(with: range)
            dismissWord(original, replacement: suggestion.replacement, suggestionId: suggestion.id)
        }
    }

    /// Not to suggest `replacement` for `original` again this session. `learn` also treats
    /// `original` as a word for the session (the person chose to keep it); an undo doesn't, so the
    /// restored word can still be marked, to learn or fix.
    func dismissWord(_ original: String, replacement: String, suggestionId: String? = nil, learn: Bool = true) {
        let pairKey = "\(original.lowercased())->\(replacement.lowercased())"
        dismissedWordReplacements.insert(pairKey)
        if let suggestionId {
            dismissedSuggestionIds.insert(suggestionId)
        }
        if learn { learnWord(original) }
    }

    func isDismissed(suggestion: JazzTextSuggestion, in paragraph: String) -> Bool {
        if let id = suggestion.id, dismissedSuggestionIds.contains(id) {
            return true
        }
        let key = makeKey(suggestion: suggestion, paragraph: paragraph)
        if dismissedSuggestionKeys.contains(key) {
            return true
        }
        let ns = paragraph as NSString
        let range = suggestion.range.nsRange
        if range.location >= 0, NSMaxRange(range) <= ns.length {
            let original = ns.substring(with: range)
            let pairKey = "\(original.lowercased())->\(suggestion.replacement.lowercased())"
            if dismissedWordReplacements.contains(pairKey) {
                return true
            }
        }
        return false
    }

    func isWordReplacementDismissed(original: String, replacement: String, suggestionId: String? = nil) -> Bool {
        if let suggestionId, dismissedSuggestionIds.contains(suggestionId) {
            return true
        }
        let pairKey = "\(original.lowercased())->\(replacement.lowercased())"
        return dismissedWordReplacements.contains(pairKey)
    }

    func learnWord(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        learnedVocabulary.insert(trimmed)
        learnedVocabulary.insert(trimmed.lowercased())
    }

    func learnWords(_ words: [String]) {
        for word in words {
            learnWord(word)
        }
    }

    /// Misspellings whose automatic fix was undone: not fixed again in this session, still marked.
    private var declinedAutoFixWords: Set<String> = []

    func declineAutoFix(_ words: [String]) {
        for word in words {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty { declinedAutoFixWords.insert(trimmed) }
        }
    }

    /// Whether the person undid the partner's fix of `word` in this session.
    func isAutoFixDeclined(_ word: String) -> Bool {
        declinedAutoFixWords.contains(word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    func isKnownWord(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return learnedVocabulary.contains(trimmed) || learnedVocabulary.contains(trimmed.lowercased())
            || Self.isInPersonalDictionary(trimmed)
    }

    /// Whether the person's own spelling dictionary has the word: Learn Spelling on the Mac
    /// (`NSSpellChecker.hasLearnedWord`) or on iPhone and iPad (`UITextChecker.hasLearnedWord`).
    /// Set by the app; the test runners leave it answering no (#317).
    nonisolated(unsafe) static var isInPersonalDictionary: (String) -> Bool = { _ in false }

    var vocabulary: Set<String> {
        learnedVocabulary
    }

    func recordFeedback(_ item: JazzTextFeedbackItem) {
        feedbackHistory.append(item)
        switch item.outcome {
        case .dismissed, .undone:
            dismissedSuggestionIds.insert(item.suggestionId)
            if let original = item.original, !original.isEmpty {
                dismissWord(original, replacement: item.replacement, suggestionId: item.suggestionId,
                            learn: item.outcome == .dismissed)
            }
        case .accepted, .edited, .ignored:
            break
        }
    }

    var recordedFeedback: [JazzTextFeedbackItem] {
        feedbackHistory
    }

    func latestOutcome(for suggestionId: String) -> JazzTextFeedbackOutcome? {
        feedbackHistory.last(where: { $0.suggestionId == suggestionId })?.outcome
    }

    private func makeKey(suggestion: JazzTextSuggestion, paragraph: String) -> String {
        "\(suggestion.kind.rawValue):\(suggestion.replacement):\(paragraph.hashValue)"
    }

    func clear() {
        dismissedSuggestionKeys.removeAll()
        dismissedSuggestionIds.removeAll()
        dismissedWordReplacements.removeAll()
        learnedVocabulary.removeAll()
        feedbackHistory.removeAll()
    }
}

nonisolated protocol WritingBandleader: Sendable {
    var provider: WritingPartnerProvider { get }
    func lead(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse?
    func reportFeedback(_ request: JazzTextFeedbackRequest) async
    func resetSession()
    func prewarm()
}

nonisolated extension WritingBandleader {
    var provider: WritingPartnerProvider { .none }
    func reportFeedback(_ request: JazzTextFeedbackRequest) async {}
    func resetSession() {}
    func prewarm() {}
}

/// The default bandleader when signed out, offline or switched off: local voices only.
nonisolated final class NoneWritingBandleader: WritingBandleader {
    init() {}
    func lead(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse? {
        return nil
    }
}

/// The available writing partner providers in Settings › Writing.
nonisolated enum WritingPartnerProvider: String, CaseIterable, Identifiable, Sendable {
    case none
    case onDevice
    case pixerate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "None (local only)"
        case .onDevice: return "On-Device (Apple Intelligence)"
        case .pixerate: return "Pixerate"
        }
    }
}

@MainActor
enum WritingBandleaderFactory {
    static var makePixerateBandleader: () -> any WritingBandleader = {
        NoneWritingBandleader()
    }

    /// Whether Pixerate can answer: signed in. Set by the app (`installPixerateBandleader`); false
    /// where the account isn't linked (Quick Look, the test runners).
    nonisolated(unsafe) static var isPixerateAvailable: () -> Bool = { false }
    /// Whether the on-device tier can answer: Apple Intelligence available (macOS 26 and later). Set
    /// by the app (`installOnDeviceBandleader`).
    nonisolated(unsafe) static var isOnDeviceAvailable: () -> Bool = { false }
    /// Whether Copyedit can run at all: with Swash Pro or Apple Intelligence. Set by the app
    /// (`installOnDeviceBandleader`); true where it isn't (Quick Look, the test runners), so their
    /// rules still play.
    nonisolated(unsafe) static var isCopyeditAvailable: () -> Bool = { true }
    /// Posted on the main thread when Apple Intelligence becomes available or stops being available
    /// while the app runs, so open editors switch the partner on or off without a relaunch.
    nonisolated static let availabilityDidChange = Notification.Name("SwashWritingBandleaderAvailabilityDidChange")
    static var makeOnDeviceBandleader: () -> any WritingBandleader = {
        NoneWritingBandleader()
    }

    /// Presents the Swash Pro paywall sheet from shared editor code (#268). Set by the app at
    /// launch; `nil` in Quick Look and headless CLI runners. Calls `onUnlocked` on the main actor
    /// if Swash Pro becomes active.
    nonisolated(unsafe) static var presentPaywall: ((_ onUnlocked: @escaping @MainActor () -> Void) -> Void)?

    static func makeBandleader(_ provider: WritingPartnerProvider) -> any WritingBandleader {
        switch provider {
        case .none:
            return NoneWritingBandleader()
        case .onDevice:
            return makeOnDeviceBandleader()
        case .pixerate:
            return makePixerateBandleader()
        }
    }
}

// MARK: - Voice Settings per Paragraph

nonisolated struct ParagraphVoiceSettings: Sendable, Equatable {
    var genre: JazzTextGenre
    var isPunctuateDisabled: Bool
    var isGrammarDisabled: Bool
    var disabledRules: Set<PunctuationRule>
    var paragraphRange: NSRange

    init(
        genre: JazzTextGenre,
        isPunctuateDisabled: Bool = false,
        isGrammarDisabled: Bool = false,
        disabledRules: Set<PunctuationRule> = [],
        paragraphRange: NSRange = NSRange(location: 0, length: 0)
    ) {
        self.genre = genre
        self.isPunctuateDisabled = isPunctuateDisabled
        self.isGrammarDisabled = isGrammarDisabled
        self.disabledRules = disabledRules
        self.paragraphRange = paragraphRange
    }

    static func from(
        response: JazzTextLeadResponse,
        paragraphRange: NSRange,
        paragraph: String? = nil
    ) -> ParagraphVoiceSettings {
        var disabled = response.genre == .poem
        var grammarDisabled = GrammarVoice.isVerseDialogueOrQuotation(
            paragraph: paragraph ?? "",
            genre: response.genre,
            why: response.why
        )
        var rules = Set<PunctuationRule>()

        for voice in response.palette {
            if voice.voice == .punctuate {
                if voice.strength <= 0 {
                    disabled = true
                }
                if let ruleStrings = voice.disabledRules {
                    for r in ruleStrings {
                        if let mapped = mapRuleName(r) {
                            rules.formUnion(expanded(mapped))
                        }
                    }
                }
            } else if voice.voice == .grammar {
                if voice.strength <= 0 {
                    grammarDisabled = true
                }
                if let ruleStrings = voice.disabledRules {
                    for r in ruleStrings {
                        if let mapped = mapRuleName(r) {
                            rules.formUnion(expanded(mapped))
                        }
                    }
                }
            }
        }

        if grammarDisabled {
            for rule in PunctuationRule.allCases where rule.isGrammar {
                rules.insert(rule)
            }
        }

        return ParagraphVoiceSettings(
            genre: response.genre,
            isPunctuateDisabled: disabled,
            isGrammarDisabled: grammarDisabled,
            disabledRules: rules,
            paragraphRange: paragraphRange
        )
    }

    /// The settings to keep when the bandleader answers `unchanged` for the paragraph at
    /// `paragraphRange`: the current settings, following the paragraph as it grows when they were
    /// read from it (they overlap it or start where it starts), or `nil` when they belong to another
    /// paragraph or there are none, so that paragraph's settings aren't applied here.
    static func keeping(
        _ current: ParagraphVoiceSettings?,
        for paragraphRange: NSRange
    ) -> ParagraphVoiceSettings? {
        guard var current else { return nil }
        let sameParagraph = NSIntersectionRange(current.paragraphRange, paragraphRange).length > 0
            || current.paragraphRange.location == paragraphRange.location
        guard sameParagraph else { return nil }
        current.paragraphRange = paragraphRange
        return current
    }

    /// These settings as the palette of a bandleader's reply, the inverse of `from(response:)`.
    var palette: [JazzTextVoice] {
        [JazzTextVoice(voice: .punctuate, strength: isPunctuateDisabled ? 0 : 1, disabledRules: disabledRules.map(\.rawValue)),
         JazzTextVoice(voice: .grammar, strength: isGrammarDisabled ? 0 : 1)]
    }

    /// "clause-comma" turns off every clause comma, not just the one before "but", so a
    /// paragraph Bandleader keeps clear of clause commas gets none before and/or/so/yet/for either.
    private static func expanded(_ rule: PunctuationRule) -> Set<PunctuationRule> {
        guard rule == .clauseComma else { return [rule] }
        return [.clauseComma, .clauseCommaAnd, .clauseCommaOr, .clauseCommaSo, .clauseCommaYet, .clauseCommaFor]
    }

    private static func mapRuleName(_ name: String) -> PunctuationRule? {
        switch name.lowercased() {
        case "end-stop", "terminal-punctuation", "terminalpunctuation":
            return .terminalPunctuation
        case "sentence-case", "sentencecase":
            return .sentenceCase
        case "pronoun-i", "pronouni":
            return .pronounI
        case "contraction", "contractions":
            return .contraction
        case "spelling":
            return .spelling
        case "capitals", "ok":
            return .capitals
        case "proper-capitals", "propercapitals":
            return .properCapitals
        case "clause-comma", "clausecomma":
            return .clauseComma
        case "clause-comma-and", "clausecommaand":
            return .clauseCommaAnd
        case "clause-comma-or", "clausecommaor":
            return .clauseCommaOr
        case "clause-comma-so", "clausecommaso":
            return .clauseCommaSo
        case "clause-comma-yet", "clausecommayet":
            return .clauseCommaYet
        case "clause-comma-for", "clausecommafor":
            return .clauseCommaFor
        case "opening-comma", "openingcomma":
            return .openingComma
        case "greeting-comma", "greetingcomma":
            return .greetingComma
        case "doubled-words", "doubledwords", "doubled-word", "doubledword":
            return .doubledWords
        case "a-and-an", "aandan", "article", "articles":
            return .aAndAn
        case "agreement-and-tense", "agreementandtense", "agreement", "tense", "word-form", "wordform":
            return .agreementAndTense
        case "missing-words", "missingwords", "missing-word", "missingword":
            return .missingWords
        case "run-on-sentences", "runonsentences", "run-on", "runon", "comma-splice", "commasplice":
            return .runOnSentences
        default:
            return nil
        }
    }
}

// MARK: - Privacy & Context Extraction

nonisolated enum BandleaderContextExtractor {
    /// Extracts the paragraph at `caret`, leaving out code blocks, math and tables, and never
    /// sending the whole document. Returns `nil` if the caret is inside code, math, or table,
    /// or if the paragraph is empty or exceeds 4000 characters.
    static func extract(
        from documentText: String,
        caret: Int,
        flavor: MarkdownFlavor
    ) -> (paragraph: String, range: NSRange, before: String?, after: String?)? {
        let ns = documentText as NSString
        guard ns.length > 0 else { return nil }
        let clampedCaret = max(0, min(caret, ns.length))

        let document = MarkdownDocument.parse(documentText, flavor: flavor)

        // If caret is inside code, math or table, do not send a request.
        if isExcludedAt(clampedCaret, ns: ns, document: document) {
            return nil
        }

        // Find the paragraph boundaries around the caret, expanding across stray blank lines when
        // the caret is inside a split list unit.
        guard let pRange = findParagraphRange(at: clampedCaret, ns: ns, document: document) else {
            return nil
        }

        let rawParagraph = ns.substring(with: pRange)
        let trimmed = rawParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, (rawParagraph as NSString).length <= 4000 else {
            return nil
        }

        // If the paragraph itself consists of a code block, math block, or table, skip it.
        if isParagraphExcluded(rawParagraph) {
            return nil
        }

        // Extract before context (up to 2000 chars, excluding code/math/tables, never whole doc).
        let beforeText = extractContext(
            from: ns,
            range: NSRange(location: 0, length: pRange.location),
            isBefore: true,
            maxChars: 2000
        )

        // Extract after context (up to 2000 chars, excluding code/math/tables, never whole doc).
        let afterStart = NSMaxRange(pRange)
        let afterLength = max(0, ns.length - afterStart)
        let afterText = extractContext(
            from: ns,
            range: NSRange(location: afterStart, length: afterLength),
            isBefore: false,
            maxChars: 2000
        )

        return (
            paragraph: rawParagraph,
            range: pRange,
            before: beforeText,
            after: afterText
        )
    }

    private static func findParagraphRange(at location: Int, ns: NSString, document: MarkdownDocument) -> NSRange? {
        guard let baseRange = rawParagraphRange(at: location, ns: ns) else { return nil }
        guard !isBarrierBlock(baseRange, ns: ns, document: document) else { return baseRange }

        var firstRange = baseRange
        var lastRange = baseRange

        if isListLikeChunk(baseRange, ns: ns, document: document) {
            // Walk backward across single blank lines, including a single short unmarked item
            // sandwiched between two list-like chunks.
            while let prev = previousSingleBlankChunk(before: firstRange, in: ns) {
                if isListLikeChunk(prev, ns: ns, document: document) {
                    let candidate = NSUnionRange(prev, lastRange)
                    guard candidate.length <= 4000 else { break }
                    firstRange = prev
                } else if let beforePrev = previousSingleBlankChunk(before: prev, in: ns),
                          isListLikeChunk(beforePrev, ns: ns, document: document),
                          isBridgeableUnmarkedItem(prev, ns: ns, prevRange: beforePrev, nextRange: firstRange, document: document) {
                    let candidate = NSUnionRange(beforePrev, lastRange)
                    guard candidate.length <= 4000 else { break }
                    firstRange = beforePrev
                } else {
                    break
                }
            }
            // Walk forward across single blank lines.
            while let next = nextSingleBlankChunk(after: lastRange, in: ns) {
                if isListLikeChunk(next, ns: ns, document: document) {
                    let candidate = NSUnionRange(firstRange, next)
                    guard candidate.length <= 4000 else { break }
                    lastRange = next
                } else if let afterNext = nextSingleBlankChunk(after: next, in: ns),
                          isListLikeChunk(afterNext, ns: ns, document: document),
                          isBridgeableUnmarkedItem(next, ns: ns, prevRange: lastRange, nextRange: afterNext, document: document) {
                    let candidate = NSUnionRange(firstRange, afterNext)
                    guard candidate.length <= 4000 else { break }
                    lastRange = afterNext
                } else {
                    break
                }
            }
        } else if let prev = previousSingleBlankChunk(before: baseRange, in: ns),
                  let next = nextSingleBlankChunk(after: baseRange, in: ns),
                  isListLikeChunk(prev, ns: ns, document: document),
                  isListLikeChunk(next, ns: ns, document: document),
                  isBridgeableUnmarkedItem(baseRange, ns: ns, prevRange: prev, nextRange: next, document: document) {
            let initialUnion = NSUnionRange(prev, next)
            if initialUnion.length <= 4000 {
                firstRange = prev
                lastRange = next
                while let beforeFirst = previousSingleBlankChunk(before: firstRange, in: ns),
                      isListLikeChunk(beforeFirst, ns: ns, document: document) {
                    let candidate = NSUnionRange(beforeFirst, lastRange)
                    guard candidate.length <= 4000 else { break }
                    firstRange = beforeFirst
                }
                while let afterLast = nextSingleBlankChunk(after: lastRange, in: ns),
                      isListLikeChunk(afterLast, ns: ns, document: document) {
                    let candidate = NSUnionRange(firstRange, afterLast)
                    guard candidate.length <= 4000 else { break }
                    lastRange = afterLast
                }
            }
        }

        return NSUnionRange(firstRange, lastRange)
    }

    private static func rawParagraphRange(at location: Int, ns: NSString) -> NSRange? {
        guard ns.length > 0 else { return nil }

        // Expand backward to double newline or start of string
        var start = min(location, ns.length)
        while start > 0 {
            if ns.character(at: start - 1) == 0x0A {
                if start >= 2 && ns.character(at: start - 2) == 0x0A {
                    break
                }
                if start == 1 {
                    break
                }
            }
            start -= 1
        }

        // Expand forward to double newline or end of string
        var end = min(location, ns.length)
        while end < ns.length {
            if ns.character(at: end) == 0x0A {
                if end + 1 < ns.length && ns.character(at: end + 1) == 0x0A {
                    break
                }
            }
            end += 1
        }

        // Trim leading and trailing newlines from paragraph range
        while start < end && ns.character(at: start) == 0x0A {
            start += 1
        }
        while end > start && ns.character(at: end - 1) == 0x0A {
            end -= 1
        }

        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private static func previousSingleBlankChunk(before range: NSRange, in ns: NSString) -> NSRange? {
        guard range.location >= 3,
              ns.character(at: range.location - 1) == 0x0A,
              ns.character(at: range.location - 2) == 0x0A,
              ns.character(at: range.location - 3) != 0x0A else { return nil }
        return rawParagraphRange(at: range.location - 3, ns: ns)
    }

    private static func nextSingleBlankChunk(after range: NSRange, in ns: NSString) -> NSRange? {
        let after = NSMaxRange(range)
        guard after + 2 < ns.length,
              ns.character(at: after) == 0x0A,
              ns.character(at: after + 1) == 0x0A,
              ns.character(at: after + 2) != 0x0A else { return nil }
        return rawParagraphRange(at: after + 2, ns: ns)
    }

    private static func isBarrierBlock(_ range: NSRange, ns: NSString, document: MarkdownDocument) -> Bool {
        if isParagraphExcluded(ns.substring(with: range)) { return true }
        for block in document.root.children {
            let blockSpan = FormattingVoice.lineSpan(of: block.range, in: ns)
            guard NSIntersectionRange(blockSpan, range).length > 0 else { continue }
            switch block.kind {
            case .heading, .codeBlock, .math, .table, .blockQuote, .alert, .thematicBreak,
                 .htmlBlock, .frontMatter, .footnoteDefinition, .linkReferenceDefinition:
                return true
            default:
                break
            }
        }
        return false
    }

    private static let listLikeLinePattern = try! NSRegularExpression(
        pattern: "^[ \\t]{0,3}(?:[-*+][ \\t]+\\S|[•◦▪‣][ \\t]*\\S|\\d{1,3}[.)][ \\t]*[\\p{L}\\[`*_~]|[-*+]?[ \\t]*\\[[ xX]?\\][ \\t]*\\S|\\(\\d{1,3}\\)[ \\t]+\\S|\\([a-zA-Z]\\)[ \\t]+\\S|[a-zA-Z]\\)[ \\t]+\\S|\\d{1,3}[ \\t]+[-–—][ \\t]+\\S)")
    private static let listLikeMissingBulletPattern = try! NSRegularExpression(
        pattern: "^[ \\t]{0,3}([-*+])(?=\\p{L})")

    private static func isListLikeChunk(_ range: NSRange, ns: NSString, document: MarkdownDocument) -> Bool {
        guard !isBarrierBlock(range, ns: ns, document: document) else { return false }
        var overlapping = 0
        var allLists = true
        for block in document.root.children {
            let blockSpan = FormattingVoice.lineSpan(of: block.range, in: ns)
            guard NSIntersectionRange(blockSpan, range).length > 0 else { continue }
            overlapping += 1
            if case .list = block.kind {
                continue
            } else {
                allLists = false
                break
            }
        }
        if overlapping > 0 && allLists { return true }

        let chunk = ns.substring(with: range)
        let lines = chunk.split(separator: "\n", omittingEmptySubsequences: true)
        guard !lines.isEmpty else { return false }
        return lines.allSatisfy { lineSub in
            let line = String(lineSub)
            let nsLine = line as NSString
            let full = NSRange(location: 0, length: nsLine.length)
            if listLikeLinePattern.firstMatch(in: line, range: full) != nil { return true }
            if let m = listLikeMissingBulletPattern.firstMatch(in: line, range: full) {
                let marker = nsLine.substring(with: m.range(at: 1))
                let tail = nsLine.substring(from: NSMaxRange(m.range(at: 1)))
                return marker != "*" || !tail.contains("*")
            }
            return false
        }
    }

    private static func isBridgeableUnmarkedItem(
        _ range: NSRange,
        ns: NSString,
        prevRange: NSRange,
        nextRange: NSRange,
        document: MarkdownDocument
    ) -> Bool {
        guard !isBarrierBlock(range, ns: ns, document: document) else { return false }
        let text = ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\n"), text.count <= 80 else { return false }
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard words.count <= 10 else { return false }
        if let last = text.last, last == "." || last == "?" || last == "!" {
            guard words.count <= 5, text.count <= 40 else { return false }
            let endsWithTerminal: (NSRange) -> Bool = { r in
                ns.substring(with: r).split(separator: "\n", omittingEmptySubsequences: true).contains { line in
                    guard let c = line.trimmingCharacters(in: .whitespaces).last else { return false }
                    return c == "." || c == "?" || c == "!"
                }
            }
            guard endsWithTerminal(prevRange) || endsWithTerminal(nextRange) else { return false }
        }
        return true
    }

    private static func isExcludedAt(_ location: Int, ns: NSString, document: MarkdownDocument) -> Bool {
        let loc = min(location, max(0, ns.length - 1))
        var node: MarkdownNode? = document.nodePath(containing: NSRange(location: loc, length: 0)).last
        while let current = node {
            switch current.kind {
            case .code, .codeBlock, .math, .table:
                return true
            default:
                node = current.parent
            }
        }
        return false
    }

    private static func isParagraphExcluded(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") || trimmed.hasPrefix("$$") {
            return true
        }
        if trimmed.hasPrefix("|") && trimmed.contains("|") {
            return true
        }
        return false
    }

    private static func extractContext(
        from ns: NSString,
        range: NSRange,
        isBefore: Bool,
        maxChars: Int
    ) -> String? {
        guard range.length > 0 else { return nil }

        let sliceRange: NSRange
        if isBefore {
            let start = max(range.location, NSMaxRange(range) - maxChars)
            sliceRange = NSRange(location: start, length: NSMaxRange(range) - start)
        } else {
            let len = min(range.length, maxChars)
            sliceRange = NSRange(location: range.location, length: len)
        }

        let raw = ns.substring(with: sliceRange)
        let cleaned = stripExcludedBlocks(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return cleaned
    }

    static func stripExcludedBlocks(_ text: String) -> String {
        // Strip fenced code blocks: ```...``` or ~~~...~~~
        var result = text
        while let open = result.range(of: "```") {
            if let close = result.range(of: "```", range: open.upperBound..<result.endIndex) {
                result.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                result.removeSubrange(open.lowerBound..<result.endIndex)
                break
            }
        }
        while let open = result.range(of: "~~~") {
            if let close = result.range(of: "~~~", range: open.upperBound..<result.endIndex) {
                result.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                result.removeSubrange(open.lowerBound..<result.endIndex)
                break
            }
        }
        // Strip display math blocks: $$...$$
        while let open = result.range(of: "$$") {
            if let close = result.range(of: "$$", range: open.upperBound..<result.endIndex) {
                result.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                result.removeSubrange(open.lowerBound..<result.endIndex)
                break
            }
        }
        // Strip table rows (lines starting with | and containing |)
        let lines = result.components(separatedBy: "\n")
        let nonTableLines = lines.filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !(trimmed.hasPrefix("|") && trimmed.contains("|"))
        }
        return nonTableLines.joined(separator: "\n")
    }
}

// MARK: - Pause Detection

nonisolated final class WritingPauseDetector: @unchecked Sendable {
    typealias Clock = @Sendable () -> Date

    var pauseDelay: TimeInterval
    private let clock: Clock

    private var scheduledTime: Date?
    private var lastRequestedRevision: String?
    private var pendingParagraph: String?
    private var pendingRange: NSRange?
    private var pendingCaret: Int = 0
    /// Where an edit with text after it in the same line was made (a raw offset), until the pause.
    private var pendingFocus: Int?

    init(pauseDelay: TimeInterval = 1.2, clock: @escaping Clock = { Date() }) {
        self.pauseDelay = pauseDelay
        self.clock = clock
    }

    /// True when a pause check is pending.
    var isScheduled: Bool { scheduledTime != nil }

    /// The time the scheduled check is waiting for.
    var deadline: Date? { scheduledTime }

    /// Records typing. If a sentence ended (`.` `?` `!` or Enter at sentence end), schedules a pause
    /// after `pauseDelay`. If the user continues typing, backs off by rescheduling to `now + pauseDelay`.
    func noteTyping(
        character: unichar,
        paragraph: String,
        range: NSRange,
        caret: Int,
        enterEndedSentence: Bool = false,
        triggersOnAnyPause: Bool = false
    ) {
        pendingParagraph = paragraph
        pendingRange = range
        pendingCaret = caret

        let now = clock()
        let isSentenceEnd = character == 0x2E || character == 0x3F || character == 0x21 || enterEndedSentence
        // An edit in the middle of a sentence: nothing ends it, so nothing would check it until the
        // caret leaves the paragraph. Check it on a pause too, with that sentence as the focus.
        let isMidSentence = Self.hasTextAfter(caret - range.location, inLineOf: paragraph as NSString)
        if isMidSentence { pendingFocus = caret }

        if isSentenceEnd || isMidSentence || (triggersOnAnyPause && !paragraph.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            scheduledTime = now.addingTimeInterval(pauseDelay)
        } else if scheduledTime != nil {
            // Backoff while the user keeps editing
            scheduledTime = now.addingTimeInterval(pauseDelay)
        }
    }

    /// Whether anything but spaces follows `offset` on its line of `paragraph`.
    static func hasTextAfter(_ offset: Int, inLineOf paragraph: NSString) -> Bool {
        guard offset >= 0 else { return false }
        var k = offset
        while k < paragraph.length {
            let c = paragraph.character(at: k)
            if c == 0x0A { return false }
            if c != 0x20 && c != 0x09 { return true }
            k += 1
        }
        return false
    }

    /// Triggered when the caret leaves the current paragraph.
    func noteLeftParagraph(
        oldParagraph: String,
        oldRange: NSRange
    ) {
        pendingParagraph = oldParagraph
        pendingRange = oldRange
        pendingCaret = oldRange.location
        // Immediate trigger on leaving a paragraph (if revision hasn't been requested)
        scheduledTime = clock()
    }

    /// Updates the pending paragraph text and range when in-paragraph edits (like local punctuation)
    /// change the text while a pause timer is already scheduled.
    func updatePendingParagraph(
        _ paragraph: String,
        range: NSRange,
        caret: Int
    ) {
        guard scheduledTime != nil else { return }
        pendingParagraph = paragraph
        pendingRange = range
        pendingCaret = caret
    }

    /// Evaluates if a pause has occurred. Returns the paragraph and range if eligible, or nil.
    func checkPause() -> (paragraph: String, range: NSRange, caret: Int, focus: Int?)? {
        guard let targetTime = scheduledTime, clock() >= targetTime else { return nil }
        scheduledTime = nil
        let focus = pendingFocus
        pendingFocus = nil

        guard let paragraph = pendingParagraph, let range = pendingRange else { return nil }

        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // At most one request per paragraph revision
        if lastRequestedRevision == paragraph {
            return nil
        }

        lastRequestedRevision = paragraph
        return (paragraph: paragraph, range: range, caret: pendingCaret, focus: focus)
    }

    /// Cancels any scheduled pause (e.g. on undo, redo or mode change).
    func cancel() {
        scheduledTime = nil
        pendingParagraph = nil
        pendingRange = nil
        pendingFocus = nil
    }

    /// Resets revision memory (for tests or document reload).
    func resetRevisions() {
        lastRequestedRevision = nil
    }
}


// MARK: - Quick Note tidy-up (#108)
//
// A subscription feature: the tidy-up comes from jazz on the Pixerate server (Swash#61's boundary).
// Swash proposes it on pause or save, previews it, and applies it as one undo step. There are no
// local tidy rules: without Pixerate (signed in with Pro), Quick Notes aren't tidied.

nonisolated extension JazzTextRange {
    var nsRange: NSRange { NSRange(location: start, length: end - start) }
}

extension WritingBandleaderFactory {
    /// A provider tests set instead of the app's.
    static var overrideBandleader: (any WritingBandleader)?

    /// Who tidies a Quick Note: Pixerate when it can answer, otherwise nobody (the on-device tier
    /// doesn't tidy notes, #102).
    static func currentBandleader() -> any WritingBandleader {
        if let overrideBandleader { return overrideBandleader }
        return isPixerateAvailable() ? makePixerateBandleader() : NoneWritingBandleader()
    }

    /// Calls the active pause-tier bandleader (`override` if set, else `provider`), and when the
    /// Pixerate tier returns `nil` or throws (signed out, out of Fuel `402`, rate-limited `429`,
    /// or offline), falls back to the on-device bandleader if available (#120).
    /// If an `existing` bandleader is passed, it is reused across pause evaluations.
    static func leadWithFallback(
        request: JazzTextLeadRequest,
        provider: WritingPartnerProvider,
        override: (any WritingBandleader)? = nil,
        existing: (any WritingBandleader)? = nil,
        existingOnDevice: (any WritingBandleader)? = nil
    ) async -> (response: JazzTextLeadResponse, bandleader: any WritingBandleader)? {
        let cachedOnDevice = existingOnDevice ?? (existing?.provider == .onDevice ? existing : nil)
        let existingPixerate = existing?.provider == .pixerate ? existing : nil

        if let override {
            if let response = try? await override.lead(request: request) {
                return (response, override)
            }
            if isOnDeviceAvailable() {
                let fallback = cachedOnDevice ?? makeOnDeviceBandleader()
                if let response = try? await fallback.lead(request: request) {
                    return (response, fallback)
                }
            }
            return nil
        }

        if let activeOverride = overrideBandleader {
            if let response = try? await activeOverride.lead(request: request) {
                return (response, activeOverride)
            }
            if isOnDeviceAvailable() {
                let fallback = cachedOnDevice ?? makeOnDeviceBandleader()
                if let response = try? await fallback.lead(request: request) {
                    return (response, fallback)
                }
            }
            return nil
        }

        switch provider {
        case .pixerate:
            let primary = existingPixerate ?? makePixerateBandleader()
            if isOnDeviceAvailable() {
                let onDevice = cachedOnDevice ?? makeOnDeviceBandleader()
                async let onDeviceLead = try? onDevice.lead(request: request)
                if let primaryResponse = try? await primary.lead(request: request) {
                    // A rewrite takes nothing from the on-device answer, so don't wait for it
                    // (leaving this scope cancels it)
                    if primaryResponse.suggestions.contains(where: { $0.kind == .tone }) {
                        return (primaryResponse, primary)
                    }
                    let merged = await onDeviceLead.map { primaryResponse.mergingOnDeviceCopyedit($0) } ?? primaryResponse
                    return (merged, primary)
                }
                if let onDeviceResponse = await onDeviceLead {
                    return (onDeviceResponse, onDevice)
                }
                return nil
            }
            if let response = try? await primary.lead(request: request) {
                return (response, primary)
            }
            return nil
        case .onDevice:
            let onDevice = cachedOnDevice ?? makeOnDeviceBandleader()
            if let response = try? await onDevice.lead(request: request) {
                return (response, onDevice)
            }
            return nil
        case .none:
            return nil
        }
    }
}

/// A bandleader that answers from a handler, for tests.
nonisolated final class StubWritingBandleader: WritingBandleader, @unchecked Sendable {
    typealias Handler = @Sendable (JazzTextLeadRequest) async throws -> JazzTextLeadResponse?
    typealias FeedbackHandler = @Sendable (JazzTextFeedbackRequest) async -> Void
    typealias PrewarmHandler = @Sendable () -> Void

    private let handler: Handler
    private let feedbackHandler: FeedbackHandler?
    private let prewarmHandler: PrewarmHandler?
    private(set) var requests: [JazzTextLeadRequest] = []
    private(set) var feedbackRequests: [JazzTextFeedbackRequest] = []
    private(set) var prewarmCount = 0

    var feedbackItems: [JazzTextFeedbackItem] {
        feedbackRequests.flatMap(\.items)
    }

    init(
        handler: @escaping Handler,
        feedbackHandler: FeedbackHandler? = nil,
        prewarmHandler: PrewarmHandler? = nil
    ) {
        self.handler = handler
        self.feedbackHandler = feedbackHandler
        self.prewarmHandler = prewarmHandler
    }

    func prewarm() {
        prewarmCount += 1
        prewarmHandler?()
    }

    func lead(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse? {
        requests.append(request)
        return try await handler(request)
    }

    func reportFeedback(_ request: JazzTextFeedbackRequest) async {
        feedbackRequests.append(request)
        await feedbackHandler?(request)
    }
}

// MARK: - Context-Aware Spelling on Device (#98)

/// What the on-device model (#102) says about a word the system spell checker leaves alone: an
/// ambiguous misspelling the sentence decides, or a real word used wrongly (`form`/`from`,
/// `there`/`their`/`they're`, `loose`/`lose`, `then`/`than`). The model names the word as written,
/// not its offsets (small models count characters badly); `ContextSpelling` finds it in the
/// paragraph and decides what to do with it.
nonisolated struct ContextSpellingCandidate: Sendable, Equatable {
    /// `.spelling` or `.wrongWord`.
    var kind: JazzTextSuggestionKind
    var original: String
    var replacement: String
    var confidence: Double
    var why: String?
    /// Other words it could be, when more than one fits (#128).
    var alternatives: [String] = []
}

nonisolated enum ContextSpelling {
    /// At or above this, a correction plays through the partner's cursor in Automatically.
    static let applyThreshold = 0.85
    /// Below `applyThreshold` and at or above this, a correction is offered, not made (#103, #128).
    /// Below this it is dropped.
    static let offerThreshold = 0.5
    /// A spelling correction fixes a word, it doesn't rewrite a phrase.
    static let maxWords = 2

    /// The paragraph's corrections as suggestions for `BandleaderSuggestionPlanner`, with ranges in
    /// the paragraph. Drops anything below `offerThreshold`, case-only changes (capitals are the
    /// Punctuate voice's), rewrites, misspelling fixes too far from the word, and words that can't
    /// be found exactly once.
    static func suggestions(from candidates: [ContextSpellingCandidate], paragraph: String) -> [JazzTextSuggestion] {
        let ns = paragraph as NSString
        var out: [JazzTextSuggestion] = []
        var taken: [NSRange] = []
        for candidate in candidates {
            guard candidate.kind == .spelling || candidate.kind == .wrongWord else { continue }
            let confidence = min(max(candidate.confidence, 0), 1)
            let original = candidate.original.trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = candidate.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard confidence >= offerThreshold, !original.isEmpty, !replacement.isEmpty,
                  original != replacement, original.lowercased() != replacement.lowercased(),
                  wordCount(original) <= maxWords, wordCount(replacement) <= maxWords,
                  replacement.rangeOfCharacter(from: .newlines) == nil else { continue }
            func fits(_ word: String) -> Bool {
                guard word != original, word.lowercased() != original.lowercased(), wordCount(word) <= maxWords,
                      word.rangeOfCharacter(from: .newlines) == nil else { return false }
                // A misspelling is close to the word it should be
                guard candidate.kind == .spelling else { return true }
                let a = original.lowercased(), b = word.lowercased()
                return editDistance(a, b) <= max(2, max(a.count, b.count) / 3)
            }
            guard fits(replacement) else { continue }
            var alternatives: [String] = []
            for alternative in candidate.alternatives.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            where fits(alternative) && alternative.lowercased() != replacement.lowercased()
                && !alternatives.contains(where: { $0.lowercased() == alternative.lowercased() }) {
                alternatives.append(alternative)
            }
            let ranges = wholeWordRanges(of: original, in: ns)
            guard ranges.count == 1, let range = ranges.first,
                  !taken.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
            taken.append(range)
            out.append(JazzTextSuggestion(
                id: "on-device:\(candidate.kind.rawValue):\(original)->\(replacement)",
                kind: candidate.kind,
                range: JazzTextRange(start: range.location, end: NSMaxRange(range)),
                replacement: replacement,
                why: candidate.why ?? candidate.kind.title,
                confidence: confidence,
                applyAtOnce: alternatives.isEmpty && confidence >= applyThreshold,
                alternatives: alternatives.isEmpty ? nil : alternatives
            ))
        }
        return out
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" }).count
    }

    /// Where `word` stands as a whole word (not inside a longer one) in `text`.
    static func wholeWordRanges(of word: String, in text: NSString, caseInsensitive: Bool = false) -> [NSRange] {
        var ranges: [NSRange] = []
        let wordLength = (word as NSString).length
        guard wordLength > 0 else { return [] }
        var search = NSRange(location: 0, length: text.length)
        let options: NSString.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
        while search.length > 0 {
            let found = text.range(of: word, options: options, range: search)
            guard found.location != NSNotFound else { break }
            let before = found.location > 0 ? text.character(at: found.location - 1) : 0x20
            let after = NSMaxRange(found) < text.length ? text.character(at: NSMaxRange(found)) : 0x20
            if !isWordCharacter(before), !isWordCharacter(after) { ranges.append(found) }
            let next = found.location + 1
            search = NSRange(location: next, length: text.length - next)
        }
        return ranges
    }

    private static func isWordCharacter(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || c == 0x27 || c == 0x2019 || c == 0x5F
    }

    /// Whether `word` recurs in the document: a word used more than once is treated as known (#98),
    /// whatever the spell checker thinks of it (a name, a term, the person's own spelling).
    static func recurs(_ word: String, in document: NSString) -> Bool {
        wholeWordRanges(of: word, in: document, caseInsensitive: true).count > 1
    }

    /// Whether a misspelling that recurs is still the person's own word (#98). Not a lowercase
    /// word that is two neighbouring letters swapped from what the spell checker offers
    /// (`itslef` → `itself`): that's a typing slip made twice, not a name or a term.
    static func recursAsOwnWord(_ word: String, correction: String?, in document: NSString) -> Bool {
        guard recurs(word, in: document) else { return false }
        return !(correction.map { isSwappedPair(word, $0) } ?? false)
    }

    /// `word` (lowercase, four letters or more) is `correction` with two neighbouring letters swapped.
    static func isSwappedPair(_ word: String, _ correction: String) -> Bool {
        let a = Array(word), b = Array(correction.lowercased())
        guard word == word.lowercased(), a.count >= 4, a.count == b.count, a != b else { return false }
        let differing = a.indices.filter { a[$0] != b[$0] }
        guard differing.count == 2, differing[1] == differing[0] + 1 else { return false }
        let i = differing[0]
        return a[i] == b[i + 1] && a[i + 1] == b[i]
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                // A swapped pair of letters ("teh") counts as one change
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    current[j] = min(current[j], previous[j - 1])
                }
            }
            previous = current
        }
        return previous[b.count]
    }
}

// MARK: - Run-On Sentences & Comma Splices on Pause (#261)

/// A run-on sentence or comma-splice fix returned by the on-device model (#261). Like
/// `ContextSpellingCandidate`, the model names the short span as written rather than its offsets.
nonisolated struct RunOnPunctuationCandidate: Sendable, Equatable {
    var original: String
    var replacement: String
    var confidence: Double
    var why: String?
}

nonisolated enum RunOnPunctuation {
    static let maxWords = 12
    private static let coordinatingConjunctions: Set<String> = ["and", "but", "or", "so", "yet", "for", "nor"]
    private static let edgePunctuation = CharacterSet(charactersIn: ".,;:!?\"'“”‘’()[]—–-")
    private static let sentenceEndCharacters = CharacterSet(charactersIn: ".?!")

    /// Converts on-device run-on / comma-splice candidates into `.punctuation` suggestions when
    /// `original` appears once in `paragraph`, passes the punctuation-only guard, and meets
    /// `ContextSpelling.offerThreshold`.
    static func suggestions(from candidates: [RunOnPunctuationCandidate], paragraph: String) -> [JazzTextSuggestion] {
        let ns = paragraph as NSString
        var out: [JazzTextSuggestion] = []
        var taken: [NSRange] = []

        for candidate in candidates {
            let confidence = min(max(candidate.confidence, 0), 1)
            let original = candidate.original.trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = candidate.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard confidence >= ContextSpelling.offerThreshold,
                  isValidPunctuationFix(original: original, replacement: replacement) else {
                continue
            }

            let ranges = exactRanges(of: original, in: ns)
            guard ranges.count == 1, let range = ranges.first,
                  !taken.contains(where: { NSIntersectionRange($0, range).length > 0 }) else {
                continue
            }
            taken.append(range)
            out.append(JazzTextSuggestion(
                id: "on-device:punctuation:\(original)->\(replacement)",
                kind: .punctuation,
                range: JazzTextRange(start: range.location, end: NSMaxRange(range)),
                replacement: replacement,
                why: candidate.why ?? "Fix run-on sentence",
                confidence: confidence,
                applyAtOnce: confidence >= ContextSpelling.applyThreshold
            ))
        }
        return out
    }

    private static func exactRanges(of needle: String, in haystack: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        let needleLength = (needle as NSString).length
        guard needleLength > 0 else { return [] }
        var search = NSRange(location: 0, length: haystack.length)
        while search.length > 0 {
            let found = haystack.range(of: needle, options: [], range: search)
            guard found.location != NSNotFound else { break }
            ranges.append(found)
            let next = found.location + 1
            search = NSRange(location: next, length: haystack.length - next)
        }
        return ranges
    }

    /// True when `replacement` changes only punctuation and the capital that follows (or inserts a
    /// single coordinating conjunction after a comma for a comma splice), never rewriting words.
    static func isValidPunctuationFix(original: String, replacement: String) -> Bool {
        let trimmedOrig = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRep = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOrig.isEmpty, !trimmedRep.isEmpty,
              trimmedOrig != trimmedRep,
              trimmedOrig.rangeOfCharacter(from: .newlines) == nil,
              trimmedRep.rangeOfCharacter(from: .newlines) == nil else {
            return false
        }

        let origTokens = trimmedOrig.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let repTokens = trimmedRep.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !origTokens.isEmpty,
              origTokens.count <= maxWords,
              repTokens.count <= maxWords + 1 else {
            return false
        }

        let origWords = origTokens.map(stripEdgePunctuation)
        let repWords = repTokens.map(stripEdgePunctuation)
        guard origWords.allSatisfy({ !$0.isEmpty }), repWords.allSatisfy({ !$0.isEmpty }) else {
            return false
        }

        if origWords.count == repWords.count {
            for i in origWords.indices {
                guard origWords[i].lowercased() == repWords[i].lowercased() else {
                    return false
                }
                if origWords[i] != repWords[i] {
                    // Only allow capitalizing the first letter right after sentence-ending punctuation
                    guard i > 0,
                          tokenEndsSentence(repTokens[i - 1]),
                          origWords[i].dropFirst() == repWords[i].dropFirst(),
                          repWords[i].first?.isUppercase == true else {
                        return false
                    }
                }
            }
            return true
        }

        // Comma splice fixed by inserting a single coordinating conjunction after the comma
        if repWords.count == origWords.count + 1 {
            var diffIndex: Int?
            var oi = 0
            var ri = 0
            while oi < origWords.count && ri < repWords.count {
                if origWords[oi] == repWords[ri] {
                    oi += 1
                    ri += 1
                } else if diffIndex == nil {
                    diffIndex = ri
                    ri += 1
                } else {
                    return false
                }
            }
            if diffIndex == nil && ri == repWords.count - 1 {
                diffIndex = ri
            }
            guard let k = diffIndex, k > 0, k < repWords.count - 1 else {
                return false
            }
            let inserted = repWords[k]
            guard coordinatingConjunctions.contains(inserted),
                  repTokens[k] == inserted,
                  origTokens[k - 1].hasSuffix(","),
                  repTokens[k - 1].hasSuffix(",") else {
                return false
            }
            return true
        }

        return false
    }

    private static func stripEdgePunctuation(_ token: String) -> String {
        token.trimmingCharacters(in: edgePunctuation)
    }

    private static func tokenEndsSentence(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’()[]"))
        return trimmed.unicodeScalars.last.map { sentenceEndCharacters.contains($0) } ?? false
    }
}

// MARK: - Bandleader Suggestion Planner (#120)

/// Plans how a `JazzTextLeadResponse` should be applied in the editor:
/// - `vocabulary`: personal and team vocabulary words learned from the server so they are neither
///   flagged nor "corrected" away by the local spell checker.
/// - `automaticEdits`: high-confidence / immediate inline spelling, wrong-word, and team-term fixes
///   played at once through the partner's cursor in Automatic mode (each as its own undo step).
/// - `offeredEdits`: lower-confidence inline suggestions (`shouldApplyAtOnce == false`) in Automatic
///   mode, or all inline suggestions in Suggest mode (#103), offered as underlined suggestions.
/// - `structuralSuggestion`: the first non-dismissed block-level structural suggestion (list, heading, etc.).
nonisolated enum BandleaderSuggestionPlanner {
    struct Plan: Sendable, Equatable {
        var voiceSettings: ParagraphVoiceSettings
        var vocabulary: [String]
        var automaticEdits: [PartnerEdit]
        var offeredEdits: [PartnerEdit]
        var structuralSuggestion: JazzTextSuggestion?
    }

    static func plan(
        response: JazzTextLeadResponse,
        paragraph: String,
        paragraphRange: NSRange,
        documentText: String,
        flavor: MarkdownFlavor = .github,
        mode: WritingPartnerMode = .copyedit,
        spellingEnabled: Bool = true,
        isRuleActive: (PunctuationRule) -> Bool = { _ in true },
        memory: BandleaderSessionMemory
    ) -> Plan {
        let voiceSettings = ParagraphVoiceSettings.from(response: response, paragraphRange: paragraphRange, paragraph: paragraph)
        let isVerseDialogueOrQuote = GrammarVoice.isVerseDialogueOrQuotation(
            paragraph: paragraph,
            in: documentText,
            paragraphRange: paragraphRange,
            genre: response.genre,
            why: response.why
        )

        var learnedWords: [String] = []
        if let vocab = response.vocabulary {
            for word in vocab {
                let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !learnedWords.contains(trimmed) {
                    learnedWords.append(trimmed)
                }
            }
            memory.learnWords(learnedWords)
        }

        let paragraphNS = paragraph as NSString
        let documentNS = documentText as NSString
        let document = MarkdownDocument.parse(documentText, flavor: flavor)
        let excludedRanges = Self.excludedRanges(in: document)
        let blockExcludedRanges = Self.blockExcludedRanges(in: document, documentNS: documentNS)

        var automaticEdits: [PartnerEdit] = []
        var offeredEdits: [PartnerEdit] = []
        var structuralSuggestion: JazzTextSuggestion?

        // Sort inline edits ascending by start offset so we can reject overlapping suggestions cleanly
        var occupiedRanges: [NSRange] = []

        for suggestion in response.suggestions {
            guard !memory.isDismissed(suggestion: suggestion, in: paragraph) else { continue }

            if !suggestion.kind.isInlineEdit {
                guard mode != .off else { continue }
                let localStart = suggestion.range.start
                let localEnd = suggestion.range.end
                guard localStart >= 0, localEnd >= localStart, localEnd <= paragraphNS.length else { continue }
                let localRange = NSRange(location: localStart, length: localEnd - localStart)
                let rawRange = NSRange(location: paragraphRange.location + localStart, length: localRange.length)
                guard NSMaxRange(rawRange) <= documentNS.length else { continue }
                let original = paragraphNS.substring(with: localRange)
                guard documentNS.substring(with: rawRange) == original, original != suggestion.replacement else { continue }
                if structuralSuggestion == nil {
                    structuralSuggestion = suggestion
                }
                continue
            }

            if suggestion.kind == .tone {
                guard mode == .ghostwrite else { continue }
                // A rewrite never deletes what was written
                guard !suggestion.replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            }

            if suggestion.kind.isSpellingKind && !spellingEnabled {
                continue
            }

            if suggestion.kind == .punctuation {
                guard mode != .off, flavor != .slack else { continue }
                guard isRuleActive(.runOnSentences) else { continue }
                guard !voiceSettings.isPunctuateDisabled,
                      !voiceSettings.isGrammarDisabled,
                      !voiceSettings.disabledRules.contains(.runOnSentences),
                      !isVerseDialogueOrQuote else {
                    continue
                }
                if let confidence = suggestion.confidence, confidence < ContextSpelling.offerThreshold {
                    continue
                }
            }

            let localStart = suggestion.range.start
            let localEnd = suggestion.range.end
            guard localStart >= 0, localEnd >= localStart, localEnd <= paragraphNS.length else { continue }

            let localRange = NSRange(location: localStart, length: localEnd - localStart)
            let rawRange = NSRange(location: paragraphRange.location + localStart, length: localRange.length)
            guard NSMaxRange(rawRange) <= documentNS.length else { continue }

            let original = paragraphNS.substring(with: localRange)
            guard documentNS.substring(with: rawRange) == original else { continue }
            guard original != suggestion.replacement else { continue }
            if suggestion.kind == .punctuation {
                guard RunOnPunctuation.isValidPunctuationFix(original: original, replacement: suggestion.replacement) else {
                    continue
                }
            }

            // Never touch code blocks, math blocks, HTML blocks, front matter, or tables.
            // A whole-paragraph Ghostwrite rewrite may touch a paragraph containing inline code,
            // inline math, HTML, or links only when every protected substring is preserved verbatim.
            let isWholeParagraphTone = suggestion.kind == .tone && localStart == 0 && localEnd == paragraphNS.length
            if isWholeParagraphTone {
                // The person typed on while the rewrite was on its way: it would leave the new words
                // dangling after a finished sentence. The next pause rewrites the whole line.
                let lineEnd = NSMaxRange(documentNS.lineRange(for: NSRange(location: NSMaxRange(rawRange), length: 0)))
                let typedSince = documentNS.substring(with: NSRange(location: NSMaxRange(rawRange), length: lineEnd - NSMaxRange(rawRange)))
                if !original.hasSuffix("\n"), !typedSince.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
                if blockExcludedRanges.contains(where: { NSIntersectionRange($0, rawRange).length > 0 }) {
                    continue
                }
                if !Self.preservesInlineExclusions(
                    original: original,
                    replacement: suggestion.replacement,
                    rawRange: rawRange,
                    excludedRanges: excludedRanges,
                    documentNS: documentNS
                ) {
                    continue
                }
            } else if excludedRanges.contains(where: { NSIntersectionRange($0, rawRange).length > 0 }) {
                continue
            }

            // If this word is in the user's vocabulary (and the suggestion isn't an explicit house-style,
            // punctuation, or Ghostwrite tone rewrite), do not flag or "correct" it away.
            if suggestion.kind != .houseStyle && suggestion.kind != .punctuation && suggestion.kind != .tone
                && memory.isKnownWord(original) {
                continue
            }

            // A misspelling that recurs in the document is the person's word, not a typo (#98)
            if suggestion.kind == .spelling, ContextSpelling.recurs(original, in: documentNS) {
                continue
            }

            // Skip if the user already undid or dismissed this specific word -> replacement
            if memory.isWordReplacementDismissed(
                original: original,
                replacement: suggestion.replacement,
                suggestionId: suggestion.effectiveId
            ) {
                continue
            }

            // Avoid overlapping inline edits in the same paragraph pass
            if occupiedRanges.contains(where: { NSIntersectionRange($0, rawRange).length > 0 }) {
                continue
            }
            occupiedRanges.append(rawRange)

            let rules: [PunctuationRule] = suggestion.kind.isSpellingKind
                ? [.spelling]
                : (suggestion.kind == .punctuation ? [.runOnSentences] : [])
            let spellingWords: [String] = suggestion.kind.isSpellingKind ? [original] : []
            let playsInstantly = suggestion.kind == .tone
                && (original.contains("\n") || suggestion.replacement.contains("\n"))
            let edit = PartnerEdit(
                range: rawRange,
                original: original,
                replacement: suggestion.replacement,
                rules: rules,
                spellingWords: spellingWords,
                actionName: WritingPartnerDefaults.actionName,
                bandleaderSuggestionId: suggestion.effectiveId,
                bandleaderSuggestionKind: suggestion.kind,
                bandleaderCheckId: suggestion.checkId,
                playsInstantly: playsInstantly,
                alternatives: (suggestion.alternatives ?? []).filter { $0 != suggestion.replacement && $0 != original },
                confidence: suggestion.confidence,
                layer: suggestion.kind == .tone ? .ghostwrite : .copyedit
            )

            if mode.isOn && suggestion.shouldApplyAtOnce {
                automaticEdits.append(edit)
            } else if mode != .off {
                offeredEdits.append(edit)
            }
        }

        automaticEdits.sort { $0.range.location < $1.range.location }
        offeredEdits.sort { $0.range.location < $1.range.location }

        return Plan(
            voiceSettings: voiceSettings,
            vocabulary: learnedWords,
            automaticEdits: automaticEdits,
            offeredEdits: offeredEdits,
            structuralSuggestion: structuralSuggestion
        )
    }

    private static func excludedRanges(in document: MarkdownDocument) -> [NSRange] {
        var ranges: [NSRange] = []
        document.root.walk { node in
            switch node.kind {
            case .code, .codeBlock, .math, .htmlInline, .htmlBlock, .frontMatter, .table:
                ranges.append(node.range)
            case .link, .image:
                // Exclude the URL/title tail after the `[label]` part of a link or image
                if let lastChild = node.children.last {
                    let tailStart = NSMaxRange(lastChild.range)
                    let tailEnd = NSMaxRange(node.range)
                    if tailEnd > tailStart {
                        ranges.append(NSRange(location: tailStart, length: tailEnd - tailStart))
                    }
                } else {
                    ranges.append(node.range)
                }
            default:
                break
            }
        }
        return ranges
    }

    private static func blockExcludedRanges(in document: MarkdownDocument, documentNS: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        document.root.walk { node in
            switch node.kind {
            case .codeBlock, .htmlBlock, .frontMatter, .table:
                ranges.append(node.range)
            case .math:
                if NSMaxRange(node.range) <= documentNS.length,
                   documentNS.substring(with: node.range).hasPrefix("$$") {
                    ranges.append(node.range)
                }
            default:
                break
            }
        }
        return ranges
    }

    private static func preservesInlineExclusions(
        original: String,
        replacement: String,
        rawRange: NSRange,
        excludedRanges: [NSRange],
        documentNS: NSString
    ) -> Bool {
        var requiredCounts: [String: Int] = [:]
        for excluded in excludedRanges {
            guard NSIntersectionRange(excluded, rawRange).length > 0,
                  excluded.location >= 0,
                  NSMaxRange(excluded) <= documentNS.length else { continue }
            let token = documentNS.substring(with: excluded)
            if !token.isEmpty {
                requiredCounts[token, default: 0] += 1
            }
        }
        guard !requiredCounts.isEmpty else { return true }
        for (token, needed) in requiredCounts {
            if occurrences(of: token, in: replacement) < max(needed, occurrences(of: token, in: original)) {
                return false
            }
        }
        return true
    }

    private static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }
}

// MARK: - Quick Note Tidy Proposal & Diff (#108)

nonisolated struct QuickNoteTidyDiffSegment: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case unchanged
        case removed
        case inserted
    }

    var kind: Kind
    var text: String

    init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

nonisolated struct QuickNoteTidyProposal: Equatable, Sendable {
    var originalText: String
    var tidiedText: String
    var suggestions: [JazzTextSuggestion]
    var why: String
    var diff: [QuickNoteTidyDiffSegment]

    init(
        originalText: String,
        tidiedText: String,
        suggestions: [JazzTextSuggestion],
        why: String,
        diff: [QuickNoteTidyDiffSegment]? = nil
    ) {
        self.originalText = originalText
        self.tidiedText = tidiedText
        self.suggestions = suggestions
        self.why = why
        self.diff = diff ?? Self.computeDiff(from: originalText, to: tidiedText)
    }

    /// Builds a tidy proposal by applying `response.suggestions` to `originalText`.
    /// Returns `nil` when there are no applicable suggestions or when the resulting text is unchanged.
    static func from(
        originalText: String,
        response: JazzTextLeadResponse,
        flavor: MarkdownFlavor = .github
    ) -> QuickNoteTidyProposal? {
        guard !response.suggestions.isEmpty else { return nil }
        let ns = originalText as NSString
        let length = ns.length
        let document = MarkdownDocument.parse(originalText)
        let excludedRanges = Self.excludedRanges(in: document, text: ns)

        // Sort ascending to validate bounds and filter overlaps or excluded code/math/table ranges
        let sorted = response.suggestions.sorted {
            if $0.range.start != $1.range.start { return $0.range.start < $1.range.start }
            return $0.range.end > $1.range.end
        }

        var accepted: [JazzTextSuggestion] = []
        var lastEnd = 0
        for suggestion in sorted {
            let start = suggestion.range.start
            let end = suggestion.range.end
            guard start >= 0, end >= start, end <= length, start >= lastEnd else { continue }
            let range = NSRange(location: start, length: end - start)
            // If this is a sub-range suggestion (not a whole-note replacement that already preserved exclusions),
            // reject suggestions that cut into code, math, or tables.
            if !(start == 0 && end == length) {
                let touchesExcluded = excludedRanges.contains { NSIntersectionRange($0, range).length > 0 }
                if touchesExcluded { continue }
            }
            if ns.substring(with: range) == suggestion.replacement { continue }
            accepted.append(suggestion)
            lastEnd = end
        }

        guard !accepted.isEmpty else { return nil }

        let working = NSMutableString(string: originalText)
        for suggestion in accepted.reversed() {
            working.replaceCharacters(in: suggestion.range.nsRange, with: suggestion.replacement)
        }
        let tidied = working as String
        guard tidied != originalText else { return nil }

        let rationale: String
        let trimmedWhy = response.why.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedWhy.isEmpty {
            rationale = trimmedWhy
        } else {
            var reasons: [String] = []
            for s in accepted {
                let w = s.why.trimmingCharacters(in: .whitespacesAndNewlines)
                if !w.isEmpty, !reasons.contains(w) { reasons.append(w) }
            }
            rationale = reasons.isEmpty ? "Tidy Quick Note" : reasons.joined(separator: "; ")
        }

        return QuickNoteTidyProposal(
            originalText: originalText,
            tidiedText: tidied,
            suggestions: accepted,
            why: rationale
        )
    }

    /// Computes a readable token-level diff between `oldText` and `newText` for the "Tidy" preview.
    static func computeDiff(from oldText: String, to newText: String) -> [QuickNoteTidyDiffSegment] {
        if oldText == newText {
            return oldText.isEmpty ? [] : [QuickNoteTidyDiffSegment(kind: .unchanged, text: oldText)]
        }
        let oldTokens = tokenize(oldText)
        let newTokens = tokenize(newText)
        let diff = newTokens.difference(from: oldTokens)

        var removedIndices = IndexSet()
        var insertedIndices = IndexSet()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removedIndices.insert(offset)
            case .insert(let offset, _, _): insertedIndices.insert(offset)
            }
        }

        var segments: [QuickNoteTidyDiffSegment] = []
        func append(_ kind: QuickNoteTidyDiffSegment.Kind, _ text: String) {
            guard !text.isEmpty else { return }
            if let last = segments.last, last.kind == kind {
                segments[segments.count - 1].text += text
            } else {
                segments.append(QuickNoteTidyDiffSegment(kind: kind, text: text))
            }
        }

        var i = 0
        var j = 0
        while i < oldTokens.count || j < newTokens.count {
            if i < oldTokens.count, j < newTokens.count, !removedIndices.contains(i), !insertedIndices.contains(j) {
                append(.unchanged, oldTokens[i])
                i += 1
                j += 1
                continue
            }
            while i < oldTokens.count, removedIndices.contains(i) {
                append(.removed, oldTokens[i])
                i += 1
            }
            while j < newTokens.count, insertedIndices.contains(j) {
                append(.inserted, newTokens[j])
                j += 1
            }
        }
        return segments
    }

    private static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        enum CharKind { case word, space, other }
        var lastKind: CharKind?

        for scalar in text.unicodeScalars {
            let kind: CharKind
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "’" {
                kind = .word
            } else if scalar == " " || scalar == "\t" {
                kind = .space
            } else {
                kind = .other
            }
            if kind == .other || (lastKind != nil && lastKind != kind) {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            }
            current.unicodeScalars.append(scalar)
            lastKind = kind
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    static func excludedRanges(in document: MarkdownDocument, text: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        document.root.walk { node in
            switch node.kind {
            case .code, .codeBlock, .math, .htmlInline, .htmlBlock, .frontMatter, .table:
                ranges.append(node.range)
            default:
                break
            }
        }
        return ranges
    }
}


// MARK: - Quick Note Pause Detector (#108)

/// Tracks typing pauses in Quick Note on an injectable clock so tests run deterministically.
nonisolated final class QuickNotePauseDetector: @unchecked Sendable {
    typealias Clock = @Sendable () -> Date

    var pauseDelay: TimeInterval
    private let clock: Clock
    private(set) var deadline: Date?
    private(set) var lastCheckedRevision: String?
    private var pendingText: String = ""

    init(pauseDelay: TimeInterval = 1.2, clock: @escaping Clock = { Date() }) {
        self.pauseDelay = pauseDelay
        self.clock = clock
    }

    var isScheduled: Bool { deadline != nil }

    /// Records an edit to the Quick Note text and schedules (or backs off) a pause check.
    func noteEdit(text: String) {
        pendingText = text
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            deadline = nil
            return
        }
        deadline = clock().addingTimeInterval(pauseDelay)
    }

    /// Evaluates whether the pause deadline has passed for an unchecked note revision.
    func checkPause(currentText: String? = nil) -> String? {
        guard let target = deadline, clock() >= target else { return nil }
        deadline = nil
        let candidate = currentText ?? pendingText
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, lastCheckedRevision != candidate else { return nil }
        lastCheckedRevision = candidate
        return candidate
    }

    func markChecked(_ revision: String) {
        lastCheckedRevision = revision
        deadline = nil
    }

    func cancel() {
        deadline = nil
    }
}

// MARK: - Quick Note Tidy Session (#108)

nonisolated enum QuickNoteSaveAction: Equatable, Sendable {
    case createDocument
    case appendToTarget
}

/// Manages a Quick Note's text, pause/save tidy-up triggers, preview proposal, and single-step undo.
@MainActor
@Observable
final class QuickNoteTidySession {
    nonisolated static let draftDefaultsKey = "quickNoteDraft"

    private(set) var text: String = ""
    private(set) var proposal: QuickNoteTidyProposal?
    private(set) var isChecking: Bool = false

    @ObservationIgnored let draftKey: String?
    @ObservationIgnored let undoManager: UndoManager
    @ObservationIgnored var bandleader: any WritingBandleader
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var flavor: MarkdownFlavor
    @ObservationIgnored let pauseDetector: QuickNotePauseDetector

    @ObservationIgnored var onCreate: ((String) -> Void)?
    @ObservationIgnored var onAppend: ((String) -> Void)?

    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    @ObservationIgnored private var dismissedRevisions: Set<String> = []
    @ObservationIgnored private var acceptedRevisions: Set<String> = []
    @ObservationIgnored private var isApplyingProgrammaticChange = false

    #if os(macOS)
    @ObservationIgnored weak var textView: NSTextView?
    #endif

    init(
        bandleader: (any WritingBandleader)? = nil,
        defaults: UserDefaults = .standard,
        flavor: MarkdownFlavor = .github,
        pauseDelay: TimeInterval = 1.2,
        clock: @escaping QuickNotePauseDetector.Clock = { Date() },
        undoManager: UndoManager? = nil,
        draftKey: String? = QuickNoteTidySession.draftDefaultsKey
    ) {
        self.draftKey = draftKey
        self.bandleader = bandleader ?? WritingBandleaderFactory.currentBandleader()
        self.defaults = defaults
        self.flavor = flavor
        self.pauseDetector = QuickNotePauseDetector(pauseDelay: pauseDelay, clock: clock)
        let manager = undoManager ?? UndoManager()
        manager.groupsByEvent = false
        self.undoManager = manager
        if let draftKey, let saved = defaults.string(forKey: draftKey), !saved.isEmpty {
            self.text = saved
        }
    }

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isTidyEnabled: Bool {
        WritingPartnerDefaults.quickNoteTidy(defaults)
    }

    var canUndo: Bool { undoManager.canUndo }
    var canRedo: Bool { undoManager.canRedo }
    var undoActionName: String { undoManager.undoActionName }
    var redoActionName: String { undoManager.redoActionName }

    // MARK: Editing

    /// Updates the Quick Note text from user typing, scheduling a pause check and recording undo.
    func userDidEditText(_ newText: String, scheduleLiveTimer: Bool = true) {
        guard newText != text else { return }
        let oldText = text
        text = newText
        persistDraft()

        if !isApplyingProgrammaticChange {
            registerTextUndo(from: oldText, to: newText, actionName: "Typing")
        }

        // Editing while a proposal is visible clears the stale proposal
        if let proposal, proposal.originalText != newText {
            self.proposal = nil
        }

        guard isTidyEnabled else {
            pauseDetector.cancel()
            pauseTask?.cancel()
            return
        }

        pauseDetector.noteEdit(text: newText)
        if scheduleLiveTimer {
            scheduleAutomaticPauseCheck()
        }
    }

    /// Simulates typing in tests without starting wall-clock timers.
    func type(_ newText: String) {
        userDidEditText(newText, scheduleLiveTimer: false)
        syncTextViewIfNeeded()
    }

    private func scheduleAutomaticPauseCheck() {
        pauseTask?.cancel()
        let delay = pauseDetector.pauseDelay
        guard delay > 0 else { return }
        pauseTask = Task { @MainActor [weak self] in
            let nanoseconds = UInt64(max(0.05, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            _ = await self.checkPause()
        }
    }

    // MARK: Pause & Save Triggers

    /// Checks whether the pause deadline has passed and, if so, asks the bandleader for a tidy-up proposal.
    @discardableResult
    func checkPause() async -> QuickNoteTidyProposal? {
        guard isTidyEnabled else { return nil }
        guard let candidate = pauseDetector.checkPause(currentText: text) else { return nil }
        guard !dismissedRevisions.contains(candidate), !acceptedRevisions.contains(candidate) else { return nil }
        return await requestProposal(for: candidate)
    }

    /// Immediately triggers a pause tidy-up check on the current note.
    @discardableResult
    func triggerPause() async -> QuickNoteTidyProposal? {
        pauseTask?.cancel()
        guard isTidyEnabled else { return nil }
        let candidate = text
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard pauseDetector.lastCheckedRevision != candidate,
              !dismissedRevisions.contains(candidate),
              !acceptedRevisions.contains(candidate) else {
            return proposal
        }
        pauseDetector.markChecked(candidate)
        return await requestProposal(for: candidate)
    }

    /// Triggered when the person saves the Quick Note ("New Document" or "Add to …").
    /// If the note hasn't been checked yet and the bandleader proposes a tidy-up, shows the "Tidy"
    /// prompt instead of saving silently and returns `false`. Once accepted, dismissed, or when no
    /// tidy-up is proposed (or Quick Note tidy-up is off in Settings), performs the save and returns `true`.
    @discardableResult
    func save(_ action: QuickNoteSaveAction = .createDocument) async -> Bool {
        pauseTask?.cancel()
        pauseDetector.cancel()
        guard !isEmpty else { return false }

        if proposal != nil {
            // A tidy proposal is already showing for the person to accept or dismiss
            return false
        }

        let current = text
        if isTidyEnabled,
           !acceptedRevisions.contains(current),
           !dismissedRevisions.contains(current),
           pauseDetector.lastCheckedRevision != current {
            pauseDetector.markChecked(current)
            if let proposed = await requestProposal(for: current), proposed.tidiedText != current {
                // Shown, never applied silently: hold save so the person can preview and accept or dismiss
                return false
            }
        }

        performSaveCallback(action)
        return true
    }

    private func performSaveCallback(_ action: QuickNoteSaveAction) {
        switch action {
        case .createDocument:
            onCreate?(text)
        case .appendToTarget:
            onAppend?(text)
        }
    }

    private func requestProposal(for snapshot: String) async -> QuickNoteTidyProposal? {
        let stats = WritingPartnerStats.load(defaults)
        var ruleStats: [String: JazzTextVoiceStats] = [:]
        var totalKept = 0
        var totalUndone = 0
        for (rule, entry) in stats.rules {
            ruleStats[rule] = JazzTextVoiceStats(kept: entry.kept, undone: entry.undone)
            totalKept += entry.kept
            totalUndone += entry.undone
        }
        let voiceState = JazzTextVoiceState(
            voice: .punctuate,
            strength: 1.0,
            kept: totalKept,
            undone: totalUndone,
            rules: ruleStats
        )
        let request = JazzTextLeadRequest(
            paragraph: snapshot,
            flavor: flavor.jazzTextFlavor,
            voices: [voiceState]
        )

        isChecking = true
        defer { isChecking = false }

        guard let response = try? await bandleader.lead(request: request) else { return nil }
        // Ensure the note wasn't edited while the request was in flight
        guard text == snapshot, isTidyEnabled else { return nil }
        guard let built = QuickNoteTidyProposal.from(originalText: snapshot, response: response, flavor: flavor) else {
            return nil
        }
        proposal = built
        return built
    }

    // MARK: Accept, Dismiss & Single-Step Undo

    /// Accepts the active tidy-up proposal, applying all of its changes as a single "Tidy" undo step.
    func acceptProposal() {
        guard let currentProposal = proposal else { return }
        proposal = nil
        let oldText = text
        let newText = currentProposal.tidiedText
        guard newText != oldText else { return }

        acceptedRevisions.insert(newText)
        pauseDetector.markChecked(newText)

        applyProgrammaticText(newText, from: oldText, actionName: WritingPartnerDefaults.tidyActionName)
    }

    /// Dismisses the active tidy-up proposal and leaves the note untouched.
    func dismissProposal() {
        guard let currentProposal = proposal else { return }
        dismissedRevisions.insert(currentProposal.originalText)
        pauseDetector.markChecked(currentProposal.originalText)
        proposal = nil
    }

    func undo() {
        guard undoManager.canUndo else { return }
        undoManager.undo()
    }

    func redo() {
        guard undoManager.canRedo else { return }
        undoManager.redo()
    }

    private func applyProgrammaticText(_ newText: String, from oldText: String, actionName: String) {
        isApplyingProgrammaticChange = true
        defer { isApplyingProgrammaticChange = false }

        text = newText
        persistDraft()
        syncTextViewIfNeeded()
        registerTextUndo(from: oldText, to: newText, actionName: actionName)
    }

    /// Clears the active draft, undo actions, tidy proposal, and removes the persisted draft from UserDefaults.
    func clear() {
        pauseTask?.cancel()
        pauseDetector.cancel()
        proposal = nil
        dismissedRevisions.removeAll()
        acceptedRevisions.removeAll()
        undoManager.removeAllActions()
        text = ""
        persistDraft()
        syncTextViewIfNeeded()
    }

    private func persistDraft() {
        guard let draftKey else { return }
        if text.isEmpty {
            defaults.removeObject(forKey: draftKey)
        } else {
            defaults.set(text, forKey: draftKey)
        }
    }

    private func registerTextUndo(from oldText: String, to newText: String, actionName: String) {
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { target in
            target.applyProgrammaticText(oldText, from: newText, actionName: actionName)
        }
        if !actionName.isEmpty {
            undoManager.setActionName(actionName)
        }
        undoManager.endUndoGrouping()
    }

    private func syncTextViewIfNeeded() {
        #if os(macOS)
        guard let textView, textView.string != text else { return }
        textView.string = text
        let length = (text as NSString).length
        let currentSelection = textView.selectedRange()
        if NSMaxRange(currentSelection) > length {
            textView.setSelectedRange(NSRange(location: length, length: 0))
        }
        #endif
    }
}

// MARK: - Document Language Support (#111)

nonisolated enum GrammarLanguageSupport {
    /// Languages supported by the on-device Foundation Models provider.
    static let onDeviceSupportedLanguages: Set<NLLanguage> = [
        .english, .french, .german, .italian, .portuguese, .spanish,
        .japanese, .simplifiedChinese, .traditionalChinese, .korean,
    ]

    /// Languages supported by the Pixerate server provider.
    static let pixerateSupportedLanguages: Set<NLLanguage> = [
        .english, .french, .german, .italian, .portuguese, .spanish, .dutch,
        .japanese, .simplifiedChinese, .traditionalChinese, .korean,
    ]

    private static let englishMarkers: Set<String> = [
        "the", "and", "is", "are", "was", "were", "to", "of", "in", "that", "it",
        "for", "with", "as", "on", "but", "be", "at", "or", "from", "an", "by",
        "not", "have", "has", "had", "this", "they", "you", "we", "she", "he",
        "went", "shop", "results", "shows", "should", "would", "could", "better",
        "walked", "says", "said", "dont", "doesnt", "didnt", "cant", "wont",
    ]

    /// Detects the dominant language of `text`, stripping excluded Markdown blocks first.
    /// Defaults to `.english` when the prose sample is short or undetermined.
    static func detectLanguage(in text: String) -> NLLanguage {
        let stripped = BandleaderContextExtractor.stripExcludedBlocks(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard stripped.count >= 12 else { return .english }

        let words = stripped.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
        let isAllASCII = stripped.unicodeScalars.allSatisfy { $0.value < 128 }
        if isAllASCII, words.contains(where: { englishMarkers.contains($0) }) {
            // Check that there aren't strong non-ASCII diacritics; short ASCII texts with English function words are English
            let englishHits = words.filter { englishMarkers.contains($0) }.count
            if englishHits >= 1 && words.count <= 12 {
                return .english
            }
            if Double(englishHits) / Double(max(1, words.count)) >= 0.15 {
                return .english
            }
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(stripped)
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else {
            return .english
        }
        return dominant
    }

    static func supportedLanguages(for provider: WritingPartnerProvider) -> Set<NLLanguage> {
        switch provider {
        case .none:
            return []
        case .onDevice:
            return onDeviceSupportedLanguages
        case .pixerate:
            return pixerateSupportedLanguages
        }
    }

    static func isSupported(_ language: NLLanguage, by provider: WritingPartnerProvider) -> Bool {
        supportedLanguages(for: provider).contains(language)
    }

    static func displayName(for language: NLLanguage) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue) ?? language.rawValue
    }

    static func providerDisplayName(_ provider: WritingPartnerProvider) -> String {
        switch provider {
        case .none: return "local rules"
        case .onDevice: return "Apple Intelligence"
        case .pixerate: return "Pixerate"
        }
    }

    /// Reason shown in Settings › Writing when the document's language is not supported by `provider`.
    /// Returns `nil` when `provider == .none` or when `language` is supported.
    static func unsupportedReason(for language: NLLanguage, provider: WritingPartnerProvider) -> String? {
        guard provider != .none, !isSupported(language, by: provider) else { return nil }
        let langName = displayName(for: language)
        let provName = providerDisplayName(provider)
        return "Off for \(langName) (not supported by \(provName))"
    }
}

// MARK: - Pause-Tier Grammar Evaluation & Local Sentence Analyzer (#111)

nonisolated extension GrammarVoice {
    /// True when the bandleader reads the paragraph as verse, dialogue or a quotation.
    static func isVerseDialogueOrQuotation(
        paragraph: String,
        in documentText: String? = nil,
        paragraphRange: NSRange? = nil,
        genre: JazzTextGenre,
        why: String = ""
    ) -> Bool {
        if genre == .poem || genre == .dialogue || genre == .quote {
            return true
        }
        let lowerWhy = why.lowercased()
        if lowerWhy.contains("verse") || lowerWhy.contains("poem") || lowerWhy.contains("poetry")
            || lowerWhy.contains("dialogue") || lowerWhy.contains("quotation") || lowerWhy.contains("blockquote") {
            return true
        }
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // Block quote ("> ...")
        let lines = trimmed.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let first = lines.first, first.hasPrefix(">") {
            return true
        }

        // Check Markdown AST if full document and range are provided
        if let documentText, let paragraphRange, paragraphRange.location < (documentText as NSString).length {
            let doc = MarkdownDocument.parse(documentText)
            var current: MarkdownNode? = node(at: paragraphRange.location, in: doc)
            while let n = current {
                if n.kind == .blockQuote { return true }
                current = n.parent
            }
        }

        // Quoted paragraph or dialogue paragraph (starts and ends with quotation marks, or dialogue lines starting with quotes/em-dash)
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("“") && trimmed.hasSuffix("”"))
            || (trimmed.hasPrefix("‘") && trimmed.hasSuffix("’")) {
            return true
        }
        if lines.allSatisfy({ $0.hasPrefix("\"") || $0.hasPrefix("“") || $0.hasPrefix("—") }) {
            return true
        }
        return false
    }

    /// Word range containing `caret` in `text`, if `caret` is inside or immediately touching a word.
    static func caretWordRange(at caret: Int, in text: NSString) -> NSRange? {
        guard caret >= 0, caret <= text.length else { return nil }
        var start = caret
        while start > 0, PunctuateVoice.isWordCharacter(text.character(at: start - 1)) {
            start -= 1
        }
        var end = caret
        while end < text.length, PunctuateVoice.isWordCharacter(text.character(at: end)) {
            end += 1
        }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// Evaluates pause-tier grammar corrections returned by the bandleader in `response.grammar`,
    /// splitting them into `automatic` edits (played through the partner's cursor as undo steps)
    /// and `suggestions` (offered in Suggest mode or when confidence is below `autoConfidenceThreshold`).
    static func pauseEdits(
        from response: JazzTextLeadResponse,
        paragraph: String,
        paragraphRange: NSRange,
        documentText: String,
        caret: Int? = nil,
        flavor: MarkdownFlavor = .github,
        provider: WritingPartnerProvider = .pixerate,
        mode: WritingPartnerMode = .copyedit,
        languageOverride: NLLanguage? = nil,
        isActive: (PunctuationRule) -> Bool = { _ in true }
    ) -> (automatic: [PartnerEdit], suggestions: [PartnerEdit]) {
        guard mode != .off, flavor != .slack, !response.grammar.isEmpty else {
            return ([], [])
        }

        // Check document language support
        let language = languageOverride ?? GrammarLanguageSupport.detectLanguage(in: documentText)
        guard GrammarLanguageSupport.isSupported(language, by: provider) else {
            return ([], [])
        }

        // Off for verse, dialogue, or quotation
        guard !isVerseDialogueOrQuotation(
            paragraph: paragraph,
            in: documentText,
            paragraphRange: paragraphRange,
            genre: response.genre,
            why: response.why
        ) else {
            return ([], [])
        }

        let settings = ParagraphVoiceSettings.from(response: response, paragraphRange: paragraphRange, paragraph: paragraph)
        guard !settings.isPunctuateDisabled, !settings.isGrammarDisabled else {
            return ([], [])
        }

        let docNS = documentText as NSString
        let paraNS = paragraph as NSString
        guard paragraphRange.location >= 0,
              NSMaxRange(paragraphRange) <= docNS.length,
              paragraphRange.length == paraNS.length else {
            return ([], [])
        }

        let document = MarkdownDocument.parse(documentText)
        let activeCaretWord = caret.flatMap { caretWordRange(at: $0, in: docNS) }

        let sorted = response.grammar.sorted {
            if $0.range.start != $1.range.start { return $0.range.start < $1.range.start }
            return $0.range.end < $1.range.end
        }

        var automatic: [PartnerEdit] = []
        var suggested: [PartnerEdit] = []
        var lastEnd = 0

        for item in sorted {
            guard item.confidence >= suggestConfidenceThreshold else { continue }
            let start = item.range.start
            let end = item.range.end
            guard start >= 0, end > start, end <= paraNS.length, start >= lastEnd else { continue }

            let rule = item.rule.punctuationRule
            guard isActive(rule), !settings.disabledRules.contains(rule) else { continue }

            let rawRange = NSRange(location: paragraphRange.location + start, length: end - start)
            let original = docNS.substring(with: rawRange)
            let replacement = item.replacement
            guard original != replacement,
                  !replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !replacement.contains("\n") else {
                continue
            }

            // "It corrects, it doesn't rewrite. A correction changes at most a few words and never the meaning."
            let origWords = original.split(whereSeparator: { $0.isWhitespace })
            let repWords = replacement.split(whereSeparator: { $0.isWhitespace })
            guard origWords.count <= maxCorrectionWords,
                  repWords.count <= maxCorrectionWords,
                  abs(repWords.count - origWords.count) <= 2 else {
                continue
            }

            // Never in the word the caret is in
            if let caretWord = activeCaretWord, NSIntersectionRange(rawRange, caretWord).length > 0 {
                continue
            }
            if let c = caret, c >= rawRange.location && c <= NSMaxRange(rawRange) {
                continue
            }

            // Never inside code, math, HTML, front matter, link destinations or tables
            guard isProseRange(rawRange, in: docNS, document: document) else {
                continue
            }

            // Widen to whole words in the document so the cursor selects and types whole words
            let widened = PunctuateVoice.word(around: rawRange, in: docNS)
            guard isProseRange(widened, in: docNS, document: document) else {
                continue
            }
            if let caretWord = activeCaretWord, NSIntersectionRange(widened, caretWord).length > 0 {
                continue
            }
            let prefixLen = rawRange.location - widened.location
            let suffixLen = NSMaxRange(widened) - NSMaxRange(rawRange)
            let prefixStr = prefixLen > 0 ? docNS.substring(with: NSRange(location: widened.location, length: prefixLen)) : ""
            let suffixStr = suffixLen > 0 ? docNS.substring(with: NSRange(location: NSMaxRange(rawRange), length: suffixLen)) : ""
            let widenedOriginal = docNS.substring(with: widened)
            let widenedReplacement = prefixStr + replacement + suffixStr

            let partnerEdit = PartnerEdit(
                range: widened,
                original: widenedOriginal,
                replacement: widenedReplacement,
                rules: [rule],
                spellingWords: [],
                confidence: item.confidence
            )

            lastEnd = end
            if item.confidence < autoConfidenceThreshold {
                suggested.append(partnerEdit)
            } else {
                automatic.append(partnerEdit)
            }
        }

        return (automatic, suggested)
    }

    // MARK: Local Deterministic Sentence Grammar Analyzer

    /// Analyzes `paragraph` for high-precision pause-tier grammar fixes (subject-verb agreement,
    /// mid-sentence tense slips, missing small words, and wrong word forms) outside excluded spans.
    static func analyzeParagraph(_ paragraph: String, flavor: MarkdownFlavor = .github) -> [JazzTextGrammarCorrection] {
        guard flavor != .slack else { return [] }
        let ns = paragraph as NSString
        guard ns.length > 0 else { return [] }
        let document = MarkdownDocument.parse(paragraph)
        guard !isVerseDialogueOrQuotation(paragraph: paragraph, in: paragraph, paragraphRange: NSRange(location: 0, length: ns.length), genre: .prose) else {
            return []
        }

        struct PatternRule {
            var regex: NSRegularExpression
            var rule: JazzTextGrammarRule
            var confidence: Double
            var why: String
            var transform: (String, NSTextCheckingResult, NSString) -> (range: NSRange, replacement: String)?
        }

        var patterns: [PatternRule] = []

        func addSimple(
            _ pattern: String,
            rule: JazzTextGrammarRule,
            confidence: Double,
            why: String,
            replacement: @escaping (String) -> String?
        ) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            patterns.append(PatternRule(regex: regex, rule: rule, confidence: confidence, why: why) { _, match, text in
                let r = match.range(at: 1)
                guard r.location != NSNotFound else { return nil }
                let matched = text.substring(with: r)
                guard let rep = replacement(matched), rep != matched else { return nil }
                return (r, preserveLeadingCase(from: matched, to: rep))
            })
        }

        // 1. Wrong word form: "should of", "could of", "would of", "must of", "might of" (not "of course" / "of all")
        addSimple(
            "\\b((?:should|could|would|must|might|may)\\s+of)\\b(?!\\s+(?:course|all|necessity|itself|theirs|ours|yours))",
            rule: .agreementAndTense,
            confidence: 0.92,
            why: "Use 'have' instead of 'of' after a modal verb"
        ) { matched in
            let parts = matched.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { return nil }
            return "\(parts[0]) have"
        }

        // 2. Wrong word form: double comparatives / superlatives ("more better" → "better", "more worse" → "worse")
        let comparatives = "better|worse|faster|slower|easier|harder|clearer|simpler|stronger|smaller|bigger|larger|higher|lower|older|younger|sooner|cleaner|safer|cheaper|shorter|longer"
        addSimple(
            "\\b(more\\s+(?:\(comparatives)))\\b",
            rule: .agreementAndTense,
            confidence: 0.92,
            why: "Avoid double comparative"
        ) { matched in
            let parts = matched.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { return nil }
            return String(parts[1])
        }

        let superlatives = "best|worst|fastest|slowest|easiest|hardest|clearest|simplest|strongest|smallest|biggest|largest|highest|lowest|oldest|youngest|soonest|cleanest|safest|cheapest"
        addSimple(
            "\\b(most\\s+(?:\(superlatives)))\\b",
            rule: .agreementAndTense,
            confidence: 0.92,
            why: "Avoid double superlative"
        ) { matched in
            let parts = matched.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { return nil }
            return String(parts[1])
        }

        // 3. Subject and verb agreement ("the results shows" → "the results show", etc.)
        let pluralNouns = "results|tests|changes|numbers|files|rules|errors|items|notes|lines|words|checks|steps|updates|options|settings|documents|pages|tables|links|users|servers|clients|events|messages|logs|metrics|values|keys|fields|columns|rows|tasks|issues|fixes"
        let singularVerbsToPlural: [String: String] = [
            "shows": "show", "fails": "fail", "breaks": "break", "tells": "tell",
            "needs": "need", "works": "work", "happens": "happen", "makes": "make",
            "takes": "take", "gives": "give", "keeps": "keep", "comes": "come",
            "goes": "go", "runs": "run", "passes": "pass", "matches": "match",
            "contains": "contain", "includes": "include", "requires": "require",
            "remains": "remain", "appears": "appear", "looks": "look", "seems": "seem",
            "is": "are", "was": "were", "has": "have", "does": "do", "doesn't": "don't",
        ]
        let verbKeys = singularVerbsToPlural.keys.sorted().joined(separator: "|")
        addSimple(
            "\\b(?:the|these|those|our|their|many|several|both|all)\\s+(?:\(pluralNouns))\\s+(\(verbKeys))\\b",
            rule: .agreementAndTense,
            confidence: 0.89,
            why: "Plural subject takes a plural verb"
        ) { matched in
            singularVerbsToPlural[matched.lowercased()]
        }

        // Pronoun-verb agreement ("they was" → "they were", "we was" → "we were", "he don't" → "he doesn't")
        addSimple(
            "\\b(?:they|we|you)\\s+(was|is|has|does)\\b",
            rule: .agreementAndTense,
            confidence: 0.90,
            why: "Subject-verb agreement"
        ) { matched in
            switch matched.lowercased() {
            case "was": return "were"
            case "is": return "are"
            case "has": return "have"
            case "does": return "do"
            default: return nil
            }
        }

        addSimple(
            "\\b(?:he|she|it)\\s+(don't|dont|have)\\b",
            rule: .agreementAndTense,
            confidence: 0.90,
            why: "Singular subject takes a singular verb"
        ) { matched in
            switch matched.lowercased() {
            case "don't", "dont": return "doesn't"
            case "have": return "has"
            default: return nil
            }
        }

        // 4. Tense that slips mid-sentence ("walked in and says" → "walked in and said", etc.)
        let pastVerbs = "walked|opened|sat|looked|ran|finished|clicked|closed|read|took|called|turned|checked|started|stopped|entered|left|wrote|sent|built|pushed|pulled|merged|deployed|typed|pressed|moved|came|went|saw|heard|asked|answered|picked|grabbed|dropped"
        let presentToPast: [String: String] = [
            "says": "said", "writes": "wrote", "starts": "started", "asks": "asked",
            "sees": "saw", "sends": "sent", "waits": "waited", "leaves": "left",
            "replies": "replied", "arrives": "arrived", "tells": "told", "goes": "went",
            "finds": "found", "takes": "took", "makes": "made", "gives": "gave",
            "comes": "came", "runs": "ran", "opens": "opened", "closes": "closed",
            "clicks": "clicked", "turns": "turned", "calls": "called", "checks": "checked",
            "looks": "looked", "walks": "walked", "sits": "sat", "stops": "stopped",
            "drops": "dropped", "picks": "picked", "grabs": "grabbed", "throws": "threw",
        ]
        let presentKeys = presentToPast.keys.sorted().joined(separator: "|")
        addSimple(
            "\\b(?:\(pastVerbs))(?:\\s+[A-Za-z']+){0,4},?\\s+and\\s+(\(presentKeys))\\b",
            rule: .agreementAndTense,
            confidence: 0.86,
            why: "Keep past tense consistent within the sentence"
        ) { matched in
            presentToPast[matched.lowercased()]
        }

        // 5. Missing small word ("went the shop" → "went to the shop", etc.)
        let destinationNouns = "shop|store|office|station|meeting|market|park|airport|room|desk|table|window|door|page|file|line|top|bottom|server| hospital|school|bank|library|gym|hotel|beach|doctor|kitchen|garden|conference|team|group|guide|manual|message|email|music|podcast"
        addSimple(
            "\\b((?:went|walked|drove|returned|headed|ran|flew|moved|replied|listened|talked|spoke|belongs|belonged|happened|refer|referred)\\s+(?:the|a|an|my|our|their|his|her)\\s+(?:\(destinationNouns)))\\b",
            rule: .missingWords,
            confidence: 0.88,
            why: "Insert missing 'to'"
        ) { matched in
            let parts = matched.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 3 else { return nil }
            return "\(parts[0]) to \(parts[1]) \(parts[2])"
        }

        addSimple(
            "\\b((?:a\\s+lot|a\\s+couple|one|some|none|most|both)\\s+the\\s+[A-Za-z]+)\\b",
            rule: .missingWords,
            confidence: 0.87,
            why: "Insert missing 'of'"
        ) { matched in
            guard let theRange = matched.range(of: "\\s+the\\s+", options: [.regularExpression, .caseInsensitive]) else { return nil }
            var out = matched
            out.replaceSubrange(theRange, with: " of the ")
            return out
        }

        addSimple(
            "\\b(a\\s+lot\\s+(?:people|work|time|money|things|files|changes|errors|items|questions|users))\\b",
            rule: .missingWords,
            confidence: 0.87,
            why: "Insert missing 'of'"
        ) { matched in
            let parts = matched.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 3 else { return nil }
            return "\(parts[0]) \(parts[1]) of \(parts[2])"
        }

        addSimple(
            "\\b((?:needs|needed|need|has|have|had|ought)\\s+to\\s+(?:fixed|updated|done|checked|removed|added|changed|tested|built|closed|opened|saved))\\b",
            rule: .missingWords,
            confidence: 0.88,
            why: "Insert missing 'be'"
        ) { matched in
            let parts = matched.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 3 else { return nil }
            return "\(parts[0]) \(parts[1]) be \(parts[2])"
        }

        var rawCorrections: [JazzTextGrammarCorrection] = []
        let fullRange = NSRange(location: 0, length: ns.length)

        for p in patterns {
            let matches = p.regex.matches(in: paragraph, options: [], range: fullRange)
            for match in matches {
                guard let (range, replacement) = p.transform(paragraph, match, ns),
                      isProseRange(range, in: ns, document: document) else {
                    continue
                }
                rawCorrections.append(JazzTextGrammarCorrection(
                    rule: p.rule,
                    range: JazzTextRange(start: range.location, end: NSMaxRange(range)),
                    replacement: replacement,
                    confidence: p.confidence,
                    why: p.why
                ))
            }
        }

        // Sort and deduplicate overlapping corrections
        let sorted = rawCorrections.sorted {
            if $0.range.start != $1.range.start { return $0.range.start < $1.range.start }
            return $0.range.end < $1.range.end
        }
        var accepted: [JazzTextGrammarCorrection] = []
        var lastEnd = 0
        for corr in sorted where corr.range.start >= lastEnd {
            accepted.append(corr)
            lastEnd = corr.range.end
        }
        return accepted
    }

    private static func preserveLeadingCase(from original: String, to replacement: String) -> String {
        guard let firstOrig = original.first, firstOrig.isUppercase,
              !original.dropFirst().contains(where: { $0.isUppercase }),
              let firstRep = replacement.first, firstRep.isLowercase else {
            return replacement
        }
        return replacement.prefix(1).uppercased() + replacement.dropFirst()
    }
}

// MARK: - Proper Capitals Pause Tier (Proper Nouns via NLTagger)

nonisolated extension ProperCapitals {
    typealias NameTagger = (_ text: String) -> [(range: NSRange, tag: NLTag?)]

    private static let commonHomographExclusions: Set<String> = [
        "may", "march", "august", "polish", "will", "can", "might", "must",
    ]

    private static let appleFoodBefore: Set<String> = [
        "an", "the", "eat", "ate", "eating", "red", "green", "fresh", "sweet",
        "sour", "baked", "sliced", "rotten", "one", "two", "another",
    ]

    private static let appleFoodAfter: Set<String> = [
        "pie", "pies", "juice", "cider", "tree", "trees", "orchard", "sauce",
        "crisp", "tart", "core", "seed", "seeds", "slice", "slices", "butter",
    ]

    private static let chinaMaterialBefore: Set<String> = [
        "fine", "bone", "broken", "old", "antique", "delicate", "white", "blue",
        "painted", "chipped", "the", "some", "real", "good", "best",
    ]

    private static let chinaMaterialAfter: Set<String> = [
        "cup", "cups", "plate", "plates", "bowl", "bowls", "tea", "teapot", "teapots",
        "set", "sets", "cabinet", "cabinets", "shop", "shops", "clay", "doll", "dolls",
        "vase", "vases", "dish", "dishes", "ware", "saucer", "saucers", "mug", "mugs",
    ]

    private static let probeStopwords: Set<String> = [
        "a", "an", "the", "in", "on", "at", "to", "for", "of", "with", "by", "from", "as",
        "and", "or", "but", "is", "are", "was", "were", "be", "been", "being", "it", "its",
        "we", "they", "he", "she", "you", "my", "our", "their", "his", "her", "this", "that",
        "these", "those", "i", "have", "has", "had", "do", "does", "did", "not", "no", "so",
    ]

    /// How many words on each side of a candidate the tagger reads with it.
    private static let probeContextWords = 12

    /// Probes candidate lowercase words (and adjacent two-word pairs like `new york`) one at a time
    /// so `NLTagger` `.nameType` does not hallucinate organization or person names across a blindly
    /// title-cased sentence (#504).
    static func defaultNameTagger(_ text: String) -> [(range: NSRange, tag: NLTag?)] {
        let lexTagger = NLTagger(tagSchemes: [.lexicalClass])
        lexTagger.string = text
        var tokens: [(range: NSRange, text: String, lex: NLTag?)] = []
        lexTagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .lexicalClass,
            options: [.omitWhitespace, .omitPunctuation]
        ) { tag, tokenRange in
            tokens.append((NSRange(tokenRange, in: text), String(text[tokenRange]), tag))
            return true
        }
        guard !tokens.isEmpty else { return [] }

        let ns = text as NSString
        let nameTagger = NLTagger(tagSchemes: [.nameType])
        let allowedLex: Set<NLTag?> = [.noun, .otherWord, nil]
        var results: [(range: NSRange, tag: NLTag?)] = []
        var usedIndices = IndexSet()

        func capitalizedFirst(_ word: String) -> String {
            guard let first = word.first else { return word }
            return String(first).uppercased() + word.dropFirst()
        }

        func isCandidate(_ tok: (range: NSRange, text: String, lex: NLTag?)) -> Bool {
            let lower = tok.text.lowercased()
            return tok.text == lower
                && lower.count >= 2
                && !probeStopwords.contains(lower)
                && tok.text.unicodeScalars.first.map { CharacterSet.lowercaseLetters.contains($0) } == true
        }

        /// The tag of `range` with `capitalized` in its place, read among the words around it. The
        /// probe is kept to those words: tagging the whole paragraph again for each candidate took
        /// a second on the main thread for a long one (GOTCHAS #223).
        func nameTag(of range: NSRange, as capitalized: String, tokens indices: ClosedRange<Int>) -> NLTag? {
            guard (capitalized as NSString).length == range.length else { return nil }
            let first = tokens[max(0, indices.lowerBound - probeContextWords)].range
            let last = tokens[min(tokens.count - 1, indices.upperBound + probeContextWords)].range
            let window = NSUnionRange(first, last)
            let local = NSRange(location: range.location - window.location, length: range.length)
            let probe = (ns.substring(with: window) as NSString).replacingCharacters(in: local, with: capitalized)
            guard let target = Range(local, in: probe) else { return nil }
            nameTagger.string = probe
            let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
            let (tag, _) = nameTagger.tag(at: target.lowerBound, unit: .word, scheme: .nameType)
            guard let tag, tag == .personalName || tag == .placeName || tag == .organizationName else { return nil }
            guard indices.count > 1 else { return tag }
            // A pair counts only when the tagger joins exactly those two words into one name
            var isJoined = false
            nameTagger.enumerateTags(in: target, unit: .word, scheme: .nameType, options: options) { _, joined in
                isJoined = joined == target
                return false
            }
            return isJoined ? tag : nil
        }

        // 1. Check adjacent two-word lowercase pairs (e.g. "new york", "san francisco")
        for i in 0..<(tokens.count - 1) where !usedIndices.contains(i) {
            let first = tokens[i]
            let second = tokens[i + 1]
            guard isCandidate(first), isCandidate(second),
                  allowedLex.contains(second.lex),
                  NSMaxRange(first.range) + 1 == second.range.location,
                  ns.character(at: NSMaxRange(first.range)) == 0x20 else {
                continue
            }
            let pairRange = NSUnionRange(first.range, second.range)
            let pair = capitalizedFirst(first.text) + " " + capitalizedFirst(second.text)
            if let tag = nameTag(of: pairRange, as: pair, tokens: i...(i + 1)) {
                results.append((pairRange, tag))
                usedIndices.insert(integersIn: i...(i + 1))
            }
        }

        // 2. Check individual lowercase noun/unknown tokens in isolation
        for (i, tok) in tokens.enumerated() where !usedIndices.contains(i) {
            guard isCandidate(tok), allowedLex.contains(tok.lex) else { continue }
            if let tag = nameTag(of: tok.range, as: capitalizedFirst(tok.text), tokens: i...i) {
                results.append((tok.range, tag))
            }
        }

        return results.sorted { $0.range.location < $1.range.location }
    }

    static func pauseEdits(
        paragraph: String,
        paragraphRange: NSRange,
        documentText: String,
        caret: Int,
        flavor: MarkdownFlavor,
        mode: WritingPartnerMode,
        voiceSettings: ParagraphVoiceSettings? = nil,
        memory: BandleaderSessionMemory? = nil,
        isActive: (PunctuationRule) -> Bool = { _ in true },
        nameTagger: NameTagger = defaultNameTagger
    ) -> [PartnerEdit] {
        guard mode != .off, flavor != .slack, isActive(.properCapitals) else { return [] }
        if let voiceSettings {
            guard !voiceSettings.isPunctuateDisabled,
                  !voiceSettings.disabledRules.contains(.properCapitals) else {
                return []
            }
        }
        guard !GrammarVoice.isVerseDialogueOrQuotation(
            paragraph: paragraph,
            in: documentText,
            paragraphRange: paragraphRange,
            genre: voiceSettings?.genre ?? .prose
        ) else {
            return []
        }

        let paraNS = paragraph as NSString
        let docNS = documentText as NSString
        let document = MarkdownDocument.parse(documentText, flavor: flavor)
        let tags = nameTagger(paragraph)
        var edits: [PartnerEdit] = []

        for (localRange, tag) in tags {
            guard let tag,
                  tag == .personalName || tag == .placeName || tag == .organizationName else {
                continue
            }
            guard localRange.location >= 0, NSMaxRange(localRange) <= paraNS.length, localRange.length > 0 else {
                continue
            }
            let original = paraNS.substring(with: localRange)
            guard original == original.lowercased(),
                  original.contains(where: \.isLetter) else {
                continue
            }

            let lower = original.lowercased()
            if commonHomographExclusions.contains(lower) { continue }

            let docRange = NSRange(location: paragraphRange.location + localRange.location, length: localRange.length)
            guard docRange.location >= 0, NSMaxRange(docRange) <= docNS.length else { continue }

            // Never edit or mark the word the caret is currently inside or touching.
            if caret >= docRange.location && caret <= NSMaxRange(docRange) {
                continue
            }

            guard GrammarVoice.isProseRange(docRange, in: docNS, document: document) else { continue }
            guard !isIdentifierOrDomainToken(wordRange: docRange, in: docNS) else { continue }

            if lower == "apple", isMaterialOrFoodContext(docRange, in: docNS, before: appleFoodBefore, after: appleFoodAfter) {
                continue
            }
            if lower == "china", isMaterialOrFoodContext(docRange, in: docNS, before: chinaMaterialBefore, after: chinaMaterialAfter) {
                continue
            }

            let replacement = titleCasedName(original)
            guard replacement != original else { continue }

            if let memory {
                if memory.isKnownWord(original) || memory.isWordReplacementDismissed(original: original, replacement: replacement) {
                    continue
                }
            }

            if isRepeatedLowercasePhrase(original, in: docNS, document: document) {
                continue
            }

            edits.append(PartnerEdit(
                range: docRange,
                original: original,
                replacement: replacement,
                rules: [.properCapitals],
                spellingWords: [],
                confidence: 0.65
            ))
        }

        return edits.sorted { $0.range.location < $1.range.location }
    }

    private static func isRepeatedLowercasePhrase(_ phrase: String, in ns: NSString, document: MarkdownDocument) -> Bool {
        if !phrase.contains(" ") {
            return isRepeatedLowercase(word: phrase, in: ns, document: document)
        }
        let target = phrase.lowercased()
        var count = 0
        var searchLocation = 0
        while searchLocation < ns.length {
            let found = ns.range(
                of: target,
                options: [],
                range: NSRange(location: searchLocation, length: ns.length - searchLocation)
            )
            guard found.location != NSNotFound else { break }
            searchLocation = NSMaxRange(found)
            let beforeOK = found.location == 0 || !PunctuateVoice.isWordCharacter(ns.character(at: found.location - 1))
            let afterOK = NSMaxRange(found) == ns.length || !PunctuateVoice.isWordCharacter(ns.character(at: NSMaxRange(found)))
            guard beforeOK && afterOK else { continue }
            guard !isIdentifierOrDomainToken(wordRange: found, in: ns) else { continue }
            guard GrammarVoice.isProseRange(found, in: ns, document: document) else { continue }
            count += 1
            if count > 1 { return true }
        }
        return false
    }

    private static func isMaterialOrFoodContext(
        _ range: NSRange,
        in ns: NSString,
        before: Set<String>,
        after: Set<String>
    ) -> Bool {
        if let prev = adjacentWord(before: range.location, in: ns), before.contains(prev.lowercased()) {
            return true
        }
        if let next = adjacentWord(after: NSMaxRange(range), in: ns), after.contains(next.lowercased()) {
            return true
        }
        return false
    }

    private static func adjacentWord(before location: Int, in ns: NSString) -> String? {
        var i = location
        while i > 0 {
            let c = ns.character(at: i - 1)
            if c == 0x0A || c == 0x0D { return nil }
            if PunctuateVoice.isWordCharacter(c) { break }
            i -= 1
        }
        guard i > 0 else { return nil }
        let end = i
        var start = end
        while start > 0 && PunctuateVoice.isWordCharacter(ns.character(at: start - 1)) {
            start -= 1
        }
        return ns.substring(with: NSRange(location: start, length: end - start))
    }

    private static func adjacentWord(after location: Int, in ns: NSString) -> String? {
        var i = location
        while i < ns.length {
            let c = ns.character(at: i)
            if c == 0x0A || c == 0x0D { return nil }
            if PunctuateVoice.isWordCharacter(c) { break }
            i += 1
        }
        guard i < ns.length else { return nil }
        let start = i
        var end = start
        while end < ns.length && PunctuateVoice.isWordCharacter(ns.character(at: end)) {
            end += 1
        }
        return ns.substring(with: NSRange(location: start, length: end - start))
    }

    private static func titleCasedName(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false).map { part in
            guard let first = part.first else { return String(part) }
            return String(first).uppercased() + part.dropFirst()
        }.joined(separator: " ")
    }
}

// MARK: - Apostrophes Pause Tier (Stray Plurals & Missing Possessives)

nonisolated enum ApostrophePause {
    private struct Token {
        var range: NSRange
        var text: String
        var lower: String { text.lowercased() }
    }

    private static let excludedContractionStems: Set<String> = [
        "it", "he", "she", "that", "what", "who", "where", "when", "why", "how",
        "there", "here", "let", "one", "someone", "everyone", "anyone", "noone",
        "nobody", "everybody", "somebody", "anybody", "nothing", "something",
        "everything", "anything", "we", "you", "they", "i",
    ]

    private static let singularOrPossessiveDeterminers: Set<String> = [
        "a", "an", "the", "my", "your", "his", "her", "its", "our", "their",
        "this", "that", "each", "every",
    ]

    private static let compoundNounPlurals: Set<String> = [
        "settings", "preferences", "options", "controls", "tools", "details", "notes",
        "docs", "specs", "logs", "metrics", "stats", "assets", "resources", "permissions",
        "entitlements", "requirements", "guidelines", "instructions", "suggestions",
        "changes", "updates", "releases", "versions", "features", "issues", "results",
        "contents", "comments", "events", "actions", "messages", "notifications",
        "warnings", "errors", "tests", "checks", "rules", "styles", "themes",
        "colors", "colours", "fonts", "icons", "images", "tables", "links", "lists",
        "headings", "blocks", "spans", "marks", "ranges", "offsets", "bookmarks",
        "defaults", "services", "accounts", "news", "series", "species", "means",
        "works", "clothes", "goods", "thanks", "savings", "earnings", "sports",
        "sales", "operations", "communications", "systems", "relations", "affairs",
        "headquarters", "premises", "remains", "arms", "customs", "damages", "funds",
        "grounds", "looks", "manners", "minutes", "quarters", "regards", "scales",
        "stairs", "surroundings", "tropics", "wages", "woods", "yours", "ours",
        "theirs", "hers", "his", "its",
    ]

    private static let commonAmbiguousNounVerbs: Set<String> = [
        "bark", "bite", "run", "walk", "work", "play", "talk", "look", "feel", "seem",
        "stay", "grow", "fall", "jump", "swim", "fly", "sing", "ring", "help", "move",
        "change", "start", "stop", "end", "open", "close", "pass", "fail", "land",
        "show", "chase", "eat", "drink", "sit", "stand", "lie", "die", "live", "wait",
        "watch", "read", "write", "speak", "listen", "drive", "ride", "dance", "laugh",
        "cry", "smile", "frown", "nod", "shake", "wave", "point", "reach", "pull",
        "push", "drop", "rise", "shine", "burn", "blow", "flow", "freeze", "melt",
        "break", "crack", "snap", "tear", "wear", "cost", "last", "matter", "belong",
        "depend", "agree", "appear", "happen", "occur", "exist", "remain", "continue",
        "begin", "finish", "sleep",
    ]

    private static let participleOrBeVerbs: Set<String> = [
        "is", "was", "has", "been", "got", "gone", "done",
    ]

    /// Words after `X's` that read as `X is …` (`mom's at the store`, `dinner's on the table`,
    /// `the CEO's in trouble`): the `'s` is a contraction, not a stray plural.
    private static let isContractionFollowers: Set<String> = [
        "at", "on", "in", "out", "off", "up", "down", "over", "under", "away", "home", "here",
        "there", "back", "inside", "outside", "upstairs", "downstairs", "by", "with", "about",
        "near", "into", "onto", "from", "behind", "beside", "around", "through", "past", "almost",
        "not", "never", "always", "still", "just", "already", "really", "so", "very", "too",
        "a", "an", "the", "no", "late", "early", "ready", "done", "gone",
    ]

    /// Words before a number that mark it as a decade (`the 1990's`, `in the early 90's`).
    private static let decadeLeadWords: Set<String> = ["the", "early", "late", "mid"]

    /// Counting words before a plural (`three CD's`, `many API's`).
    private static let pluralQuantifiers: Set<String> = [
        "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "dozen",
        "dozens", "hundreds", "thousands", "many", "several", "some", "few", "all", "more",
        "most", "these", "those", "multiple", "various", "both", "numerous", "lots", "no",
    ]

    /// Heads of plural-attributive compounds (`parts list`, `jobs report`, `games industry`,
    /// `users guide`): the plural there is not a missing possessive.
    private static let compoundHeads: Set<String> = [
        "list", "lists", "report", "reports", "industry", "guide", "guides", "market", "markets",
        "department", "manual", "page", "section", "team", "office", "club", "room", "center",
        "centre", "store", "shop", "union", "association", "council", "committee", "card", "menu",
        "panel", "bar", "tab", "file", "folder", "data", "database", "board", "desk", "counter",
        "group", "program", "programme", "policy", "budget", "figures", "numbers", "count",
        "tax", "rate", "season", "fair", "show", "festival", "network", "agency", "bureau",
        "service", "system", "sector", "economy", "editor", "manager", "director", "coach",
        "teacher", "class", "course", "league", "match", "hall", "court", "drive",
        "magazine", "column", "chart", "crisis", "collection", "catalog", "catalogue", "box",
    ]

    static func pauseEdits(
        paragraph: String,
        paragraphRange: NSRange,
        documentText: String,
        caret: Int,
        flavor: MarkdownFlavor,
        mode: WritingPartnerMode,
        voiceSettings: ParagraphVoiceSettings? = nil,
        memory: BandleaderSessionMemory? = nil,
        isActive: (PunctuationRule) -> Bool = { _ in true },
        tagger: TextMechanicsTagger = TextMechanics.naturalLanguageTagger
    ) -> [PartnerEdit] {
        guard mode != .off, isActive(.contraction) else { return [] }
        if let voiceSettings {
            guard !voiceSettings.isPunctuateDisabled,
                  !voiceSettings.disabledRules.contains(.contraction) else {
                return []
            }
        }
        if flavor != .slack,
           GrammarVoice.isVerseDialogueOrQuotation(
               paragraph: paragraph,
               in: documentText,
               paragraphRange: paragraphRange,
               genre: voiceSettings?.genre ?? .prose
           ) {
            return []
        }

        let paraNS = paragraph as NSString
        let docNS = documentText as NSString
        let document = MarkdownDocument.parse(documentText, flavor: flavor)
        let tokens = tokenize(paraNS)
        guard !tokens.isEmpty else { return [] }

        let tags = tagger(paragraph)
        let useCurlyQuotes = isActive(.curlyQuotes) && flavor != .slack
        let quoted = quotedRanges(in: paraNS)
        var edits: [PartnerEdit] = []

        for (index, token) in tokens.enumerated() {
            let docRange = NSRange(location: paragraphRange.location + token.range.location, length: token.range.length)
            guard docRange.location >= 0, NSMaxRange(docRange) <= docNS.length else { continue }
            if caret >= docRange.location && caret <= NSMaxRange(docRange) { continue }
            // Someone else's words, or a title: leave text inside quotation marks alone
            if quoted.contains(where: { NSLocationInRange(token.range.location, $0) }) { continue }
            guard GrammarVoice.isProseRange(docRange, in: docNS, document: document) else { continue }
            guard !ProperCapitals.isIdentifierOrDomainToken(wordRange: docRange, in: docNS) else { continue }
            if memory?.isKnownWord(token.text) == true { continue }

            let prevToken: Token? = (index > 0 && hasOnlyWhitespace(between: tokens[index - 1].range, and: token.range, in: paraNS))
                ? tokens[index - 1] : nil
            let nextToken: Token? = (index + 1 < tokens.count && hasOnlyWhitespace(between: token.range, and: tokens[index + 1].range, in: paraNS))
                ? tokens[index + 1] : nil

            let hyphenatedLead: Token? = (index > 0 && token.range.location > 0
                && NSMaxRange(tokens[index - 1].range) == token.range.location - 1
                && paraNS.character(at: token.range.location - 1) == 0x2D) ? tokens[index - 1] : nil

            if let strayEdit = checkStrayPluralApostrophe(
                token: token,
                docRange: docRange,
                prevToken: prevToken ?? hyphenatedLead,
                nextToken: nextToken,
                tags: tags,
                memory: memory
            ) {
                edits.append(strayEdit)
                continue
            }

            if let possessiveEdit = checkMissingPossessive(
                token: token,
                docRange: docRange,
                prevToken: prevToken,
                nextToken: nextToken,
                tags: tags,
                useCurlyQuotes: useCurlyQuotes,
                memory: memory
            ) {
                edits.append(possessiveEdit)
            }
        }

        return edits.sorted { $0.range.location < $1.range.location }
    }

    private static func checkStrayPluralApostrophe(
        token: Token,
        docRange: NSRange,
        prevToken: Token?,
        nextToken: Token?,
        tags: [(range: NSRange, tag: TextMechanicsWordClass)],
        memory: BandleaderSessionMemory?
    ) -> PartnerEdit? {
        let text = token.text
        let suffix: String
        if text.hasSuffix("'s") {
            suffix = "'s"
        } else if text.hasSuffix("’s") {
            suffix = "’s"
        } else {
            return nil
        }
        let stem = String(text.dropLast(suffix.count))
        guard stem.count >= 2 else { return nil }

        let nextTag = nextToken.flatMap { tagAt($0.range.location, in: tags) }

        let prevLower = prevToken?.lower
        let suggestionConfidence = 0.65

        // 1. Decades (`the 1990's`, `the early 90's` -> `1990s`, `90s`): only after a decade lead
        // word, so `30's and 40's to spare` and `I like 2020's best` stay. Not before a
        // noun/adjective (possessive: `1990's fashion`).
        if isDecadeStem(stem) {
            guard let prevLower, decadeLeadWords.contains(prevLower) else { return nil }
            if nextToken != nil {
                guard !tags.isEmpty else { return nil }
                if nextTag == .noun || nextTag == .adjective { return nil }
            }
            let replacement = stem + "s"
            if memory?.isWordReplacementDismissed(original: text, replacement: replacement) == true { return nil }
            return PartnerEdit(range: docRange, original: text, replacement: replacement,
                               rules: [.contraction], spellingWords: [], confidence: 0.85)
        }

        // 2. All-caps acronyms (`three CD's`, `API's are` -> `CDs`, `APIs`). Not after a determiner
        // (`the CEO's leaving`), not before a noun/adjective/`own`, an -ing word, a be-verb or a
        // preposition (`the NFL's in trouble`), and not for stems ending in S (`the US's`).
        if isAllCapsAcronymStem(stem), !excludedContractionStems.contains(stem.lowercased()) {
            guard !stem.hasSuffix("S") else { return nil }
            if let prevLower, singularOrPossessiveDeterminers.contains(prevLower) { return nil }
            let replacement = stem + "s"
            if memory?.isWordReplacementDismissed(original: text, replacement: replacement) == true { return nil }
            if let nextToken {
                guard !tags.isEmpty else { return nil }
                let next = nextToken.lower
                if nextTag == .noun || nextTag == .adjective || nextTag == .preposition || next == "own" ||
                   next.hasSuffix("ing") || participleOrBeVerbs.contains(next) ||
                   isContractionFollowers.contains(next) {
                    return nil
                }
            } else if !(prevLower.map { pluralQuantifiers.contains($0) || isNumber($0) } ?? false) {
                // Nothing after it: `I sold old CD's.` is likely a stray plural, but `It was
                // Apple's.` style standalone possessives exist too, so only offer it
                return PartnerEdit(range: docRange, original: text, replacement: replacement,
                                   rules: [.contraction], spellingWords: [], confidence: suggestionConfidence)
            }
            return PartnerEdit(range: docRange, original: text, replacement: replacement,
                               rules: [.contraction], spellingWords: [], confidence: 0.85)
        }

        // 3. Lowercase common nouns (`apple's for sale` -> `apples for sale`). `'s` after a
        // lowercase noun is as often `is` (`dinner's ready`) or a standalone possessive
        // (`dinner at grandma's`), so this is only ever offered, never applied.
        let stemLower = stem.lowercased()
        guard text == token.lower,
              isAllLetters(stem),
              !excludedContractionStems.contains(stemLower),
              !hasIrregularPluralStem(stemLower) else {
            return nil
        }
        if let prevToken, singularOrPossessiveDeterminers.contains(prevToken.lower) {
            // `the apple's on the table` could be `the apple is on the table`.
            return nil
        }
        // Nothing after it: a standalone possessive (`The car is dad's.`)
        guard let nextToken, !tags.isEmpty else { return nil }
        let next = nextToken.lower
        if next == "own" || participleOrBeVerbs.contains(next) || isContractionFollowers.contains(next) ||
           next.hasSuffix("ing") || next.hasSuffix("ed") {
            return nil
        }
        guard let nextTag, nextTag == .verb || nextTag == .preposition || nextTag == .conjunction else {
            return nil
        }
        let replacement = stem + "s"
        if memory?.isWordReplacementDismissed(original: text, replacement: replacement) == true { return nil }
        return PartnerEdit(range: docRange, original: text, replacement: replacement,
                           rules: [.contraction], spellingWords: [], confidence: suggestionConfidence)
    }

    private static func checkMissingPossessive(
        token: Token,
        docRange: NSRange,
        prevToken: Token?,
        nextToken: Token?,
        tags: [(range: NSRange, tag: TextMechanicsWordClass)],
        useCurlyQuotes: Bool,
        memory: BandleaderSessionMemory?
    ) -> PartnerEdit? {
        guard !tags.isEmpty,
              let prevToken, singularOrPossessiveDeterminers.contains(prevToken.lower),
              let nextToken,
              token.text == token.lower,
              token.text.count >= 3,
              token.text.hasSuffix("s"),
              isAllLetters(token.text),
              !hasNaturalSEnding(token.lower),
              !compoundNounPlurals.contains(token.lower),
              nextToken.text == nextToken.lower,
              isAllLetters(nextToken.text),
              !commonAmbiguousNounVerbs.contains(nextToken.lower),
              !compoundHeads.contains(nextToken.lower) else {
            return nil
        }

        guard tagAt(token.range.location, in: tags) == .noun,
              tagAt(nextToken.range.location, in: tags) == .noun else {
            return nil
        }

        let stem = String(token.text.dropLast())
        guard stem.count >= 2 else { return nil }
        let mark = useCurlyQuotes ? "’" : "'"
        // A plural owned thing after a determiner that allows plurals (`my kids toys`) reads as
        // a plural owner: `kids'`. After `a`/`an`/`this`/`each`/`every` the owner is singular.
        let singularOnly: Set<String> = ["a", "an", "this", "each", "every"]
        let next = nextToken.lower
        let ownedIsPlural = next.hasSuffix("s") && !hasNaturalSEnding(next)
        let replacement = (ownedIsPlural && !singularOnly.contains(prevToken.lower))
            ? token.text + mark
            : stem + mark + "s"
        if memory?.isWordReplacementDismissed(original: token.text, replacement: replacement) == true { return nil }
        let rules: [PunctuationRule] = useCurlyQuotes ? [.contraction, .curlyQuotes] : [.contraction]
        return PartnerEdit(range: docRange, original: token.text, replacement: replacement,
                           rules: rules, spellingWords: [], confidence: 0.65)
    }

    private static func isNumber(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
    }

    /// Ranges between paired quotation marks (`“…”`, `"…"`) in the paragraph.
    private static func quotedRanges(in ns: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var curlyOpen: Int?
        var straightOpen: Int?
        for i in 0..<ns.length {
            switch ns.character(at: i) {
            case 0x201C:
                curlyOpen = i
            case 0x201D:
                if let open = curlyOpen {
                    ranges.append(NSRange(location: open, length: i - open + 1))
                    curlyOpen = nil
                }
            case 0x22:
                if let open = straightOpen {
                    ranges.append(NSRange(location: open, length: i - open + 1))
                    straightOpen = nil
                } else {
                    straightOpen = i
                }
            default:
                break
            }
        }
        return ranges
    }

    private static func tokenize(_ ns: NSString) -> [Token] {
        var tokens: [Token] = []
        var i = 0
        let length = ns.length
        while i < length {
            let c = ns.character(at: i)
            if !isApostropheTokenChar(c) {
                i += 1
                continue
            }
            let start = i
            while i < length && isApostropheTokenChar(ns.character(at: i)) {
                i += 1
            }
            let range = NSRange(location: start, length: i - start)
            tokens.append(Token(range: range, text: ns.substring(with: range)))
        }
        return tokens
    }

    private static func isApostropheTokenChar(_ c: unichar) -> Bool {
        if c >= 0x30 && c <= 0x39 { return true }
        return PunctuateVoice.isWordCharacter(c)
    }

    private static func hasOnlyWhitespace(between first: NSRange, and second: NSRange, in ns: NSString) -> Bool {
        let start = NSMaxRange(first)
        let end = second.location
        guard start < end else { return false }
        for idx in start..<end {
            let c = ns.character(at: idx)
            if c != 0x20 && c != 0x09 { return false }
        }
        return true
    }

    private static func tagAt(_ offset: Int, in tags: [(range: NSRange, tag: TextMechanicsWordClass)]) -> TextMechanicsWordClass? {
        tags.first { $0.range.location <= offset && offset < NSMaxRange($0.range) }?.tag
    }

    private static func isDecadeStem(_ stem: String) -> Bool {
        let scalars = Array(stem.unicodeScalars)
        guard scalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else { return false }
        if scalars.count == 4 {
            return (scalars[0] == "1" || scalars[0] == "2") && scalars[3] == "0"
        }
        if scalars.count == 2 {
            return scalars[0] >= "2" && scalars[1] == "0"
        }
        return false
    }

    private static func isAllCapsAcronymStem(_ stem: String) -> Bool {
        guard stem.count >= 2 else { return false }
        return stem.unicodeScalars.allSatisfy { CharacterSet.uppercaseLetters.contains($0) }
    }

    private static func isAllLetters(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
    }

    private static func hasIrregularPluralStem(_ stemLower: String) -> Bool {
        if stemLower.hasSuffix("s") || stemLower.hasSuffix("x") || stemLower.hasSuffix("z") ||
           stemLower.hasSuffix("ch") || stemLower.hasSuffix("sh") || stemLower.hasSuffix("f") ||
           stemLower.hasSuffix("fe") {
            return true
        }
        if stemLower.hasSuffix("y"), stemLower.count >= 2 {
            let beforeY = stemLower[stemLower.index(stemLower.endIndex, offsetBy: -2)]
            if !"aeiou".contains(beforeY) { return true }
        }
        return false
    }

    private static func hasNaturalSEnding(_ lower: String) -> Bool {
        lower.hasSuffix("ss") || lower.hasSuffix("us") || lower.hasSuffix("is") ||
        lower.hasSuffix("ous") || lower.hasSuffix("as") || lower.hasSuffix("os") ||
        lower.hasSuffix("ics") || lower.hasSuffix("ies")
    }
}

