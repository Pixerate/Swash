// Regional English spelling dialect resolution, spell checker integration, and prompt/request handling (#SWA-182).

import AppKit
import Foundation
import NaturalLanguage

func runDialectTests() async {
    // 1. Automatic resolution across preferredLanguages and regionIdentifier
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en-GB"], regionIdentifier: "US") == .british,
          "Automatic resolves en-GB from preferredLanguages before regionIdentifier")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en-US"], regionIdentifier: "GB") == .american,
          "Automatic resolves en-US from preferredLanguages")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en-CA"], regionIdentifier: nil) == .canadian,
          "Automatic resolves en-CA from preferredLanguages")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en-AU"], regionIdentifier: nil) == .australian,
          "Automatic resolves en-AU from preferredLanguages")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en_GB"], regionIdentifier: nil) == .british,
          "Automatic handles underscore regional tags")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en"], regionIdentifier: "GB") == .british,
          "Automatic falls back to regionIdentifier GB")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en"], regionIdentifier: "AU") == .australian,
          "Automatic falls back to regionIdentifier AU")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en"], regionIdentifier: "CA") == .canadian,
          "Automatic falls back to regionIdentifier CA")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["en"], regionIdentifier: "US") == .american,
          "Automatic falls back to regionIdentifier US")
    check(EnglishDialect.automatic.resolvedDialect(preferredLanguages: ["fr-FR"], regionIdentifier: "FR") == nil,
          "Automatic returns nil for non-English language and region")

    // Explicit cases override system locale
    check(EnglishDialect.british.resolvedDialect(preferredLanguages: ["en-US"], regionIdentifier: "US") == .british,
          "Explicit British ignores US locale")

    // 2. Picker titles
    check(EnglishDialect.automatic.pickerTitle(preferredLanguages: ["en-GB"], regionIdentifier: nil) == "Automatic (British)",
          "Automatic picker title includes resolved short name")
    check(EnglishDialect.automatic.pickerTitle(preferredLanguages: ["fr-FR"], regionIdentifier: "FR") == "Automatic",
          "Unresolved Automatic picker title is plain Automatic")
    check(EnglishDialect.british.pickerTitle() == "British", "British picker title")
    check(EnglishDialect.american.pickerTitle() == "American", "American picker title")
    check(EnglishDialect.canadian.pickerTitle() == "Canadian", "Canadian picker title")
    check(EnglishDialect.australian.pickerTitle() == "Australian", "Australian picker title")

    // 3. Checker language resolution
    let available = ["en_US", "en_GB", "en_CA", "en_AU", "fr_FR"]
    check(EnglishDialect.british.resolvedCheckerLanguage(documentLanguage: .english, availableLanguages: available, fallback: "en_US") == "en_GB",
          "British dialect selects en_GB checker")
    check(EnglishDialect.british.resolvedCheckerLanguage(documentLanguage: .french, availableLanguages: available, preferredLanguages: ["fr-FR"], fallback: "en_US") == "fr_FR",
          "French document ignores English dialect")
    check(EnglishDialect.canadian.resolvedCheckerLanguage(documentLanguage: .english, availableLanguages: ["en_US"], fallback: "en_US") == "en_US",
          "Missing regional dictionary falls back to available English dictionary")

    // 4. UserDefaults persistence
    let suiteName = "com.pixerate.Swash.DialectTests.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suiteName) {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        check(WritingPartnerDefaults.englishDialect(defaults) == .automatic, "Default dialect is Automatic")
        defaults.set(EnglishDialect.australian.rawValue, forKey: WritingPartnerDefaults.englishDialect)
        check(WritingPartnerDefaults.englishDialect(defaults) == .australian, "Stored dialect round-trips")
    }

    // 5. NSSpellChecker integration (when en_GB and en_US dictionaries are installed)
    let checker = NSSpellChecker.shared
    if checker.availableLanguages.contains("en_GB") && checker.availableLanguages.contains("en_US") {
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        defer { checker.closeSpellDocument(withTag: tag) }
        let gbMiss = checker.checkSpelling(of: "The colour is bright.", startingAt: 0, language: "en_GB", wrap: false, inSpellDocumentWithTag: tag, wordCount: nil)
        let usMiss = checker.checkSpelling(of: "The colour is bright.", startingAt: 0, language: "en_US", wrap: false, inSpellDocumentWithTag: tag, wordCount: nil)
        check(gbMiss.location == NSNotFound, "NSSpellChecker accepts 'colour' under en_GB")
        check(usMiss.location != NSNotFound, "NSSpellChecker flags 'colour' under en_US")
    }

    // 6. OnDeviceWritingBandleader prompt directive
    #if canImport(FoundationModels)
    let gbPrompt = OnDeviceWritingBandleader.buildPrompt(for: JazzTextLeadRequest(paragraph: "The colour.", language: "en-GB"))
    check(gbPrompt.contains("English spelling: British (en-GB)"), "On-device prompt includes British English directive")
    let nilPrompt = OnDeviceWritingBandleader.buildPrompt(for: JazzTextLeadRequest(paragraph: "The color.", language: nil))
    check(!nilPrompt.contains("English spelling:"), "On-device prompt omits directive when language is nil")
    let frPrompt = OnDeviceWritingBandleader.buildPrompt(for: JazzTextLeadRequest(paragraph: "Bonjour.", language: "fr"))
    check(!frPrompt.contains("English spelling:"), "On-device prompt omits directive for non-English")
    #endif

    // 7. PixerateWritingBandleader keeps English dialect local-only
    let box = CapturedBodyBox()
    let pixerate = PixerateWritingBandleader(
        postHandler: { _, body in
            box.append(body)
            return Data("{\"genre\":\"prose\",\"palette\":[],\"why\":\"ok\"}".utf8)
        },
        teamIdProvider: { nil }
    )
    _ = try? await pixerate.lead(request: JazzTextLeadRequest(paragraph: "The colour.", language: "en-GB"))
    _ = try? await pixerate.lead(request: JazzTextLeadRequest(paragraph: "Bonjour.", language: "fr"))
    let bodies = box.snapshot()
    if bodies.count == 2,
       let first = try? JSONDecoder().decode(JazzTextLeadRequest.self, from: bodies[0]),
       let second = try? JSONDecoder().decode(JazzTextLeadRequest.self, from: bodies[1]) {
        check(first.language == nil, "PixerateWritingBandleader strips English dialect tag so it stays local-only")
        check(second.language == "fr", "PixerateWritingBandleader preserves non-English language tag")
    } else {
        check(false, "PixerateWritingBandleader captured both requests")
    }
}

private nonisolated final class CapturedBodyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        bodies.append(data)
    }

    func snapshot() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }
}
