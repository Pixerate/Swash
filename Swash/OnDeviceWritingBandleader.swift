//
//  OnDeviceWritingBandleader.swift
//  Swash
//
//  The writing partner's on-device bandleader provider (macOS 26+, #102):
//  runs Apple's Foundation Models on-device with no account and no network.
//  Uses guided generation (`@Generable` types matching the schema) to guarantee
//  well-formed replies.
//

import Foundation
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if canImport(FoundationModels)
import FoundationModels

// MARK: - Guided Generation Types (@Generable)

@available(macOS 26.0, *)
@Generable
nonisolated enum OnDeviceGenre: String, Codable, Sendable, CaseIterable {
    case prose
    case notes
    case chat
    case poem
    case list
    case technical
    case heading

    var toJazzTextGenre: JazzTextGenre {
        JazzTextGenre(rawValue: rawValue) ?? .prose
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated enum OnDeviceSuggestionKind: String, Codable, Sendable, CaseIterable {
    // Simple structure hints only (#102's limit); math, titles, alerts and quotes are the
    // subscription's, through jazz on the server
    case list
    case heading

    var toJazzTextSuggestionKind: JazzTextSuggestionKind {
        JazzTextSuggestionKind(rawValue: rawValue) ?? .list
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated enum OnDeviceVoiceId: String, Codable, Sendable, CaseIterable {
    case punctuate
    case chat

    var toJazzTextVoiceId: JazzTextVoiceId {
        JazzTextVoiceId(rawValue: rawValue) ?? .punctuate
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated struct OnDeviceRange: Codable, Sendable, Equatable {
    var start: Int
    var end: Int

    var toJazzTextRange: JazzTextRange {
        JazzTextRange(start: start, end: end)
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated struct OnDeviceSuggestion: Codable, Sendable, Equatable {
    var kind: OnDeviceSuggestionKind
    var range: OnDeviceRange
    var replacement: String
    var why: String

    var toJazzTextSuggestion: JazzTextSuggestion {
        JazzTextSuggestion(
            kind: kind.toJazzTextSuggestionKind,
            range: range.toJazzTextRange,
            replacement: replacement,
            why: why
        )
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated struct OnDeviceVoice: Codable, Sendable, Equatable {
    var voice: OnDeviceVoiceId
    var strength: Double
    var disabledRules: [String]?

    var toJazzTextVoice: JazzTextVoice {
        JazzTextVoice(
            voice: voice.toJazzTextVoiceId,
            strength: strength,
            disabledRules: disabledRules
        )
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated enum OnDeviceGrammarRule: String, Codable, Sendable, CaseIterable {
    case agreementAndTense = "agreement-and-tense"
    case missingWords = "missing-words"

    var toJazzTextGrammarRule: JazzTextGrammarRule {
        JazzTextGrammarRule(rawValue: rawValue) ?? .agreementAndTense
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated struct OnDeviceGrammarCorrection: Codable, Sendable, Equatable {
    var rule: OnDeviceGrammarRule
    var range: OnDeviceRange
    var replacement: String
    var confidence: Double
    var why: String?

    var toJazzTextGrammarCorrection: JazzTextGrammarCorrection {
        JazzTextGrammarCorrection(
            rule: rule.toJazzTextGrammarRule,
            range: range.toJazzTextRange,
            replacement: replacement,
            confidence: confidence,
            why: why
        )
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated enum OnDeviceSpellingKind: String, Codable, Sendable, CaseIterable {
    /// A misspelling the sentence decides between.
    case spelling
    /// A real word used wrongly: form/from, there/their, loose/lose, then/than.
    case wrongWord

    var toJazzTextSuggestionKind: JazzTextSuggestionKind {
        self == .spelling ? .spelling : .wrongWord
    }
}

/// Context-aware spelling (#98): the word as written (the model's offsets aren't trusted), its
/// correction and the model's confidence.
@available(macOS 26.0, *)
@Generable
nonisolated struct OnDeviceSpellingCorrection: Codable, Sendable, Equatable {
    var kind: OnDeviceSpellingKind
    var original: String
    var replacement: String
    /// Other words it could be, when more than one fits the sentence (#128).
    var alternatives: [String]
    var confidence: Double

    var candidate: ContextSpellingCandidate {
        ContextSpellingCandidate(kind: kind.toJazzTextSuggestionKind, original: original, replacement: replacement,
                                 confidence: confidence, alternatives: alternatives)
    }
}

/// Run-on sentence and comma-splice fixes (#261): the short span around the join as written,
/// its punctuation fix, and the model's confidence.
@available(macOS 26.0, *)
@Generable
nonisolated struct OnDevicePunctuationCorrection: Codable, Sendable, Equatable {
    var original: String
    var replacement: String
    var confidence: Double
    var why: String?

    var candidate: RunOnPunctuationCandidate {
        RunOnPunctuationCandidate(
            original: original,
            replacement: replacement,
            confidence: confidence,
            why: why
        )
    }
}

@available(macOS 26.0, *)
@Generable
nonisolated struct OnDeviceLeadResponse: Codable, Sendable, Equatable {
    var genre: OnDeviceGenre
    var palette: [OnDeviceVoice]
    var suggestions: [OnDeviceSuggestion]
    var grammar: [OnDeviceGrammarCorrection]
    var spelling: [OnDeviceSpellingCorrection]
    var punctuation: [OnDevicePunctuationCorrection]
    var why: String

    init(
        genre: OnDeviceGenre,
        palette: [OnDeviceVoice],
        suggestions: [OnDeviceSuggestion] = [],
        grammar: [OnDeviceGrammarCorrection] = [],
        spelling: [OnDeviceSpellingCorrection] = [],
        punctuation: [OnDevicePunctuationCorrection] = [],
        why: String
    ) {
        self.genre = genre
        self.palette = palette
        self.suggestions = suggestions
        self.grammar = grammar
        self.spelling = spelling
        self.punctuation = punctuation
        self.why = why
    }

    /// The reply for `paragraph`, with its spelling and punctuation corrections found in it and judged (#98, #261).
    func toJazzTextLeadResponse(paragraph: String) -> JazzTextLeadResponse {
        var response = toJazzTextLeadResponse
        response.suggestions += ContextSpelling.suggestions(from: spelling.map(\.candidate), paragraph: paragraph)
        response.suggestions += RunOnPunctuation.suggestions(from: punctuation.map(\.candidate), paragraph: paragraph)
        return response
    }

    var toJazzTextLeadResponse: JazzTextLeadResponse {
        JazzTextLeadResponse(
            genre: genre.toJazzTextGenre,
            palette: palette.map(\.toJazzTextVoice),
            suggestions: suggestions.map(\.toJazzTextSuggestion),
            grammar: grammar.map(\.toJazzTextGrammarCorrection),
            why: why,
            fuelBalance: nil
        )
    }
}

// MARK: - Availability Helper

/// Checks availability of on-device Foundation Models for Apple Intelligence.
@MainActor
final class OnDeviceBandleaderAvailability: Sendable {
    enum Status: Equatable, Sendable {
        case available
        case notAvailable(String)
        case unsupportedOS
    }

    static var currentStatus: Status {
        if #available(macOS 26.0, iOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return .notAvailable("Apple Intelligence is not supported on this Mac.")
                case .appleIntelligenceNotEnabled:
                    return .notAvailable("Apple Intelligence is turned off in System Settings.")
                case .modelNotReady:
                    return .notAvailable("Apple Intelligence model is downloading or preparing.")
                @unknown default:
                    return .notAvailable("Apple Intelligence is currently unavailable.")
                }
            }
        } else {
            return .unsupportedOS
        }
    }

    static var isAvailable: Bool {
        currentStatus == .available
    }

    /// Turned on, but the model is still downloading or preparing.
    static var isPreparing: Bool {
        if #available(macOS 26.0, iOS 26.0, *) {
            return SystemLanguageModel.default.availability == .unavailable(.modelNotReady)
        }
        return false
    }

    static var statusMessage: String? {
        switch currentStatus {
        case .available:
            return "Ready (on-device Apple Intelligence)"
        case .notAvailable(let reason):
            return reason
        case .unsupportedOS:
            return "Requires macOS 26 or later with Apple Intelligence."
        }
    }
}

// MARK: - OnDeviceWritingBandleader

nonisolated final class OnDeviceWritingBandleader: WritingBandleader, @unchecked Sendable {
    var provider: WritingPartnerProvider { .onDevice }

    typealias Generator = @MainActor @Sendable (JazzTextLeadRequest) async throws -> JazzTextLeadResponse?
    typealias PrewarmHandler = @Sendable () -> Void

    static let prewarmCooldownSeconds: TimeInterval = 10

    private let customGenerator: Generator?
    private let customPrewarm: PrewarmHandler?
    private let timeoutNanoseconds: UInt64
    private let sessionLock = NSLock()
    private var sessionBox: Any? = nil
    private var sessionDialect: String? = nil
    private var lastPrewarmDate: Date? = nil
    private var _prewarmCount = 0

    /// System instructions for bandleader guidance.
    static let instructions = """
    You are Swash's writing partner on this Mac. Read only the paragraph you are given, with its \
    immediate context, and do five things. First, say what kind of text it is (prose, notes, chat, \
    poem, list, technical or heading), and hold back punctuation and grammar rules where they'd be \
    wrong, such as in a poem, dialogue or a quotation, though a short quoted phrase or a heading \
    still gets word-level fixes for spelling and wrong words. Second, return word-level grammar corrections \
    with a confidence (0.0 to 1.0) for subject and verb agreement, tense that slips mid-sentence, \
    missing small words, and wrong word forms ("should of", "more better") — correct only a few words \
    and never rewrite for style, tone or length. Third, only if you are sure, suggest one simple \
    structure change: these lines are a list, this broken or split list is one Markdown list (such as \
    "(1)" or "1 -" markers, an unmarked item between list items, or stray blank lines splitting one \
    list apart, while leaving deliberate loose lists and separate prose paragraphs alone), or this \
    line is a heading. Return no suggestions when in doubt. Fourth, find spelling the system spell checker misses: a misspelt word whose fix \
    depends on the sentence, and a real word used wrongly (form for from, their or they're for \
    there, its for it's ("its been", "how its found"), loose for lose, then for than). For each, give the word exactly as written in the \
    paragraph, the word it should be, any other word it could as well be, whether it is a \
    misspelling or a wrong word, and your confidence (0.0 to 1.0). Fifth, fix run-on sentences \
    (two clauses joined with no punctuation) and comma splices (two clauses joined only by a comma): \
    return the short span around the join as written, its fix (a full stop and capital between \
    fused sentences, or a full stop, semicolon or coordinating conjunction for a comma splice), and \
    your confidence (0.0 to 1.0). Change punctuation and the capital that follows only, never the \
    words. Never change names, product names, code, capitals or a word the \
    writer uses more than once. Give a short reason. Do nothing else.
    """

    init(
        customGenerator: Generator? = nil,
        customPrewarm: PrewarmHandler? = nil,
        timeoutSeconds: TimeInterval = 3.0
    ) {
        self.customGenerator = customGenerator
        self.customPrewarm = customPrewarm
        self.timeoutNanoseconds = UInt64(max(0.1, timeoutSeconds) * 1_000_000_000)
    }

    /// Number of times `prewarm()` has warmed a session (for tests).
    var prewarmCount: Int {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return _prewarmCount
    }

    /// Whether a cached session instance is currently stored.
    var hasActiveSession: Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return sessionBox != nil
    }

    /// Resets the on-device session, clearing session memory and cached context.
    func resetSession() {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        sessionBox = nil
        sessionDialect = nil
        sessionTurns = 0
        lastPrewarmDate = nil
    }

    /// Pre-allocates and warms the per-document `LanguageModelSession` so the first editing pause
    /// avoids cold-start latency. Deduplicates rapid repeat calls within `prewarmCooldownSeconds`.
    func prewarm() {
        let now = Date()
        if let customPrewarm {
            sessionLock.lock()
            if let last = lastPrewarmDate, now.timeIntervalSince(last) < Self.prewarmCooldownSeconds {
                sessionLock.unlock()
                return
            }
            lastPrewarmDate = now
            _prewarmCount += 1
            sessionLock.unlock()
            customPrewarm()
            return
        }

        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        guard case .available = SystemLanguageModel.default.availability else { return }

        sessionLock.lock()
        let session: LanguageModelSession
        if let existing = sessionBox as? LanguageModelSession {
            if existing.isResponding {
                sessionLock.unlock()
                return
            }
            if sessionTurns >= Self.maxTurnsPerSession {
                let fresh = Self.makeSession()
                sessionBox = fresh
                sessionTurns = 0
                lastPrewarmDate = nil
                session = fresh
            } else {
                if let last = lastPrewarmDate, now.timeIntervalSince(last) < Self.prewarmCooldownSeconds {
                    sessionLock.unlock()
                    return
                }
                session = existing
            }
        } else {
            let fresh = Self.makeSession()
            sessionBox = fresh
            sessionTurns = 0
            session = fresh
        }
        lastPrewarmDate = now
        _prewarmCount += 1
        sessionLock.unlock()

        session.prewarm()
    }

    /// How many exchanges a shared session keeps before it starts again. The on-device model's
    /// context window is small (about 4,096 tokens) and every pause adds a paragraph with its
    /// context, so a long-lived session would otherwise grow until it overflows (SWA-30).
    static let maxTurnsPerSession = 6

    private var sessionTurns = 0

    /// The shared session for this document, or a new one. Returns `isShared == false` for a
    /// one-off session when the shared one is still answering an earlier pause (a timed-out or
    /// cancelled request that hasn't unwound yet): `LanguageModelSession` refuses overlapping
    /// requests, so the new pause must not wait on, or collide with, the old one.
    @available(macOS 26.0, iOS 26.0, *)
    private func currentOrNewSession(for dialect: String?) -> (session: LanguageModelSession, isShared: Bool) {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if sessionDialect == dialect, let existing = sessionBox as? LanguageModelSession {
            if existing.isResponding {
                return (Self.makeSession(), false)
            }
            if sessionTurns < Self.maxTurnsPerSession {
                sessionTurns += 1
                return (existing, true)
            }
        }
        let newSession = Self.makeSession()
        sessionBox = newSession
        sessionDialect = dialect
        sessionTurns = 1
        return (newSession, true)
    }

    @available(macOS 26.0, iOS 26.0, *)
    private static func makeSession() -> LanguageModelSession {
        LanguageModelSession(model: .default, instructions: instructions)
    }

    /// Drops the shared session if it's still `session` (not one a later pause already replaced).
    @available(macOS 26.0, iOS 26.0, *)
    private func discardSession(_ session: LanguageModelSession) {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if let existing = sessionBox as? LanguageModelSession, existing === session {
            sessionBox = nil
            sessionDialect = nil
            sessionTurns = 0
            lastPrewarmDate = nil
        }
    }

    func lead(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse? {
        // If a test or mock generator is provided, use it directly.
        if let customGenerator {
            return try await customGenerator(request)
        }

        if #available(macOS 26.0, iOS 26.0, *) {
            return try await leadOnDevice(request: request)
        } else {
            return nil
        }
    }

    @available(macOS 26.0, iOS 26.0, *)
    private func leadOnDevice(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse? {
        // Confirm model availability first
        guard case .available = SystemLanguageModel.default.availability else {
            return nil
        }

        // Run with timeout so slow responses skip this pause
        return try await withThrowingTaskGroup(of: JazzTextLeadResponse?.self) { group in
            group.addTask {
                try await self.performGeneration(request: request)
            }

            group.addTask {
                try await Task.sleep(nanoseconds: self.timeoutNanoseconds)
                return nil
            }

            // Return the first task to finish (either completion or timeout)
            let result = try await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    @available(macOS 26.0, iOS 26.0, *)
    private func performGeneration(request: JazzTextLeadRequest, isRetry: Bool = false) async throws -> JazzTextLeadResponse? {
        let dialect = request.language.flatMap { EnglishDialect(rawValue: $0)?.bcp47Tag }
        let (session, isShared) = currentOrNewSession(for: dialect)
        do {
            let prompt = Self.buildPrompt(for: request)
            let response = try await session.respond(
                to: prompt,
                generating: OnDeviceLeadResponse.self
            )

            return response.content.toJazzTextLeadResponse(paragraph: request.paragraph)
        } catch let error as LanguageModelSession.GenerationError {
            // A failed exchange can leave a refused or partial turn in the transcript, which would
            // colour every later pause: start the next one on a fresh session.
            if isShared { discardSession(session) }
            // Context window exceeded: the shared transcript filled up, so try this pause once more
            // on a fresh session rather than dropping it (SWA-30). Other errors (guardrail
            // refusals, rate limits, missing assets) quietly skip the pause.
            if case .exceededContextWindowSize = error, isShared, !isRetry, !Task.isCancelled {
                return try await performGeneration(request: request, isRetry: true)
            }
            return nil
        } catch {
            // Timed out, cancelled or another system error: skip this pause quietly.
            if isShared { discardSession(session) }
            return nil
        }
    }

    static func buildPrompt(for request: JazzTextLeadRequest) -> String {
        var parts: [String] = []

        if let before = request.before, !before.isEmpty {
            parts.append("Context before:\n\(before)")
        }

        parts.append("Current paragraph:\n\(request.paragraph)")

        let paragraph = request.paragraph as NSString
        if let focus = request.focus, focus.start >= 0, focus.end > focus.start, focus.end <= paragraph.length {
            let sentence = paragraph.substring(with: NSRange(location: focus.start, length: focus.end - focus.start))
            parts.append("The writer just edited this sentence in the middle; check all of it:\n\(sentence)")
        }

        if let after = request.after, !after.isEmpty {
            parts.append("Context after:\n\(after)")
        }

        parts.append("Markdown flavor: \(request.flavor.rawValue)")

        if let lang = request.language, let dialect = EnglishDialect(rawValue: lang), dialect != .automatic {
            parts.append("English spelling: \(dialect.title) (\(dialect.rawValue)). Keep valid spellings for this English variant and do not convert them to another variant.")
        }

        return parts.joined(separator: "\n\n")
    }
}

#else

// Fallback when FoundationModels cannot be imported (e.g. older SDKs)

nonisolated final class OnDeviceBandleaderAvailability: Sendable {
    enum Status: Equatable, Sendable {
        case available
        case notAvailable(String)
        case unsupportedOS
    }

    static var currentStatus: Status {
        .unsupportedOS
    }

    static var isAvailable: Bool {
        false
    }

    static var isPreparing: Bool {
        false
    }

    static var statusMessage: String? {
        "Requires macOS 26 or later with Apple Intelligence."
    }
}

nonisolated final class OnDeviceWritingBandleader: WritingBandleader, @unchecked Sendable {
    var provider: WritingPartnerProvider { .onDevice }

    typealias Generator = @MainActor @Sendable (JazzTextLeadRequest) async throws -> JazzTextLeadResponse?
    typealias PrewarmHandler = @Sendable () -> Void

    init(customGenerator: Generator? = nil, customPrewarm: PrewarmHandler? = nil, timeoutSeconds: TimeInterval = 3.0) {}

    var prewarmCount: Int { 0 }
    var hasActiveSession: Bool { false }
    func resetSession() {}
    func prewarm() {}

    func lead(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse? {
        return nil
    }
}

#endif

extension WritingBandleaderFactory {
    static func installOnDeviceBandleader() {
        makeOnDeviceBandleader = { OnDeviceWritingBandleader() }
        isOnDeviceAvailable = {
            MainActor.assumeIsolated {
                // Read live, and through the monitor so SwiftUI redraws when it changes
                _ = AppleIntelligenceMonitor.shared.isAvailable
                return OnDeviceBandleaderAvailability.isAvailable
            }
        }
        isCopyeditAvailable = { isPixerateAvailable() || isOnDeviceAvailable() }
        AppleIntelligenceMonitor.shared.start()
    }
}

/// Notices Apple Intelligence being turned on or off in System Settings while the app runs. The
/// system's own observation doesn't fire reliably for that, so it also checks when the app comes
/// back to the front, and every few seconds while the model is still downloading or preparing.
@MainActor
@Observable
final class AppleIntelligenceMonitor {
    static let shared = AppleIntelligenceMonitor()

    private(set) var isAvailable = OnDeviceBandleaderAvailability.isAvailable
    @ObservationIgnored private var started = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    func start() {
        guard !started else { return }
        started = true
        #if os(macOS)
        let activation = NSApplication.didBecomeActiveNotification
        #else
        let activation = UIApplication.didBecomeActiveNotification
        #endif
        NotificationCenter.default.addObserver(forName: activation, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppleIntelligenceMonitor.shared.refresh() }
        }
        observeSystemModel()
        updatePolling()
    }

    /// Checks again, and tells the editors if the answer changed.
    func refresh() {
        let now = OnDeviceBandleaderAvailability.isAvailable
        updatePolling()
        guard now != isAvailable else { return }
        isAvailable = now
        NotificationCenter.default.post(name: WritingBandleaderFactory.availabilityDidChange, object: nil)
    }

    private func observeSystemModel() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            withObservationTracking {
                _ = SystemLanguageModel.default.availability
            } onChange: {
                Task { @MainActor in
                    AppleIntelligenceMonitor.shared.refresh()
                    AppleIntelligenceMonitor.shared.observeSystemModel()
                }
            }
        }
        #endif
    }

    /// Polls only while the model is downloading or preparing; turning Apple Intelligence on or
    /// off happens in Settings, and coming back to the app checks again.
    private func updatePolling() {
        if !OnDeviceBandleaderAvailability.isPreparing {
            pollTask?.cancel()
            pollTask = nil
        } else if pollTask == nil {
            pollTask = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    AppleIntelligenceMonitor.shared.refresh()
                }
            }
        }
    }
}
