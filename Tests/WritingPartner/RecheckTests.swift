//
//  RecheckTests.swift
//  Swash
//
//  `its` before a past participle, stray characters after a stop, the pause after an edit in the
//  middle of a sentence, and misspellings that recur as typing slips (macOS 1.74.4 feedback).
//

import Foundation
import PixerateMarkdown

func runRecheckTests() {
    // `its` + past participle → `it's`, a closing quote or bracket before the stop
    expect("How its found.\n", "How it's found.\n")
    expect("\"How its found\".", "\"How it's found\".")
    expect("(how its done)\n", "(How it's done)\n")
    expect("its been a while ", "It's been a while ")
    expect("I think its been fixed ", "I think it's been fixed ")
    expect("its done by hand ", "It's done by hand ")
    expect("if its gone now ", "If it's gone now ")
    expect("when its painted.", "When it's painted.")
    // …but not where a participle is an adjective before a noun, nor `its own`, nor after a preposition
    expect("its found objects ", "Its found objects ")
    expect("The museum and its found objects.", "The museum and its found objects.")
    expect("its painted walls ", "Its painted walls ")
    expect("its own.\n", "Its own.\n")
    expect("with its hidden.", "With its hidden.")
    expect("The house and its garden.", "The house and its garden.")
    expect("The car kept its speed.", "The car kept its speed.")
    expect("its broken handle ", "Its broken handle ")
    // Without the tagger (the iOS Simulator), only the irregular participles
    expect("how its found.", "How it's found.", tagger: emptyTagger)
    expect("when its painted.", "When its painted.", tagger: emptyTagger)

    // Stray characters after a stop
    func stray(_ text: String) -> [String] {
        let ns = text as NSString
        return UnmatchedMarks.strayCharacterFindings(in: ns, document: MarkdownDocument.parse(text)).map {
            ns.replacingCharacters(in: $0.range, with: $0.replacement)
        }
    }
    check(stray("It fixed itself./") == ["It fixed itself."], "./ at the end of a paragraph: \(stray("It fixed itself./"))")
    check(stray("Done.; Then more.") == ["Done. Then more."], ".; mid-paragraph: \(stray("Done.; Then more."))")
    check(stray("Really?/ Yes.") == ["Really? Yes."], "?/: \(stray("Really?/ Yes."))")
    check(stray("Over here..") == ["Over here."], "a doubled full stop: \(stray("Over here.."))")
    check(stray("All set.=\nNext line.") == ["All set.\nNext line."], ".= at a line end: \(stray("All set.=\nNext line."))")
    check(stray("Nearly there.']") == ["Nearly there."], "two stray characters: \(stray("Nearly there.']"))")
    for clean in ["Wait for it...", "Run `make./` now.", "See [the docs](./guide.md).", "Open https://example.com/./ today.",
                  "Go to ~/src/app./ then build.", "Lists, notes, etc.; and more.", "He said 'done.'", "[See below.]",
                  "First line.\\\nSecond line.", "Three strays.;/] here.", "Use a.b./c here.", "# Heading./",
                  "| a./ | b |\n|---|---|", "```\nx./\n```", "Email me at a.b@c.com./", "It's 1.5./2 of them."] {
        let found = stray(clean)
        check(found.isEmpty, "no stray characters in \(clean.debugDescription): \(found)")
    }
    let strayMark = UnmatchedMarks.strayCharacterFindings(in: "Fixed itself./" as NSString,
                                                           document: MarkdownDocument.parse("Fixed itself./")).first?.toUncertainMark(id: 1)
    check(strayMark?.edit.rules == [.strayCharacters] && strayMark?.candidates == ["."] && strayMark?.original == "./",
          "A stray-characters mark offers the stop alone: \(String(describing: strayMark))")
    check(PunctuationRule.strayCharacters.isSuggestionOnly, "Stray characters is suggestion-only")

    // Pause after an edit in the middle of a sentence
    let paragraph = "The cat sat on the mat. It was itslef again."
    let range = NSRange(location: 0, length: (paragraph as NSString).length)
    final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
    let clock = Clock()
    let detector = WritingPauseDetector(pauseDelay: 1.2, clock: { clock.now })
    // At the end of the paragraph, a letter doesn't schedule a pause
    detector.noteTyping(character: 0x61, paragraph: paragraph, range: range, caret: range.length)
    check(!detector.isScheduled, "Typing a letter at the end schedules no pause")
    // In the middle of a sentence it does, with the edit as the focus
    detector.noteTyping(character: 0x61, paragraph: paragraph, range: range, caret: 34)
    check(detector.isScheduled, "An edit with text after it schedules a pause")
    clock.now = clock.now.addingTimeInterval(1.3)
    let pause = detector.checkPause()
    check(pause?.focus == 34, "The pause carries the edit as its focus: \(String(describing: pause))")
    check(WritingPauseDetector.hasTextAfter(3, inLineOf: "ab \n cd" as NSString) == false, "Only the edit's own line counts")

    // The sentence around an edit
    let ns = paragraph as NSString
    let sentence = PunctuateVoice.sentenceRange(around: 34, in: ns, within: range)
    check(ns.substring(with: sentence) == "It was itslef again.", "Sentence around the edit: \(ns.substring(with: sentence))")
    let first = PunctuateVoice.sentenceRange(around: 2, in: ns, within: range)
    check(ns.substring(with: first) == "The cat sat on the mat.", "First sentence: \(ns.substring(with: first))")
    let quoted = "He said \"stop.\" Then he went." as NSString
    let afterQuote = PunctuateVoice.sentenceRange(around: 20, in: quoted, within: NSRange(location: 0, length: quoted.length))
    check(quoted.substring(with: afterQuote) == "Then he went.", "A sentence after a closing quote: \(quoted.substring(with: afterQuote))")

    // The review looks before the caret only in the focus, never in the caret's word
    let reviewText = "i think its fine and teh rest is here"
    let reviewNS = reviewText as NSString
    let caret = reviewNS.range(of: "rest").location + 2
    let spelling: (String, NSRange, String) -> String? = { word, _, _ in word == "teh" ? "the" : nil }
    let reviewRange = NSRange(location: 0, length: reviewNS.length)
    let unfocused = PunctuateVoice.reviewEdits(text: reviewText, range: reviewRange, document: MarkdownDocument.parse(reviewText),
                                               flavor: .github, caret: caret, isActive: { !$0.isTypography },
                                               spellingCorrection: spelling, misspellings: nil)
    let focused = PunctuateVoice.reviewEdits(text: reviewText, range: reviewRange, document: MarkdownDocument.parse(reviewText),
                                             flavor: .github, caret: caret, focus: reviewRange, isActive: { !$0.isTypography },
                                             spellingCorrection: spelling, misspellings: nil)
    check(!unfocused.contains { $0.original == "teh" }, "Without a focus, words before the caret are left to the as-you-type voice")
    check(focused.contains { $0.original == "teh" && $0.replacement == "the" }, "In the focus, `teh` before the caret is offered: \(focused.map(\.original))")
    check(!focused.contains { NSLocationInRange(caret, $0.range) }, "Never the caret's own word")

    // A recurring swapped pair is still a typo; a recurring word that isn't one is the person's
    let doc = "It fixed itslef. Then itslef again. Zorblax met Zorblax." as NSString
    check(ContextSpelling.recursAsOwnWord("itslef", correction: "itself", in: doc) == false, "itslef twice is still a slip")
    check(ContextSpelling.recursAsOwnWord("Zorblax", correction: "Zorbax", in: doc) == true, "A recurring name is the person's word")
    check(ContextSpelling.isSwappedPair("teh", "the") == false, "Three-letter words are left to the spell checker's sure fixes")
    check(ContextSpelling.isSwappedPair("recieve", "receive"), "recieve → receive is a swapped pair")

    // A misspelling's mark isn't replaced by a capital for the same word
    let markText = "It was teh best day." as NSString
    let tehRange = markText.range(of: "teh")
    let spellingMark = PartnerUncertainMark(id: 1, edit: PartnerEdit(range: tehRange, original: "teh", replacement: "the",
                                                                     rules: [.spelling], spellingWords: ["teh"]), candidates: ["the"])
    let capitalMark = PartnerUncertainMark(id: 2, edit: PartnerEdit(range: tehRange, original: "teh", replacement: "Teh",
                                                                    rules: [.properCapitals], spellingWords: []), candidates: ["Teh"])
    let combined = PartnerMarks.adding([capitalMark], to: [spellingMark], kept: [], in: markText)
    check(combined.map(\.id) == [1], "The spelling mark stays: \(combined.map(\.candidates))")

    // Undoing a fix declines the fix, not the word
    let memory = BandleaderSessionMemory()
    memory.declineAutoFix(["Itslef"])
    check(memory.isAutoFixDeclined("itslef") && !memory.isKnownWord("itslef"), "An undone fix isn't made again, but the word isn't learned")

    // The on-device prompt
    check(OnDeviceWritingBandleader.instructions.contains("its for it's"), "The on-device prompt lists its/it's among wrong words")
    check(OnDeviceWritingBandleader.instructions.contains("short quoted phrase"), "Quoted short phrases still get word-level fixes")
    let focusRequest = JazzTextLeadRequest(paragraph: paragraph, focus: JazzTextRange(start: 24, end: 44))
    let encoded = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(focusRequest))) as? [String: Any]
    let sentFocus = encoded?["focus"] as? [String: Any]
    check(sentFocus?["start"] as? Int == 24 && sentFocus?["end"] as? Int == 44, "The focus hint is sent to Pixerate: \(String(describing: sentFocus))")
    let decoded = try? JSONDecoder().decode(JazzTextLeadRequest.self, from: JSONEncoder().encode(focusRequest))
    check(decoded?.focus == JazzTextRange(start: 24, end: 44), "The focus hint survives a round trip")
    let unfocusedJSON = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(JazzTextLeadRequest(paragraph: paragraph)))) as? [String: Any]
    check(unfocusedJSON?["focus"] == nil, "A pause at the end of a sentence sends no focus")

    // Leaving a paragraph to an empty line (\n\n) and resetting revisions (mode/style switch)
    let modeDetector = WritingPauseDetector(pauseDelay: 0, clock: { Date(timeIntervalSince1970: 5000) })
    let firstPara = "met sam today."
    let firstRange = NSRange(location: 0, length: (firstPara as NSString).length)
    modeDetector.noteTyping(character: 0x2E, paragraph: firstPara, range: firstRange, caret: firstRange.length)
    check(modeDetector.checkPause()?.paragraph == firstPara, "First pause evaluates the finished paragraph")
    modeDetector.noteTyping(character: 0x2E, paragraph: firstPara, range: firstRange, caret: firstRange.length)
    check(modeDetector.checkPause() == nil, "Same revision is memoized before mode switch")
    modeDetector.resetRevisions()
    modeDetector.noteTyping(character: 0x2E, paragraph: firstPara, range: firstRange, caret: firstRange.length)
    check(modeDetector.checkPause()?.paragraph == firstPara, "resetRevisions allows re-evaluating the same paragraph after mode/style switch")
    modeDetector.noteLeftParagraph(oldParagraph: "left behind note", oldRange: NSRange(location: 0, length: 16))
    check(modeDetector.checkPause()?.paragraph == "left behind note", "noteLeftParagraph schedules the finished paragraph")
}
