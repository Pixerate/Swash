// The choices a click on a mark opens, the undo churn that brings the pause reminder, and where the
// partner's callouts go (Swash/PartnerMarks.swift).

import Foundation
import CoreGraphics

func runChoicesTests() {
    // A mark with two candidates: both, Keep, Learn Spelling; Tab's key on the one shown
    let edit = PartnerEdit(range: NSRange(location: 7, length: 4), original: "form", replacement: "from",
                           rules: [.spelling], spellingWords: ["form"])
    let mark = PartnerUncertainMark(id: 4, edit: edit, candidates: ["from", "for"])
    let choices = PartnerChoices.forMark(mark, shown: 1)
    check(choices.items.map(\.title) == ["Use “from”", "Use “for”", "Keep “form”", "Learn Spelling"],
          "Mark choices list each candidate, Keep and Learn Spelling: \(choices.items.map(\.title))")
    check(choices.items.map(\.shortcut) == [nil, "⇥", "⎋", nil], "Tab's key marks the candidate shown in place")
    check(choices.markID == 4 && choices.range == NSRange(location: 7, length: 4), "Choices point at their mark")
    check(choices.items.map(\.action) == [.use(0), .use(1), .keep, .learnSpelling], "Each item does what it says")

    // A word the spell checker doesn't know and has no guess for: nothing to use
    let unknown = PartnerUncertainMark(id: 5, edit: PartnerEdit(range: NSRange(location: 0, length: 5), original: "qwzxv",
                                                                 replacement: "qwzxv", rules: [.spelling], spellingWords: ["qwzxv"]),
                                       candidates: [])
    check(PartnerChoices.forMark(unknown).items.map(\.action) == [.keep, .learnSpelling], "An unknown word offers Keep and Learn only")

    // A grammar mark across words: no Learn Spelling
    let phrase = PartnerUncertainMark(id: 6, edit: PartnerEdit(range: NSRange(location: 0, length: 9), original: "could of",
                                                                replacement: "could have", rules: [], spellingWords: []),
                                      candidates: ["could have"])
    check(!PartnerChoices.forMark(phrase).items.contains { $0.action == .learnSpelling }, "A phrase isn't learnable")

    // An offered fix
    let offer = PartnerChoices.forOffer(edit, range: edit.range)
    check(offer.items.map(\.title) == ["Accept “from”", "Dismiss", "Learn Spelling"] && offer.markID == nil,
          "An offered fix: Accept, Dismiss, Learn Spelling: \(offer.items.map(\.title))")

    // Undo churn: one undo is nothing; three within two minutes is churn; old ones age out
    var churn = PartnerUndoChurn()
    let start = Date(timeIntervalSince1970: 1_000_000)
    check(!churn.note(at: start), "One undo doesn't bring the reminder")
    check(!churn.note(at: start.addingTimeInterval(30)), "Two undos don't either")
    check(churn.note(at: start.addingTimeInterval(60)), "A third within two minutes does")
    var slow = PartnerUndoChurn()
    _ = slow.note(at: start)
    _ = slow.note(at: start.addingTimeInterval(100))
    check(!slow.note(at: start.addingTimeInterval(200)), "Undos spread past the window don't add up")
    slow.reset()
    check(slow.times.isEmpty, "Reset (another document) clears the count")
    var once = PartnerUndoChurn(threshold: 1, window: 10)
    check(once.note(at: start), "A threshold of one (tests) fires at once")

    // Callouts: below the word by default; above when there's no room below
    let visible = CGRect(x: 0, y: 0, width: 600, height: 400)
    let size = CGSize(width: 200, height: 80)
    let word = CGRect(x: 100, y: 100, width: 40, height: 18)
    let below = PartnerCallout.place(size: size, anchor: word, avoiding: nil, visible: visible)
    check(below.edge == .below && below.frame.minY == word.maxY + 8, "A choices callout sits under its word")
    let low = CGRect(x: 100, y: 360, width: 40, height: 18)
    check(PartnerCallout.place(size: size, anchor: low, avoiding: nil, visible: visible).edge == .above,
          "Near the bottom, it goes above")

    // The heading prompt: never on the caret's line. Caret on the line after the paragraph (Return
    // pressed): above. Caret on the paragraph's first line with no room above: below.
    let paragraph = CGRect(x: 20, y: 150, width: 400, height: 36)
    let caretAfter = CGRect(x: 20, y: 190, width: 2, height: 18)
    let heading = PartnerCallout.place(size: CGSize(width: 320, height: 46), anchor: paragraph, avoiding: caretAfter,
                                       visible: visible, order: [.below, .above, .trailing])
    check(heading.edge == .above && !heading.frame.intersects(CGRect(x: 0, y: caretAfter.minY, width: 600, height: caretAfter.height)),
          "A prompt that would cover the caret's line goes above instead: \(heading)")
    let top = CGRect(x: 20, y: 10, width: 400, height: 18)
    let caretTop = CGRect(x: 120, y: 10, width: 2, height: 18)
    let atTop = PartnerCallout.place(size: CGSize(width: 320, height: 46), anchor: top, avoiding: caretTop,
                                     visible: visible, order: [.above, .below, .trailing])
    check(atTop.edge == .below && atTop.frame.minY >= top.maxY, "At the top of the view it goes below")
    // A keyboard leaves too little room for either: the side that spills out least (here, above)
    let squeezed = PartnerCallout.place(size: CGSize(width: 200, height: 63), anchor: CGRect(x: 20, y: 400, width: 2, height: 20),
                                        avoiding: nil, visible: CGRect(x: 0, y: 0, width: 600, height: 140))
    check(squeezed.edge == .above, "With no room either way, the side that spills out least: \(squeezed)")
    // Clamped inside the visible width
    let right = PartnerCallout.place(size: size, anchor: CGRect(x: 580, y: 100, width: 15, height: 18), avoiding: nil, visible: visible)
    check(right.frame.maxX <= visible.maxX - 8, "Kept inside the visible width")

    // Ghostwrite writing style enum, defaults, and request encoding (#511)
    check(JazzGhostwriteStyle.allCases.map(\.rawValue) == ["general", "business", "technical", "narrative", "persuasive"],
          "JazzGhostwriteStyle raw values match @pixerate/jazz")
    let suiteName = "swash-ghostwrite-style-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    check(WritingPartnerDefaults.ghostwriteStyle(defaults) == .general, "Ghostwrite style defaults to general")
    defaults.set(JazzGhostwriteStyle.technical.rawValue, forKey: WritingPartnerDefaults.ghostwriteStyle)
    check(WritingPartnerDefaults.ghostwriteStyle(defaults) == .technical, "Ghostwrite style persists valid selection")
    defaults.set("invalid", forKey: WritingPartnerDefaults.ghostwriteStyle)
    check(WritingPartnerDefaults.ghostwriteStyle(defaults) == .general, "Unknown Ghostwrite style falls back to general")

    let req = JazzTextLeadRequest(paragraph: "Check release notes.", engagementMode: .ghostwrite, ghostwriteStyle: .business)
    if let data = try? JSONEncoder().encode(req),
       let decoded = try? JSONDecoder().decode(JazzTextLeadRequest.self, from: data) {
        check(decoded.ghostwriteStyle == .business, "JazzTextLeadRequest round-trips ghostwriteStyle")
    } else {
        check(false, "JazzTextLeadRequest failed to encode/decode ghostwriteStyle")
    }
    let legacyJSON = #"{"paragraph":"Plain line."}"#.data(using: .utf8)!
    if let decoded = try? JSONDecoder().decode(JazzTextLeadRequest.self, from: legacyJSON) {
        check(decoded.ghostwriteStyle == nil, "Legacy request omits ghostwriteStyle")
    } else {
        check(false, "Legacy JazzTextLeadRequest failed to decode")
    }
}
