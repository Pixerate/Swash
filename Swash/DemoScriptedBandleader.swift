//
//  DemoScriptedBandleader.swift
//  Swash
//
//  Debug only: a writing partner that answers pauses from a script, so the App Store preview
//  videos (`scripts/app_preview/`) can record Ghostwrite and Copyedit in the real editor without
//  a Pixerate account or a network. Launch with `-demoPartnerScript <the script's JSON, base64-encoded>` (or a readable path).
//
//  The script is a list of steps. When a pause sends a paragraph containing a step's `match`
//  (case-insensitive), the partner replaces the whole paragraph with `replacement`, played
//  through its cursor like a real rewrite. Paragraphs that match nothing are left alone.
//
//  A step can instead list `fixes`: each `find` in the paragraph becomes its own small fix (the
//  way Copyedit corrects a word or a comma), applied in turn by the partner's cursor.
//
//  [{ "match": "met sam", "replacement": "We met Sam and agreed the budget.", "kind": "tone" },
//   { "match": "teh", "fixes": [{ "find": "Teh", "replace": "The", "kind": "spelling" }] }]
//

#if DEBUG
import Foundation

nonisolated struct DemoPartnerStep: Codable, Sendable {
    nonisolated struct Fix: Codable, Sendable {
        var find: String
        var replace: String
        var kind: JazzTextSuggestionKind?
        var why: String?
    }
    var match: String
    var replacement: String?
    var fixes: [Fix]?
    var kind: JazzTextSuggestionKind?
    var why: String?
}

extension WritingBandleaderFactory {
    /// Installs the scripted partner when `-demoPartnerScript` names a readable script.
    static func installDemoScriptedBandleaderIfRequested(defaults: UserDefaults = .standard) {
        // The script as base64 (a JSON array argument would be read as a property list), or a
        // path the app can read; the sandbox keeps most paths out, so record.sh passes it inline.
        guard let value = defaults.string(forKey: "demoPartnerScript") else { return }
        guard let data = Data(base64Encoded: value) ?? FileManager.default.contents(atPath: value),
              let steps = try? JSONDecoder().decode([DemoPartnerStep].self, from: data),
              !steps.isEmpty
        else {
            NSLog("Swash demo partner: couldn't read the script")
            return
        }
        NSLog("Swash demo partner: %d scripted steps", steps.count)
        let stub = StubWritingBandleader { request in
            let response = DemoScriptedBandleader.response(for: request, steps: steps)
            NSLog("Swash demo partner: %d suggestion(s) for a %d-character paragraph", response?.suggestions.count ?? 0, (request.paragraph as NSString).length)
            return response
        }
        makePixerateBandleader = { stub }
        makeOnDeviceBandleader = { stub }
        isPixerateAvailable = { true }
        isOnDeviceAvailable = { true }
        isCopyeditAvailable = { true }
    }
}

nonisolated enum DemoScriptedBandleader {
    static func response(for request: JazzTextLeadRequest, steps: [DemoPartnerStep]) -> JazzTextLeadResponse? {
        let paragraph = request.paragraph
        let lowered = paragraph.lowercased()
        let unchanged = JazzTextLeadResponse(genre: .prose, palette: [], why: "Nothing to change", unchanged: request.acceptsUnchanged == true)
        guard let step = steps.first(where: { lowered.contains($0.match.lowercased()) }) else { return unchanged }
        let text = paragraph as NSString
        var suggestions: [JazzTextSuggestion] = []
        if let fixes = step.fixes {
            for fix in fixes {
                let found = text.range(of: fix.find)
                guard found.location != NSNotFound else { continue }
                suggestions.append(JazzTextSuggestion(
                    id: UUID().uuidString, kind: fix.kind ?? .spelling,
                    range: JazzTextRange(start: found.location, end: found.location + found.length),
                    replacement: fix.replace, why: fix.why ?? "Fixed", confidence: 0.99, applyAtOnce: true))
            }
        } else if let replacement = step.replacement, replacement != paragraph {
            suggestions.append(JazzTextSuggestion(
                id: UUID().uuidString, kind: step.kind ?? .tone,
                range: JazzTextRange(start: 0, end: text.length),
                replacement: replacement, why: step.why ?? "Finished the sentence", confidence: 0.99, applyAtOnce: true))
        }
        guard !suggestions.isEmpty else { return unchanged }
        return JazzTextLeadResponse(genre: .prose, palette: [], suggestions: suggestions, why: step.why ?? "Finished the sentence")
    }
}
#endif
