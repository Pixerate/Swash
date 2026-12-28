// Types text character by character through the Punctuate voice (Swash/WritingPartner.swift, #61)
// and checks the fixes it makes. Run with scripts/run_writing_partner_tests.sh.

import Foundation
import NaturalLanguage
import PixerateMarkdown


var failures = 0
var passes = 0

/// Types `typed` at the end of `prefix` one character at a time, applying every fix as the editor
/// would, and returns the text with the rules that fired.
/// A stand-in for the system spell checker's autocorrection.
let fakeSpelling: (String, NSRange, String) -> String? = { word, _, _ in
    ["becuase": "because", "teh": "the", "happenign": "happening", "Becuase": "Because"][word]
}

func type(_ typed: String, after prefix: String = "", suffix: String = "", flavor: MarkdownFlavor = .github,
          isActive: (PunctuationRule) -> Bool = { !$0.isTypography },
          spelling: ((String, NSRange, String) -> String?)? = nil,
          tagger: @escaping TextMechanicsTagger = TextMechanics.naturalLanguageTagger) -> (text: String, rules: [PunctuationRule]) {
    var text = prefix
    var rules: [PunctuationRule] = []
    for character in typed {
        text += String(character)
        let boundary = (text as NSString).length - (String(character) as NSString).length
        let full = text + suffix
        let document = MarkdownDocument.parse(full, flavor: flavor)
        let edits = PunctuateVoice.edits(text: full, boundary: boundary, document: document, flavor: flavor, isActive: isActive,
                                         spellingCorrection: spelling, tagger: tagger)
        var updated = full as NSString
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            updated = updated.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
            rules.append(contentsOf: edit.rules)
        }
        text = String((updated as String).dropLast(suffix.count))
    }
    return (text + suffix, rules)
}

func expect(_ typed: String, _ expected: String, after prefix: String = "", suffix: String = "", flavor: MarkdownFlavor = .github,
            isActive: (PunctuationRule) -> Bool = { !$0.isTypography },
            tagger: @escaping TextMechanicsTagger = TextMechanics.naturalLanguageTagger,
            line: Int = #line) {
    let result = type(typed, after: prefix, suffix: suffix, flavor: flavor, isActive: isActive, tagger: tagger).text
    if result == expected {
        passes += 1
    } else {
        failures += 1
        print("FAIL (line \(line)): typing \(typed.debugDescription) after \(prefix.debugDescription)\n  got      \(result.debugDescription)\n  expected \(expected.debugDescription)")
    }
}

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if condition { passes += 1 } else { failures += 1; print("FAIL (line \(line)): \(message)") }
}

// Capital I and contractions
expect("so i think ", "So I think ")
expect("Then i'm off ", "Then I'm off ")
expect("I dont know ", "I don't know ")
expect("It doesnt matter, ", "It doesn't matter, ")
expect("Dont go ", "Don't go ")
expect("DONT STOP ", "DON'T STOP ")
expect("Well im here ", "Well, I'm here ")
expect("Its fine, well see ", "It's fine, we'll see ") // predicate adjective before comma + we'll
expect("its really interesting ", "It's really interesting ")
expect("I think its a good day ", "I think it's a good day ")
expect("its going well ", "It's going well ")
expect("Its not fine ", "It's not fine ")
expect("I know its me ", "I know it's me ")
expect("The dog wagged its tail ", "The dog wagged its tail ")
expect("Its colour is red ", "Its colour is red ")
expect("in its own way ", "In its own way ")
expect("its about time ", "Its about time ")
expect("See `its really` ", "See `its really` ")
expect("The wont of it ", "The wont of it ")
// SWA-42 reproduction: predicate-adjective it's, -s verb/noun homograph guard, won't, and let's
expect("its easy to add ", "It's easy to add ")
expect("and if its stable weve got ", "And if it's stable we've got ")
expect("and its ok when ", "And it's OK when ")
expect("but its much harder to ", "But it's much harder to ")
expect("I think its stable.\n", "I think it's stable.\n")
expect("once warm, its fine\n", "Once warm, it's fine.\n")
expect("tracks whether its fixes are kept ", "Tracks whether its fixes are kept ")
expect("It wont replace ", "It won't replace ")
expect("but it wont rewrite ", "But it won't rewrite ")
expect("wont you stay for dinner\n", "Won't you stay for dinner?\n")
expect("I asked, but he wont.\n", "I asked, but he won't.\n")
expect("lets go ", "Let's go ")
expect("lets check the logs ", "Let's check the logs ")
expect("ok, lets merge ", "OK, let's merge ")
expect("lets not forget ", "Let's not forget ")
expect("lets just ship ", "Let's just ship ")

// SWA-42 negative homograph traps (must remain untouched)
expect("its big red ball ", "Its big red ball ")
expect("on its own.\n", "On its own.\n")
expect("at its best.\n", "At its best.\n")
expect("for its good to ", "For its good to ")
expect("Its original was lost ", "Its original was lost ")
expect("As was her wont, ", "As was her wont, ")
expect("He is wont to complain ", "He is wont to complain ")
expect("His customary wont was ", "His customary wont was ")
expect("She lets the cat out ", "She lets the cat out ")
expect("This lets it edit ", "This lets it edit ")
expect("Swash lets people write ", "Swash lets people write ")
expect("emits URLs and lets the schema decide ", "Emits URLs and lets the schema decide ")
expect("stops propagation, lets printable keys through ", "Stops propagation, lets printable keys through ")
expect("Short lets in London ", "Short lets in London ")
expect("Lets the cat out ", "Lets the cat out ")

// SWA-42 Slack Chat voice parity & curly quotes composition
expect("if its stable weve ", "if it's stable we've ", flavor: .slack)
expect("wont go ", "won't go ", flavor: .slack)
expect("- lets check ", "- let's check ", flavor: .slack)
expect("its easy to add ", "It’s easy to add ", isActive: { _ in true })
expect("It wont replace ", "It won’t replace ", isActive: { _ in true })
expect("lets go ", "Let’s go ", isActive: { _ in true })

// SWA-42 Nil-tagger Simulator fallback (zero false-positive edits)
let emptyTagger: TextMechanicsTagger = { _ in [] }
expect("its easy to add ", "Its easy to add ", tagger: emptyTagger)
expect("It wont replace ", "It wont replace ", tagger: emptyTagger)
expect("lets go ", "Lets go ", tagger: emptyTagger)

// SWA-42 Protected Markdown contexts
expect("See `its easy to` ", "See `its easy to` ")
expect("See `wont go` ", "See `wont go` ")
expect("See `lets check` ", "See `lets check` ")
expect("See $its easy to$ ", "See $its easy to$ ")
expect("| its easy | wont go | lets check |\n", "| its easy | wont go | lets check |\n")
expect("[its easy](https://example.com/wont/lets) ", "[its easy](https://example.com/wont/lets) ")
expect("iPhone is here ", "iPhone is here ")
expect("Ask McDonalds now ", "Ask McDonalds now ")

// SWA-152: homograph contractions (well -> we'll, were -> we're, shell -> she'll, hell -> he'll, wed -> we'd)
// Positive restorations
expect("well see ", "We'll see ")
expect("well be there ", "We'll be there ")
expect("I think well need ", "I think we'll need ")
expect("well just ship ", "We'll just ship ")
expect("well run the tests ", "We'll run the tests ")
expect("WELL GO ", "WE'LL GO ")

expect("were going ", "We're going ")
expect("I think were working ", "I think we're working ")
expect("were not sure ", "We're not sure ")
expect("were still testing ", "We're still testing ")
expect("were ready.\n", "We're ready.\n")
expect("were happy to help ", "We're happy to help ")
expect("were about to ship ", "We're about to ship ")
expect("were all going ", "We're all going ")

expect("shell be here ", "She'll be here ")
expect("I think shell join ", "I think she'll join ")
expect("shell probably send ", "She'll probably send ")
expect("If she's free, shell come ", "If she's free, she'll come ")

expect("hell fix it ", "He'll fix it ")
expect("I hope hell arrive ", "I hope he'll arrive ")
expect("hell never forget ", "He'll never forget ")
expect("If asked, hell help ", "If asked, he'll help ")

expect("wed like to ", "We'd like to ")
expect("wed better go ", "We'd better go ")
expect("wed rather stay ", "We'd rather stay ")
expect("wed been waiting ", "We'd been waiting ")
expect("wed already tested ", "We'd already tested ")
expect("I thought wed seen ", "I thought we'd seen ")
expect("wed just finished ", "We'd just finished ")

// SWA-152 negative homograph traps (must remain untouched)
expect("That works well ", "That works well ")
expect("as well ", "As well ")
expect("You might as well go ", "You might as well go ")
expect("How well do you know ", "How well do you know ")
expect("Well actually we should go ", "Well, actually we should go ")
expect("Well done.\n", "Well done.\n")
expect("Well said.\n", "Well said.\n")
expect("Well put.\n", "Well put.\n")
expect("Well known fact ", "Well known fact ")
expect("a deep well ", "A deep well ")
expect("Tears well up ", "Tears well up ")
expect("Get well soon ", "Get well soon ")
expect("It's a well-placed quote ", "It's a well-placed quote ")

expect("They were going ", "They were going ")
expect("People were happy ", "People were happy ")
expect("The tests were running ", "The tests were running ")
expect("The files that were missing ", "The files that were missing ")
expect("They came in and were talking ", "They came in and were talking ")
expect("Tests failed, but were passing ", "Tests failed, but were passing ")
expect("More than were needed ", "More than were needed ")
expect("Were you going home\n", "Were you going home?\n")
expect("Were they ready yet\n", "Were they ready yet?\n")
expect("Were the tests passing\n", "Were the tests passing?\n")
expect("Were there any left\n", "Were there any left?\n")
expect("Were new tests added\n", "Were new tests added?\n")
expect("If I were going ", "If I were going ")

expect("source code, shell commands, and ", "Source code, shell commands, and ")
expect("I've tested shell snippets ", "I've tested shell snippets ")
expect("Shell script runner ", "Shell script runner ")
expect("Shell prompt formatting ", "Shell prompt formatting ")
expect("Shell access is off ", "Shell access is off ")
expect("Shell check passed ", "Shell check passed ")
expect("a sea shell ", "A sea shell ")
expect("to shell peas ", "To shell peas ")

expect("What the hell ", "What the hell ")
expect("Go to hell ", "Go to hell ")
expect("Oh hell no ", "Oh hell no ")
expect("Hell yeah ", "Hell yeah ")
expect("Dependency hell is real ", "Dependency hell is real ")
expect("When hell freezes over ", "When hell freezes over ")
expect("All hell broke loose ", "All hell broke loose ")

expect("on Wed morning ", "On Wed morning ")
expect("Mon, Tue, Wed, Thu ", "Mon, Tue, Wed, Thu ")
expect("Wed 15 Jan ", "Wed 15 Jan ")
expect("Wed standup notes ", "Wed standup notes ")
expect("Wed release checklist ", "Wed release checklist ")
expect("They wed in June ", "They wed in June ")
expect("to wed her ", "To wed her ")

// SWA-152 Slack Chat voice parity & curly quotes composition
expect("well see ", "we'll see ", flavor: .slack)
expect("were ready.\n", "we're ready.\n", flavor: .slack)
expect("shell join ", "she'll join ", flavor: .slack)
expect("hell fix ", "he'll fix ", flavor: .slack)
expect("wed better ", "we'd better ", flavor: .slack)
expect("well see ", "We’ll see ", isActive: { _ in true })
expect("were going ", "We’re going ", isActive: { _ in true })
expect("shell join ", "She’ll join ", isActive: { _ in true })
expect("hell fix ", "He’ll fix ", isActive: { _ in true })
expect("wed better ", "We’d better ", isActive: { _ in true })

// SWA-152 Nil-tagger Simulator fallback
expect("well see ", "Well see ", tagger: emptyTagger)
expect("were going ", "Were going ", tagger: emptyTagger)
expect("shell join ", "Shell join ", tagger: emptyTagger)
expect("hell fix ", "Hell fix ", tagger: emptyTagger)
expect("wed like ", "Wed like ", tagger: emptyTagger)

// SWA-152 Protected Markdown contexts
expect("See `well see` ", "See `well see` ")
expect("See `were going` ", "See `were going` ")
expect("See `shell join` ", "See `shell join` ")
expect("See `hell fix` ", "See `hell fix` ")
expect("See `wed like` ", "See `wed like` ")
expect("See $well see$ ", "See $well see$ ")
expect("| well see | were going | shell join |\n", "| well see | were going | shell join |\n")
expect("[well see](https://example.com/were/shell/hell/wed) ", "[well see](https://example.com/were/shell/hell/wed) ")

// SWA-152 Pause-tier reviewEdits
do {
    let reviewInput = "Well see. Were going. Shell join. Hell fix. Wed like to "
    let reviewNS = reviewInput as NSString
    let reviewRange = NSRange(location: 0, length: reviewNS.length)
    let reviewDoc = MarkdownDocument.parse(reviewInput, flavor: .github)
    let suggestions = PunctuateVoice.reviewEdits(
        text: reviewInput, range: reviewRange, document: reviewDoc, flavor: .github,
        caret: nil, isActive: { !$0.isTypography }, spellingCorrection: nil, misspellings: { _, _ in [] }
    )
    let pairs = suggestions.map { "\($0.original)→\($0.replacement)" }
    check(
        pairs.contains("Well→We'll") && pairs.contains("Were→We're") && pairs.contains("Shell→She'll")
            && pairs.contains("Hell→He'll") && pairs.contains("Wed→We'd"),
        "reviewEdits restores all five homographs, got: \(pairs)"
    )
}

// SWA-106 / #265: it's -> its before a noun (typing tier)
expect("the dog wagged it's tail ", "The dog wagged its tail ")
expect("the dog wagged it’s tail ", "The dog wagged its tail ")
// `it's` at the start of a sentence starts a clause, so it stays even when it reads wrong
expect("It's colour is red ", "It's colour is red ")
expect("it lay on it's side ", "It lay on its side ")
expect("the cat licked it's paw ", "The cat licked its paw ")
expect("in it's own way ", "In its own way ")
expect("the dog wagged it's tail ", "the dog wagged its tail ", flavor: .slack)
expect("it's time to go ", "It's time to go ")
expect("it's Sarah ", "It's Sarah ")
expect("it's raining ", "It's raining ")
expect("it's a good day ", "It's a good day ")
expect("See `the dog wagged it's tail` ", "See `the dog wagged it's tail` ")
expect("the dog wagged it's tail ", "The dog wagged it's tail ", tagger: emptyTagger)
// Clefts and idioms: `it's` is `it is` (the next word's noun tag must not decide it)
for idiom in ["it's lunch", "it's dinner time", "it's party time", "it's money that matters",
              "it's water under the bridge", "it's business as usual", "it's bedtime", "it's game over",
              "it's half past", "it's rocket science"] {
    let typed = idiom + " "
    expect(typed, "I" + typed.dropFirst())
    expect("I think " + typed, "I think " + typed)
    expect("Well, " + typed, "Well, " + typed)
}
expect("she said it's money that matters ", "She said it's money that matters ")
expect("he acts like it's nothing ", "He acts like it's nothing ")
expect("wait until it's dinner time ", "Wait until it's dinner time ")

// Capitals at the start of sentences
expect("hello world. this is it ", "Hello world. This is it ")
expect("Really? yes! ok ", "Really? Yes! OK ")
expect("See e.g. this one ", "See e.g. this one ")
expect("It costs 3.50 today ", "It costs 3.50 today ")
expect("Wait... and then ", "Wait... and then ")
expect("Ask J. smith ", "Ask J. smith ")
expect("He said \"done.\" then left ", "He said \"done.\" Then left ")
expect("first line\nsecond line ", "First line\nSecond line ") // Swash shows each line on its own
expect("# hello there ", "# Hello there ")
expect("- buy milk ", "- Buy milk ")
expect("> quoted text ", "> Quoted text ")
expect("**bold** start ", "**Bold** start ") // a closed bold word gets its sentence capital (Pixerate/editor#899)
expect("**bold start ", "**Bold start ")

// Never in code, math, links' addresses, HTML or URLs
expect("`dont i` ", "`dont i` ")
expect("```\ndont i \n", "```\ndont i \n")
expect("$x i y$ ", "$x i y$ ")
expect("See https://example.com/dont i ", "See https://example.com/dont I ")
expect("Mail me@dont.com ", "Mail me@dont.com ")
expect("Tag #dont here ", "Tag #dont here ")
expect("A file_dont name ", "A file_dont name ")
expect("<span>dont</span> ", "<span>dont</span> ")
expect("| a | b |\n|---|---|\n| dont | i |", "| a | b |\n|---|---|\n| dont | i |")
expect("| dont | i |\n|---|---|\n", "| dont | i |\n|---|---|\n")
expect("---\ntitle: dont i\n---\n", "---\ntitle: dont i\n---\n")
expect("![alt](img.png \"dont i\") ", "![alt](img.png \"dont i\") ")
expect("[ref]: https://x.y \"dont i\"\n", "[ref]: https://x.y \"dont i\"\n")

// Full stops and question marks when Enter ends a line
expect("this is a whole sentence\n", "This is a whole sentence.\n")
expect("this is a whole sentence\n\n", "This is a whole sentence.\n\n")
expect("how does this work then\n", "How does this work then?\n")
expect("Too short\n\n", "Too short\n\n")
expect("Already done here, really.\n\n", "Already done here, really.\n\n")
expect("roses are red\nviolets are blue now\n", "Roses are red\nViolets are blue now.\n")
expect("It's really interesting becuase I dont know how to do this any more\nwhat could be happenign here\nthis should be capitilised but isnt\n",
       "It's really interesting becuase I don't know how to do this any more.\nWhat could be happenign here?\nThis should be capitilised but isn't.\n")
expect("ends in isnt\n", "Ends in isn't\n") // three words: no full stop, but the last word is still fixed
expect("\n", "Split this line here and\n there", after: "Split this line here and", suffix: " there") // Enter that splits a line adds nothing
expect("- a list item with words\n\n", "- A list item with words\n\n")
expect("# A heading with four words\n\n", "# A heading with four words\n\n")
expect("Ends with a `code span`\n\n", "Ends with a `code span`\n\n")
expect("It ends with a [link here](https://x.y)\n\n", "It ends with a [link here](https://x.y)\n\n")

// Multi-sentence lines: terminal punctuation inspects only the final sentence
expect("How does this work? It watches for word boundaries\n", "How does this work? It watches for word boundaries.\n")
expect("\"What happened?\" She told me everything was fine\n", "\"What happened?\" She told me everything was fine.\n")
expect("How does this work? `foo` is the answer\n", "How does this work? `foo` is the answer.\n")
expect("First sentence. `how` is a keyword in this grammar\n", "First sentence. `how` is a keyword in this grammar.\n")
expect("I checked the trace. Where did the worker stall\n", "I checked the trace. Where did the worker stall?\n")
expect("He said \"done.\" When does the next job start\n", "He said \"done.\" When does the next job start?\n")
expect("It was i. Where did everyone go\n", "It was I. Where did everyone go?\n")
// 4-word minimum applies to the final sentence
expect("How does this work? Yes it does\n", "How does this work? Yes, it does\n")
expect("How does this work? Yes it really does\n", "How does this work? Yes, it really does.\n")
expect("How does this work? It watches the the\n", "How does this work? It watches the\n")

// Mid-line non-terminal .?! preservation (abbreviations, decimals, ellipses, initials, code, links)
expect("How does e.g. this option change the build\n", "How does e.g. this option change the build?\n")
expect("Where did Dr. Smith leave the notes\n", "Where did Dr. Smith leave the notes?\n")
expect("Why did it take 3.50 seconds to run\n", "Why did it take 3.50 seconds to run?\n")
expect("How does this... wait and see what happens\n", "How does this... wait and see what happens?\n")
expect("Where did J. Smith put the keys\n", "Where did J. Smith put the keys?\n")
expect("I. Asimov wrote many classic books\n", "Intro.\n\nI. Asimov wrote many classic books.\n", after: "Intro.\n\n")
expect("Why does `a? b` fail in the parser\n", "Why does `a? b` fail in the parser?\n")
expect("You can [read the guide](https://example.com?x=1) to see how offsets map\n",
       "You can [read the guide](https://example.com?x=1) to see how offsets map.\n")
expect("Why does [the guide](https://example.com \"Wait? Here\") say that\n",
       "Why does [the guide](https://example.com \"Wait? Here\") say that?\n")

// "When" and "Where" declarative subordinate clauses (→ .)
expect("When a sentence finishes, the editor keeps pace\n", "When a sentence finishes, the editor keeps pace.\n")
expect("When you're documenting a system, a quote draws the eye\n", "When you're documenting a system, a quote draws the eye.\n")
expect("> When in doubt, leave the extra chrome out of the window\n", "> When in doubt, leave the extra chrome out of the window.\n")
expect("When editing a table, press tab to advance\n", "When editing a table, press tab to advance.\n")
expect("Where possible, prefer composition over inheritance\n", "Where possible, prefer composition over inheritance.\n")
expect("When to use a callout in technical docs\n", "When to use a callout in technical docs.\n")
expect("When i tested the build everything worked\n", "When I tested the build everything worked.\n")
expect("Where this shines is in long files\n", "Where this shines is in long files.\n")
expect("Where there is smoke there is fire\n", "Where there is smoke there is fire.\n")
expect("When in doubt do the simplest thing\n", "When in doubt do the simplest thing.\n")
expect("When `foo` is nil it returns early\n", "When `foo` is nil it returns early.\n")
// Commands after a "When" / "Where" clause and a comma: "do" and "have" open the command (SWA-41)
expect("When in doubt, do the simplest thing\n", "When in doubt, do the simplest thing.\n")
expect("Where possible, have the build run tests\n", "Where possible, have the build run tests.\n")
expect("When ready, do the following steps\n", "When ready, do the following steps.\n")
expect("When in doubt, don't break the build\n", "When in doubt, don't break the build.\n")

// "When" and "Where" genuine questions (→ ?)
expect("When does this happen in production\n", "When does this happen in production?\n")
expect("Where are the snapshots stored now\n", "Where are the snapshots stored now?\n")
expect("When's the next release scheduled\n", "When's the next release scheduled?\n")
expect("wheres the config file kept\n", "Where's the config file kept?\n")
check(type("wheres the config file kept\n", isActive: { _ in true }).text == "Where’s the config file kept?\n",
      "curly quotes + wheres question")
expect("Where exactly do we store the cache\n", "Where exactly do we store the cache?\n")
expect("Where else can i find the logs\n", "Where else can I find the logs?\n")
expect("Where in the repo does this live\n", "Where in the repo does this live?\n")
expect("When on earth did the worker stall\n", "When on earth did the worker stall?\n")
expect("When, if ever, does this happen\n", "When, if ever, does this happen?\n")
expect("When youre ready, can you check this\n", "When you're ready, can you check this?\n")
expect("When the window closes, what happens next\n", "When the window closes, what happens next?\n")
expect("When you call `foo(a, b)`, what happens next\n", "When you call `foo(a, b)`, what happens next?\n")
expect("When you get there, do you call me\n", "When you get there, do you call me?\n")
expect("Where it failed, have the tests passed since\n", "Where it failed, have the tests passed since?\n")
check(type("how does this work then\n", isActive: { $0 != .terminalPunctuation }).text == "How does this work then\n",
      "terminalPunctuation can be turned off")

// iOS Simulator fallback: when NLTagger returns no tags, closed-class + structural rules preserve accuracy
do {
    let nilTagger: TextMechanicsTagger = { _ in [] }
    let declaratives = [
        "When I tested the build everything worked",
        "Where this shines is in long files",
        "When a sentence finishes, the editor keeps pace",
        "When in doubt do the simplest thing",
        "When in doubt, do the simplest thing",
        "Where possible, have the build run tests",
        "When ready, do the following steps",
    ]
    for clause in declaratives {
        expect(clause + "\n", clause + ".\n", tagger: nilTagger)
    }
    let questions = [
        "When does this happen",
        "Where exactly do we store the cache",
        "Where in the repo does this live",
        "When you're ready, can you check this",
        "When you get there, do you call me",
    ]
    for clause in questions {
        expect(clause + "\n", clause + "?\n", tagger: nilTagger)
    }
}

// Slack: the Chat voice (#105) fixes apostrophes, capital I and spelling, and leaves lowercase
// starts, message ends, ok, lol, :emoji: shortcodes and Slack syntax alone
expect("ok so i dont know\n\n", "ok so I don't know\n\n", flavor: .slack)
expect("hey i think its really good but i cant make it today\n",
       "hey I think it's really good but I can't make it today\n", flavor: .slack)
expect("what could be happening here\n", "what could be happening here\n", flavor: .slack)
// "id" followed by a verb like "like" reads as "I'd" (the editor's TextMechanics, 0.91.0)
expect("id like to help and ill be there soon ", "I'd like to help and I'll be there soon ", flavor: .slack)
expect("done. next message starts lowercase ", "done. next message starts lowercase ", flavor: .slack)
expect("lol ok tbh imo idk btw brb lgtm ", "lol ok tbh imo idk btw brb lgtm ", flavor: .slack)
expect("nice work :thumbsup: :thumbs_up: :+1: :dont: :i: ",
       "nice work :thumbsup: :thumbs_up: :+1: :dont: :i: ", flavor: .slack)
expect("hey <@U123> <@dont> in <#C456|dont i> <#channel> <!here> <!subteam^S1|dont> i dont know ",
       "hey <@U123> <@dont> in <#C456|dont i> <#channel> <!here> <!subteam^S1|dont> I don't know ", flavor: .slack)
expect("see <https://example.com|dont i> and <https://dont.com/i> when youre free ",
       "see <https://example.com|dont i> and <https://dont.com/i> when you're free ", flavor: .slack)
// Slack's *bold*, _italic_ and ~strike~ markers are never changed, but the words inside them are
// fixed (Pixerate/editor#899)
expect("*bold* _italic_ ~strike~ and *dont* _i dont know_ ~cant~ _its really_ ",
       "*bold* _italic_ ~strike~ and *don't* _I don't know_ ~can't~ _it's really_ ", flavor: .slack)
// An identifier stays as it is; emphasis that opens a token doesn't make it one
expect("keep file_dont and __dont__ alone ", "keep file_dont and __don't__ alone ", flavor: .slack)
do {
    let chatSpelling: (String, NSRange, String) -> String? = { word, _, _ in
        ["becuase": "because", "teh": "the", "lol": "Lot", "tbh": "the", "idk": "ink", "lgtm": "let", "monday": "Monday"][word]
    }
    let msg = type("teh build failed becuase i dont know lol tbh idk lgtm on monday\n", flavor: .slack, spelling: chatSpelling)
    check(msg.text == "the build failed because I don't know lol tbh idk lgtm on monday\n", "chat spelling: \(msg.text)")
    let link = type("check <https://example.com|teh becuase> and :becuase: becuase i said so ", flavor: .slack, spelling: chatSpelling)
    check(link.text == "check <https://example.com|teh becuase> and :becuase: because I said so ", "chat spelling skips Slack tokens: \(link.text)")

    func checkedSlack(_ text: String, _ boundary: Int) -> String? {
        let document = MarkdownDocument.parse(text, flavor: .slack)
        return PunctuateVoice.checkedRange(text: text, boundary: boundary, document: document).map { (text as NSString).substring(with: $0) }
    }
    check(checkedSlack("ok i dont ", 9) == "dont", "chat checkedRange: word before space")
    check(checkedSlack(":thumbsup: ", 9) == nil, "chat checkedRange: not an emoji shortcode")
    check(checkedSlack("<@dont> ", 6) == nil, "chat checkedRange: not a Slack mention")
    check(checkedSlack("<https://x.y|dont> ", 17) == nil, "chat checkedRange: not a Slack link label")

    check(WritingPartnerVoice(flavor: .slack) == .chat && WritingPartnerVoice(flavor: .github) == .punctuate, "voice follows flavor")
    check(WritingPartnerVoice.summary(for: .slack) == "Chat (Slack mrkdwn)", "Slack voice summary")
    check(WritingPartnerVoice.summary(for: .github) == "Punctuate (GitHub Markdown)", "GitHub voice summary")
    check(WritingPartnerVoice.chat.rules == [.pronounI, .contraction, .spelling], "Chat voice rules")
    // Settings › Writing (#321): a note only where the voice differs
    check(WritingPartnerVoice.settingsNote(for: .github) == nil, "no voice note for GitHub")
    check(WritingPartnerVoice.settingsNote(for: .slack)?.contains("lighter touch") == true, "voice note for Slack")
    // Learned rules list only what the partner has used (#313)
    var learned = WritingPartnerStats()
    check(!learned.hasUsed(.pronounI), "a new voice has used no rules")
    learned.kept(.pronounI)
    learned.undone(.contraction)
    check(learned.hasUsed(.pronounI) && learned.hasUsed(.contraction) && !learned.hasUsed(.sentenceCase), "kept and undone rules count as used")
}

// The rest of the document is untouched
expect("so i ", "Intro.\n\nSo I ", after: "Intro.\n\n")
expect("dont ", "Para one.\n\nDon't \n\nPara two.", after: "Para one.\n\n", suffix: "\n\nPara two.")

// What is shown as being checked
do {
    func checked(_ text: String, _ boundary: Int) -> String? {
        let document = MarkdownDocument.parse(text, flavor: .github)
        return PunctuateVoice.checkedRange(text: text, boundary: boundary, document: document).map { (text as NSString).substring(with: $0) }
    }
    check(checked("so i dont ", 9) == "dont", "the word before a space")
    check(checked("hello there\n", 11) == "hello there", "the line before a newline")
    check(checked("see `code` ", 10) == nil, "not code")
    check(checked("https://x.y/dont ", 16) == nil, "not a URL")
    check(checked("\n", 0) == nil && checked("a\n\n", 2) == nil, "not an empty line")
}

// Spelling, through the system spell checker (faked here)
do {
    let result = type("teh dog was there becuase i said so\n", spelling: fakeSpelling)
    check(result.text == "The dog was there because I said so.\n", "spelling: \(result.text)")
    check(result.rules.contains(.spelling), "spelling rule fired")
    check(type("becuase ", spelling: fakeSpelling).text == "Because ", "spelling, then a capital")
    check(type("see `becuase` ", spelling: fakeSpelling).text == "See `becuase` ", "no spelling in code")
    check(type("teh ", isActive: { $0 != .spelling }, spelling: fakeSpelling).text == "Teh ", "spelling off")
    check(type("ab ", spelling: { _, _, _ in "an" }).text == "Ab ", "no spelling for two-letter words")
    check(type("McDonlads ", spelling: { _, _, _ in "McDonalds" }).text == "McDonlads ", "no spelling for mixed case")
    check(type("hte ", spelling: { _, _, _ in "the end" }).text == "Hte ", "no corrections that split a word")
}

// Rules can be turned off
do {
    let result = type("so i dont ", isActive: { $0 != .contraction })
    check(result.text == "So I dont ", "contraction off: \(result.text)")
    check(result.rules == [.sentenceCase, .pronounI], "rules fired: \(result.rules)")
}

// Learning: undoing halves a rule's weight; two undos stop it; keeping raises it
do {
    var stats = WritingPartnerStats()
    check(stats.isActive(.contraction), "active at first")
    stats.undone(.contraction)
    check(stats.isActive(.contraction), "one undo keeps it")
    stats.undone(.contraction)
    check(!stats.isActive(.contraction), "two undos stop it")
    var kept = WritingPartnerStats()
    for _ in 0..<5 { kept.kept(.sentenceCase) }
    kept.undone(.sentenceCase)
    kept.undone(.sentenceCase)
    check(kept.isActive(.sentenceCase), "a kept rule survives two undos (weight \(kept.weight(.sentenceCase)))")
    let defaults = UserDefaults(suiteName: "swash-writing-partner-tests")!
    defaults.removePersistentDomain(forName: "swash-writing-partner-tests")
    kept.save(defaults)
    check(WritingPartnerStats.load(defaults) == kept, "stats round-trip")
    // Chat and prose learn separately (#105)
    var chatStats = WritingPartnerStats.load(defaults, voice: .chat)
    check(chatStats.isActive(.pronounI) && chatStats.isActive(.contraction), "chat stats start fresh")
    chatStats.undone(.pronounI)
    chatStats.undone(.pronounI)
    chatStats.save(defaults, flavor: .slack)
    check(!WritingPartnerStats.load(defaults, voice: .chat).isActive(.pronounI), "two undos in chat stop pronounI in chat")
    check(WritingPartnerStats.load(defaults, voice: .punctuate).isActive(.pronounI), "prose pronounI is unaffected by chat undos")
    check(WritingPartnerStats.load(defaults, flavor: .github) == kept, "prose stats unchanged after saving chat stats")
    check(WritingPartnerDefaults.mode(defaults) == .copyedit, "on (Copyedit) by default (#112, #229)")
    // Upgrades keep their setting (#112): earlier Swash keys with no mode stored mean the partner was off
    do {
        let suite = "swash-writing-partner-migration-tests"
        let fresh = UserDefaults(suiteName: suite)!
        fresh.removePersistentDomain(forName: suite)
        check(WritingPartnerDefaults.migrateExistingInstall(fresh) == .copyedit, "a new install is on, in Copyedit")
        fresh.removePersistentDomain(forName: suite)
        fresh.set(true, forKey: "SUHasLaunchedBefore")
        check(WritingPartnerDefaults.migrateExistingInstall(fresh) == .off && WritingPartnerDefaults.mode(fresh) == .off,
              "an upgrade with no mode stored stays off")
        fresh.set(WritingPartnerMode.ghostwrite.rawValue, forKey: WritingPartnerDefaults.mode)
        check(WritingPartnerDefaults.migrateExistingInstall(fresh) == .ghostwrite, "a later choice isn't migrated again")
        // Levels stored before #229: Automatically and Suggest both become Copyedit, and are rewritten
        for legacy in ["automatic", "suggest"] {
            fresh.removePersistentDomain(forName: suite)
            fresh.set(true, forKey: "SUHasLaunchedBefore")
            fresh.set(legacy, forKey: WritingPartnerDefaults.mode)
            check(WritingPartnerDefaults.migrateExistingInstall(fresh) == .copyedit
                    && fresh.string(forKey: WritingPartnerDefaults.mode) == "copyedit", "\(legacy) becomes Copyedit (#229)")
        }
        // The switches Settings no longer shows are cleared once (#229), so nothing stays off unseen
        fresh.removePersistentDomain(forName: suite)
        fresh.set(false, forKey: WritingPartnerDefaults.spelling)
        fresh.set(false, forKey: WritingPartnerDefaults.doubledWords)
        fresh.set(false, forKey: WritingPartnerDefaults.formattingKey(.formatTables))
        fresh.set(true, forKey: WritingPartnerDefaults.curlyQuotes)
        WritingPartnerDefaults.migrateExistingInstall(fresh)
        check(WritingPartnerDefaults.spelling(fresh) && WritingPartnerDefaults.isRuleEnabled(.doubledWords, fresh)
                && WritingPartnerDefaults.isRuleEnabled(.formatTables, fresh), "old rule switches are cleared on upgrade (#229)")
        check(WritingPartnerDefaults.curlyQuotes(fresh), "Curly quotes stays a choice (#229)")
        fresh.set(false, forKey: WritingPartnerDefaults.spelling)
        WritingPartnerDefaults.migrateExistingInstall(fresh)
        check(!WritingPartnerDefaults.spelling(fresh), "the switches are cleared only once")
        fresh.removePersistentDomain(forName: suite)
    }
    check(WritingPartnerMode(rawValue: "suggest") == .copyedit && WritingPartnerMode(rawValue: "automatic") == .copyedit
            && WritingPartnerMode(rawValue: "ghostwrite") == .ghostwrite && WritingPartnerMode(rawValue: "nonsense") == nil,
          "legacy levels read as Copyedit")
    check(WritingPartnerMode.allCases.map(\.title) == ["Off", "Copyedit", "Ghostwrite"], "level titles (#229)")
    check(WritingPartnerMode.copyedit.engagementMode == .copyedit && WritingPartnerMode.ghostwrite.engagementMode == .ghostwrite
            && WritingPartnerMode.off.engagementMode == nil, "each level's engagementMode")
    check(WritingPartnerDefaults.spelling(defaults), "spelling on by default")
    check(WritingPartnerDefaults.suggestions(UserDefaults(suiteName: "swash-suggestions-empty")!), "Suggestions is on by default (#229)")
    defaults.removePersistentDomain(forName: "swash-writing-partner-tests")
}

// The partner's cursor plays a fix as whole-word edits, left to right, each with its own rules (#878)
do {
    let old = "so its teh end" as NSString
    let new = "So it's the end." as NSString
    let marks = [
        PartnerMark(range: NSRange(location: 0, length: 2), rules: [.sentenceCase]),
        PartnerMark(range: NSRange(location: 3, length: 4), rules: [.contraction]),
        PartnerMark(range: NSRange(location: 8, length: 3), rules: [.spelling], spellingWord: "teh"),
        PartnerMark(range: NSRange(location: 15, length: 1), rules: [.terminalPunctuation]),
    ]
    let edits = PunctuateVoice.partnerEdits(from: old, to: new, marks: marks)
    check(edits.map(\.original) == ["so", "its", "teh", "end"], "whole words selected: \(edits.map(\.original))")
    check(edits.map(\.replacement) == ["So", "it's", "the", "end."], "whole words typed: \(edits.map(\.replacement))")
    check(edits.map(\.rules) == [[.sentenceCase], [.contraction], [.spelling], [.terminalPunctuation]], "rules per edit: \(edits.map(\.rules))")
    check(edits[2].spellingWords == ["teh"] && edits[0].spellingWords.isEmpty, "the spelling word goes with its edit")
    check(edits.map(\.range) == [NSRange(location: 0, length: 2), NSRange(location: 3, length: 3), NSRange(location: 7, length: 3),
                                  NSRange(location: 11, length: 3)], "ranges in the text before the fix: \(edits.map(\.range))")
    // Played left to right, each on the text the earlier ones left, they make the fixed text
    var text = old as String
    var shift = 0
    for edit in edits {
        let range = NSRange(location: edit.range.location + shift, length: edit.range.length)
        text = (text as NSString).replacingCharacters(in: range, with: edit.replacement)
        shift += (edit.replacement as NSString).length - edit.range.length
    }
    check(text == new as String, "edits replay to the fix: \(text)")
    // Two changes in one word are one edit
    let merged = PunctuateVoice.partnerEdits(from: "i dont" as NSString, to: "I don't" as NSString, marks: [])
    check(merged.map(\.replacement) == ["I", "don't"], "one edit per word: \(merged.map(\.replacement))")
    let both = PunctuateVoice.partnerEdits(from: "dont" as NSString, to: "Don't" as NSString,
                                           marks: [PartnerMark(range: NSRange(location: 0, length: 5), rules: [.contraction, .sentenceCase])])
    check(both.count == 1 && both[0].replacement == "Don't" && both[0].rules == [.contraction, .sentenceCase], "capital and apostrophe in one word")
}

// "ok" → "OK", "id like" → "I'd like", and a comma before "but" that starts a clause
expect("this is ok but for now id like to see what can be done to make it better\n",
       "This is OK, but for now I'd like to see what can be done to make it better.\n")
expect("ill be there soon ", "I'll be there soon ")
expect("I feel ill today ", "I feel ill today ")
expect("the id field is empty ", "The id field is empty ")
expect("I tried but it failed ", "I tried, but it failed ")
expect("it was cheap but good ", "It was cheap but good ")
expect("not red but blue ", "Not red but blue ")
expect("I have nothing but the best ", "I have nothing but the best ")
expect("It works, but it is slow ", "It works, but it is slow ")
expect("Ok so ", "Ok so ")


// MARK: - Writing Bandleader Tests (#101)

// 1. None provider
do {
    let none = NoneWritingBandleader()
    let req = JazzTextLeadRequest(paragraph: "Test paragraph", flavor: .gfm)
    let res = try await none.lead(request: req)
    check(res == nil, "None provider returns nil")
}

// 2. Pixerate provider mock network and schema contract
do {
    let sampleJSON = """
    {
      "genre": "poem",
      "palette": [
        {
          "voice": "punctuate",
          "strength": 0.0,
          "disabledRules": ["sentenceCase"]
        }
      ],
      "suggestions": [
        {
          "kind": "list",
          "range": { "start": 0, "end": 18 },
          "replacement": "- First\\n- Second\\n- Third",
          "why": "Three short lines sound like items"
        },
        {
          "kind": "heading",
          "range": { "start": 0, "end": 8 },
          "replacement": "## Overview",
          "why": "A short summary at the start of a section"
        }
      ],
      "why": "Detected poetic form"
    }
    """
    /// What the stub received. A class, because the @Sendable stub can't mutate captured locals
    /// (in top-level async code that crashed the runner).
    nonisolated final class Sent: @unchecked Sendable { var path: String?; var body: Data? }
    let sent = Sent()
    let bandleader = PixerateWritingBandleader(
        postHandler: { path, body in
            sent.path = path
            sent.body = body
            return sampleJSON.data(using: .utf8)!
        },
        teamIdProvider: { "team_mock_123" }
    )
    let req = JazzTextLeadRequest(
        paragraph: "First\nSecond\nThird",
        before: "Some header\n\n",
        after: "\n\nFollow up text",
        flavor: .gfm,
        voices: [.init(voice: .punctuate, strength: 1.0, kept: 5, undone: 1)]
    )
    let res = try await bandleader.lead(request: req)
    check(sent.path == "/api/agent/text-lead", "Pixerate bandleader posts to /api/agent/text-lead")
    check(sent.body != nil, "Pixerate bandleader sends request body")
    if let sentBody = sent.body, let decodedReq = try? JSONDecoder().decode(JazzTextLeadRequest.self, from: sentBody) {
        check(decodedReq.teamId == "team_mock_123", "Request includes teamId from provider")
        check(decodedReq.paragraph == "First\nSecond\nThird", "Request has paragraph")
        check(decodedReq.before == "Some header\n\n", "Request has before context")
        check(decodedReq.voices.first?.voice == .punctuate, "Request includes voices")
    } else {
        check(false, "Failed to decode sent request body")
    }

    check(res != nil, "Response decoded successfully")
    check(res?.genre == .poem, "Response has genre 'poem'")
    check(res?.suggestions.count == 2, "Response has 2 suggestions")
    check(res?.suggestions[0].kind == .list, "First suggestion is list")
    check(res?.suggestions[0].kind.title == "Make this a list", "Suggestion title derived from kind")
    check(res?.suggestions[0].promptTitle(replacing: "First\nSecond\nThird") == "Make this a list", "Plain lines prompt as Make this a list")
    check(res?.suggestions[0].promptTitle(replacing: "1. First\n\nSecond\n\n3. Third") == "Fix list", "Split list prompts as Fix list")
    check(res?.suggestions[0].promptTitle(replacing: "(1) First\n(2) Second") == "Fix list", "Broken marker list prompts as Fix list")
    check(res?.suggestions[1].kind == .heading, "Second suggestion is heading")
    check(res?.palette.first?.voice == .punctuate, "Palette voice is punctuate")
    check(res?.palette.first?.strength == 0.0, "Palette voice strength is 0.0")

    // The Basic plan (Pixerate Pro required) handled quietly
    let basicBandleader = PixerateWritingBandleader(postHandler: { _, _ in
        throw PixerateRefusal.subscriptionRequired
    })
    let basicRes = try await basicBandleader.lead(request: req)
    check(basicRes == nil, "The Basic plan (Pro required) returns nil quietly")

    // Rate limited (429) handled quietly
    let rateBandleader = PixerateWritingBandleader(postHandler: { _, _ in
        throw PixerateRefusal.rateLimited(until: Date().addingTimeInterval(60))
    })
    let rateRes = try await rateBandleader.lead(request: req)
    check(rateRes == nil, "Rate limited (429) returns nil quietly")

    // Signed out handled quietly
    let signoutBandleader = PixerateWritingBandleader(postHandler: { _, _ in
        throw PixerateRefusal.signedOut
    })
    let signoutRes = try await signoutBandleader.lead(request: req)
    check(signoutRes == nil, "Signed out returns nil quietly")

    // Feature off handled quietly
    let offBandleader = PixerateWritingBandleader(postHandler: { _, _ in
        throw PixerateRefusal.featureOff
    })
    let offRes = try await offBandleader.lead(request: req)
    check(offRes == nil, "Feature off returns nil quietly")
}

// 3. Pause detection on a manual clock
do {
    nonisolated final class PauseClock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }
    let clock = PauseClock()
    let detector = WritingPauseDetector(pauseDelay: 1.2, clock: { clock.now })

    // Initially, nothing pending
    check(detector.checkPause() == nil, "No pause on clean state")

    // Typing 'a' (no sentence end)
    detector.noteTyping(character: unichar(0x61), paragraph: "Hello world a", range: NSRange(location: 0, length: 13), caret: 13)
    check(!detector.isScheduled, "No pause scheduled after typing normal character 'a'")

    // Typing '.' (sentence end)
    detector.noteTyping(character: 0x2E, paragraph: "Hello world a.", range: NSRange(location: 0, length: 14), caret: 14)
    check(detector.isScheduled, "Pause is scheduled after typing period")

    // Advancing time before delay elapsed
    clock.advance(0.5)
    check(detector.checkPause() == nil, "No pause before 1.2s delay elapsed")

    // Typing 'b' keeps advancing deadline (backoff/debouncing)
    detector.noteTyping(character: unichar(0x62), paragraph: "Hello world a. b", range: NSRange(location: 0, length: 16), caret: 16)
    clock.advance(0.8)
    check(detector.checkPause() == nil, "No pause while person keeps typing within backoff window")

    // Typing '!' (sentence end)
    detector.noteTyping(character: 0x21, paragraph: "Hello world a. b!", range: NSRange(location: 0, length: 17), caret: 17)
    clock.advance(1.3)
    let pause = detector.checkPause()
    check(pause != nil, "Pause triggers after sentence end and 1.2s delay")
    check(pause?.paragraph == "Hello world a. b!", "Pause returns correct paragraph")

    // Second check immediately or after same paragraph revision returns nil (memoized)
    detector.noteTyping(character: 0x21, paragraph: "Hello world a. b!", range: NSRange(location: 0, length: 17), caret: 17)
    clock.advance(1.3)
    check(detector.checkPause() == nil, "At most one request per paragraph revision")

    // Leaving paragraph triggers immediate pause check
    detector.noteLeftParagraph(oldParagraph: "New paragraph left behind.", oldRange: NSRange(location: 0, length: 26))
    let leftPause = detector.checkPause()
    check(leftPause != nil, "Leaving paragraph triggers pause check")
    check(leftPause?.paragraph == "New paragraph left behind.", "Pause returns left paragraph")
}

// 4. Bandleader context extractor privacy tests
do {
    let doc = """
    # Intro

    This is the first paragraph.

    ```swift
    let secret = "private code"
    ```

    A regular paragraph with the caret inside.

    $$
    e = mc^2
    $$

    | Name | Value |
    | --- | --- |
    | A | 1 |

    Concluding paragraph.
    """

    // Caret inside normal paragraph: "A regular paragraph with the caret inside."
    let normalLoc = (doc as NSString).range(of: "caret inside").location
    let req = BandleaderContextExtractor.extract(from: doc, caret: normalLoc, flavor: .github)
    check(req != nil, "Context extracted for normal paragraph")
    check(req?.paragraph == "A regular paragraph with the caret inside.", "Extracts exact paragraph: \(req?.paragraph ?? "")")
    check(!(req?.before?.contains("private code") ?? true), "Leaves out fenced code from contextBefore")
    check(!(req?.after?.contains("e = mc^2") ?? true), "Leaves out display math from contextAfter")
    check(!(req?.after?.contains("| Name | Value |") ?? true), "Leaves out tables from contextAfter")

    // Caret inside code block: returns nil
    let codeLoc = (doc as NSString).range(of: "private code").location
    let codeReq = BandleaderContextExtractor.extract(from: doc, caret: codeLoc, flavor: .github)
    check(codeReq == nil, "Returns nil when caret is inside a code block")

    // Caret inside display math: returns nil
    let mathLoc = (doc as NSString).range(of: "mc^2").location
    let mathReq = BandleaderContextExtractor.extract(from: doc, caret: mathLoc, flavor: .github)
    check(mathReq == nil, "Returns nil when caret is inside display math")

    // Caret inside table: returns nil
    let tableLoc = (doc as NSString).range(of: "| Name |").location
    let tableReq = BandleaderContextExtractor.extract(from: doc, caret: tableLoc, flavor: .github)
    check(tableReq == nil, "Returns nil when caret is inside a table")

    // Document length limit: never sends whole document
    let hugeDoc = String(repeating: "Line of text.\n\n", count: 500)
    let midLoc = hugeDoc.count / 2
    let hugeReq = BandleaderContextExtractor.extract(from: hugeDoc, caret: midLoc, flavor: .github)
    check(hugeReq != nil, "Extracts context from large doc")
    check((hugeReq?.before?.count ?? 0) <= 2000, "Context before capped at 2000 chars")
    check((hugeReq?.after?.count ?? 0) <= 2000, "Context after capped at 2000 chars")

    // Split-list grouping across stray blank lines (SWA-83)
    let splitDoc = """
    # Heading

    Introductory prose paragraph.

    1. First

    Second

    3. Third

    Concluding prose paragraph.
    """
    let splitFirstLoc = (splitDoc as NSString).range(of: "First").location
    let splitMidLoc = (splitDoc as NSString).range(of: "Second").location
    let splitThirdLoc = (splitDoc as NSString).range(of: "Third").location
    let splitFromFirst = BandleaderContextExtractor.extract(from: splitDoc, caret: splitFirstLoc, flavor: .github)
    let splitFromMid = BandleaderContextExtractor.extract(from: splitDoc, caret: splitMidLoc, flavor: .github)
    let splitFromThird = BandleaderContextExtractor.extract(from: splitDoc, caret: splitThirdLoc, flavor: .github)
    let expectedSplit = "1. First\n\nSecond\n\n3. Third"
    check(splitFromFirst?.paragraph == expectedSplit, "Groups split list from first item: \(splitFromFirst?.paragraph ?? "nil")")
    check(splitFromMid?.paragraph == expectedSplit, "Groups split list from unmarked middle item: \(splitFromMid?.paragraph ?? "nil")")
    check(splitFromThird?.paragraph == expectedSplit, "Groups split list from last item: \(splitFromThird?.paragraph ?? "nil")")
    check(splitFromFirst?.before?.contains("Introductory prose paragraph.") == true, "Before context keeps intro outside split list")
    check(splitFromFirst?.after?.contains("Concluding prose paragraph.") == true, "After context keeps conclusion outside split list")

    let parenDoc = "(1) First\n\n(2) Second"
    let parenReq = BandleaderContextExtractor.extract(from: parenDoc, caret: 2, flavor: .github)
    check(parenReq?.paragraph == parenDoc, "Groups non-CommonMark (1)/(2) split list items")

    let strayBulletDoc = "- Apples\n- Oranges\n\n- Bananas"
    let strayBulletReq = BandleaderContextExtractor.extract(from: strayBulletDoc, caret: 4, flavor: .github)
    check(strayBulletReq?.paragraph == strayBulletDoc, "Groups bullet list split by blank line")

    let separatedListsDoc = """
    - Item one.

    This is a completely separate prose sentence explaining the next section.

    - Another item.
    """
    let sepLoc = (separatedListsDoc as NSString).range(of: "Item one").location
    let sepReq = BandleaderContextExtractor.extract(from: separatedListsDoc, caret: sepLoc, flavor: .github)
    check(sepReq?.paragraph == "- Item one.", "Does not bridge two lists separated by full prose sentence")
}

// 5. Paragraph voice settings tests
do {
    let poemResp = JazzTextLeadResponse(
        genre: .poem,
        palette: [],
        suggestions: [],
        why: "Poetic lines"
    )
    let poemSettings = ParagraphVoiceSettings.from(response: poemResp, paragraphRange: NSRange(location: 0, length: 10))
    check(poemSettings.genre == .poem, "Genre is poem")
    check(poemSettings.isPunctuateDisabled == true, "Poem disables auto-punctuation")

    let customVoiceResp = JazzTextLeadResponse(
        genre: .prose,
        palette: [
            .init(voice: .punctuate, strength: 1.0, disabledRules: ["sentenceCase"])
        ],
        suggestions: [],
        why: "Standard prose"
    )
    let customSettings = ParagraphVoiceSettings.from(response: customVoiceResp, paragraphRange: NSRange(location: 0, length: 10))
    check(customSettings.genre == .prose, "Genre is prose")
    check(customSettings.isPunctuateDisabled == false, "Punctuate is enabled for prose")
    check(customSettings.disabledRules.contains(.sentenceCase), "Disabled rules include sentenceCase")

    // "clause-comma" turns off every clause comma, not only the one before "but"
    let clauseCommaResp = JazzTextLeadResponse(
        genre: .prose,
        palette: [.init(voice: .punctuate, strength: 1.0, disabledRules: ["clause-comma"])],
        suggestions: [],
        why: "Long flowing sentences"
    )
    let clauseCommaSettings = ParagraphVoiceSettings.from(response: clauseCommaResp, paragraphRange: NSRange(location: 0, length: 10))
    check(clauseCommaSettings.disabledRules.isSuperset(of: [.clauseComma, .clauseCommaAnd, .clauseCommaOr, .clauseCommaSo, .clauseCommaYet, .clauseCommaFor]),
          "clause-comma disables the comma before every conjunction")

    // An unchanged answer keeps the paragraph's settings, following it as it grows (Pixerate/pixerate#858)
    let grown = ParagraphVoiceSettings.keeping(poemSettings, for: NSRange(location: 0, length: 24))
    check(grown?.genre == .poem && grown?.isPunctuateDisabled == true, "Unchanged keeps the poem's settings")
    check(grown?.paragraphRange == NSRange(location: 0, length: 24), "Kept settings follow the grown paragraph")
    check(ParagraphVoiceSettings.keeping(poemSettings, for: NSRange(location: 40, length: 12)) == nil,
          "Another paragraph's settings aren't kept for this one")
    check(ParagraphVoiceSettings.keeping(nil, for: NSRange(location: 0, length: 10)) == nil, "No settings, nothing kept")
}

// 5b. Unchanged answers on the wire (Pixerate/pixerate#858)
do {
    let req = JazzTextLeadRequest(paragraph: "roses are red", acceptsUnchanged: true)
    let reqJSON = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(req))) as? [String: Any]
    check(reqJSON?["acceptsUnchanged"] as? Bool == true, "Request sends acceptsUnchanged when set")
    let legacyReqJSON = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(JazzTextLeadRequest(paragraph: "x")))) as? [String: Any]
    check(legacyReqJSON?["acceptsUnchanged"] == nil, "Request leaves acceptsUnchanged out when unset")

    let unchangedJSON = #"{"genre":"prose","palette":[],"suggestions":[],"why":"","unchanged":true}"#
    let unchanged = try? JSONDecoder().decode(JazzTextLeadResponse.self, from: Data(unchangedJSON.utf8))
    check(unchanged?.unchanged == true, "Response decodes unchanged")
    let fullJSON = #"{"genre":"poem","palette":[{"voice":"punctuate","strength":0}],"why":"Poem"}"#
    let full = try? JSONDecoder().decode(JazzTextLeadResponse.self, from: Data(fullJSON.utf8))
    check(full?.unchanged == false, "A response without the marker is applied as usual")
    let reencoded = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(full!))) as? [String: Any]
    check(reencoded?["unchanged"] == nil, "unchanged is only encoded when true")
}

// 6. Session memory tests
do {
    let memory = BandleaderSessionMemory()
    let suggestion = JazzTextSuggestion(
        kind: .list,
        range: .init(start: 0, end: 10),
        replacement: "- A\n- B",
        why: "Three items"
    )
    let paragraph = "Item A\nItem B"
    check(!memory.isDismissed(suggestion: suggestion, in: paragraph), "Suggestion not dismissed initially")
    memory.dismiss(suggestion: suggestion, in: paragraph)
    check(memory.isDismissed(suggestion: suggestion, in: paragraph), "Suggestion is dismissed after record")

    // Another paragraph is not affected
    check(!memory.isDismissed(suggestion: suggestion, in: "Different text"), "Dismissal is scoped to paragraph content")
}

// An undone fix isn't a word the person chose to keep: it can still be marked, to learn or fix.
// Dismissing (Keep as Written) does keep it for the session.
do {
    let memory = BandleaderSessionMemory()
    memory.recordFeedback(JazzTextFeedbackItem(suggestionId: "s1", kind: .spelling, outcome: .undone,
                                               original: "teh", replacement: "the"))
    check(!memory.isKnownWord("teh"), "undoing a fix doesn't learn the word")
    check(memory.isWordReplacementDismissed(original: "teh", replacement: "the"), "an undone fix isn't made again")
    memory.recordFeedback(JazzTextFeedbackItem(suggestionId: "s2", kind: .spelling, outcome: .dismissed,
                                               original: "kat", replacement: "cat"))
    check(memory.isKnownWord("kat"), "dismissing a fix keeps the word for the session")
}

// Typography (#104): curly quotes (a switch, off by default), dashes and ellipses (learned), from the editor's checks
do {
    let all: (PunctuationRule) -> Bool = { _ in true }
    check(type("dont say \"no\" -- it works... ", isActive: all).text == "Don’t say “no” – it works… ", "typography on: \(type("dont say \"no\" -- it works... ", isActive: all).text)")
    check(type("dont say \"no\" -- it works... ").text == "Don't say \"no\" -- it works... ", "typography off by default")
    check(type("see `don't` and --flag ", isActive: all).text == "See `don't` and --flag ", "no typography in code or on a --flag")
    check(type("it works--mostly ", isActive: all).text == "It works—mostly ", "-- between words is an em dash")
    check(type("it works -- mostly ", isActive: all).text == "It works – mostly ", "a spaced -- is an en dash")
    let rules = type("dont say \"no\" ", isActive: all).rules
    check(rules.contains(.curlyQuotes) && rules.contains(.contraction), "curly quotes is its own rule: \(rules)")
    let defaults = UserDefaults(suiteName: "swash-typography-tests")!
    defaults.removePersistentDomain(forName: "swash-typography-tests")
    check(!WritingPartnerDefaults.curlyQuotes(defaults) && !WritingPartnerDefaults.isRuleEnabled(.curlyQuotes, defaults), "curly quotes off unless turned on")
    check(WritingPartnerDefaults.isRuleEnabled(.dashes, defaults) && WritingPartnerDefaults.isRuleEnabled(.ellipses, defaults), "dashes and ellipses are on, and learned like other rules")
    defaults.set(true, forKey: WritingPartnerDefaults.curlyQuotes)
    check(WritingPartnerDefaults.isRuleEnabled(.curlyQuotes, defaults), "the curly quotes switch turns it on")
    defaults.removePersistentDomain(forName: "swash-typography-tests")
}

// 7. OnDeviceWritingBandleader tests with stubbed model (#102)
do {
    // 7.1 Schema validation with stubbed model generator
    let stubbedResponse = JazzTextLeadResponse(
        genre: .technical,
        palette: [
            JazzTextVoice(voice: .smartTypography, strength: 0.8),
            JazzTextVoice(voice: .punctuate, strength: 1.0, disabledRules: ["clauseComma"])
        ],
        suggestions: [
            JazzTextSuggestion(
                kind: .heading,
                range: JazzTextRange(start: 0, end: 12),
                replacement: "### Overview",
                why: "Convert short introductory phrase into subhead"
            ),
            JazzTextSuggestion(
                kind: .alert,
                range: JazzTextRange(start: 14, end: 50),
                replacement: "> [!NOTE]\n> Ensure permissions are granted.",
                why: "Convert note sentence into standard GFM alert"
            )
        ],
        why: "Detected technical documentation with note",
        fuelBalance: nil
    )

    final class OnDeviceCapture: @unchecked Sendable {
        nonisolated(unsafe) static var receivedRequest: JazzTextLeadRequest?
    }

    let onDeviceLeader = OnDeviceWritingBandleader(
        customGenerator: { req in
            OnDeviceCapture.receivedRequest = req
            return stubbedResponse
        },
        timeoutSeconds: 2.0
    )

    let testReq = JazzTextLeadRequest(
        paragraph: "Overview now\nNote: Ensure permissions are granted.",
        before: "# Setup\n\n",
        after: "\n\nNext steps follow.",
        flavor: .gfm,
        voices: [.init(voice: .punctuate, strength: 1.0, kept: 2, undone: 0)]
    )

    let res = try await onDeviceLeader.lead(request: testReq)
    check(res != nil, "OnDevice leader returns response via stubbed generator")
    check(OnDeviceCapture.receivedRequest?.paragraph == testReq.paragraph, "OnDevice received correct paragraph")
    check(OnDeviceCapture.receivedRequest?.flavor == .gfm, "OnDevice received correct flavor")
    check(res?.genre == .technical, "OnDevice response genre is technical")
    check(res?.fuelBalance == nil, "OnDevice provider never uses Fuel (fuelBalance is nil)")
    check(res?.palette.count == 2, "OnDevice palette contains 2 voices")
    check(res?.palette.first?.voice == .smartTypography, "Palette voice is smartTypography")
    check(res?.palette.last?.disabledRules == ["clauseComma"], "Palette disabled rules preserved")
    check(res?.suggestions.count == 2, "OnDevice suggestions has 2 items")
    check(res?.suggestions.first?.kind == .heading, "First suggestion is heading")
    check(res?.suggestions.first?.replacement == "### Overview", "First suggestion replacement matches")
    check(res?.suggestions.last?.kind == .alert, "Second suggestion is alert")
    check(res?.why == "Detected technical documentation with note", "OnDevice why explanation matches")

    // 7.2 Guided generation mirror types schema validation
    #if canImport(FoundationModels)
    if #available(macOS 26.0, *) {
        let mirrorResponse = OnDeviceLeadResponse(
            genre: .prose,
            palette: [
                OnDeviceVoice(voice: .punctuate, strength: 1.0, disabledRules: nil)
            ],
            suggestions: [
                OnDeviceSuggestion(
                    kind: .heading,
                    range: OnDeviceRange(start: 0, end: 20),
                    replacement: "## In the beginning",
                    why: "Looks like a heading"
                )
            ],
            why: "Literary prose opening"
        )
        let converted = mirrorResponse.toJazzTextLeadResponse
        check(converted.genre == .prose, "Mirror type genre converts to JazzTextGenre")
        check(converted.palette.first?.voice == .punctuate, "Mirror type voice converts to JazzTextVoiceId")
        check(converted.suggestions.first?.kind == .heading, "Mirror type suggestion converts to JazzTextSuggestionKind")
        check(OnDeviceSuggestionKind.allCases == [.list, .heading], "On device: only simple structure hints (#102)")
        check(converted.suggestions.first?.range.start == 0 && converted.suggestions.first?.range.end == 20, "Mirror range converts accurately")
        check(converted.fuelBalance == nil, "Mirror conversion has nil fuelBalance")
    }
    #endif

    // 7.3 Timeout / skip pause handling
    let timeoutSimulatingLeader = OnDeviceWritingBandleader(
        customGenerator: { _ in
            // Simulates model timeout or guardrail refusal returning nil quietly
            return nil
        }
    )
    let timedOutRes = try await timeoutSimulatingLeader.lead(request: testReq)
    check(timedOutRes == nil, "Timeout or refusal returns nil quietly (skips pause)")

    // 7.4 Settings availability helper
    let status = OnDeviceBandleaderAvailability.currentStatus
    let msg = OnDeviceBandleaderAvailability.statusMessage
    check(msg != nil, "Availability helper produces descriptive status message: \(msg ?? "")")
    if #available(macOS 26.0, *) {
        // macOS 26+ environment
        check(status == .available || status != .unsupportedOS, "On macOS 26+, status reflects system availability")
    } else {
        check(status == .unsupportedOS, "Pre-macOS 26 returns unsupportedOS")
        check(msg?.contains("macOS 26") == true, "Status message mentions macOS 26 or later")
        check(!OnDeviceBandleaderAvailability.isAvailable, "Pre-macOS 26 isAvailable is false")
    }
}

// 8. Eval Comparison Suite: Strip-and-Restore and Structural Suggestions (Pixerate vs OnDevice) (#102)
do {
    // Strip-and-Restore Eval:
    // Markdown text has its markdown formatting stripped. The bandleader is evaluated on whether
    // its structural suggestions successfully propose the restoration of the stripped markdown.
    struct EvalSample {
        let name: String
        let originalMarkdown: String
        let strippedRawText: String
        let expectedKind: JazzTextSuggestionKind
        let expectedReplacementPrefix: String
    }

    let evalSamples: [EvalSample] = [
        EvalSample(
            name: "Unordered List",
            originalMarkdown: "- Apples\n- Oranges\n- Bananas",
            strippedRawText: "Apples\nOranges\nBananas",
            expectedKind: .list,
            expectedReplacementPrefix: "- Apples"
        ),
        EvalSample(
            name: "Heading 2",
            originalMarkdown: "## Architectural Overview",
            strippedRawText: "Architectural Overview",
            expectedKind: .heading,
            expectedReplacementPrefix: "## "
        ),
        EvalSample(
            name: "Block Quote",
            originalMarkdown: "> Simplicity is prerequisite for reliability.",
            strippedRawText: "Simplicity is prerequisite for reliability.",
            expectedKind: .quote,
            expectedReplacementPrefix: "> "
        ),
        EvalSample(
            name: "Alert / Callout",
            originalMarkdown: "> [!WARNING]\n> Deprecated API: migrate to v2.",
            strippedRawText: "Warning: Deprecated API: migrate to v2.",
            expectedKind: .alert,
            expectedReplacementPrefix: "> [!WARNING]"
        ),
        EvalSample(
            name: "Display Math",
            originalMarkdown: "$$\nE = mc^2\n$$",
            strippedRawText: "E = mc^2",
            expectedKind: .math,
            expectedReplacementPrefix: "$$"
        )
    ]

    // Generator function for mock eval: behaves consistently for both Pixerate and OnDevice models
    let generateEvalResponse: @Sendable (JazzTextLeadRequest) -> JazzTextLeadResponse = { req in
        let text = req.paragraph
        if text.contains("\n") && text.components(separatedBy: "\n").count >= 3 {
            let items = text.components(separatedBy: "\n").map { "- \($0)" }.joined(separator: "\n")
            return JazzTextLeadResponse(
                genre: .list,
                palette: [JazzTextVoice(voice: .punctuate, strength: 0.5)],
                suggestions: [
                    JazzTextSuggestion(
                        kind: .list,
                        range: JazzTextRange(start: 0, end: text.utf16.count),
                        replacement: items,
                        why: "Series of lines formatted as list"
                    )
                ],
                why: "List structure detected"
            )
        } else if text.lowercased().hasPrefix("warning:") {
            return JazzTextLeadResponse(
                genre: .technical,
                palette: [JazzTextVoice(voice: .punctuate, strength: 1.0)],
                suggestions: [
                    JazzTextSuggestion(
                        kind: .alert,
                        range: JazzTextRange(start: 0, end: text.utf16.count),
                        replacement: "> [!WARNING]\n> " + text.dropFirst("warning:".count).trimmingCharacters(in: .whitespaces),
                        why: "Warning callout formatted as alert"
                    )
                ],
                why: "Alert syntax detected"
            )
        } else if text.contains("=") && text.contains("^") {
            return JazzTextLeadResponse(
                genre: .technical,
                palette: [JazzTextVoice(voice: .punctuate, strength: 0.0)],
                suggestions: [
                    JazzTextSuggestion(
                        kind: .math,
                        range: JazzTextRange(start: 0, end: text.utf16.count),
                        replacement: "$$\n\(text)\n$$",
                        why: "Mathematical equation formatted as display math"
                    )
                ],
                why: "Math detected"
            )
        } else if text.contains("reliability") {
            return JazzTextLeadResponse(
                genre: .prose,
                palette: [JazzTextVoice(voice: .punctuate, strength: 1.0)],
                suggestions: [
                    JazzTextSuggestion(
                        kind: .quote,
                        range: JazzTextRange(start: 0, end: text.utf16.count),
                        replacement: "> \(text)",
                        why: "Aphorism formatted as block quote"
                    )
                ],
                why: "Quote detected"
            )
        } else {
            return JazzTextLeadResponse(
                genre: .heading,
                palette: [JazzTextVoice(voice: .punctuate, strength: 0.0)],
                suggestions: [
                    JazzTextSuggestion(
                        kind: .heading,
                        range: JazzTextRange(start: 0, end: text.utf16.count),
                        replacement: "## \(text)",
                        why: "Title phrase formatted as heading"
                    )
                ],
                why: "Section title detected"
            )
        }
    }

    // Set up Pixerate provider and OnDevice provider with corresponding mock backends
    let pixerateEvalLeader = PixerateWritingBandleader(
        postHandler: { _, body in
            let req = try JSONDecoder().decode(JazzTextLeadRequest.self, from: body)
            let res = generateEvalResponse(req)
            return try JSONEncoder().encode(res)
        }
    )

    let onDeviceEvalLeader = OnDeviceWritingBandleader(
        customGenerator: { req in
            return generateEvalResponse(req)
        }
    )

    // Run Strip-and-Restore and Structural Comparison
    for sample in evalSamples {
        let req = JazzTextLeadRequest(paragraph: sample.strippedRawText, flavor: .gfm)

        let pixRes = try await pixerateEvalLeader.lead(request: req)
        let onDeviceRes = try await onDeviceEvalLeader.lead(request: req)

        check(pixRes != nil, "Pixerate returned eval response for '\(sample.name)'")
        check(onDeviceRes != nil, "OnDevice returned eval response for '\(sample.name)'")

        // Schema equivalence check between providers
        check(pixRes?.genre == onDeviceRes?.genre, "Genre matches between Pixerate and OnDevice for '\(sample.name)'")
        check(pixRes?.suggestions.count == onDeviceRes?.suggestions.count, "Suggestion counts match for '\(sample.name)'")

        let pixSugg = pixRes?.suggestions.first
        let onDeviceSugg = onDeviceRes?.suggestions.first

        check(pixSugg?.kind == sample.expectedKind, "Pixerate restored expected kind '\(sample.expectedKind)'")
        check(onDeviceSugg?.kind == sample.expectedKind, "OnDevice restored expected kind '\(sample.expectedKind)'")

        check(pixSugg?.replacement.hasPrefix(sample.expectedReplacementPrefix) == true,
              "Pixerate replacement has expected prefix '\(sample.expectedReplacementPrefix)'")
        check(onDeviceSugg?.replacement.hasPrefix(sample.expectedReplacementPrefix) == true,
              "OnDevice replacement has expected prefix '\(sample.expectedReplacementPrefix)'")

        check(pixSugg?.range == onDeviceSugg?.range, "Range matches between providers for '\(sample.name)'")
    }
}

// Quick Note tidy-up (#108): the tidy-up comes from Pixerate (stubbed here with fixed answers); Swash
// proposes it on pause or save, previews it, applies it as one undo step, or leaves the note alone
do {
    nonisolated final class ManualClock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }
    /// A server that tidies the notes it knows (by their whole text) and leaves others alone.
    func server(_ tidied: [String: String]) -> StubWritingBandleader {
        StubWritingBandleader { request in
            guard let result = tidied[request.paragraph] else { return nil }
            return JazzTextLeadResponse(
                genre: .notes, palette: [],
                suggestions: [JazzTextSuggestion(kind: .list, range: JazzTextRange(start: 0, end: (request.paragraph as NSString).length),
                                                 replacement: result, why: "Tidy")],
                why: "A rough note")
        }
    }

    let defaults = UserDefaults(suiteName: "swash-quick-note-tidy-tests")!
    defaults.removePersistentDomain(forName: "swash-quick-note-tidy-tests")

    // 1. Settings: on by default, and it can be turned off on its own
    check(WritingPartnerDefaults.quickNoteTidy(defaults), "Quick Note tidy-up is on by default")
    defaults.set(false, forKey: WritingPartnerDefaults.quickNoteTidy)
    check(!WritingPartnerDefaults.quickNoteTidy(defaults), "Quick Note tidy-up can be turned off")
    defaults.removeObject(forKey: WritingPartnerDefaults.quickNoteTidy)

    // 2. Without Pixerate there's no tidy-up: no local rules (the subscription's, #61)
    check(WritingBandleaderFactory.currentBandleader() is NoneWritingBandleader, "No Pixerate, no tidy-up")

    // 3. The proposal and its diff preview
    let rough = "launch checklist\nbuy coffee"
    let tidy = "# Launch checklist\n- [ ] Buy coffee"
    let response = JazzTextLeadResponse(genre: .notes, palette: [],
                                        suggestions: [JazzTextSuggestion(kind: .list, range: JazzTextRange(start: 0, end: (rough as NSString).length), replacement: tidy, why: "Tidy")],
                                        why: "")
    if let proposal = QuickNoteTidyProposal.from(originalText: rough, response: response) {
        check(proposal.tidiedText == tidy, "The proposal applies the server's suggestion: \(proposal.tidiedText)")
        check(proposal.diff.filter { $0.kind != .inserted }.map(\.text).joined() == rough, "The diff reconstructs the note")
        check(proposal.diff.filter { $0.kind != .removed }.map(\.text).joined() == tidy, "The diff reconstructs the tidied note")
    } else {
        check(false, "Expected a proposal")
    }

    // 4. Pause: shown, never applied silently; accept is one undo step
    let clock = ManualClock()
    let note = "sprint notes\nbuy milk\ncall alex at 4pm"
    let tidied = "# Sprint notes\n- [ ] Buy milk\n- [ ] Call alex at 4:00 PM"
    let stub = server([note: tidied])
    let session = QuickNoteTidySession(bandleader: stub, defaults: defaults, pauseDelay: 1.2, clock: { clock.now })
    session.type("sprint notes\nbuy milk")
    clock.advance(0.6)
    check(await session.checkPause() == nil, "No proposal before the pause")
    session.type(note)
    clock.advance(0.8)
    check(await session.checkPause() == nil, "Typing backs off the pause")
    clock.advance(0.5)
    check(await session.checkPause() != nil && session.proposal != nil, "A pause brings a proposal")
    check(stub.requests.count == 1, "Pixerate is asked once")
    check(session.text == note, "The proposal is shown, never applied silently")
    session.acceptProposal()
    check(session.proposal == nil && session.text == tidied, "Accept applies the tidy-up: \(session.text)")
    check(session.canUndo && session.undoActionName == WritingPartnerDefaults.tidyActionName, "Accept is one Tidy undo step")
    session.undo()
    check(session.text == note, "One undo takes the whole tidy-up back")
    check(session.canUndo && session.undoActionName == "Typing", "The typing before it is its own step")
    session.redo()
    check(session.text == tidied, "One redo puts it back")

    // 5. Save: a proposal first; dismiss leaves the note alone and doesn't ask again
    let untidied = "todo: send invoice\nreview pr at 2pm"
    let saveStub = server([untidied: "- [ ] Send invoice\n- [ ] Review PR at 2:00 PM"])
    var created: [String] = []
    let saveSession = QuickNoteTidySession(bandleader: saveStub, defaults: defaults, pauseDelay: 1.2, clock: { clock.now })
    saveSession.onCreate = { created.append($0) }
    saveSession.type(untidied)
    check(!(await saveSession.save(.createDocument)) && created.isEmpty && saveSession.proposal != nil, "Save shows the proposal before saving")
    saveSession.dismissProposal()
    check(saveSession.proposal == nil && saveSession.text == untidied, "Dismiss leaves the note alone")
    check(saveSession.undoActionName != WritingPartnerDefaults.tidyActionName, "Dismiss adds no Tidy step")
    check(await saveSession.save(.createDocument) && created == [untidied], "Saving again keeps the note as it was")
    check(saveStub.requests.count == 1, "A dismissed note isn't sent again")

    // 6. Save after accept appends the tidied note
    var appended: [String] = []
    let appendSession = QuickNoteTidySession(bandleader: server(["first item\nsecond item": "- First item\n- Second item"]), defaults: defaults,
                                             pauseDelay: 1.2, clock: { clock.now })
    appendSession.onAppend = { appended.append($0) }
    appendSession.type("first item\nsecond item")
    check(!(await appendSession.save(.appendToTarget)) && appendSession.proposal != nil, "Append save shows the proposal")
    appendSession.acceptProposal()
    check(await appendSession.save(.appendToTarget) && appended == ["- First item\n- Second item"], "Append saves the tidied note")

    // 7. Off in Settings: pause and save never ask Pixerate
    defaults.set(false, forKey: WritingPartnerDefaults.quickNoteTidy)
    let offStub = server([:])
    var createdOff: [String] = []
    let offSession = QuickNoteTidySession(bandleader: offStub, defaults: defaults, pauseDelay: 1.2, clock: { clock.now })
    offSession.onCreate = { createdOff.append($0) }
    offSession.type("todo: buy milk")
    clock.advance(2.0)
    check(await offSession.checkPause() == nil, "No tidy-up on pause when it's off")
    check(await offSession.save(.createDocument) && createdOff == ["todo: buy milk"], "Save goes straight through when it's off")
    check(offStub.requests.isEmpty, "Pixerate is never asked when it's off")

    // 8. Draft persistence across session re-creation and clear (SWA-51)
    let persistenceSuite = "swash-quick-note-draft-tests"
    let draftDefaults = UserDefaults(suiteName: persistenceSuite)!
    draftDefaults.removePersistentDomain(forName: persistenceSuite)

    let draftKey = QuickNoteTidySession.draftDefaultsKey
    check(draftDefaults.string(forKey: draftKey) == nil, "Draft defaults start empty")

    // Typing persists to UserDefaults
    let note1 = QuickNoteTidySession(bandleader: offStub, defaults: draftDefaults)
    check(note1.text.isEmpty, "New session with empty defaults has empty text")
    note1.type("First line of draft\nSecond line")
    check(note1.text == "First line of draft\nSecond line", "Session text updated")
    check(draftDefaults.string(forKey: draftKey) == "First line of draft\nSecond line", "Draft text persisted to UserDefaults")

    // Recreating session restores draft
    let note2 = QuickNoteTidySession(bandleader: offStub, defaults: draftDefaults)
    check(note2.text == "First line of draft\nSecond line", "Recreated session restores draft from UserDefaults")

    // Accepting tidy-up proposal updates persisted draft
    let tidyProposalText = "# First line of draft\n- Second line"
    let tidyStub = server(["First line of draft\nSecond line": tidyProposalText])
    let tidySession = QuickNoteTidySession(bandleader: tidyStub, defaults: draftDefaults, pauseDelay: 1.2, clock: { clock.now })
    check(tidySession.text == "First line of draft\nSecond line", "Session restored existing draft")
    _ = await tidySession.triggerPause()
    check(tidySession.proposal != nil, "Proposal generated for draft")
    tidySession.acceptProposal()
    check(tidySession.text == tidyProposalText, "Draft text updated after accept")
    check(draftDefaults.string(forKey: draftKey) == tidyProposalText, "Persisted draft updated after accepting proposal")

    // Undo restores previous text and updates persisted draft
    tidySession.undo()
    check(tidySession.text == "First line of draft\nSecond line", "Undo reverts text")
    check(draftDefaults.string(forKey: draftKey) == "First line of draft\nSecond line", "Undo updates persisted draft in UserDefaults")

    // Redo reapplies tidy and updates persisted draft
    tidySession.redo()
    check(tidySession.text == tidyProposalText, "Redo reapplies tidied text")
    check(draftDefaults.string(forKey: draftKey) == tidyProposalText, "Redo updates persisted draft in UserDefaults")

    // clear() empties text and removes draft from UserDefaults
    tidySession.clear()
    check(tidySession.text.isEmpty, "clear() empties session text")
    check(draftDefaults.string(forKey: draftKey) == nil, "clear() removes draft from UserDefaults")

    // Recreating session after clear starts empty
    let note3 = QuickNoteTidySession(bandleader: offStub, defaults: draftDefaults)
    check(note3.text.isEmpty, "Session after clear starts empty")

    // Emptying draft by typing empty string removes draft key
    note3.type("Temporary thought")
    check(draftDefaults.string(forKey: draftKey) == "Temporary thought", "Temporary thought persisted")
    note3.type("")
    check(draftDefaults.string(forKey: draftKey) == nil, "Emptying text removes key from UserDefaults")

    // draftKey: nil disables persistence
    let noPersistSession = QuickNoteTidySession(bandleader: offStub, defaults: draftDefaults, draftKey: nil)
    noPersistSession.type("Should not persist")
    check(draftDefaults.string(forKey: draftKey) == nil, "draftKey: nil does not write to defaults")

    draftDefaults.removePersistentDomain(forName: persistenceSuite)
    defaults.removePersistentDomain(forName: "swash-quick-note-tidy-tests")
}

// MARK: - Grammar Voice Tests (#111)

// 1. Typing-tier grammar rules: doubled words, a/an, and capital after a sentence the partner closed
do {
    // 1.1 Doubled words ("the the" → "the"), keeping deliberate ones ("had had", "that that", "do do", "is is", "her her")
    expect("the the book ", "The book ")
    expect("I went to the the shop ", "I went to the shop ")
    expect("We saw a a bird and and left ", "We saw a bird and left ")
    expect("She had had enough ", "She had had enough ")
    expect("I know that that works ", "I know that that works ")
    expect("What people do do is wait ", "What people do do is wait ")
    expect("The thing it is is simple ", "The thing it is is simple ")
    expect("She came in in the morning ", "She came in in the morning ")
    expect("I told her her name ", "I told her her name ")
    expect("We flew to Bora Bora today ", "We flew to Bora Bora today ")

    let doubledRun = type("I went to the the shop ")
    check(doubledRun.rules.contains(.doubledWords), "doubledWords rule fired: \(doubledRun.rules)")
    check(type("I went to the the shop ", isActive: { $0 != .doubledWords }).text == "I went to the the shop ", "doubledWords can be turned off")

    // PartnerEdit diffing for doubled words selects "the the" and types "the"
    let oldDoubled = "I went to the the " as NSString
    let newDoubled = "I went to the " as NSString
    let doubledEdits = PunctuateVoice.partnerEdits(
        from: oldDoubled,
        to: newDoubled,
        marks: [PartnerMark(range: NSRange(location: 10, length: 3), rules: [.doubledWords])]
    )
    check(doubledEdits.count == 1, "One partnerEdit for doubled words")
    check(doubledEdits.first?.original == "the the", "partnerEdit selects 'the the': \(doubledEdits.first?.original ?? "")")
    check(doubledEdits.first?.replacement == "the", "partnerEdit types 'the': \(doubledEdits.first?.replacement ?? "")")
    check(doubledEdits.first?.rules == [.doubledWords], "partnerEdit carries .doubledWords rule")

    // 1.2 "a" and "an" before a vowel or consonant sound
    expect("a apple ", "An apple ")
    expect("I ate a apple and a orange ", "I ate an apple and an orange ")
    expect("It is a editor for Markdown ", "It is an editor for Markdown ")
    expect("Wait for a hour or a honest answer ", "Wait for an hour or an honest answer ")
    expect("She is a heir to the estate ", "She is an heir to the estate ")
    expect("She is an user of the app ", "She is a user of the app ")
    expect("It is an university and an unique unit ", "It is a university and a unique unit ")
    expect("That was an one time thing and an once in a lifetime trip ", "That was a one time thing and a once in a lifetime trip ")
    expect("He met an European delegate ", "He met a European delegate ")
    expect("I read an book and drove an car ", "I read a book and drove a car ")
    expect("An horse rode by ", "A horse rode by ")
    // Valid articles and ambiguous words stay untouched
    expect("I ate an apple and a pear ", "I ate an apple and a pear ")
    expect("A user waited an hour for a one way ticket ", "A user waited an hour for a one way ticket ")
    expect("It was a historic day and an historic moment ", "It was a historic day and an historic moment ")
    expect("Add a herb or an herb to the soup ", "Add a herb or an herb to the soup ")
    expect("Choose a or b and set a in the table ", "Choose a or b and set a in the table ")

    let articleRun = type("I bought a apple ")
    check(articleRun.rules.contains(.aAndAn), "aAndAn rule fired: \(articleRun.rules)")
    check(type("I bought a apple ", isActive: { $0 != .aAndAn }).text == "I bought a apple ", "aAndAn can be turned off")

    // 1.3 A capital after a sentence that the partner itself just closed
    expect("It was i. then we left ", "It was I. Then we left ")
    expect("He said 'done.' then left ", "He said 'done.' Then left ")
    expect("He said ‘done.’ then left ", "He said ‘done.’ Then left ")
    expect("This is *done.* then we go ", "This is *done.* Then we go ")
    expect("> first line is a whole sentence.\n> second line starts here ", "> First line is a whole sentence.\n> Second line starts here ")
    expect("this is a whole sentence\nand the next sentence starts here\n",
           "This is a whole sentence.\nAnd the next sentence starts here.\n")
}

// 2. Typing-timeline tests covering every excluded context for grammar rules
do {
    // Inline code and unclosed inline code
    expect("See `the the a apple an user` ", "See `the the a apple an user` ")
    expect("See `the the a apple ", "See `the the a apple ")

    // Fenced code blocks (backticks and tildes)
    expect("```\nthe the a apple an user \n```\n", "```\nthe the a apple an user \n```\n")
    expect("~~~\nthe the a apple an user \n~~~\n", "~~~\nthe the a apple an user \n~~~\n")

    // Inline math, display math, unclosed math, and ```math blocks
    expect("Compute $the the a apple$ ", "Compute $the the a apple$ ")
    expect("Compute $the the a apple ", "Compute $the the a apple ")
    expect("$$\nthe the a apple \n$$\n", "$$\nthe the a apple \n$$\n")
    expect("```math\nthe the a apple \n```\n", "```math\nthe the a apple \n```\n")

    // HTML inline, HTML block, and unclosed HTML tag
    expect("<span>the the a apple</span> ", "<span>the the a apple</span> ")
    expect("<div>\nthe the a apple \n</div>\n", "<div>\nthe the a apple \n</div>\n")
    expect("<div class=\"the the a apple ", "<div class=\"the the a apple ")

    // YAML front matter (closed and unclosed)
    expect("---\ntitle: the the a apple an user\n---\n", "---\ntitle: the the a apple an user\n---\n")
    expect("---\ntitle: the the a apple ", "---\ntitle: the the a apple ")

    // Link destinations, unclosed link destinations, images, reference definitions, and autolinks
    expect("[label](https://example.com/the/the \"the the a apple\") ", "[label](https://example.com/the/the \"the the a apple\") ")
    expect("[label](https://example.com/the the a apple ", "[label](https://example.com/the the a apple ")
    expect("![the the a apple](img.png \"the the a apple\") ", "![the the a apple](img.png \"the the a apple\") ")
    expect("[ref]: https://example.com \"the the a apple\"\n", "[ref]: https://example.com \"the the a apple\"\n")
    expect("Visit <https://example.com/the> ", "Visit <https://example.com/the> ")

    // Tables (closed and unclosed table rows)
    expect("| a | b |\n|---|---|\n| the the | a apple |\n", "| a | b |\n|---|---|\n| the the | a apple |\n")
    expect("| the the | a apple ", "| the the | a apple ")

    // URLs, emails, file paths, hashtags, mentions
    expect("Open https://example.com/a/apple and the_the/a_apple ", "Open https://example.com/a/apple and the_the/a_apple ")
    expect("Mail a@apple.com or #the ", "Mail a@apple.com or #the ")

    // Slack Chat voice leaves grammar rules off
    expect("the the a apple an user ", "the the a apple an user ", flavor: .slack)

    // Never in the word the caret is in while typing (no edits fire before the boundary character)
    let midWordText = "I went to the the"
    let midWordDoc = MarkdownDocument.parse(midWordText, flavor: .github)
    let midWordEdits = PunctuateVoice.edits(text: midWordText, boundary: midWordText.count - 1, document: midWordDoc, flavor: .github)
    check(midWordEdits.isEmpty, "Never edits the word the caret is currently in while typing")
}

// 3. Settings › Writing: four grammar rules and learning from ⌘Z
do {
    let defaults = UserDefaults(suiteName: "swash-grammar-settings-tests")!
    defaults.removePersistentDomain(forName: "swash-grammar-settings-tests")

    check(PunctuationRule.doubledWords.title == "Doubled words", "Rule title: Doubled words")
    check(PunctuationRule.aAndAn.title == "A and an", "Rule title: A and an")
    check(PunctuationRule.agreementAndTense.title == "Agreement and tense", "Rule title: Agreement and tense")
    check(PunctuationRule.missingWords.title == "Missing words", "Rule title: Missing words")

    let grammarRules = PunctuationRule.allCases.filter(\.isGrammar)
    check(grammarRules == [.doubledWords, .aAndAn, .agreementAndTense, .missingWords], "All four grammar rules present in PunctuationRule.allCases")

    // All four rules default to on (#229: no switches in Settings; the old keys are hidden overrides for tests)
    for rule in grammarRules {
        check(WritingPartnerDefaults.isRuleEnabled(rule, defaults), "\(rule.title) is on by default")
    }
    defaults.set(false, forKey: WritingPartnerDefaults.doubledWords)
    check(!WritingPartnerDefaults.isRuleEnabled(.doubledWords, defaults) && WritingPartnerDefaults.isRuleEnabled(.aAndAn, defaults), "Doubled words switch is independent")
    defaults.set(false, forKey: WritingPartnerDefaults.aAndAn)
    check(!WritingPartnerDefaults.isRuleEnabled(.aAndAn, defaults) && WritingPartnerDefaults.isRuleEnabled(.agreementAndTense, defaults), "A and an switch is independent")
    defaults.set(false, forKey: WritingPartnerDefaults.agreementAndTense)
    check(!WritingPartnerDefaults.isRuleEnabled(.agreementAndTense, defaults) && WritingPartnerDefaults.isRuleEnabled(.missingWords, defaults), "Agreement and tense switch is independent")
    defaults.set(false, forKey: WritingPartnerDefaults.missingWords)
    check(!WritingPartnerDefaults.isRuleEnabled(.missingWords, defaults), "Missing words switch is independent")

    // Each grammar rule learns from ⌘Z (two undos in a row stop it; keeping raises weight)
    for rule in grammarRules {
        var stats = WritingPartnerStats()
        check(stats.isActive(rule), "\(rule.title) starts active")
        stats.undone(rule)
        check(stats.isActive(rule), "\(rule.title) active after one undo")
        stats.undone(rule)
        check(!stats.isActive(rule), "\(rule.title) stops after two undos")
    }

    let voiceState = WritingPartnerStats().toVoiceState()
    check(voiceState.rules["doubled-words"] != nil, "Voice state schema includes doubled-words")
    check(voiceState.rules["a-and-an"] != nil, "Voice state schema includes a-and-an")
    check(voiceState.rules["agreement-and-tense"] != nil, "Voice state schema includes agreement-and-tense")
    check(voiceState.rules["missing-words"] != nil, "Voice state schema includes missing-words")

    defaults.removePersistentDomain(forName: "swash-grammar-settings-tests")
}

// 4. Pause-tier grammar rules through the bandleader protocol (stubbed provider & schema validation)
do {
    // 4.1 Sample JSON response from provider checked against the schema
    let sampleGrammarJSON = """
    {
      "genre": "prose",
      "palette": [
        {
          "voice": "punctuate",
          "strength": 1.0
        }
      ],
      "suggestions": [],
      "grammar": [
        {
          "rule": "agreement-and-tense",
          "range": { "start": 12, "end": 17 },
          "replacement": "show",
          "confidence": 0.92,
          "why": "Plural subject 'results' takes 'show'"
        },
        {
          "rule": "agreement-and-tense",
          "range": { "start": 47, "end": 51 },
          "replacement": "said",
          "confidence": 0.88,
          "why": "Keep past tense consistent with 'walked'"
        },
        {
          "rule": "missing-words",
          "range": { "start": 56, "end": 69 },
          "replacement": "went to the shop",
          "confidence": 0.85,
          "why": "Missing preposition 'to'"
        },
        {
          "rule": "agreement-and-tense",
          "range": { "start": 74, "end": 83 },
          "replacement": "should have",
          "confidence": 0.91,
          "why": "Use 'should have' instead of 'should of'"
        },
        {
          "rule": "agreement-and-tense",
          "range": { "start": 92, "end": 103 },
          "replacement": "better",
          "confidence": 0.65,
          "why": "Avoid double comparative 'more better'"
        },
        {
          "rule": "missing-words",
          "range": { "start": 0, "end": 3 },
          "replacement": "Those",
          "confidence": 0.30,
          "why": "Low confidence guess"
        }
      ],
      "why": "Prose paragraph with agreement, tense, missing word and word-form slips"
    }
    """

    let paragraph = "The results shows that she walked in and says she went the shop and should of known a more better way."
    // Verify exact UTF-16 ranges in `paragraph`
    let paraNS = paragraph as NSString
    let showsRange = paraNS.range(of: "shows")
    let saysRange = paraNS.range(of: "says")
    let wentRange = paraNS.range(of: "went the shop")
    let shouldOfRange = paraNS.range(of: "should of")
    let moreBetterRange = paraNS.range(of: "more better")
    check(showsRange == NSRange(location: 12, length: 5), "shows range is 12..<17")
    check(saysRange == NSRange(location: 41, length: 4), "says range check: \(saysRange)")

    // Build schema-validated JSON with exact ranges from `paragraph`
    let exactJSON = """
    {
      "genre": "prose",
      "palette": [{ "voice": "punctuate", "strength": 1.0 }],
      "suggestions": [],
      "grammar": [
        {
          "rule": "agreement-and-tense",
          "range": { "start": \(showsRange.location), "end": \(NSMaxRange(showsRange)) },
          "replacement": "show",
          "confidence": 0.92,
          "why": "Subject and verb agreement"
        },
        {
          "kind": "tense",
          "range": { "start": \(saysRange.location), "end": \(NSMaxRange(saysRange)) },
          "replacement": "said",
          "confidence": 0.88,
          "why": "Tense slip mid-sentence"
        },
        {
          "rule": "missing-words",
          "range": { "start": \(wentRange.location), "end": \(NSMaxRange(wentRange)) },
          "replacement": "went to the shop",
          "confidence": 0.85,
          "why": "Missing small word 'to'"
        },
        {
          "kind": "word-form",
          "range": { "start": \(shouldOfRange.location), "end": \(NSMaxRange(shouldOfRange)) },
          "replacement": "should have",
          "confidence": 0.91,
          "why": "Wrong word form 'should of'"
        },
        {
          "rule": "agreement-and-tense",
          "range": { "start": \(moreBetterRange.location), "end": \(NSMaxRange(moreBetterRange)) },
          "replacement": "better",
          "confidence": 0.65,
          "why": "Below auto threshold: offered as suggestion"
        },
        {
          "rule": "missing-words",
          "range": { "start": 0, "end": 3 },
          "replacement": "Those",
          "confidence": 0.30,
          "why": "Very low confidence: dropped"
        }
      ],
      "why": "Prose paragraph with grammar corrections"
    }
    """

    // Check schema decoding via PixerateWritingBandleader and round-trip JSON encoding
    let decodedSample = try? JSONDecoder().decode(JazzTextLeadResponse.self, from: sampleGrammarJSON.data(using: .utf8)!)
    check(decodedSample != nil && decodedSample?.grammar.count == 6, "Sample grammar JSON decodes against JazzTextLeadResponse schema")

    let stubProvider = PixerateWritingBandleader(
        postHandler: { _, _ in exactJSON.data(using: .utf8)! },
        teamIdProvider: { "team_grammar_test" }
    )
    let leadRes = try await stubProvider.lead(request: JazzTextLeadRequest(paragraph: paragraph, flavor: .gfm))
    check(leadRes != nil, "Bandleader protocol returns decoded grammar response")
    check(leadRes?.grammar.count == 6, "Response contains 6 grammar items")

    if let leadRes {
        let roundTripData = try JSONEncoder().encode(leadRes)
        let roundTrip = try JSONDecoder().decode(JazzTextLeadResponse.self, from: roundTripData)
        check(roundTrip == leadRes, "JazzTextLeadResponse with grammar round-trips through JSON cleanly")

        // Evaluate pauseEdits in Automatic mode
        let result = GrammarVoice.pauseEdits(
            from: leadRes,
            paragraph: paragraph,
            paragraphRange: NSRange(location: 0, length: paraNS.length),
            documentText: paragraph,
            caret: paraNS.length,
            flavor: .github,
            provider: .pixerate,
            mode: .copyedit
        )
        // 4 items have confidence >= 0.80 -> automatic; 1 item has confidence 0.65 -> suggestion; 1 item has 0.30 -> dropped
        check(result.automatic.count == 4, "4 high-confidence corrections become automatic PartnerEdits (got \(result.automatic.count))")
        check(result.suggestions.count == 1, "1 medium-confidence correction (0.65) becomes a suggestion (got \(result.suggestions.count))")
        check(result.automatic.map(\.original) == ["shows", "says", "went the shop", "should of"], "Automatic originals match: \(result.automatic.map(\.original))")
        check(result.automatic.map(\.replacement) == ["show", "said", "went to the shop", "should have"], "Automatic replacements match: \(result.automatic.map(\.replacement))")
        check(result.automatic.map(\.rules) == [[.agreementAndTense], [.agreementAndTense], [.missingWords], [.agreementAndTense]], "Each automatic edit carries its PunctuationRule")
        check(result.suggestions.first?.original == "more better" && result.suggestions.first?.replacement == "better", "Below-threshold correction offered as suggestion")

        // Ghostwrite (#229) makes the same corrections as Copyedit; Off makes none
        let ghostResult = GrammarVoice.pauseEdits(
            from: leadRes,
            paragraph: paragraph,
            paragraphRange: NSRange(location: 0, length: paraNS.length),
            documentText: paragraph,
            caret: paraNS.length,
            flavor: .github,
            provider: .pixerate,
            mode: .ghostwrite
        )
        check(ghostResult.automatic.count == 4 && ghostResult.suggestions.count == 1, "Ghostwrite makes the same grammar corrections as Copyedit")
        let offResult = GrammarVoice.pauseEdits(from: leadRes, paragraph: paragraph, paragraphRange: NSRange(location: 0, length: paraNS.length),
                                                documentText: paragraph, caret: paraNS.length, flavor: .github, provider: .pixerate, mode: .off)
        check(offResult.automatic.isEmpty && offResult.suggestions.isEmpty, "Off makes no grammar corrections")
    }

    // 4.2 OnDeviceLeadResponse guided generation mirror types with grammar
    #if canImport(FoundationModels)
    if #available(macOS 26.0, *) {
        let onDeviceGrammar = OnDeviceLeadResponse(
            genre: .prose,
            palette: [OnDeviceVoice(voice: .punctuate, strength: 1.0, disabledRules: nil)],
            suggestions: [],
            grammar: [
                OnDeviceGrammarCorrection(
                    rule: .agreementAndTense,
                    range: OnDeviceRange(start: 12, end: 17),
                    replacement: "show",
                    confidence: 0.90,
                    why: "Plural agreement"
                ),
                OnDeviceGrammarCorrection(
                    rule: .missingWords,
                    range: OnDeviceRange(start: 56, end: 69),
                    replacement: "went to the shop",
                    confidence: 0.85,
                    why: "Missing 'to'"
                )
            ],
            why: "Grammar check"
        )
        let converted = onDeviceGrammar.toJazzTextLeadResponse
        check(converted.grammar.count == 2, "OnDeviceLeadResponse converts grammar corrections to JazzTextLeadResponse")
        check(converted.grammar.first?.rule == .agreementAndTense && converted.grammar.last?.rule == .missingWords, "OnDeviceGrammarRule maps accurately")
    }
    #endif

    // 4.3 "It corrects, it doesn't rewrite": rejects multi-word stylistic rewrites
    let rewritePara = "The results shows that this sentence is a bit wordy and could be shorter."
    let rewriteResp = JazzTextLeadResponse(
        genre: .prose,
        palette: [],
        grammar: [
            JazzTextGrammarCorrection(
                rule: .agreementAndTense,
                range: JazzTextRange(start: 12, end: 17),
                replacement: "show",
                confidence: 0.92
            ),
            JazzTextGrammarCorrection(
                rule: .agreementAndTense,
                range: JazzTextRange(start: 23, end: 72),
                replacement: "it should be concise",
                confidence: 0.95,
                why: "Style rewrite"
            )
        ],
        why: "Test rewrite rejection"
    )
    let rewriteFiltered = GrammarVoice.pauseEdits(
        from: rewriteResp,
        paragraph: rewritePara,
        paragraphRange: NSRange(location: 0, length: (rewritePara as NSString).length),
        documentText: rewritePara
    )
    check(rewriteFiltered.automatic.count == 1 && rewriteFiltered.automatic.first?.replacement == "show",
          "Accepts word-level correction ('shows' -> 'show') and rejects multi-word clause rewrite")

    // 4.4 Never in the word the caret is in, and never inside code, math, HTML, links, or tables
    let mixedPara = "The results shows `should of` and $more better$ and [went the shop](https://example.com/should_of) while typing wordshere"
    let mixedNS = mixedPara as NSString
    let codeRange = mixedNS.range(of: "should of")
    let mathRange = mixedNS.range(of: "more better")
    let caretWordRange = mixedNS.range(of: "wordshere")
    let mixedResp = JazzTextLeadResponse(
        genre: .prose,
        palette: [],
        grammar: [
            JazzTextGrammarCorrection(rule: .agreementAndTense, range: JazzTextRange(start: 12, end: 17), replacement: "show", confidence: 0.92),
            JazzTextGrammarCorrection(rule: .agreementAndTense, range: JazzTextRange(start: codeRange.location, end: NSMaxRange(codeRange)), replacement: "should have", confidence: 0.95),
            JazzTextGrammarCorrection(rule: .agreementAndTense, range: JazzTextRange(start: mathRange.location, end: NSMaxRange(mathRange)), replacement: "better", confidence: 0.95),
            JazzTextGrammarCorrection(rule: .missingWords, range: JazzTextRange(start: caretWordRange.location, end: NSMaxRange(caretWordRange)), replacement: "words here", confidence: 0.95)
        ],
        why: "Mixed exclusions"
    )
    let mixedFiltered = GrammarVoice.pauseEdits(
        from: mixedResp,
        paragraph: mixedPara,
        paragraphRange: NSRange(location: 0, length: mixedNS.length),
        documentText: mixedPara,
        caret: caretWordRange.location + 3 // caret is inside "wordshere"
    )
    check(mixedFiltered.automatic.count == 1 && mixedFiltered.automatic.first?.original == "shows",
          "Pause tier skips code, math, and the word the caret is in")

    // 4.5 Off for a paragraph the bandleader reads as verse (poem), dialogue, or a quotation
    let versePara = "The results shows in the night\nWent the shop in the light"
    let verseCorrection = [
        JazzTextGrammarCorrection(rule: .agreementAndTense, range: JazzTextRange(start: 12, end: 17), replacement: "show", confidence: 0.95)
    ]
    let poemResp = JazzTextLeadResponse(genre: .poem, palette: [], grammar: verseCorrection, why: "Verse")
    let dialogueResp = JazzTextLeadResponse(genre: .dialogue, palette: [], grammar: verseCorrection, why: "Dialogue")
    let quoteResp = JazzTextLeadResponse(genre: .quote, palette: [], grammar: verseCorrection, why: "Quotation")
    check(GrammarVoice.pauseEdits(from: poemResp, paragraph: versePara, paragraphRange: NSRange(location: 0, length: (versePara as NSString).length), documentText: versePara).automatic.isEmpty,
          "Pause-tier grammar is off for verse (.poem)")
    check(GrammarVoice.pauseEdits(from: dialogueResp, paragraph: versePara, paragraphRange: NSRange(location: 0, length: (versePara as NSString).length), documentText: versePara).automatic.isEmpty,
          "Pause-tier grammar is off for dialogue (.dialogue)")
    check(GrammarVoice.pauseEdits(from: quoteResp, paragraph: versePara, paragraphRange: NSRange(location: 0, length: (versePara as NSString).length), documentText: versePara).automatic.isEmpty,
          "Pause-tier grammar is off for quotation (.quote)")

    let blockQuotePara = "> The results shows that she went the shop."
    let proseOnBlockQuote = JazzTextLeadResponse(
        genre: .prose,
        palette: [],
        grammar: [JazzTextGrammarCorrection(rule: .agreementAndTense, range: JazzTextRange(start: 14, end: 19), replacement: "show", confidence: 0.95)],
        why: "Blockquote"
    )
    check(GrammarVoice.pauseEdits(from: proseOnBlockQuote, paragraph: blockQuotePara, paragraphRange: NSRange(location: 0, length: (blockQuotePara as NSString).length), documentText: blockQuotePara).automatic.isEmpty,
          "Pause-tier grammar is off inside Markdown blockquotes")

    let quotedDialoguePara = "“The results shows that she went the shop,” he whispered."
    check(GrammarVoice.isVerseDialogueOrQuotation(paragraph: "\"The results shows that she went the shop.\"", genre: .prose),
          "Quoted dialogue paragraph is recognized as quotation/dialogue")
    check(ParagraphVoiceSettings.from(response: poemResp, paragraphRange: NSRange(location: 0, length: 10), paragraph: versePara).isGrammarDisabled,
          "ParagraphVoiceSettings disables grammar rules for verse")
    check(ParagraphVoiceSettings.from(response: dialogueResp, paragraphRange: NSRange(location: 0, length: 10), paragraph: quotedDialoguePara).disabledRules.contains(.doubledWords),
          "ParagraphVoiceSettings disables typing-tier grammar rules for dialogue")

    // 4.6 Document language detection and unsupported language handling
    let englishLang = GrammarLanguageSupport.detectLanguage(in: "The results shows that she walked in and says hello.")
    check(englishLang == .english, "Detects English for prose sentence (got \(englishLang.rawValue))")
    check(GrammarLanguageSupport.isSupported(.english, by: .onDevice) && GrammarLanguageSupport.isSupported(.english, by: .pixerate),
          "English is supported by both OnDevice and Pixerate")
    check(GrammarLanguageSupport.unsupportedReason(for: .english, provider: .onDevice) == nil,
          "No unsupported reason for English")

    let greekText = "Καλημέρα κόσμε, αυτό είναι ένα κείμενο στα ελληνικά για τον έλεγχο της γλώσσας του εγγράφου."
    let greekLang = GrammarLanguageSupport.detectLanguage(in: greekText)
    check(greekLang == .greek, "Detects Greek language (got \(greekLang.rawValue))")
    check(!GrammarLanguageSupport.isSupported(greekLang, by: .onDevice), "Greek is not supported by OnDevice provider")
    check(!GrammarLanguageSupport.isSupported(greekLang, by: .pixerate), "Greek is not supported by Pixerate provider")
    let greekReasonOnDevice = GrammarLanguageSupport.unsupportedReason(for: greekLang, provider: .onDevice)
    let greekReasonPixerate = GrammarLanguageSupport.unsupportedReason(for: greekLang, provider: .pixerate)
    check(greekReasonOnDevice?.contains("Greek") == true && greekReasonOnDevice?.contains("Apple Intelligence") == true,
          "Settings reason for unsupported language on device: \(greekReasonOnDevice ?? "")")
    check(greekReasonPixerate?.contains("Greek") == true && greekReasonPixerate?.contains("Pixerate") == true,
          "Settings reason for unsupported language on Pixerate: \(greekReasonPixerate ?? "")")

    let unsupportedPauseResult = GrammarVoice.pauseEdits(
        from: JazzTextLeadResponse(
            genre: .prose,
            palette: [],
            grammar: [JazzTextGrammarCorrection(rule: .agreementAndTense, range: JazzTextRange(start: 0, end: 5), replacement: "fixed", confidence: 0.95)],
            why: "Test"
        ),
        paragraph: paragraph,
        paragraphRange: NSRange(location: 0, length: paraNS.length),
        documentText: paragraph,
        provider: .onDevice,
        languageOverride: .greek
    )
    check(unsupportedPauseResult.automatic.isEmpty && unsupportedPauseResult.suggestions.isEmpty,
          "Unsupported document language leaves pause-tier grammar rules off")
}

// MARK: - Subscription Spelling, Vocabulary, Team Terms & Feedback (#120, Pixerate/schemas#87, Pixerate/jazz#30)

do {
    // 1. Decoding server suggestions for spelling, wrong-word, and team terms (house-style / terms)
    let serverJSON = """
    {
      "genre": "prose",
      "palette": [{"voice": "punctuate", "strength": 1.0}],
      "vocabulary": ["Pixerate", "Uchiage", "Swash"],
      "suggestions": [
        {
          "id": "sug-team-1",
          "kind": "terms",
          "range": {"start": 3, "end": 11},
          "replacement": "Pixerate",
          "why": "Team house style: capitalize product name",
          "confidence": 0.98,
          "applyAtOnce": true,
          "checkId": "terms.product-casing"
        },
        {
          "id": "sug-wrong-1",
          "kind": "wrong-word",
          "range": {"start": 17, "end": 21},
          "replacement": "from",
          "why": "Wrong word in context: 'from' instead of 'form'",
          "confidence": 0.94,
          "applyAtOnce": true
        },
        {
          "id": "sug-uncertain-1",
          "kind": "wrong-word",
          "range": {"start": 22, "end": 27},
          "replacement": "there",
          "why": "Possible wrong word: 'there' vs 'their'",
          "confidence": 0.65,
          "applyAtOnce": false
        },
        {
          "id": "sug-vocab-ignored",
          "kind": "spelling",
          "range": {"start": 31, "end": 38},
          "replacement": "UchiageFixed",
          "why": "Should be suppressed because Uchiage is in vocabulary",
          "confidence": 0.95,
          "applyAtOnce": true
        }
      ],
      "why": "Checked with personal vocabulary and team terms",
      "fuelBalance": 84
    }
    """
    let decoded = try! JSONDecoder().decode(JazzTextLeadResponse.self, from: Data(serverJSON.utf8))
    check(decoded.vocabulary == ["Pixerate", "Uchiage", "Swash"], "Server response decodes personal & team vocabulary")
    check(decoded.suggestions.count == 4, "Decoded all 4 server suggestions")
    check(decoded.suggestions[0].kind == .houseStyle, "'terms' kind maps to .houseStyle")
    check(decoded.suggestions[0].checkId == "terms.product-casing", "Preserves house-style checkId")
    check(decoded.suggestions[0].shouldApplyAtOnce, "Certain team-term suggestion applies at once")
    check(decoded.suggestions[1].kind == .wrongWord && decoded.suggestions[1].shouldApplyAtOnce, "Certain wrong-word suggestion applies at once")
    check(!decoded.suggestions[2].shouldApplyAtOnce, "Uncertain wrong-word suggestion is offered rather than applied at once")

    // 2. Planner separates immediate edits from offered suggestions and protects vocabulary & code
    let paragraph = "In pixerate sent form their on Uchiage with `pixerate`."
    let memory = BandleaderSessionMemory()
    let plan = BandleaderSuggestionPlanner.plan(
        response: decoded,
        paragraph: paragraph,
        paragraphRange: NSRange(location: 0, length: (paragraph as NSString).length),
        documentText: paragraph,
        flavor: .github,
        mode: .copyedit,
        spellingEnabled: true,
        memory: memory
    )
    check(memory.isKnownWord("Uchiage") && memory.isKnownWord("uchiage"), "Vocabulary words are learned in session memory")
    check(plan.automaticEdits.count == 2, "2 certain suggestions planned for immediate playback: got \(plan.automaticEdits.count)")
    check(plan.automaticEdits.map { "\($0.original)->\($0.replacement)" } == ["pixerate->Pixerate", "form->from"],
          "Automatic edits fix team term and certain wrong-word error, skipping vocabulary word 'Uchiage'")
    check(plan.offeredEdits.count == 1, "1 uncertain suggestion planned for Suggest-style offer")
    check(plan.offeredEdits.first?.original == "their" && plan.offeredEdits.first?.replacement == "there",
          "Uncertain wrong-word suggestion is offered as underline")

    // Off (#229) plans nothing
    let offMemory = BandleaderSessionMemory()
    let offPlan = BandleaderSuggestionPlanner.plan(
        response: decoded,
        paragraph: paragraph,
        paragraphRange: NSRange(location: 0, length: (paragraph as NSString).length),
        documentText: paragraph,
        flavor: .github,
        mode: .off,
        spellingEnabled: true,
        memory: offMemory
    )
    check(offPlan.automaticEdits.isEmpty && offPlan.offeredEdits.isEmpty, "Off plans no inline suggestions")

    // Inline code is never modified even if server sends a range inside backticks
    let codeSuggestion = JazzTextSuggestion(
        id: "sug-code",
        kind: .houseStyle,
        range: JazzTextRange(start: 45, end: 53), // inside `pixerate`
        replacement: "Pixerate",
        why: "Should skip inline code"
    )
    let codePlan = BandleaderSuggestionPlanner.plan(
        response: JazzTextLeadResponse(genre: .prose, palette: [], suggestions: [codeSuggestion], why: ""),
        paragraph: paragraph,
        paragraphRange: NSRange(location: 0, length: (paragraph as NSString).length),
        documentText: paragraph,
        flavor: .github,
        mode: .copyedit,
        spellingEnabled: true,
        memory: memory
    )
    check(codePlan.automaticEdits.isEmpty && codePlan.offeredEdits.isEmpty, "Planner never edits inside inline code")

    // Structural .list suggestion spans split list range and rejects no-op / out-of-bounds
    let splitParagraph = "1. First\n\nSecond\n\n3. Third"
    let splitSuggestion = JazzTextSuggestion(
        id: "sug-fix-split-list",
        kind: .list,
        range: JazzTextRange(start: 0, end: (splitParagraph as NSString).length),
        replacement: "1. First\n2. Second\n3. Third",
        why: "Merge split list items"
    )
    let noopSuggestion = JazzTextSuggestion(
        id: "sug-noop-list",
        kind: .list,
        range: JazzTextRange(start: 0, end: (splitParagraph as NSString).length),
        replacement: splitParagraph,
        why: "No change"
    )
    let oobSuggestion = JazzTextSuggestion(
        id: "sug-oob-list",
        kind: .list,
        range: JazzTextRange(start: 0, end: 999),
        replacement: "1. First",
        why: "Out of bounds"
    )
    let splitPlan = BandleaderSuggestionPlanner.plan(
        response: JazzTextLeadResponse(genre: .list, palette: [], suggestions: [noopSuggestion, oobSuggestion, splitSuggestion], why: "Broken list"),
        paragraph: splitParagraph,
        paragraphRange: NSRange(location: 0, length: (splitParagraph as NSString).length),
        documentText: splitParagraph,
        flavor: .github,
        mode: .copyedit,
        spellingEnabled: true,
        memory: BandleaderSessionMemory()
    )
    check(splitPlan.structuralSuggestion?.id == "sug-fix-split-list",
          "Planner selects valid split-list structural suggestion and skips no-op/OOB ones")

    // 3. Feedback reporting (POST /api/agent/text-feedback, Pixerate/schemas#87)
    nonisolated final class FeedbackRecorder: @unchecked Sendable {
        var paths: [String] = []
        var requests: [JazzTextFeedbackRequest] = []
    }
    let recorder = FeedbackRecorder()
    let feedbackBandleader = PixerateWritingBandleader(
        postHandler: { path, body in
            recorder.paths.append(path)
            if let req = try? JSONDecoder().decode(JazzTextFeedbackRequest.self, from: body) {
                recorder.requests.append(req)
            }
            return Data("{\"ok\":true}".utf8)
        },
        teamIdProvider: { "team_pixerate" }
    )

    let feedbackItems = [
        JazzTextFeedbackItem(
            suggestionId: "sug-team-1",
            kind: .houseStyle,
            outcome: .accepted,
            original: "pixerate",
            replacement: "Pixerate",
            finalText: "Pixerate",
            checkId: "terms.product-casing"
        ),
        JazzTextFeedbackItem(
            suggestionId: "sug-uncertain-1",
            kind: .wrongWord,
            outcome: .dismissed,
            original: "their",
            replacement: "there"
        ),
        JazzTextFeedbackItem(
            suggestionId: "sug-wrong-1",
            kind: .wrongWord,
            outcome: .undone,
            original: "form",
            replacement: "from",
            finalText: "form"
        )
    ]
    await feedbackBandleader.reportFeedback(JazzTextFeedbackRequest(items: feedbackItems))
    check(recorder.paths == ["/api/agent/text-feedback"], "Feedback posts to /api/agent/text-feedback")
    check(recorder.requests.first?.teamId == "team_pixerate", "Feedback includes active teamId")
    check(recorder.requests.first?.items == feedbackItems, "Feedback round-trips accepted, dismissed, and undone outcomes")

    // Undone or dismissed feedback teaches session memory so the same correction isn't offered again
    for item in feedbackItems {
        memory.recordFeedback(item)
    }
    let repeatPlan = BandleaderSuggestionPlanner.plan(
        response: decoded,
        paragraph: paragraph,
        paragraphRange: NSRange(location: 0, length: (paragraph as NSString).length),
        documentText: paragraph,
        flavor: .github,
        mode: .copyedit,
        spellingEnabled: true,
        memory: memory
    )
    check(repeatPlan.automaticEdits.map(\.original) == ["pixerate"],
          "Undone correction ('form'->'from') is not applied again in the session")
    check(repeatPlan.offeredEdits.isEmpty,
          "Dismissed suggestion ('their'->'there') is not offered again in the session")

    // 4. Fallback chain: Signed out, out of Fuel (402), rate-limited (429), or offline -> on-device tier -> local spell checker
    let savedMakePixerate = WritingBandleaderFactory.makePixerateBandleader
    let savedMakeOnDevice = WritingBandleaderFactory.makeOnDeviceBandleader
    let savedIsPixerate = WritingBandleaderFactory.isPixerateAvailable
    let savedIsOnDevice = WritingBandleaderFactory.isOnDeviceAvailable
    let savedOverride = WritingBandleaderFactory.overrideBandleader
    WritingBandleaderFactory.overrideBandleader = nil

    let onDeviceStub = StubWritingBandleader { req in
        JazzTextLeadResponse(
            genre: .prose,
            palette: [JazzTextVoice(voice: .punctuate, strength: 1.0)],
            suggestions: [
                JazzTextSuggestion(
                    id: "on-device-1",
                    kind: .wrongWord,
                    range: JazzTextRange(start: 0, end: 4),
                    replacement: "From",
                    why: "On-device fallback fixed wrong word"
                )
            ],
            why: "On-device fallback"
        )
    }
    WritingBandleaderFactory.makeOnDeviceBandleader = { onDeviceStub }

    let sampleReq = JazzTextLeadRequest(paragraph: "Form here we go.")
    let refusals: [(String, Error)] = [
        ("signedOut", PixerateRefusal.signedOut),
        ("outOfFuel", PixerateRefusal.subscriptionRequired),
        ("rateLimited", PixerateRefusal.rateLimited(until: Date().addingTimeInterval(60))),
        ("offline", URLError(.notConnectedToInternet))
    ]

    for (label, refusalError) in refusals {
        WritingBandleaderFactory.isPixerateAvailable = { true }
        WritingBandleaderFactory.isOnDeviceAvailable = { true }
        WritingBandleaderFactory.makePixerateBandleader = {
            PixerateWritingBandleader(postHandler: { _, _ in throw refusalError })
        }
        let fallbackResult = await WritingBandleaderFactory.leadWithFallback(request: sampleReq, provider: .pixerate)
        check(fallbackResult?.response.why == "On-device fallback",
              "When Pixerate fails with \(label), falls back to on-device tier")
    }

    // When on-device is also unavailable, falls back cleanly to nil (local PunctuateVoice + system spell checker)
    WritingBandleaderFactory.isOnDeviceAvailable = { false }
    let localFallback = await WritingBandleaderFactory.leadWithFallback(request: sampleReq, provider: .pixerate)
    check(localFallback == nil, "When both Pixerate and on-device are unavailable, falls back to local spell checker")

    WritingBandleaderFactory.makePixerateBandleader = savedMakePixerate
    WritingBandleaderFactory.makeOnDeviceBandleader = savedMakeOnDevice
    WritingBandleaderFactory.isPixerateAvailable = savedIsPixerate
    WritingBandleaderFactory.isOnDeviceAvailable = savedIsOnDevice
    WritingBandleaderFactory.overrideBandleader = savedOverride
}

// On-device session sharing & bandleader reuse (#SWA-30)
do {
    let savedMakeOnDevice = WritingBandleaderFactory.makeOnDeviceBandleader
    let savedIsOnDevice = WritingBandleaderFactory.isOnDeviceAvailable

    // 1. Session Lifecycle & Invalidation on OnDeviceWritingBandleader
    let bandleader = OnDeviceWritingBandleader()
    check(!bandleader.hasActiveSession, "OnDeviceWritingBandleader starts with no active session")
    bandleader.resetSession()
    check(!bandleader.hasActiveSession, "Resetting inactive session keeps hasActiveSession false")

    // 2. Bandleader reuse in leadWithFallback for .onDevice provider
    let existingOnDevice = OnDeviceWritingBandleader(customGenerator: { _ in
        JazzTextLeadResponse(genre: .prose, palette: [], suggestions: [], why: "Custom")
    })
    WritingBandleaderFactory.isOnDeviceAvailable = { true }
    WritingBandleaderFactory.makeOnDeviceBandleader = { OnDeviceWritingBandleader() }

    let req = JazzTextLeadRequest(paragraph: "Test paragraph")
    let leadResult = await WritingBandleaderFactory.leadWithFallback(
        request: req,
        provider: .onDevice,
        existing: existingOnDevice
    )
    check(leadResult != nil, "leadWithFallback returns result with existing on-device bandleader")
    if let result = leadResult {
        let isSame = (result.bandleader as AnyObject) === (existingOnDevice as AnyObject)
        check(isSame, "leadWithFallback reuses existing OnDeviceWritingBandleader instance for .onDevice")
    }

    // 3. Fallback Reuse: when Pixerate fails, existing on-device bandleader is reused
    let savedMakePixerate = WritingBandleaderFactory.makePixerateBandleader
    let savedIsPixerate = WritingBandleaderFactory.isPixerateAvailable
    WritingBandleaderFactory.isPixerateAvailable = { true }
    WritingBandleaderFactory.makePixerateBandleader = {
        PixerateWritingBandleader(postHandler: { _, _ in throw PixerateRefusal.signedOut })
    }

    let fallbackReuseResult = await WritingBandleaderFactory.leadWithFallback(
        request: req,
        provider: .pixerate,
        existing: existingOnDevice
    )
    check(fallbackReuseResult != nil, "leadWithFallback falls back when Pixerate fails")
    if let result = fallbackReuseResult {
        let isSame = (result.bandleader as AnyObject) === (existingOnDevice as AnyObject)
        check(isSame, "leadWithFallback reuses existing on-device bandleader upon Pixerate fallback")
    }

    WritingBandleaderFactory.makePixerateBandleader = savedMakePixerate
    WritingBandleaderFactory.isPixerateAvailable = savedIsPixerate
    WritingBandleaderFactory.makeOnDeviceBandleader = savedMakeOnDevice
    WritingBandleaderFactory.isOnDeviceAvailable = savedIsOnDevice
}

// Pre-warm LanguageModelSession on document open / window activation (SWA-43)
do {
    nonisolated final class Counter: @unchecked Sendable {
        var value = 0
    }
    let customCalls = Counter()
    let leader = OnDeviceWritingBandleader(customPrewarm: {
        customCalls.value += 1
    })
    check(leader.prewarmCount == 0, "OnDeviceWritingBandleader starts with prewarmCount == 0")
    leader.prewarm()
    check(leader.prewarmCount == 1 && customCalls.value == 1, "prewarm() invokes customPrewarm and increments prewarmCount")
    // Rapid repeat within cooldown is deduplicated
    leader.prewarm()
    check(leader.prewarmCount == 1 && customCalls.value == 1, "prewarm() deduplicates rapid repeat calls within cooldown")
    // resetSession() clears cooldown so a new document pre-warms immediately
    leader.resetSession()
    leader.prewarm()
    check(leader.prewarmCount == 2 && customCalls.value == 2, "resetSession() clears prewarm cooldown for next document")

    let stubPrewarmCount = Counter()
    let stub = StubWritingBandleader(
        handler: { _ in nil },
        prewarmHandler: { stubPrewarmCount.value += 1 }
    )
    stub.prewarm()
    check(stub.prewarmCount == 1 && stubPrewarmCount.value == 1, "StubWritingBandleader records prewarm() calls")
}

// WritingPartner protocol conformance (#61): PunctuateVoice conforms to WritingPartner so the fast-tier
// duet can be injected or moved to a shared package
do {
    let partner: any WritingPartner = PunctuateVoice()
    let text = "i dont "
    let doc = MarkdownDocument.parse(text, flavor: .github)
    let checked = partner.checkedRange(text: text, boundary: 6, document: doc)
    check(checked == NSRange(location: 2, length: 4), "WritingPartner protocol checkedRange returns the word before the boundary")
    let edits = partner.edits(text: text, boundary: 6, document: doc, flavor: .github, enterEndedLine: nil, isActive: { !$0.isTypography }, spellingCorrection: nil)
    check(edits.contains(where: { $0.replacement == "don't" && $0.rules.contains(.contraction) }), "WritingPartner protocol edits computes contraction replacement")
}


// Context-aware spelling on device (#98): what ContextSpelling keeps of the model's corrections
do {
    let paragraph = "I came form the shop and their was a liek on the post."
    let found = ContextSpelling.suggestions(from: [
        ContextSpellingCandidate(kind: .wrongWord, original: "form", replacement: "from", confidence: 0.95),
        ContextSpellingCandidate(kind: .wrongWord, original: "their", replacement: "there", confidence: 0.7),
        ContextSpellingCandidate(kind: .spelling, original: "liek", replacement: "like", confidence: 0.4),
        ContextSpellingCandidate(kind: .spelling, original: "shop", replacement: "Shop", confidence: 0.99),
        ContextSpellingCandidate(kind: .wrongWord, original: "the post", replacement: "a letter in the box", confidence: 0.99),
        ContextSpellingCandidate(kind: .spelling, original: "post", replacement: "parcel", confidence: 0.99),
        ContextSpellingCandidate(kind: .spelling, original: "teh", replacement: "the", confidence: 0.99),
    ], paragraph: paragraph)
    check(found.map(\.replacement) == ["from", "there"], "Context spelling keeps confident fixes and drops low confidence, case-only, rewrites, far-off and missing words: \(found.map(\.replacement))")
    let ns = paragraph as NSString
    check(found.first.map { ns.substring(with: NSRange(location: $0.range.start, length: $0.range.end - $0.range.start)) } == "form",
          "Context spelling finds the word as written")
    check(found.first?.shouldApplyAtOnce == true, "A confident correction is made")
    check(found.last?.shouldApplyAtOnce == false, "A less confident correction is offered, not made")
    check(found.allSatisfy { $0.kind.isSpellingKind }, "Context spelling corrections are spelling kinds, so undo ignores the word")
    let twice = ContextSpelling.suggestions(from: [
        ContextSpellingCandidate(kind: .wrongWord, original: "form", replacement: "from", confidence: 0.95),
    ], paragraph: "Fill in the form form the office.")
    check(twice.isEmpty, "A word written twice in the paragraph is ambiguous and left alone")
    let inWord = ContextSpelling.suggestions(from: [
        ContextSpellingCandidate(kind: .wrongWord, original: "then", replacement: "than", confidence: 0.95),
    ], paragraph: "Better thenceforth then ever.")
    check(inWord.count == 1 && inWord[0].range.start == 19, "A word is found whole, not inside a longer one")
    check(ContextSpelling.editDistance("teh", "the") == 1, "A swapped pair of letters is one change")
    check(ContextSpelling.recurs("colur", in: "The colur, the Colur." as NSString), "A word used twice recurs")
    check(!ContextSpelling.recurs("colur", in: "The colur, the colours." as NSString), "A longer word isn't a recurrence")

    // The planner leaves a recurring misspelling alone, makes the confident fix and offers the other
    let doc = "Send it form home so we dont loose the colur, and the colur."
    let response = JazzTextLeadResponse(
        genre: .prose, palette: [JazzTextVoice(voice: .punctuate, strength: 1)],
        suggestions: ContextSpelling.suggestions(from: [
            ContextSpellingCandidate(kind: .wrongWord, original: "form", replacement: "from", confidence: 0.95),
            ContextSpellingCandidate(kind: .wrongWord, original: "loose", replacement: "lose", confidence: 0.6),
            ContextSpellingCandidate(kind: .spelling, original: "colur", replacement: "colour", confidence: 0.9),
        ], paragraph: doc),
        why: "test")
    let plan = BandleaderSuggestionPlanner.plan(response: response, paragraph: doc,
                                                paragraphRange: NSRange(location: 0, length: (doc as NSString).length),
                                                documentText: doc, memory: BandleaderSessionMemory())
    check(plan.automaticEdits.map(\.replacement) == ["from"], "On-device context spelling: the confident fix is made")
    check(plan.offeredEdits.map(\.replacement) == ["lose"], "On-device context spelling: the unsure fix is offered")
    let ghostPlan = BandleaderSuggestionPlanner.plan(response: response, paragraph: doc,
                                                     paragraphRange: NSRange(location: 0, length: (doc as NSString).length),
                                                     documentText: doc, mode: .ghostwrite, memory: BandleaderSessionMemory())
    check(ghostPlan.automaticEdits.map(\.replacement) == ["from"] && ghostPlan.offeredEdits.map(\.replacement) == ["lose"],
          "Ghostwrite plans context spelling like Copyedit")
    let off = BandleaderSuggestionPlanner.plan(response: response, paragraph: doc,
                                               paragraphRange: NSRange(location: 0, length: (doc as NSString).length),
                                               documentText: doc, spellingEnabled: false, memory: BandleaderSessionMemory())
    check(off.automaticEdits.isEmpty && off.offeredEdits.isEmpty, "With spelling off, no context spelling")
    check(OnDeviceWritingBandleader.instructions.contains("real word used wrongly"), "The on-device instructions ask for context spelling")
}

// Marks (#128): what the partner isn't sure about, kept beside the text
do {
    func mark(_ id: Int, _ location: Int, _ original: String, _ candidates: [String], confidence: Double = 0.6) -> PartnerUncertainMark {
        PartnerUncertainMark(id: id, edit: PartnerEdit(range: NSRange(location: location, length: (original as NSString).length),
                                                       original: original, replacement: candidates[0], rules: [.spelling],
                                                       spellingWords: [original], confidence: confidence),
                             candidates: candidates)
    }
    let text = "I came form the shop and their it was." as NSString
    let form = mark(1, 7, "form", ["from", "for"])
    let their = mark(2, 25, "their", ["there"])
    var marks = PartnerMarks.adding([their, form], to: [], kept: [], in: text)
    check(marks.map(\.id) == [1, 2], "Marks are kept in document order")
    var moved = PartnerMarks.moved(marks, through: NSRange(location: 38, length: 0), replacement: " More")
    check(moved.edited.isEmpty && moved.marks.map(\.range.location) == [7, 25], "Typing past a mark leaves it")
    moved = PartnerMarks.moved(marks, through: NSRange(location: 0, length: 0), replacement: "So ")
    check(moved.edited.isEmpty && moved.marks.map(\.range.location) == [10, 28], "Typing before a mark moves it")
    moved = PartnerMarks.moved(marks, through: NSRange(location: 11, length: 0), replacement: "s")
    check(moved.edited.isEmpty && moved.marks.first?.range.location == 7, "Typing just after a mark leaves it")
    moved = PartnerMarks.moved(marks, through: NSRange(location: 9, length: 1), replacement: "")
    check(moved.edited.map(\.id) == [1] && moved.marks.map(\.id) == [2], "Editing inside a mark settles it")
    marks = PartnerMarks.adding([mark(3, 7, "form", ["from"])], to: [their], kept: ["form"], in: text)
    check(marks.map(\.id) == [2], "A word kept as written isn't marked again")
    marks = PartnerMarks.adding([mark(4, 7, "form", ["from"], confidence: 0.7)], to: [form, their], kept: [], in: text)
    check(marks.map(\.id) == [4, 2], "A new mark replaces one in the same place")
    let rough = "a b c d e f g h\n\nnext para x" as NSString
    let many = (0..<5).map { mark(10 + $0, $0 * 2, String(rough.substring(with: NSRange(location: $0 * 2, length: 1))), ["z"], confidence: 0.5 + Double($0) / 100) }
    let capped = PartnerMarks.adding(many + [mark(20, 25, "x", ["y"])], to: [], kept: [], in: rough)
    check(capped.map(\.id) == [12, 13, 14, 20], "Each paragraph keeps its \(PartnerMarks.maxPerParagraph) most confident marks: \(capped.map(\.id))")
    // Words the spell checker doesn't know stand in for the system's hidden underline: all are kept,
    // and one with no guess is marked with nothing to accept
    var unknown = (0..<5).map { index -> PartnerUncertainMark in
        var m = mark(30 + index, index * 2, String(rough.substring(with: NSRange(location: index * 2, length: 1))), ["z"])
        m.edit.isUnknownWord = true
        return m
    }
    unknown[0].candidates = []
    let withUnknown = PartnerMarks.adding(many + unknown, to: [], kept: [], in: rough)
    check(withUnknown.filter(\.isMisspelling).count == 5, "Unknown words aren't held back by the cap: \(withUnknown.map(\.id))")
    check(unknown[0].edit(choosing: 0).replacement == unknown[0].original && unknown[0].label.contains("isn't a word"),
          "A misspelling with no guess offers nothing to accept")
    check(PartnerMarks.paragraph(at: 3, in: rough) == NSRange(location: 0, length: 15), "A paragraph ends at a blank line")
    check(PartnerMarks.step(from: nil, by: 1, count: 3) == 0 && PartnerMarks.step(from: 2, by: 1, count: 3) == 0
          && PartnerMarks.step(from: 0, by: -1, count: 3) == 2, "Review steps through the marks in order, wrapping")
    check(PartnerMarks.index(at: 9, in: [form, their]) == 0 && PartnerMarks.index(at: 11, in: [form, their]) == 0
          && PartnerMarks.index(at: 7, in: [form, their]) == nil, "The caret is in a mark from its second character to just after it")
    check(form.label == "“form” could be “from” or “for”", "A mark says what it could be: \(form.label)")
    check(form.edit(choosing: 1).replacement == "for", "Choosing the other candidate")
    let two = ContextSpelling.suggestions(from: [
        ContextSpellingCandidate(kind: .wrongWord, original: "form", replacement: "from", confidence: 0.95, alternatives: ["for", "form", "FROM"]),
    ], paragraph: "I came form the shop.")
    check(two.first?.alternatives == ["for"] && two.first?.shouldApplyAtOnce == false,
          "A correction with two candidates is marked, not made: \(String(describing: two.first?.alternatives))")
    check(WritingPartnerDefaults.suggestions(UserDefaults(suiteName: "marks-tests-empty")!), "Suggestions (marking) is on by default")
    check(!WritingPartnerDefaults.announceMarks(UserDefaults(suiteName: "marks-tests-empty")!), "Announcing marks is off unless asked for")
}

// 16. Short-sentence pause punctuation (#263)
do {
    func pauseShort(_ text: String, caret: Int? = nil, flavor: MarkdownFlavor = .github) -> (automatic: [PartnerEdit], suggestions: [PartnerEdit]) {
        let doc = MarkdownDocument.parse(text, flavor: flavor)
        return PunctuateVoice.shortSentencePauseEdits(text: text, document: doc, flavor: flavor, caret: caret)
    }
    func appliedPause(_ text: String, caret: Int? = nil) -> String {
        let result = pauseShort(text, caret: caret)
        var ns = text as NSString
        for edit in result.automatic.sorted(by: { $0.range.location > $1.range.location }) {
            ns = ns.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        }
        return ns as String
    }

    // Typing tier still leaves < 4-word lines unpunctuated on Enter
    check(type("First paragraph.\n\nVery true\n").text == "First paragraph.\n\nVery true\n",
          "Typing tier leaves short sentence unpunctuated on Enter")
    check(type("First paragraph.\n\nI agree\n").text == "First paragraph.\n\nI agree\n",
          "Typing tier leaves 2-word verb sentence unpunctuated on Enter")

    // High-confidence short sentences between punctuated paragraphs
    check(appliedPause("First paragraph.\n\nVery true\n\nSecond paragraph.") == "First paragraph.\n\nVery true.\n\nSecond paragraph.",
          "Pause tier adds full stop to 'Very true'")
    check(appliedPause("First paragraph!\n\nI agree\n\nSecond paragraph?") == "First paragraph!\n\nI agree.\n\nSecond paragraph?",
          "Pause tier adds full stop to 'I agree'")
    check(appliedPause("First paragraph.\n\nIt works\n\nSecond paragraph.") == "First paragraph.\n\nIt works.\n\nSecond paragraph.",
          "Pause tier adds full stop to 'It works'")
    check(appliedPause("First paragraph.\n\nWe tried\n\nSecond paragraph.") == "First paragraph.\n\nWe tried.\n\nSecond paragraph.",
          "Pause tier adds full stop to 'We tried'")
    check(appliedPause("First paragraph.\n\nNot yet\n\nSecond paragraph.") == "First paragraph.\n\nNot yet.\n\nSecond paragraph.",
          "Pause tier adds full stop to 'Not yet'")
    check(appliedPause("First paragraph.\n\nMakes sense\n\nSecond paragraph.") == "First paragraph.\n\nMakes sense.\n\nSecond paragraph.",
          "Pause tier adds full stop to 'Makes sense'")
    check(appliedPause("First paragraph.\n\nIt's true\n\nSecond paragraph.") == "First paragraph.\n\nIt's true.\n\nSecond paragraph.",
          "Pause tier adds full stop to 'It's true'")
    check(appliedPause("First paragraph.\n\nWhy not\n\nSecond paragraph.") == "First paragraph.\n\nWhy not?\n\nSecond paragraph.",
          "Pause tier adds question mark to 'Why not'")
    check(appliedPause("First paragraph.\n\nDid it\n\nSecond paragraph.") == "First paragraph.\n\nDid it?\n\nSecond paragraph.",
          "Pause tier adds question mark to 'Did it'")
    check(appliedPause("First paragraph.\n\nHow so\n\nSecond paragraph.") == "First paragraph.\n\nHow so?\n\nSecond paragraph.",
          "Pause tier adds question mark to 'How so'")

    // Caret guard: resting on the candidate line does NOT punctuate; after Enter or moving off DOES
    let restingDoc = "First paragraph.\n\nVery true\n\nSecond paragraph."
    let lineEndCaret = ("First paragraph.\n\nVery true" as NSString).length
    check(pauseShort(restingDoc, caret: lineEndCaret).automatic.isEmpty,
          "Does not punctuate while caret rests at end of short line")
    check(pauseShort(restingDoc, caret: lineEndCaret - 2).automatic.isEmpty,
          "Does not punctuate while caret is inside short line")
    check(appliedPause(restingDoc, caret: lineEndCaret + 1) == "First paragraph.\n\nVery true.\n\nSecond paragraph.",
          "Punctuates once Enter or caret move leaves the short line")

    // Excluded cases
    check(pauseShort("First paragraph.\n\n## Very true\n\nSecond paragraph.").automatic.isEmpty, "Headings excluded")
    check(pauseShort("First paragraph.\n\nNext steps\n\nSecond paragraph.").automatic.isEmpty, "Title lines excluded")
    check(pauseShort("First paragraph.\n\nBackground\n\nSecond paragraph.").automatic.isEmpty, "Single-word title excluded")
    check(pauseShort("First paragraph.\n\nHow it works\n\nSecond paragraph.").automatic.isEmpty, "Title 'How it works' excluded")
    check(pauseShort("First paragraph.\n\n- Very true\n\nSecond paragraph.").automatic.isEmpty, "Bullet list items excluded")
    check(pauseShort("First paragraph.\n\n1. I agree\n\nSecond paragraph.").automatic.isEmpty, "Ordered list items excluded")
    check(pauseShort("First paragraph.\n\n- [ ] Not yet\n\nSecond paragraph.").automatic.isEmpty, "Task list items excluded")
    check(pauseShort("First paragraph.\n\nHi Sam\n\nSecond paragraph.").automatic.isEmpty, "Greetings excluded")
    check(pauseShort("First paragraph.\n\nThanks\n\nSecond paragraph.").automatic.isEmpty, "Thanks excluded")
    check(pauseShort("First paragraph.\n\nBest regards\n\nSecond paragraph.").automatic.isEmpty, "Sign-offs excluded")
    check(pauseShort("First paragraph.\n\nCheers\n\nSecond paragraph.").automatic.isEmpty, "Cheers excluded")
    check(pauseShort("First paragraph.\n\nVery true\n\nSecond paragraph.", flavor: .slack).automatic.isEmpty, "Slack chat excluded")
    check(pauseShort("Very true\n\nSecond paragraph.").automatic.isEmpty, "Top of document without preceding paragraph excluded")
    check(pauseShort("First paragraph.\n\nVery true").automatic.isEmpty, "Bottom of document without following paragraph excluded")
    check(pauseShort("First paragraph without stop\n\nVery true\n\nSecond paragraph.").automatic.isEmpty,
          "Unpunctuated preceding paragraph excluded")
    check(pauseShort("First paragraph.\n\nVery true\n\nSecond paragraph without stop").automatic.isEmpty,
          "Unpunctuated following paragraph excluded")
    check(pauseShort("First paragraph.\n\n```\nVery true\n```\n\nSecond paragraph.").automatic.isEmpty, "Code blocks excluded")
    check(pauseShort("First paragraph.\n\n`Very true`\n\nSecond paragraph.").automatic.isEmpty, "Inline code excluded")
    check(pauseShort("First paragraph.\n\n$x = 1$\n\nSecond paragraph.").automatic.isEmpty, "Math excluded")
    check(pauseShort("First paragraph.\n\nhttps://example.com\n\nSecond paragraph.").automatic.isEmpty, "URLs excluded")

    // Low-confidence Suggestions (single-word replies & bare verb phrases)
    let agreed = pauseShort("First paragraph.\n\nAgreed\n\nSecond paragraph.")
    check(agreed.automatic.isEmpty && agreed.suggestions.count == 1 && agreed.suggestions[0].replacement == "Agreed.",
          "Single-word reply 'Agreed' goes to low-confidence Suggestions")
    let checkResults = pauseShort("First paragraph.\n\nCheck results\n\nSecond paragraph.")
    check(checkResults.automatic.isEmpty && checkResults.suggestions.count == 1 && checkResults.suggestions[0].replacement == "results.",
          "Bare verb phrase 'Check results' goes to low-confidence Suggestions")
    let titleCaseResults = pauseShort("First paragraph.\n\nCheck Results\n\nSecond paragraph.")
    check(titleCaseResults.automatic.isEmpty && titleCaseResults.suggestions.isEmpty,
          "Title-cased 'Check Results' is excluded as a title")
}
// MARK: - Proper Capitals: Days, Months, Languages and Names (#266)
do {
    // Unambiguous days, months, languages/nationalities, plurals and possessives
    expect("meet on monday ", "Meet on Monday ")
    expect("on mondays we sync ", "On Mondays we sync ")
    expect("monday's notes ", "Monday's notes ")
    expect("monday's notes ", "Monday’s notes ", isActive: { $0 == .properCapitals || $0 == .curlyQuotes || $0 == .sentenceCase })
    expect("in january and december ", "In January and December ")
    expect("she speaks english, french and japanese ", "She speaks English, French and Japanese ")
    expect("put some english on it ", "Put some english on it ")

    // Ambiguous words: calendar/language/country vs common words
    expect("see you in may ", "See you in May ")
    expect("born on 15th of may ", "Born on 15th of May ")
    expect("scheduled for may 2026 ", "Scheduled for May 2026 ")
    expect("from april and may ", "From April and May ")
    expect("between may and june ", "Between May and June ")
    expect("logging in may fail ", "Logging in may fail ")
    expect("we may go later ", "We may go later ")
    expect("come what may ", "Come what may ")

    expect("starting in march ", "Starting in March ")
    expect("due march 15 ", "Due March 15 ")
    expect("from february and march ", "From February and March ")
    expect("a long march ", "A long march ")
    expect("they march on ", "They march on ")
    expect("we will march ", "We will march ")

    expect("back in august ", "Back in August ")
    expect("on august 12 ", "On August 12 ")
    expect("an august gathering ", "An august gathering ")
    expect("his august presence ", "His august presence ")

    expect("they speak polish ", "They speak Polish ")
    expect("written in polish ", "Written in Polish ")
    expect("the polish language ", "The Polish language ")
    expect("bought nail polish ", "Bought nail polish ")
    expect("polish the table ", "Polish the table ")
    expect("covered in polish ", "Covered in polish ")

    expect("traveling in china ", "Traveling in China ")
    expect("japan and china ", "Japan and China ")
    expect("fine bone china ", "Fine bone china ")
    expect("a china cup ", "A china cup ")
    expect("pieces of china ", "Pieces of china ")

    expect("speaks danish ", "Speaks Danish ")
    expect("a cheese danish ", "A cheese danish ")
    expect("speaks mandarin ", "Speaks Mandarin ")
    expect("a mandarin orange ", "A mandarin orange ")

    // Per-language rules & Simulator emptyTagger safety
    expect("am montag im januar ist das wetter kalt ", "Am Montag im Januar ist das wetter kalt ", isActive: { $0 == .properCapitals || $0 == .sentenceCase })
    expect("am 5. august treffen wir uns ", "Am 5. August treffen wir uns ", isActive: { $0 == .properCapitals || $0 == .sentenceCase })
    expect("ik spreek nederlands en engels ", "Ik spreek Nederlands en Engels ")
    expect("op maandag in januari ", "Op maandag in januari ")
    expect("le lundi en janvier ", "Le lundi en janvier ")
    expect("el lunes en enero ", "El lunes en enero ")
    expect("see you in may ", "See you in May ", tagger: emptyTagger)
    expect("logging in may fail ", "Logging in may fail ", tagger: emptyTagger)
    expect("polish the table ", "Polish the table ", tagger: emptyTagger)

    // Protected contexts: Slack, code, math, HTML, tables, front matter, link URLs, domains, repeated lowercase
    expect("meet on monday ", "meet on monday ", flavor: .slack)
    expect("use `monday` ", "Use `monday` ")
    expect("math $monday$ ", "Math $monday$ ")
    expect("see [monday](https://example.com/monday) ", "See [Monday](https://example.com/monday) ")
    expect("visit monday.com ", "Visit monday.com ")
    expect("see monday ", "monday was busy. See monday ", after: "monday was busy. ")
    expect("write ", "---\ntitle: monday\n---\n\nWrite ", after: "---\ntitle: monday\n---\n\n")

    // Pause-tier proper nouns via deterministic mock name-tagger
    let mockTagger: ProperCapitals.NameTagger = { text in
        let ns = text as NSString
        var out: [(NSRange, NLTag?)] = []
        for (word, tag) in [("paris", NLTag.placeName), ("google", NLTag.organizationName), ("sarah", NLTag.personalName), ("new york", NLTag.placeName), ("china", NLTag.placeName), ("apple", NLTag.organizationName)] {
            var search = 0
            while search < ns.length {
                let r = ns.range(of: word, options: [], range: NSRange(location: search, length: ns.length - search))
                if r.location == NSNotFound { break }
                out.append((r, tag))
                search = NSMaxRange(r)
            }
        }
        return out
    }

    let docText = "I met sarah in paris and visited new york for google."
    let pauseEdits = ProperCapitals.pauseEdits(
        paragraph: docText,
        paragraphRange: NSRange(location: 0, length: (docText as NSString).length),
        documentText: docText,
        caret: (docText as NSString).length,
        flavor: .github,
        mode: .copyedit,
        nameTagger: mockTagger
    )
    check(pauseEdits.map(\.original) == ["sarah", "paris", "new york", "google"], "Pause tier detects lowercase proper nouns")
    check(pauseEdits.map(\.replacement) == ["Sarah", "Paris", "New York", "Google"], "Pause tier title-cases proper nouns")
    check(pauseEdits.allSatisfy { $0.rules == [.properCapitals] && ($0.confidence ?? 1) < GrammarVoice.autoConfidenceThreshold }, "Pause tier emits low-confidence .properCapitals marks")

    // Repeated lowercase, domain tokens, and food/material homographs are skipped
    let repeatedDoc = "google is fast. I use google every day. Also fine china and ate an apple."
    let repeatedEdits = ProperCapitals.pauseEdits(
        paragraph: repeatedDoc,
        paragraphRange: NSRange(location: 0, length: (repeatedDoc as NSString).length),
        documentText: repeatedDoc,
        caret: (repeatedDoc as NSString).length,
        flavor: .github,
        mode: .copyedit,
        nameTagger: mockTagger
    )
    check(repeatedEdits.isEmpty, "Pause tier skips repeated lowercase words and material/food homographs")

    // Slack profile disables properCapitals pause edits
    let slackEdits = ProperCapitals.pauseEdits(
        paragraph: docText,
        paragraphRange: NSRange(location: 0, length: (docText as NSString).length),
        documentText: docText,
        caret: (docText as NSString).length,
        flavor: .slack,
        mode: .copyedit,
        nameTagger: mockTagger
    )
    check(slackEdits.isEmpty, "Pause tier skips Slack flavor")

    // NLTagger smoke test on macOS
    let nlText = "I flew to paris to meet sarah."
    let nlEdits = ProperCapitals.pauseEdits(
        paragraph: nlText,
        paragraphRange: NSRange(location: 0, length: (nlText as NSString).length),
        documentText: nlText,
        caret: (nlText as NSString).length,
        flavor: .github,
        mode: .copyedit
    )
    check(nlEdits.contains { $0.original == "paris" && $0.replacement == "Paris" } || nlEdits.contains { $0.original == "sarah" && $0.replacement == "Sarah" }, "macOS NLTagger detects lowercase proper nouns")

    // Learning from undo disables .properCapitals after two undos in a row
    var learnedStats = WritingPartnerStats()
    check(learnedStats.isActive(.properCapitals), "properCapitals starts active")
    learnedStats.undone(.properCapitals)
    learnedStats.undone(.properCapitals)
    check(!learnedStats.isActive(.properCapitals), "Two undos disable properCapitals")
}

// MARK: - Swash Pro gating for Ghostwrite (#268)
do {
    check(WritingPartnerMode.off.effective(isSubscribed: false) == .off, "Off stays Off without Pro")
    check(WritingPartnerMode.off.effective(isSubscribed: true) == .off, "Off stays Off with Pro")
    check(WritingPartnerMode.copyedit.effective(isSubscribed: false) == .copyedit, "Copyedit stays Copyedit without Pro")
    check(WritingPartnerMode.copyedit.effective(isSubscribed: true) == .copyedit, "Copyedit stays Copyedit with Pro")
    check(WritingPartnerMode.ghostwrite.effective(isSubscribed: false) == .copyedit, "Ghostwrite acts as Copyedit without Pro")
    // Copyedit needs Swash Pro or Apple Intelligence: without either the partner is off
    check(WritingPartnerMode.copyedit.effective(isSubscribed: false, canCopyedit: false) == .off, "Copyedit is off without Pro or Apple Intelligence")
    check(WritingPartnerMode.ghostwrite.effective(isSubscribed: false, canCopyedit: false) == .off, "Lapsed Ghostwrite is off without Apple Intelligence")
    check(WritingPartnerMode.copyedit.effective(isSubscribed: true, canCopyedit: false) == .copyedit, "Copyedit runs with Pro alone")
    check(WritingPartnerMode.ghostwrite.effective(isSubscribed: true, canCopyedit: false) == .ghostwrite, "Ghostwrite runs with Pro alone")
    check(WritingPartnerMode.copyedit.effective(isSubscribed: false, canCopyedit: true) == .copyedit, "Copyedit runs with Apple Intelligence alone")
    check(WritingPartnerMode.ghostwrite.effective(isSubscribed: true) == .ghostwrite, "Ghostwrite stays Ghostwrite with Pro")
    check(!WritingPartnerMode.copyedit.hasLapsedGhostwrite(isSubscribed: false), "Copyedit is not lapsed Ghostwrite")
    check(WritingPartnerMode.ghostwrite.hasLapsedGhostwrite(isSubscribed: false), "Ghostwrite without Pro is lapsed")
    check(!WritingPartnerMode.ghostwrite.hasLapsedGhostwrite(isSubscribed: true), "Ghostwrite with Pro is not lapsed")

    let suiteName = "ghostwrite-pro-gating-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let savedIsPixerate = WritingBandleaderFactory.isPixerateAvailable
    defer {
        WritingBandleaderFactory.isPixerateAvailable = savedIsPixerate
        defaults.removePersistentDomain(forName: suiteName)
    }

    defaults.set(WritingPartnerMode.ghostwrite.rawValue, forKey: WritingPartnerDefaults.mode)
    WritingBandleaderFactory.isPixerateAvailable = { false }
    check(WritingPartnerDefaults.mode(defaults) == .copyedit, "Stored Ghostwrite resolves to Copyedit while Pro is inactive")
    check(WritingPartnerDefaults.storedMode(defaults) == .ghostwrite, "Stored Ghostwrite preference is preserved while Pro is inactive")
    check(defaults.string(forKey: WritingPartnerDefaults.mode) == WritingPartnerMode.ghostwrite.rawValue, "UserDefaults string remains ghostwrite")
    let migrated = WritingPartnerDefaults.migrateExistingInstall(defaults)
    check(migrated == .ghostwrite && defaults.string(forKey: WritingPartnerDefaults.mode) == WritingPartnerMode.ghostwrite.rawValue,
          "migrateExistingInstall preserves stored ghostwrite before entitlements load")

    WritingBandleaderFactory.isPixerateAvailable = { true }
    check(WritingPartnerDefaults.mode(defaults) == .ghostwrite, "Stored Ghostwrite returns as soon as Pro becomes active")
}

// Run-on sentences and comma splices on pause (#261)
do {
    // 1. JazzTextSuggestionKind.punctuation & lenient decoding in older/newer clients
    check(JazzTextSuggestionKind.punctuation.rawValue == "punctuation", "JazzTextSuggestionKind.punctuation rawValue")
    check(JazzTextSuggestionKind.punctuation.isInlineEdit, "punctuation suggestion kind is an inline edit")
    check(!JazzTextSuggestionKind.punctuation.isSpellingKind, "punctuation suggestion kind is not a spelling kind")
    check(JazzTextSuggestionKind.punctuation.title == "Fix punctuation", "punctuation suggestion kind title")

    let lenientJSON = """
    {
      "genre": "prose",
      "palette": [{ "voice": "punctuate", "strength": 1.0 }],
      "suggestions": [
        {
          "kind": "future-unknown-kind",
          "range": { "start": 0, "end": 4 },
          "replacement": "test",
          "why": "Unknown future kind"
        },
        {
          "kind": "punctuation",
          "range": { "start": 7, "end": 15 },
          "replacement": "late. We",
          "why": "Comma splice",
          "confidence": 0.91
        }
      ],
      "why": "Punctuation check"
    }
    """
    let lenientDecoded = try JSONDecoder().decode(JazzTextLeadResponse.self, from: Data(lenientJSON.utf8))
    check(lenientDecoded.suggestions.count == 1 && lenientDecoded.suggestions.first?.kind == .punctuation,
          "JazzTextLeadResponse decodes suggestions leniently, skipping unknown kinds")

    // 2. PunctuationRule.runOnSentences & learning from ⌘Z
    check(PunctuationRule.runOnSentences.title == "Run-on sentences", "Rule title: Run-on sentences")
    check(WritingPartnerStats.schemaRuleKey(for: .runOnSentences) == "run-on-sentences", "Schema key for runOnSentences")
    let defaults = UserDefaults(suiteName: "swash-run-on-tests")!
    defaults.removePersistentDomain(forName: "swash-run-on-tests")
    check(WritingPartnerDefaults.isRuleEnabled(.runOnSentences, defaults), "Run-on sentences enabled by default")

    var stats = WritingPartnerStats()
    check(stats.isActive(.runOnSentences), "Run-on sentences starts active")
    stats.undone(.runOnSentences)
    check(stats.isActive(.runOnSentences), "Run-on sentences stays active after one undo")
    stats.undone(.runOnSentences)
    check(!stats.isActive(.runOnSentences), "Run-on sentences stops after two undos")

    let voiceState = WritingPartnerStats().toVoiceState()
    check(voiceState.rules["run-on-sentences"] != nil, "Voice state schema includes run-on-sentences")
    defaults.removePersistentDomain(forName: "swash-run-on-tests")

    // 3. OnDeviceWritingBandleader.instructions & OnDevicePunctuationCorrection
    check(OnDeviceWritingBandleader.instructions.contains("run-on")
          && OnDeviceWritingBandleader.instructions.contains("comma splice")
          && OnDeviceWritingBandleader.instructions.contains("never the words"),
          "OnDeviceWritingBandleader.instructions asks for run-on and comma-splice fixes without rewriting words")

    let fusedPara = "We were thinking about where to go next very strange behaviour."
    let splicePara = "It was late, we went home."
    #if canImport(FoundationModels)
    if #available(macOS 26.0, *) {
        let onDevicePunct = OnDeviceLeadResponse(
            genre: .prose,
            palette: [OnDeviceVoice(voice: .punctuate, strength: 1.0, disabledRules: nil)],
            punctuation: [
                OnDevicePunctuationCorrection(
                    original: "next very",
                    replacement: "next. Very",
                    confidence: 0.92,
                    why: "Fused sentences"
                ),
                OnDevicePunctuationCorrection(
                    original: "go next very strange",
                    replacement: "go next, which is very strange",
                    confidence: 0.95,
                    why: "Word rewrite should be dropped"
                )
            ],
            why: "Run-on check"
        )
        let converted = onDevicePunct.toJazzTextLeadResponse(paragraph: fusedPara)
        check(converted.suggestions.count == 1 && converted.suggestions.first?.kind == .punctuation,
              "OnDeviceLeadResponse converts valid punctuation correction and drops word rewrites")
        check(converted.suggestions.first?.replacement == "next. Very",
              "OnDeviceLeadResponse punctuation replacement preserved")
    }
    #endif

    // 4. BandleaderSuggestionPlanner & stubbed OnDeviceWritingBandleader
    let stubbedLeader = OnDeviceWritingBandleader(customGenerator: { req in
        if req.paragraph == splicePara {
            return JazzTextLeadResponse(
                genre: .prose,
                palette: [],
                suggestions: [
                    JazzTextSuggestion(kind: .punctuation, range: JazzTextRange(start: 7, end: 15),
                                       replacement: "late. We", why: "Comma splice", confidence: 0.90)
                ],
                why: "Comma splice"
            )
        }
        return nil
    })
    let stubbedResp = try await stubbedLeader.lead(request: JazzTextLeadRequest(paragraph: splicePara))!
    let splicePlan = BandleaderSuggestionPlanner.plan(
        response: stubbedResp,
        paragraph: splicePara,
        paragraphRange: NSRange(location: 0, length: (splicePara as NSString).length),
        documentText: splicePara,
        mode: .copyedit,
        memory: BandleaderSessionMemory()
    )
    check(splicePlan.automaticEdits.count == 1 && splicePlan.automaticEdits.first?.rules == [.runOnSentences],
          "High-confidence comma splice plays automatically with .runOnSentences rule")
    check(splicePlan.automaticEdits.first?.replacement == "late. We", "Comma splice fix applied")

    // Semicolon and coordinating conjunction fixes for comma splices are allowed; word rewrites are rejected
    check(RunOnPunctuation.isValidPunctuationFix(original: "late, we", replacement: "late; we"),
          "Semicolon fix for comma splice is allowed")
    check(RunOnPunctuation.isValidPunctuationFix(original: "late, we", replacement: "late, so we"),
          "Coordinating conjunction fix for comma splice is allowed")
    check(!RunOnPunctuation.isValidPunctuationFix(original: "It was late, we went home.", replacement: "Because it was late, we went home."),
          "Word rewrite is rejected by RunOnPunctuation guard")
    check(!RunOnPunctuation.isValidPunctuationFix(original: "late, we", replacement: "late, We"),
          "Capitalizing after a comma without sentence-ending punctuation is rejected")

    // Confidence thresholds: below 0.85 offered, below 0.5 dropped
    let thresholdResp = JazzTextLeadResponse(
        genre: .prose,
        palette: [],
        suggestions: [
            JazzTextSuggestion(kind: .punctuation, range: JazzTextRange(start: 7, end: 15),
                               replacement: "late; we", why: "Uncertain splice", confidence: 0.70),
            JazzTextSuggestion(kind: .punctuation, range: JazzTextRange(start: 16, end: 25),
                               replacement: "went. Home", why: "Too low", confidence: 0.35)
        ],
        why: "Thresholds"
    )
    let thresholdPlan = BandleaderSuggestionPlanner.plan(
        response: thresholdResp,
        paragraph: splicePara,
        paragraphRange: NSRange(location: 0, length: (splicePara as NSString).length),
        documentText: splicePara,
        mode: .copyedit,
        memory: BandleaderSessionMemory()
    )
    check(thresholdPlan.automaticEdits.isEmpty && thresholdPlan.offeredEdits.count == 1
          && thresholdPlan.offeredEdits.first?.replacement == "late; we",
          "Below-threshold punctuation fix is offered as suggestion, and < 0.5 is dropped")

    // Held back in poems, dialogue, quotations, Slack, and when rule is inactive
    let poemPlan = BandleaderSuggestionPlanner.plan(
        response: JazzTextLeadResponse(genre: .poem, palette: [], suggestions: thresholdResp.suggestions, why: "Verse"),
        paragraph: splicePara,
        paragraphRange: NSRange(location: 0, length: (splicePara as NSString).length),
        documentText: splicePara,
        mode: .copyedit,
        memory: BandleaderSessionMemory()
    )
    check(poemPlan.automaticEdits.isEmpty && poemPlan.offeredEdits.isEmpty, "Run-on fixes held back in poems")

    let quotePara = "\"It was late, we went home.\""
    let quotePlan = BandleaderSuggestionPlanner.plan(
        response: JazzTextLeadResponse(
            genre: .prose,
            palette: [],
            suggestions: [
                JazzTextSuggestion(kind: .punctuation, range: JazzTextRange(start: 8, end: 16),
                                   replacement: "late. We", why: "Comma splice", confidence: 0.95)
            ],
            why: "Dialogue"
        ),
        paragraph: quotePara,
        paragraphRange: NSRange(location: 0, length: (quotePara as NSString).length),
        documentText: quotePara,
        mode: .copyedit,
        memory: BandleaderSessionMemory()
    )
    check(quotePlan.automaticEdits.isEmpty && quotePlan.offeredEdits.isEmpty, "Run-on fixes held back in dialogue/quotations")

    let disabledRulePlan = BandleaderSuggestionPlanner.plan(
        response: stubbedResp,
        paragraph: splicePara,
        paragraphRange: NSRange(location: 0, length: (splicePara as NSString).length),
        documentText: splicePara,
        mode: .copyedit,
        isRuleActive: { $0 != .runOnSentences },
        memory: BandleaderSessionMemory()
    )
    check(disabledRulePlan.automaticEdits.isEmpty && disabledRulePlan.offeredEdits.isEmpty,
          "Run-on fixes stop when .runOnSentences is inactive (learned from ⌘Z)")
}

// Punctuation spacing and doubled punctuation (#264, PunctuateVoice typing tier)
expect("Word ,next ", "Word, next ")
expect("Word , next ", "Word, next ")
expect("Word . ", "Word. ")
expect("Word ; next ", "Word; next ")
expect("Word : next ", "Word: next ")
expect("Word ? ", "Word? ")
expect("Word ! ", "Word! ")
expect("End.Next ", "End. Next ")
expect("Hello,world ", "Hello, world ")
expect("One;two ", "One; two ")
expect("Note:see ", "Note: see ")
expect("Why?Because ", "Why? Because ")
expect("Stop!Now ", "Stop! Now ")
expect("Word,, ", "Word, ")
expect("Word.. ", "Word. ")
expect("Word;; ", "Word; ")
expect("Word,,next ", "Word, next ")
expect("End..Next ", "End. Next ")
// Ellipsis, !!, ?! left alone
expect("Word... ", "Word... ")
expect("Wait... ", "Wait... ")
expect("Wait!! ", "Wait!! ")
expect("What?! ", "What?! ")
// Decimals, times, abbreviations, URLs, file names, domains left alone
expect("Pi is 3.14 ", "Pi is 3.14 ")
expect("At 10:30 ", "At 10:30 ")
expect("Use e.g. this ", "Use e.g. this ")
expect("Also i.e. that ", "Also i.e. that ", isActive: { $0 == .formatSpacing })
expect("Visit https://example.com ", "Visit https://example.com ")
expect("Check www.example.com ", "Check www.example.com ")
expect("Open file.txt ", "Open file.txt ")
expect("Edit Package.swift ", "Edit Package.swift ")
expect("See example.com ", "See example.com ")
expect("Open .gitignore ", "Open .gitignore ")
expect("Hello :) ", "Hello :) ")
expect("React :smile: ", "React :smile: ")
// Non-prose and Slack left alone
expect("`word ,next` ", "`word ,next` ")
expect("$a,b$ ", "$a,b$ ")
expect("[link ,here](https://example.com) ", "[link ,here](https://example.com) ")
expect("word ,next ", "word ,next ", flavor: .slack)
// French spacing before ?, !, :, ; stays; space before , and . is still removed
expect("Bonjour ! Comment ça va ? ", "Bonjour ! Comment ça va ? ")
expect("Oui : c'est vrai ; merci ! ", "Oui : c'est vrai ; merci ! ")
expect("Bonjour , comment ça va . ", "Bonjour, comment ça va. ")

runFormattingTests()
runUnmatchedMarksTests()
runChoicesTests()
runRecheckTests()

do {
    let suiteName = "writing-partner-mode-pro-gating-\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: suiteName)!
    defer { suite.removePersistentDomain(forName: suiteName) }

    suite.set(WritingPartnerMode.ghostwrite.rawValue, forKey: WritingPartnerDefaults.mode)
    check(WritingPartnerDefaults.effectiveMode(suite, hasPro: false) == .copyedit,
          "Ghostwrite falls back to Copyedit when Swash Pro is unavailable")
    check(WritingPartnerDefaults.storedMode(suite) == .ghostwrite,
          "Fallback does not overwrite stored ghostwrite preference in UserDefaults")
    check(WritingPartnerDefaults.effectiveMode(suite, hasPro: true) == .ghostwrite,
          "Ghostwrite stays active when Swash Pro is available")

    let freeBridge = WritingPartnerProBridge(isSubscribed: false, hasLoadedEntitlements: true)
    suite.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
    var paywallOpened = 0
    let switchedFree = freeBridge.selectMode(.ghostwrite, defaults: suite) { paywallOpened += 1 }
    check(!switchedFree && paywallOpened == 1,
          "Selecting Ghostwrite without Pro triggers paywall and returns false")
    check(WritingPartnerDefaults.storedMode(suite) == .copyedit,
          "Selecting Ghostwrite without Pro leaves stored mode unchanged")

    let proBridge = WritingPartnerProBridge(isSubscribed: true, hasLoadedEntitlements: true)
    let switchedPro = proBridge.selectMode(.ghostwrite, defaults: suite) { paywallOpened += 1 }
    check(switchedPro && paywallOpened == 1,
          "Selecting Ghostwrite with Pro succeeds without opening paywall")
    check(WritingPartnerDefaults.storedMode(suite) == .ghostwrite,
          "Selecting Ghostwrite with Pro writes ghostwrite to UserDefaults")

    // Without Apple Intelligence, Copyedit needs Swash Pro too: badged, and choosing it opens the sheet
    let savedCopyedit = WritingBandleaderFactory.isCopyeditAvailable
    WritingBandleaderFactory.isCopyeditAvailable = { false }
    check(freeBridge.needsPro(.copyedit) && freeBridge.needsPro(.ghostwrite) && !freeBridge.needsPro(.off),
          "Without Apple Intelligence or Pro, Copyedit and Ghostwrite need Pro")
    check(!proBridge.needsPro(.copyedit), "Copyedit doesn't need Pro with Pro")
    suite.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
    let switchedCopyedit = freeBridge.selectMode(.copyedit, defaults: suite) { paywallOpened += 1 }
    check(!switchedCopyedit && paywallOpened == 2 && WritingPartnerDefaults.storedMode(suite) == .off,
          "Choosing Copyedit without Apple Intelligence or Pro opens the paywall and keeps Off")
    WritingBandleaderFactory.isCopyeditAvailable = { true }
    check(!freeBridge.needsPro(.copyedit), "With Apple Intelligence, Copyedit doesn't need Pro")
    WritingBandleaderFactory.isCopyeditAvailable = savedCopyedit
}

// Reviewing a paragraph (text typed with Copyedit off, typos the voice couldn't fix): offered, not made
do {
    let text = "i cant count the reasons i shoudl stay one bone they all just fasdfe a way.\n\n"
    let ns = text as NSString
    let paragraph = NSRange(location: 0, length: ns.range(of: "\n").location)
    let reviewSpelling: (String, NSRange, String) -> String? = { word, _, _ in ["shoudl": "should"][word] }
    let unknown: (String, NSRange) -> [(range: NSRange, guesses: [String])] = { text, range in
        let ns = text as NSString
        return ["shoudl", "fasdfe"].compactMap { word in
            let r = ns.range(of: word, options: [], range: range)
            return r.location == NSNotFound ? nil : (r, word == "fasdfe" ? ["faded", "fasted"] : ["should"])
        }
    }
    let edits = PunctuateVoice.reviewEdits(
        text: text, range: paragraph, document: MarkdownDocument.parse(text), flavor: .github,
        caret: ns.length, isActive: { !$0.isTypography }, spellingCorrection: reviewSpelling, misspellings: unknown
    )
    let pairs = edits.map { "\($0.original)→\($0.replacement)" }
    check(pairs.contains("i→I") || pairs.contains("i cant→I can't"), "Review offers the capital I typed before Copyedit was on: \(pairs)")
    check(pairs.contains { $0.hasSuffix("can't") }, "Review offers the apostrophe in cant: \(pairs)")
    check(pairs.contains("shoudl→should"), "Review offers the spell checker's correction: \(pairs)")
    check(edits.first { $0.original == "fasdfe" }.map { $0.replacement == "faded" && $0.alternatives == ["fasted"] } == true,
          "Review offers an unknown word with the spell checker's guesses: \(pairs)")
    check(edits.filter { $0.original == "shoudl" }.count == 1, "A word the voice corrects isn't offered twice: \(pairs)")
    check(edits.allSatisfy { $0.confidence != nil }, "Review edits are ranked for the per-paragraph cap")

    // The word the caret is in is still being typed
    let typing = "we went to teh"
    let typingEdits = PunctuateVoice.reviewEdits(
        text: typing, range: NSRange(location: 0, length: (typing as NSString).length), document: MarkdownDocument.parse(typing),
        flavor: .github, caret: (typing as NSString).length, isActive: { !$0.isTypography },
        spellingCorrection: fakeSpelling, misspellings: { _, _ in [(NSRange(location: 11, length: 3), ["the"])] }
    )
    check(!typingEdits.contains { $0.original == "teh" }, "Review leaves the word at the caret alone: \(typingEdits.map(\.original))")

    // Code isn't reviewed
    let code = "Run `fasdfe` now.\n"
    let codeEdits = PunctuateVoice.reviewEdits(
        text: code, range: NSRange(location: 0, length: 17), document: MarkdownDocument.parse(code), flavor: .github,
        caret: nil, isActive: { !$0.isTypography }, spellingCorrection: nil,
        misspellings: { _, _ in [(NSRange(location: 5, length: 6), ["faded"])] }
    )
    check(codeEdits.isEmpty, "Review leaves code alone: \(codeEdits.map(\.original))")
}

// Clause commas before and, or, so, yet, and for (#262, SWA-103)
do {
    check(PunctuationRule.clauseCommaAnd.title == "Commas before “and”", "Rule title: Commas before “and”")
    check(PunctuationRule.clauseCommaOr.title == "Commas before “or”", "Rule title: Commas before “or”")
    check(PunctuationRule.clauseCommaSo.title == "Commas before “so”", "Rule title: Commas before “so”")
    check(PunctuationRule.clauseCommaYet.title == "Commas before “yet”", "Rule title: Commas before “yet”")
    check(PunctuationRule.clauseCommaFor.title == "Commas before “for”", "Rule title: Commas before “for”")
    check(WritingPartnerStats.schemaRuleKey(for: .clauseCommaAnd) == "clause-comma-and", "Schema key: clause-comma-and")
    check(WritingPartnerStats.schemaRuleKey(for: .clauseCommaOr) == "clause-comma-or", "Schema key: clause-comma-or")
    check(WritingPartnerStats.schemaRuleKey(for: .clauseCommaSo) == "clause-comma-so", "Schema key: clause-comma-so")
    check(WritingPartnerStats.schemaRuleKey(for: .clauseCommaYet) == "clause-comma-yet", "Schema key: clause-comma-yet")
    check(WritingPartnerStats.schemaRuleKey(for: .clauseCommaFor) == "clause-comma-for", "Schema key: clause-comma-for")

    expect("I finished the early draft and I sent ", "I finished the early draft, and I sent ")
    expect("You can stay right here or you can come ", "You can stay right here, or you can come ")
    expect("It was late so we went ", "It was late, so we went ")
    expect("He tried hard yet he missed ", "He tried hard, yet he missed ")
    expect("We stayed indoors for the storm was ", "We stayed indoors, for the storm was ")

    // Cases that must not fire
    expect("I bought apples and pears ", "I bought apples and pears ")
    expect("She went home and slept ", "She went home and slept ")
    expect("I ran and I won ", "I ran and I won ")
    expect("I waited for the bus ", "I waited for the bus ")
    expect("I don't need an account or an internet connection to get ", "I don't need an account or an internet connection to get ")

    // Per-conjunction ⌘Z learning: undoing clauseCommaAnd stops "and" while keeping "or"/"so"/"yet"/"for"/"but" active
    var stats = WritingPartnerStats()
    stats.undone(.clauseCommaAnd)
    stats.undone(.clauseCommaAnd)
    check(stats.hasUsed(.clauseCommaAnd) && !stats.isActive(.clauseCommaAnd),
          "Undoing clauseCommaAnd twice disables only clauseCommaAnd")
    check(stats.isActive(.clauseComma) && stats.isActive(.clauseCommaOr) && stats.isActive(.clauseCommaSo)
          && stats.isActive(.clauseCommaYet) && stats.isActive(.clauseCommaFor),
          "Other clause-comma conjunctions stay active after undoing clauseCommaAnd")
    let (afterUndo, undoRules) = type("I finished the early draft and I sent ", isActive: { !$0.isTypography && stats.isActive($0) })
    check(afterUndo == "I finished the early draft and I sent " && !undoRules.contains(.clauseCommaAnd),
          "Disabled clauseCommaAnd no longer inserts a comma before and: \(afterUndo)")
}

// Opening words, conjunctive adverbs, direct address, and greetings (#260)
do {
    // Interjections and answer words
    expect("Yes that's right ", "Yes, that's right ")
    expect("No thanks ", "No, thanks ")
    expect("Well actually we should go ", "Well, actually we should go ")
    expect("Oh I see ", "Oh, I see ")
    expect("OK let's start ", "OK, let's start ")
    expect("Sure I can help ", "Sure, I can help ")

    // Conjunctive adverbs and multi-word opening phrases
    expect("However the plan failed ", "However, the plan failed ")
    expect("Meanwhile the build finished ", "Meanwhile, the build finished ")
    expect("Therefore we should ship ", "Therefore, we should ship ")
    expect("Of course it works ", "Of course, it works ")
    expect("In fact it's faster ", "In fact, it's faster ")
    expect("For example we could cache it ", "For example, we could cache it ")

    // Direct address: decided once the word after the name is typed
    expect("Thanks John for the review ", "Thanks, John for the review ")
    expect("Sam please wait ", "Sam, please wait ")

    // House-style greeting commas (separate learned rule), also decided at the word after the name
    expect("Hi Sam how are you ", "Hi, Sam how are you ")
    expect("Hello Alice and welcome ", "Hello, Alice and welcome ")

    // Protected contexts and Slack profile stay untouched
    expect("See `Yes I know` ", "See `Yes I know` ")
    expect("Yes that's right ", "Yes that's right ", flavor: .slack)
    expect("Hi Sam how are you ", "Hi Sam how are you ", flavor: .slack)

    // False-positive guards
    expect("However hard we try ", "However hard we try ")
    expect("Oh my god ", "Oh my god ")
    expect("However we do it ", "However we do it ")
    expect("However you look at it ", "However you look at it ")
    expect("Sam thanks you ", "Sam thanks you ")
    expect("Hey Jude is a song ", "Hey Jude is a song ")
    expect("Hello World is a program ", "Hello World is a program ")

    // Rule metadata and schema keys
    check(PunctuationRule.openingComma.title == "Commas after opening words and names",
          "Rule title: Commas after opening words and names")
    check(PunctuationRule.greetingComma.title == "Commas in greetings",
          "Rule title: Commas in greetings")
    check(WritingPartnerStats.schemaRuleKey(for: .openingComma) == "opening-comma",
          "Schema rule key: opening-comma")
    check(WritingPartnerStats.schemaRuleKey(for: .greetingComma) == "greeting-comma",
          "Schema rule key: greeting-comma")

    // Separate learning: undoing "Hi, Sam" twice disables greetingComma while keeping openingComma active
    var stats = WritingPartnerStats()
    stats.undone(.greetingComma)
    stats.undone(.greetingComma)
    check(!stats.isActive(.greetingComma), "Two undos disable greetingComma")
    check(stats.isActive(.openingComma), "Undoing greetingComma keeps openingComma active")

    let isActive: (PunctuationRule) -> Bool = { stats.isActive($0) }
    let greetingText = "Hi Sam how "
    let greetingEdits = PunctuateVoice.edits(
        text: greetingText,
        boundary: (greetingText as NSString).length - 1,
        document: MarkdownDocument.parse(greetingText, flavor: .github),
        flavor: .github,
        isActive: isActive
    )
    check(greetingEdits.isEmpty, "Learned greetingComma off stops Hi Sam -> Hi, Sam: \(greetingEdits)")

    let openingText = "However the "
    let openingEdits = PunctuateVoice.edits(
        text: openingText,
        boundary: (openingText as NSString).length - 1,
        document: MarkdownDocument.parse(openingText, flavor: .github),
        flavor: .github,
        isActive: isActive
    )
    check(openingEdits.contains { $0.replacement == "," && $0.rules == [.openingComma] },
          "openingComma still fires when greetingComma is disabled: \(openingEdits)")

    let vocativeText = "Thanks John for "
    let vocativeEdits = PunctuateVoice.edits(
        text: vocativeText,
        boundary: (vocativeText as NSString).length - 1,
        document: MarkdownDocument.parse(vocativeText, flavor: .github),
        flavor: .github,
        isActive: isActive
    )
    check(vocativeEdits.contains { $0.replacement == "," && $0.rules == [.openingComma] },
          "Direct address still fires when greetingComma is disabled: \(vocativeEdits)")
}

// MARK: - ApostrophePause (stray plural apostrophes & missing possessives, #265)
do {
    func pause(_ text: String, isActive: @escaping (PunctuationRule) -> Bool = { !$0.isTypography }) -> [PartnerEdit] {
        ApostrophePause.pauseEdits(
            paragraph: text,
            paragraphRange: NSRange(location: 0, length: (text as NSString).length),
            documentText: text,
            caret: (text as NSString).length,
            flavor: .github,
            mode: .copyedit,
            isActive: isActive
        )
    }
    func auto(_ edits: [PartnerEdit]) -> [String] {
        edits.filter { ($0.confidence ?? 0) >= GrammarVoice.autoConfidenceThreshold }.map(\.replacement)
    }
    func offered(_ edits: [PartnerEdit]) -> [String] {
        edits.filter { ($0.confidence ?? 0) < GrammarVoice.autoConfidenceThreshold }.map(\.replacement)
    }

    let strayText = "We have apple's for sale from the 1990's and three CD's."
    let strayEdits = pause(strayText)
    check(strayEdits.map(\.original) == ["apple's", "1990's", "CD's"],
          "Stray plural apostrophes detected: \(strayEdits.map(\.original))")
    check(strayEdits.map(\.replacement) == ["apples", "1990s", "CDs"],
          "Stray plural apostrophes fixed: \(strayEdits.map(\.replacement))")
    check(strayEdits.allSatisfy { $0.rules == [.contraction] },
          "Stray plural apostrophes are .contraction edits")
    // Decades and counted acronyms are applied; a lowercase noun's `'s` is only offered
    check(auto(strayEdits) == ["1990s", "CDs"] && offered(strayEdits) == ["apples"],
          "Decades and counted acronyms auto, lowercase offered: auto=\(auto(strayEdits)) offered=\(offered(strayEdits))")
    let oldCDs = pause("We sold old CD's.")
    check(auto(oldCDs).isEmpty && offered(oldCDs) == ["CDs"],
          "Acronym with nothing after it is only offered: \(oldCDs.map(\.replacement))")
    let midDecade = pause("Music from the mid-90's was loud.")
    check(auto(midDecade) == ["90s"], "mid-90's is a decade: \(midDecade.map(\.replacement))")

    // Correct text that must stay unchanged, or at least never be auto-applied (SWA-106 review)
    for text in [
        "We had dinner at grandma's.", "The car is dad's.", "mom's at the store", "dinner's on the table",
        "breakfast's at eight", "love's on hold",
        "The CEO's leaving", "The CEO's on vacation", "The NFL's in trouble", "It was the CEO's.", "It is the US's.",
        "We have 30's and 40's to spare", "I like 2020's best",
        "Check the parts list today.", "Read the jobs report today.", "She works in the games industry now.",
        "Open the users guide first.", "My kids toys are everywhere.",
        "She wrote “the dogs bone” on the card.", "He said \"the dogs bone\" twice.",
    ] {
        let edits = pause(text)
        check(auto(edits).isEmpty, "No auto apostrophe edit in \(text.debugDescription): \(auto(edits))")
    }
    for text in [
        "We had dinner at grandma's.", "The car is dad's.", "mom's at the store", "dinner's on the table",
        "breakfast's at eight", "love's on hold",
        "The CEO's leaving", "The CEO's on vacation", "The NFL's in trouble", "It was the CEO's.", "It is the US's.",
        "We have 30's and 40's to spare", "I like 2020's best",
        "Check the parts list today.", "Read the jobs report today.", "She works in the games industry now.",
        "Open the users guide first.",
        "She wrote “the dogs bone” on the card.", "He said \"the dogs bone\" twice.",
    ] {
        let edits = pause(text)
        check(edits.isEmpty, "Unchanged: \(text.debugDescription) got \(edits.map(\.replacement))")
    }
    // A plural owner gets a plural possessive, if anything
    let kidsToys = pause("My kids toys are everywhere.")
    check(kidsToys.allSatisfy { $0.replacement == "kids'" }, "Plural owner suggests kids': \(kidsToys.map(\.replacement))")

    // Following noun means it's a possessive, not a stray plural apostrophe
    let possessiveText = "The CEO's office has 1990's fashion and the apple's skin is red."
    let possessiveKept = ApostrophePause.pauseEdits(
        paragraph: possessiveText,
        paragraphRange: NSRange(location: 0, length: (possessiveText as NSString).length),
        documentText: possessiveText,
        caret: (possessiveText as NSString).length,
        flavor: .github,
        mode: .copyedit,
        isActive: { !$0.isTypography }
    )
    check(possessiveKept.isEmpty,
          "Possessives before nouns are not stripped as stray plurals: \(possessiveKept.map(\.original))")

    // Missing possessives: low-confidence suggestion
    let missingText = "I found the dogs bone under the porch."
    let missingEdits = ApostrophePause.pauseEdits(
        paragraph: missingText,
        paragraphRange: NSRange(location: 0, length: (missingText as NSString).length),
        documentText: missingText,
        caret: (missingText as NSString).length,
        flavor: .github,
        mode: .copyedit,
        isActive: { !$0.isTypography }
    )
    check(missingEdits.map(\.original) == ["dogs"] && missingEdits.map(\.replacement) == ["dog's"],
          "Missing possessive detected with straight quote when curly quotes off: \(missingEdits)")
    check(missingEdits.allSatisfy { $0.rules == [.contraction] && ($0.confidence ?? 1) < GrammarVoice.autoConfidenceThreshold },
          "Missing possessive is low-confidence suggestion")

    let missingCurlyEdits = ApostrophePause.pauseEdits(
        paragraph: missingText,
        paragraphRange: NSRange(location: 0, length: (missingText as NSString).length),
        documentText: missingText,
        caret: (missingText as NSString).length,
        flavor: .github,
        mode: .copyedit,
        isActive: { _ in true }
    )
    check(missingCurlyEdits.map(\.replacement) == ["dog’s"] && missingCurlyEdits.first?.rules == [.contraction, .curlyQuotes],
          "Missing possessive uses curly apostrophe when curlyQuotes is active")

    // Negative cases: plural noun + verb, compound noun, protected code, caret word
    let negativeText = "The dogs bark at the settings page and `apple's`."
    let negativeEdits = ApostrophePause.pauseEdits(
        paragraph: negativeText,
        paragraphRange: NSRange(location: 0, length: (negativeText as NSString).length),
        documentText: negativeText,
        caret: (negativeText as NSString).length,
        flavor: .github,
        mode: .copyedit,
        isActive: { !$0.isTypography }
    )
    check(negativeEdits.isEmpty, "Plural noun + verb, compound noun, and code stay untouched: \(negativeEdits.map(\.original))")

    let caretText = "I bought CD's"
    let caretEdits = ApostrophePause.pauseEdits(
        paragraph: caretText,
        paragraphRange: NSRange(location: 0, length: (caretText as NSString).length),
        documentText: caretText,
        caret: (caretText as NSString).length,
        flavor: .github,
        mode: .copyedit,
        isActive: { !$0.isTypography }
    )
    check(caretEdits.isEmpty, "Word at the caret is not edited on pause: \(caretEdits.map(\.original))")
}

// Ghostwrite & Copyedit fixes (v1.83.0 regressions, #502, #504)
do {
    // 1. PixerateWritingBandleader.lead strips `feedback` so v1 requests never route to v2 (HTTP 400)
    nonisolated final class PayloadBox: @unchecked Sendable {
        var json: [String: Any]?
    }
    let payloadBox = PayloadBox()
    let bandleader = PixerateWritingBandleader(
        postHandler: { path, body in
            if path == "/api/agent/text-lead" {
                payloadBox.json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            }
            return #"{"genre":"prose","palette":[],"suggestions":[],"why":"ok"}"#.data(using: .utf8)!
        },
        teamIdProvider: { nil }
    )
    let reqWithFeedback = JazzTextLeadRequest(
        paragraph: "met sam, budget ok",
        feedback: [JazzTextFeedbackItem(suggestionId: "s1", kind: .spelling, outcome: .accepted, replacement: "Sam")],
        engagementMode: .ghostwrite
    )
    _ = try? await bandleader.lead(request: reqWithFeedback)
    check(payloadBox.json != nil && payloadBox.json?["feedback"] == nil,
          "v1 /api/agent/text-lead omits feedback field even when session has recorded feedback")

    // 2. WritingPauseDetector triggers on any pause when requested (Ghostwrite shorthand)
    nonisolated final class GWClock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 2000)
    }
    let clock = GWClock()
    let detector = WritingPauseDetector(pauseDelay: 1.2, clock: { clock.now })
    let roughNote = "met sam, budget ok"
    let roughRange = NSRange(location: 0, length: (roughNote as NSString).length)
    detector.noteTyping(character: 0x6B, paragraph: roughNote, range: roughRange, caret: roughRange.length, triggersOnAnyPause: false)
    check(!detector.isScheduled, "Copyedit does not schedule a pause on plain trailing letter")
    detector.noteTyping(character: 0x6B, paragraph: roughNote, range: roughRange, caret: roughRange.length, triggersOnAnyPause: true)
    check(detector.isScheduled, "Ghostwrite schedules a pause on rough notes without terminal punctuation")
    clock.now = clock.now.addingTimeInterval(1.3)
    check(detector.checkPause()?.paragraph == roughNote, "Ghostwrite pause fires for rough note")

    // 3. BandleaderSuggestionPlanner: .tone requires Ghostwrite, uses .ghostwrite layer, preserves inline Markdown
    let mem = BandleaderSessionMemory()
    let toneParagraph = "use `foo` and see [docs](https://example.com) soon"
    let toneNS = toneParagraph as NSString
    let toneRange = NSRange(location: 0, length: toneNS.length)
    let validToneResp = JazzTextLeadResponse(
        genre: .notes,
        palette: [],
        suggestions: [
            JazzTextSuggestion(
                kind: .tone,
                range: JazzTextRange(start: 0, end: toneNS.length),
                replacement: "Use `foo` and check [the docs](https://example.com) soon.",
                why: "Written up."
            )
        ],
        why: "Written up."
    )
    let ghostPlan = BandleaderSuggestionPlanner.plan(
        response: validToneResp,
        paragraph: toneParagraph,
        paragraphRange: toneRange,
        documentText: toneParagraph,
        flavor: .github,
        mode: .ghostwrite,
        memory: mem
    )
    check(ghostPlan.automaticEdits.count == 1 && ghostPlan.automaticEdits.first?.layer == .ghostwrite,
          "Ghostwrite applies whole-paragraph .tone rewrite preserving inline code and links on .ghostwrite layer")

    let copyeditPlan = BandleaderSuggestionPlanner.plan(
        response: validToneResp,
        paragraph: toneParagraph,
        paragraphRange: toneRange,
        documentText: toneParagraph,
        flavor: .github,
        mode: .copyedit,
        memory: mem
    )
    check(copyeditPlan.automaticEdits.isEmpty && copyeditPlan.offeredEdits.isEmpty,
          "Copyedit never applies or offers .tone rewrites")

    let badToneResp = JazzTextLeadResponse(
        genre: .notes,
        palette: [],
        suggestions: [
            JazzTextSuggestion(
                kind: .tone,
                range: JazzTextRange(start: 0, end: toneNS.length),
                replacement: "Use foo and check the docs soon.",
                why: "Dropped code and link."
            )
        ],
        why: "Dropped."
    )
    let badGhostPlan = BandleaderSuggestionPlanner.plan(
        response: badToneResp,
        paragraph: toneParagraph,
        paragraphRange: toneRange,
        documentText: toneParagraph,
        flavor: .github,
        mode: .ghostwrite,
        memory: mem
    )
    check(badGhostPlan.automaticEdits.isEmpty && badGhostPlan.offeredEdits.isEmpty,
          "Ghostwrite rejects .tone rewrite that drops inline code or link URL")

    // 4. mergingOnDeviceCopyedit merges grammar/inline copyedit into Pixerate v1 & unchanged responses
    let pixerateUnchanged = JazzTextLeadResponse(genre: .prose, palette: [], suggestions: [], why: "", unchanged: true)
    let onDeviceReply = JazzTextLeadResponse(
        genre: .prose,
        palette: [],
        suggestions: [
            JazzTextSuggestion(kind: .wrongWord, range: JazzTextRange(start: 0, end: 4), replacement: "From", why: "Wrong word")
        ],
        grammar: [
            JazzTextGrammarCorrection(rule: .missingWords, range: JazzTextRange(start: 10, end: 12), replacement: "to go", confidence: 0.9)
        ],
        why: "On-device"
    )
    let mergedCopyedit = pixerateUnchanged.mergingOnDeviceCopyedit(onDeviceReply)
    check(mergedCopyedit.unchanged && mergedCopyedit.suggestions.count == 1 && mergedCopyedit.grammar.count == 1,
          "mergingOnDeviceCopyedit adds on-device grammar and wrong-word edits onto Pixerate unchanged response")

    let ghostMerged = validToneResp.mergingOnDeviceCopyedit(onDeviceReply)
    check(ghostMerged.suggestions.count == 1 && ghostMerged.suggestions.first?.kind == .tone && ghostMerged.grammar.isEmpty,
          "mergingOnDeviceCopyedit leaves Ghostwrite .tone rewrite untouched")

    // 5. ProperCapitals.defaultNameTagger does not flag ordinary lowercase words (#504)
    for ordinary in [
        "The last character in a sentence should be right.",
        "Copyedit mode should check and correct as I type."
    ] {
        let falseEdits = ProperCapitals.pauseEdits(
            paragraph: ordinary,
            paragraphRange: NSRange(location: 0, length: (ordinary as NSString).length),
            documentText: ordinary,
            caret: (ordinary as NSString).length,
            flavor: .github,
            mode: .copyedit
        )
        check(falseEdits.isEmpty, "ProperCapitals leaves ordinary prose alone (\(ordinary)): \(falseEdits.map(\.original))")
    }
    let realCity = "I flew to paris to meet sarah."
    let cityEdits = ProperCapitals.pauseEdits(
        paragraph: realCity,
        paragraphRange: NSRange(location: 0, length: (realCity as NSString).length),
        documentText: realCity,
        caret: (realCity as NSString).length,
        flavor: .github,
        mode: .copyedit
    )
    check(cityEdits.contains { $0.original == "paris" && $0.replacement == "Paris" },
          "ProperCapitals still detects lowercase proper noun 'paris': \(cityEdits.map(\.original))")
}

// Review fixes for the merged Copyedit, rewrites and the name tagger (#519)
do {
    // What Apple Intelligence suggested stays on the device, and so does what became of it
    let server = JazzTextLeadResponse(genre: .prose, palette: [], suggestions: [
        JazzTextSuggestion(id: "srv", kind: .spelling, range: JazzTextRange(start: 0, end: 3), replacement: "The", why: "")
    ], why: "")
    let local = JazzTextLeadResponse(
        genre: .poem, palette: [JazzTextVoice(voice: .punctuate, strength: 0)],
        suggestions: [JazzTextSuggestion(kind: .wrongWord, range: JazzTextRange(start: 8, end: 12), replacement: "from", why: "")],
        why: "Verse")
    let merged = server.mergingOnDeviceCopyedit(local)
    check(merged.genre == .prose, "Pixerate's own reading of the paragraph wins")
    nonisolated final class Bodies: @unchecked Sendable { var sent: [Data] = [] }
    let bodies = Bodies()
    let reporter = PixerateWritingBandleader(postHandler: { _, body in bodies.sent.append(body); return Data() }, teamIdProvider: { nil })
    let items = merged.suggestions.map {
        JazzTextFeedbackItem(suggestionId: $0.effectiveId, kind: $0.kind, outcome: .accepted, original: "form", replacement: $0.replacement)
    }
    await reporter.reportFeedback(JazzTextFeedbackRequest(items: items))
    let sentIds = bodies.sent.compactMap { try? JSONDecoder().decode(JazzTextFeedbackRequest.self, from: $0) }.flatMap(\.items).map(\.suggestionId)
    check(sentIds == ["srv"], "Feedback on an on-device suggestion isn't sent to Pixerate: \(sentIds)")
    await reporter.reportFeedback(JazzTextFeedbackRequest(items: Array(items.suffix(1))))
    check(bodies.sent.count == 1, "Feedback on on-device suggestions alone sends no request")

    // An unchanged answer's genre is a placeholder
    let unchanged = JazzTextLeadResponse(genre: .prose, palette: [], suggestions: [], why: "", unchanged: true)
    let poem = unchanged.mergingOnDeviceCopyedit(local)
    check(poem.unchanged && poem.genre == .poem, "With an unchanged answer, the on-device reading of the genre is used")
    let kept = ParagraphVoiceSettings(genre: .poem, isPunctuateDisabled: true, disabledRules: [.sentenceCase])
    let read = ParagraphVoiceSettings.from(response: unchanged.reading(kept), paragraphRange: kept.paragraphRange, paragraph: "roses are red")
    check(read.genre == .poem && read.isPunctuateDisabled && read.disabledRules.contains(.sentenceCase),
          "Settings kept for a paragraph survive being read back from a reply")

    // A rewrite never deletes the paragraph, or leaves words typed since dangling after it
    func rewrite(_ replacement: String, of paragraph: String, in document: String) -> Int {
        let length = (paragraph as NSString).length
        let reply = JazzTextLeadResponse(genre: .notes, palette: [], suggestions: [
            JazzTextSuggestion(kind: .tone, range: JazzTextRange(start: 0, end: length), replacement: replacement, why: "")
        ], why: "")
        return BandleaderSuggestionPlanner.plan(response: reply, paragraph: paragraph, paragraphRange: NSRange(location: 0, length: length),
                                                documentText: document, mode: .ghostwrite, memory: BandleaderSessionMemory()).automaticEdits.count
    }
    check(rewrite("Met Sam.", of: "met sam", in: "met sam\n\nNext") == 1, "A rewrite of an untouched paragraph is made")
    check(rewrite(" ", of: "met sam", in: "met sam") == 0, "An empty rewrite is refused")
    check(rewrite("Met Sam.", of: "met sam", in: "met sam about the budget") == 0, "A rewrite is dropped when the person typed on")

    // A Ghostwrite rewrite doesn't wait for the on-device model, whose answer it wouldn't use
    let savedAvailable = WritingBandleaderFactory.isOnDeviceAvailable
    let savedPixerate = WritingBandleaderFactory.makePixerateBandleader
    let savedOnDevice = WritingBandleaderFactory.makeOnDeviceBandleader
    WritingBandleaderFactory.isOnDeviceAvailable = { true }
    WritingBandleaderFactory.makePixerateBandleader = {
        StubWritingBandleader(handler: { _ in
            JazzTextLeadResponse(genre: .notes, palette: [], suggestions: [
                JazzTextSuggestion(kind: .tone, range: JazzTextRange(start: 0, end: 7), replacement: "Met Sam.", why: "")
            ], why: "")
        })
    }
    WritingBandleaderFactory.makeOnDeviceBandleader = {
        StubWritingBandleader(handler: { _ in try await Task.sleep(nanoseconds: 5_000_000_000); return nil })
    }
    let began = Date()
    let rewritten = await WritingBandleaderFactory.leadWithFallback(request: JazzTextLeadRequest(paragraph: "met sam"), provider: .pixerate)
    check(rewritten?.response.suggestions.first?.kind == .tone && Date().timeIntervalSince(began) < 2.5,
          "A rewrite is returned without waiting for the on-device model")
    WritingBandleaderFactory.isOnDeviceAvailable = savedAvailable
    WritingBandleaderFactory.makePixerateBandleader = savedPixerate
    WritingBandleaderFactory.makeOnDeviceBandleader = savedOnDevice

    // The name tagger runs on the main thread at each pause: its time grows with the paragraph, not its square
    let sentence = "we took the early train to the coast and spent the afternoon looking at old maps in a small shop near the river. "
    _ = ProperCapitals.defaultNameTagger(sentence)
    func seconds(_ count: Int) -> TimeInterval {
        let text = String(repeating: sentence, count: count)
        let start = Date()
        _ = ProperCapitals.defaultNameTagger(text)
        return Date().timeIntervalSince(start)
    }
    let short = min(seconds(8), seconds(8)), long = min(seconds(32), seconds(32))
    print("name tagger: \(Int(short * 1000)) ms for 8 sentences, \(Int(long * 1000)) ms for 32")
    check(long < short * 9, "Tagging four times the text takes about four times as long (\(short) s, \(long) s)")
    let cities = ProperCapitals.defaultNameTagger("We flew from new york to paris last week.").map(\.range)
    check(zip(cities, cities.dropFirst()).allSatisfy { NSMaxRange($0) <= $1.location }, "Names found never overlap: \(cities)")
}

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
