// The Formatting voice (Swash/FormattingVoice.swift, #113): each rule, the places it never goes,
// typing timelines that never touch the block the caret is in, and a tidy pass over the CommonMark
// and GFM spec examples that must leave every rendering as it was.

import Foundation
import PixerateMarkdown

/// `text` after one tidy pass with the caret at `caret` (nil: no caret, tidy everything).
func tidied(_ text: String, caret: Int? = nil, flavor: MarkdownFlavor = .github,
            isActive: (PunctuationRule) -> Bool = { _ in true }, verify: Bool = true) -> (text: String, rules: [PunctuationRule]) {
    let document = MarkdownDocument.parse(text, flavor: flavor)
    let edits = FormattingVoice.edits(text: text, document: document, flavor: flavor, caret: caret, isActive: isActive, verify: verify)
    return (FormattingVoice.apply(edits, to: text), edits.flatMap(\.rules))
}

func expectTidy(_ input: String, _ expected: String, caret: Int? = nil, flavor: MarkdownFlavor = .github,
                rule: PunctuationRule? = nil, line: Int = #line) {
    let isActive: (PunctuationRule) -> Bool = { rule == nil || $0 == rule }
    let result = tidied(input, caret: caret, flavor: flavor, isActive: isActive)
    // A second pass finishes anything the first left for later, as the next caret move would
    let again = tidied(result.text, caret: caret, flavor: flavor, isActive: isActive).text
    if again == expected {
        passes += 1
    } else {
        failures += 1
        print("FAIL (line \(line)): tidying \(input.debugDescription)\n  got      \(again.debugDescription)\n  expected \(expected.debugDescription)")
    }
}

/// Types `typed` one character at a time with the caret at the end, tidying after every character
/// as the partner would, and checks no tidy ever reaches the block being typed. Then leaves the
/// last block (two Enters) and tidies once more.
func typeWithFormatting(_ typed: String, flavor: MarkdownFlavor = .github, line: Int = #line) -> String {
    var text = ""
    for character in typed {
        text += String(character)
        let ns = text as NSString
        let document = MarkdownDocument.parse(text, flavor: flavor)
        let edits = FormattingVoice.edits(text: text, document: document, flavor: flavor, caret: ns.length)
        // The last block is being typed while the caret is in it or on the line just after it
        if let caretBlock = document.root.children.last.map({ FormattingVoice.lineSpan(of: $0.range, in: ns) }),
           FormattingVoice.lineSpan(of: NSRange(location: ns.length, length: 0), in: ns).location <= NSMaxRange(caretBlock) + 1,
           edits.contains(where: { NSMaxRange($0.range) > caretBlock.location }) {
            failures += 1
            print("FAIL (line \(line)): a tidy reached the block being typed in \(text.debugDescription): \(edits)")
            return text
        }
        text = FormattingVoice.apply(edits, to: text)
    }
    text += "\n\n"
    let document = MarkdownDocument.parse(text, flavor: flavor)
    let edits = FormattingVoice.edits(text: text, document: document, flavor: flavor, caret: (text as NSString).length)
    return FormattingVoice.apply(edits, to: text)
}

func runFormattingTests() {
    // MARK: Lists
    expectTidy("1. one\n3. two\n2. three\n", "1. one\n2. two\n3. three\n", rule: .formatLists)
    expectTidy("4. one\n9. two\n", "4. one\n5. two\n", rule: .formatLists)
    expectTidy("1. one\n1. two\n1. three\n", "1. one\n1. two\n1. three\n", rule: .formatLists) // deliberate
    expectTidy("- one\n* two\n* three\n", "- one\n- two\n- three\n", rule: .formatLists)
    expectTidy("- one\n\n* two\n", "- one\n\n* two\n", rule: .formatLists) // a blank line makes them two lists
    expectTidy("- one\n - two\n", "- one\n- two\n", rule: .formatLists)
    expectTidy("- one\n  - nested\n- two\n", "- one\n  - nested\n- two\n", rule: .formatLists)

    // Broken & split list repairs (SWA-83)
    expectTidy("1.First\n2.Second\n", "1. First\n2. Second\n", rule: .formatLists)
    expectTidy("1)First\n", "1) First\n", rule: .formatLists)
    expectTidy("1. First\n2.Second\n", "1. First\n2. Second\n", rule: .formatLists)
    expectTidy("1. First\n2)Second\n", "1. First\n2. Second\n", rule: .formatLists)
    expectTidy("-First\n-Second\n", "- First\n- Second\n", rule: .formatLists)
    expectTidy("+First\n+Second\n", "+ First\n+ Second\n", rule: .formatLists)
    expectTidy("- First\n-Second\n", "- First\n- Second\n", rule: .formatLists)
    expectTidy("• milk\n• eggs\n", "- milk\n- eggs\n", rule: .formatLists)
    expectTidy("◦ one\n◦ two\n", "- one\n- two\n", rule: .formatLists)
    expectTidy("Intro:\n2. Second\n3. Third\n", "Intro:\n\n2. Second\n3. Third\n", rule: .formatLists)
    expectTidy("1.\nFirst item\n", "1. First item\n", rule: .formatLists)
    expectTidy("-\nFirst item\n", "- First item\n", rule: .formatLists)
    expectTidy("1. Alpha\n2.\nBeta\n", "1. Alpha\n2. Beta\n", rule: .formatLists)
    expectTidy("- one\n-\n- two\n", "- one\n- two\n", rule: .formatLists)
    expectTidy("1. one\n2. \n3. two\n", "1. one\n2. two\n", rule: .formatLists)
    expectTidy("1. one\n2. \n\nAfter\n", "1. one\n\nAfter\n", rule: .formatLists)
    expectTidy("- one\n\n\n- two\n", "- one\n\n- two\n", rule: .formatLists)
    expectTidy("- one\n- two\n\n- three\n", "- one\n- two\n- three\n", rule: .formatLists)
    expectTidy("- one\n- two\n\n\n- three\n", "- one\n- two\n- three\n", rule: .formatLists)
    expectTidy("1. First\n\n1. Second\n", "1. First\n2. Second\n", rule: .formatLists)
    expectTidy("1. First\n2) Second\n", "1. First\n2. Second\n", rule: .formatLists)
    expectTidy("- one\n\n- two\n\n- three\n", "- one\n\n- two\n\n- three\n", rule: .formatLists) // deliberate uniform loose list
    check(tidied("1.\nFirst item\n", isActive: { $0 == .formatSpacing }).text == "1.\nFirst item\n",
          "gapEdit never widens a dangling empty list marker before its paragraph")

    // False-positive guards for broken list detection
    expectTidy("3.14 is pi\n", "3.14 is pi\n", rule: .formatLists)
    expectTidy("1.1 Introduction\n", "1.1 Introduction\n", rule: .formatLists)
    expectTidy("*italic* text\n", "*italic* text\n", rule: .formatLists)
    expectTidy("**bold** text\n", "**bold** text\n", rule: .formatLists)
    expectTidy("---\n", "---\n", rule: .formatLists)
    expectTidy("-Shakespeare\n", "-Shakespeare\n", rule: .formatLists)
    expectTidy("The number of windows is\n14. The number of doors is 6.\n",
               "The number of windows is\n14. The number of doors is 6.\n", rule: .formatLists)

    // MARK: Headings
    expectTidy("#Heading\n", "# Heading\n", rule: .formatHeadings)
    expectTidy("##Heading\n", "## Heading\n", rule: .formatHeadings)
    expectTidy("#hashtag\n", "#hashtag\n", rule: .formatHeadings)
    expectTidy("#  Title ##\n", "# Title\n", rule: .formatHeadings)
    expectTidy("## Title.\n", "## Title\n", rule: .formatHeadings)
    expectTidy("## Title etc.\n", "## Title etc.\n", rule: .formatHeadings)
    expectTidy("## Wait...\n", "## Wait...\n", rule: .formatHeadings)
    expectTidy("# C#\n", "# C#\n", rule: .formatHeadings)

    // MARK: Spacing
    expectTidy("One\n\n\n\nTwo\n", "One\n\nTwo\n", rule: .formatSpacing)
    expectTidy("One\n  \n\t\nTwo\n", "One\n\nTwo\n", rule: .formatSpacing)
    expectTidy("# Title\nText\n", "# Title\n\nText\n", rule: .formatSpacing)
    expectTidy("Text\n# Title\n", "Text\n\n# Title\n", rule: .formatSpacing)
    expectTidy("Text\n```\ncode\n```\nMore\n", "Text\n\n```\ncode\n```\n\nMore\n", rule: .formatSpacing)
    expectTidy("hello  world\n", "hello world\n", rule: .formatSpacing)
    expectTidy("a **b**   c\n", "a **b** c\n", rule: .formatSpacing)
    expectTidy("trailing \n", "trailing\n", rule: .formatSpacing)
    expectTidy("line one  \nline two\n", "line one  \nline two\n", rule: .formatSpacing) // hard break
    expectTidy("line one \nline two\n", "line one\nline two\n", rule: .formatSpacing)
    expectTidy("say ** hello ** now\n", "say **hello** now\n", rule: .formatSpans)
    expectTidy("say **hello ** now\n", "say **hello** now\n", rule: .formatSpans)
    expectTidy("~~ gone ~~\n", "~~gone~~\n", rule: .formatSpans)
    expectTidy("2 ** 3 ** 4\n", "2 ** 3 ** 4\n", rule: .formatSpans) // no letters: not emphasis
    expectTidy("``\nfoo \n``\n", "``\nfoo \n``\n", rule: .formatSpacing) // a space inside a code span stays
    expectTidy("*_foo_*\n", "*_foo_*\n", rule: .formatEmphasis) // would become **foo**
    expectTidy("`a  b`\n", "`a  b`\n", rule: .formatSpacing)
    expectTidy("    indented  code\n", "    indented  code\n", rule: .formatSpacing)
    expectTidy("<div>\n\n\n\n</div>\n", "<div>\n\n\n\n</div>\n", rule: .formatSpacing)

    // Punctuation spacing and doubled punctuation (#264)
    expectTidy("word ,next\n", "word, next\n", rule: .formatSpacing)
    expectTidy("word , next\n", "word, next\n", rule: .formatSpacing)
    expectTidy("word . Next\n", "word. Next\n", rule: .formatSpacing)
    expectTidy("end.Next\n", "end. Next\n", rule: .formatSpacing)
    expectTidy("hello,world;one:two\n", "hello, world; one: two\n", rule: .formatSpacing)
    expectTidy("why?Because!Now\n", "why? Because! Now\n", rule: .formatSpacing)
    expectTidy("word,,\n", "word,\n", rule: .formatSpacing)
    expectTidy("word..\n", "word.\n", rule: .formatSpacing)
    expectTidy("word;;\n", "word;\n", rule: .formatSpacing)
    expectTidy("word...\n", "word...\n", rule: .formatSpacing)
    expectTidy("Wait!! What?!\n", "Wait!! What?!\n", rule: .formatSpacing)
    expectTidy("Pi is 3.14 at 10:30, e.g. in file.txt or https://example.com and example.com.\n",
               "Pi is 3.14 at 10:30, e.g. in file.txt or https://example.com and example.com.\n", rule: .formatSpacing)
    expectTidy("`word ,next` and $a,b$ and [a ,b](https://example.com)\n",
               "`word ,next` and $a,b$ and [a ,b](https://example.com)\n", rule: .formatSpacing)
    expectTidy("| a ,b | end.Next |\n|---|---|\n| 1 | 2 |\n",
               "| a ,b | end.Next |\n|---|---|\n| 1 | 2 |\n", rule: .formatSpacing)
    expectTidy("---\ntitle: a:b\n---\n\nword ,next\n",
               "---\ntitle: a:b\n---\n\nword, next\n", rule: .formatSpacing)
    expectTidy("Bonjour ! Comment ça va ? Voici : un test ; merci.\n",
               "Bonjour ! Comment ça va ? Voici : un test ; merci.\n", rule: .formatSpacing)
    expectTidy("Bonjour , comment ça va .\n",
               "Bonjour, comment ça va.\n", rule: .formatSpacing)

    // MARK: Span wrapping
    expectTidy("Say `hell`o now\n", "Say `hello` now\n", rule: .formatSpans)
    expectTidy("Say **hell**o now\n", "Say **hello** now\n", rule: .formatSpans)
    expectTidy("Say <em>hell</em>o now\n", "Say <em>hello</em> now\n", rule: .formatSpans)
    expectTidy("Say h`ello` now\n", "Say `hello` now\n", rule: .formatSpans)
    expectTidy("Say h**ello** now\n", "Say **hello** now\n", rule: .formatSpans)
    expectTidy("The `foo`'s value\n", "The `foo`'s value\n", rule: .formatSpans)
    expectTidy("Two `int`s here\n", "Two `int`s here\n", rule: .formatSpans)
    expectTidy("A `foo`-bar here\n", "A `foo`-bar here\n", rule: .formatSpans)
    expectTidy("un*frigging*believable\n", "un*frigging*believable\n", rule: .formatSpans)

    // MARK: Emphasis
    expectTidy("*one* and _two_\n", "*one* and *two*\n", rule: .formatEmphasis)
    expectTidy("_one_ and _two_ and *three*\n", "_one_ and _two_ and _three_\n", rule: .formatEmphasis)
    expectTidy("_one_ _two_ un*believ*able\n", "_one_ _two_ un*believ*able\n", rule: .formatEmphasis) // "_" can't go inside a word
    expectTidy("**strong** and __strong__ *em*\n", "**strong** and __strong__ *em*\n", rule: .formatEmphasis)

    // MARK: Tasks
    expectTidy("- [] buy milk\n- [X] eggs\n", "- [ ] buy milk\n- [x] eggs\n", rule: .formatTasks)
    expectTidy("* [ ] one\n* [x] two\n", "- [ ] one\n- [x] two\n", rule: .formatTasks)
    expectTidy("- [link] text\n", "- [link] text\n", rule: .formatTasks)
    expectTidy("-[ ] milk\n", "- [ ] milk\n", rule: .formatTasks)
    expectTidy("-[] milk\n", "- [ ] milk\n", rule: .formatTasks)
    expectTidy("-[x]milk\n", "- [x] milk\n", rule: .formatTasks)
    expectTidy("- [ ]milk\n", "- [ ] milk\n", rule: .formatTasks)
    expectTidy("- []milk\n", "- [ ] milk\n", rule: .formatTasks)
    expectTidy("- [X]milk\n", "- [x] milk\n", rule: .formatTasks)
    expectTidy("[ ] milk\n[x] eggs\n", "- [ ] milk\n- [x] eggs\n", rule: .formatTasks)
    expectTidy("- [ ]\nFirst item\n", "- [ ] First item\n", rule: .formatTasks)
    expectTidy("- []\nFirst item\n", "- [ ] First item\n", rule: .formatTasks)
    expectTidy("- [x](https://example.com)\n", "- [x](https://example.com)\n", rule: .formatTasks)

    // MARK: Tables
    expectTidy("| a | bbb |\n|---|:-:|\n| cccc | d |\n", "| a    | bbb |\n| ---- | :-: |\n| cccc |  d  |\n", rule: .formatTables)
    expectTidy("a | b\n--|--:\nlong | 1\n", "| a    |   b |\n| ---- | --: |\n| long |   1 |\n", rule: .formatTables)
    expectTidy("| a | b |\n|---|---|\n| x \\| y | z |\n", "| a      | b   |\n| ------ | --- |\n| x \\| y | z   |\n", rule: .formatTables)
    expectTidy("| a | b |\n|---|---|\n| one |\n", "| a   | b   |\n| --- | --- |\n| one |     |\n", rule: .formatTables)

    // MARK: Links
    expectTidy("https://example.com/page\n", "<https://example.com/page>\n", rule: .formatLinks)
    expectTidy("See https://example.com/page\n", "See https://example.com/page\n", rule: .formatLinks)
    expectTidy("https://example.com.\n", "https://example.com.\n", rule: .formatLinks)
    expectTidy("- https://example.com\n", "- <https://example.com>\n", rule: .formatLinks)
    expectTidy("https://example.com\n", "<https://example.com>\n", flavor: .commonMark, rule: .formatLinks)

    // MARK: Never inside code, math, HTML or front matter
    expectTidy("```\n1. one\n3. two\n#Heading\nhello  world\n```\n", "```\n1. one\n3. two\n#Heading\nhello  world\n```\n")
    expectTidy("$$\na  b\n$$\n", "$$\na  b\n$$\n")
    expectTidy("<pre>\nhello  world\n\n\n</pre>\n", "<pre>\nhello  world\n\n\n</pre>\n")
    expectTidy("---\ntitle:  x\n---\n", "---\ntitle:  x\n---\n")
    expectTidy("Inline $a  b$ math\n", "Inline $a  b$ math\n")
    expectTidy("Say `hell`o\n", "Say `hell`o\n", flavor: .slack)

    // MARK: Never the block the caret is in
    let caretText = "1. one\n3. two"
    expectTidy(caretText, caretText, caret: (caretText as NSString).length)
    let oneEnter = "1. one\n3. two\n"
    expectTidy(oneEnter, oneEnter, caret: (oneEnter as NSString).length) // one Enter: the list may go on
    let left = "1. one\n3. two\n\nNext"
    expectTidy(left, "1. one\n2. two\n\nNext", caret: (left as NSString).length)
    let table = "| a | bbb |\n|---|---|\n| c | d |"
    expectTidy(table, table, caret: 3)
    let gap = "# Title\nText"
    expectTidy(gap, gap, caret: (gap as NSString).length) // the gap is next to the caret's block

    // MARK: Switches
    check(tidied("hello  world\n", isActive: { $0 != .formatSpacing }).text == "hello  world\n", "A rule that's off makes no fix")
    check(tidied("1. a\n3. b\n").rules == [.formatLists], "A fix carries its rule, so ⌘Z counts against it")
    check(FormattingVoice.rules.allSatisfy(\.isFormatting) && !PunctuationRule.pronounI.isFormatting, "Formatting rules are marked")
    check(!WritingPartnerStats().toVoiceState().rules.keys.contains { $0.hasPrefix("format-") }, "Formatting rules stay out of the bandleader's voice state")
    let suite = UserDefaults(suiteName: "formatting-tests")!
    suite.removePersistentDomain(forName: "formatting-tests")
    check(WritingPartnerDefaults.isRuleEnabled(.formatTables, suite), "Formatting rules are on by default")
    suite.set(false, forKey: WritingPartnerDefaults.formattingKey(.formatTables))
    check(!WritingPartnerDefaults.isRuleEnabled(.formatTables, suite), "A formatting rule's hidden override still turns it off (tests)")

    // MARK: Title lines (Copyedit auto-formatting, #229)
    let body = "This paragraph goes on to explain what the section is about in some detail.\n"
    expectTidy("Next steps\n\n" + body, "# Next steps\n\n" + body, rule: .formatTitleLines)
    expectTidy("Intro text that opens the document and runs on.\n\nNext steps\n\n" + body,
               "Intro text that opens the document and runs on.\n\n## Next steps\n\n" + body, rule: .formatTitleLines)
    expectTidy("# Plan\n\nOverview\n\n" + body, "# Plan\n\n## Overview\n\n" + body, rule: .formatTitleLines)
    expectTidy("### Old\n\nText.\n\nNew section\n\n" + body, "### Old\n\nText.\n\n### New section\n\n" + body, rule: .formatTitleLines)
    expectTidy("Shopping\n\n- milk\n- eggs\n", "# Shopping\n\n- milk\n- eggs\n", rule: .formatTitleLines)
    // Left alone: sentences, greetings, lines that run on, lines followed by something short or nothing
    expectTidy("This is done.\n\n" + body, "This is done.\n\n" + body, rule: .formatTitleLines)
    expectTidy("Hi Sam\n\n" + body, "Hi Sam\n\n" + body, rule: .formatTitleLines)
    expectTidy("lowercase start\n\n" + body, "lowercase start\n\n" + body, rule: .formatTitleLines)
    expectTidy("Next steps\n" + body, "Next steps\n" + body, rule: .formatTitleLines)
    expectTidy("Thanks\n\nJack\n", "Thanks\n\nJack\n", rule: .formatTitleLines)
    expectTidy("Next steps\n\nShort.\n", "Next steps\n\nShort.\n", rule: .formatTitleLines)
    expectTidy("Next steps\n", "Next steps\n", rule: .formatTitleLines)
    expectTidy("Use `code` here\n\n" + body, "Use `code` here\n\n" + body, rule: .formatTitleLines)
    expectTidy("Next steps\n\n" + body, "Next steps\n\n" + body, caret: 3, rule: .formatTitleLines)
    // The list the caret is still starting isn't yet the text the line introduces
    expectTidy("Don't\n\n- ", "Don't\n\n- ", caret: 9, rule: .formatTitleLines)
    expectTidy("Shopping\n\n- milk\n- eggs", "Shopping\n\n- milk\n- eggs", caret: 22, rule: .formatTitleLines)
    // Short sentences between punctuated prose paragraphs are not promoted to headings (#263)
    expectTidy("Intro text that opens the document and runs on.\n\nVery true\n\n" + body,
               "Intro text that opens the document and runs on.\n\nVery true\n\n" + body, rule: .formatTitleLines)
    expectTidy("Intro text that opens the document and runs on.\n\nI agree\n\n" + body,
               "Intro text that opens the document and runs on.\n\nI agree\n\n" + body, rule: .formatTitleLines)

    // MARK: Edit layers (#229)
    do {
        var layers = EditLayerStack()
        // "i dont know" → "I dont know" → "I don't know", then the person types at the end
        var text = "i dont know" as NSString
        layers.recordPartnerEdit(replacing: NSRange(location: 0, length: 1), original: "i", replacement: "I",
                                 layer: .copyedit, rules: [.pronounI])
        text = text.replacingCharacters(in: NSRange(location: 0, length: 1), with: "I") as NSString
        layers.recordPartnerEdit(replacing: NSRange(location: 2, length: 4), original: "dont", replacement: "don't",
                                 layer: .copyedit, rules: [.contraction])
        text = text.replacingCharacters(in: NSRange(location: 2, length: 4), with: "don't") as NSString
        layers.move(through: NSRange(location: text.length, length: 0), replacement: " why")
        text = text.appending(" why") as NSString
        check(layers.edits.map(\.range) == [NSRange(location: 0, length: 1), NSRange(location: 2, length: 5)],
              "Layer edits keep their place as the person types after them")
        // The person types before them: they move along
        layers.move(through: NSRange(location: 0, length: 0), replacement: "So ")
        text = ("So " + (text as String)) as NSString
        check(layers.edits.first?.range == NSRange(location: 3, length: 1), "Layer edits move with typing before them")
        // Revert just the apostrophe: the typing after it stays
        let one = layers.reverts(for: [layers.edits[1].id], in: text)
        let reverted = EditLayerStack.apply(one, to: text, caret: text.length)
        check(reverted.text == "So I dont know why" && reverted.caret == (reverted.text as NSString).length,
              "Reverting one edit keeps the person's typing and caret: \(reverted.text)")
        // Revert the whole Copyedit layer
        let all = layers.reverts(for: layers.ids(on: .copyedit), in: text)
        check(EditLayerStack.apply(all, to: text, caret: 0).text == "So i dont know why", "Reverting the layer puts back both")
        // The person retypes the partner's word: it's theirs now and leaves the layer
        layers.move(through: NSRange(location: 5, length: 5), replacement: "do not")
        check(layers.edits.count == 1 && layers.edits.first?.layer == .copyedit, "Text the person rewrote leaves its layer")
        // An edit whose text changed out of sight isn't reverted
        check(layers.reverts(for: layers.ids(on: .copyedit), in: "So X" as NSString).isEmpty, "A changed edit isn't reverted")
        check(layers.validate(against: "So X" as NSString).count == 1 && layers.isEmpty, "Validation drops it")
        // Layers are separate, and a later edit on the same layer folds in an earlier one it rewrote
        var stack = EditLayerStack()
        stack.recordPartnerEdit(replacing: NSRange(location: 0, length: 4), original: "teh", replacement: "the ", layer: .copyedit)
        stack.recordPartnerEdit(replacing: NSRange(location: 0, length: 4), original: "the ", replacement: "The ", layer: .copyedit)
        check(stack.edits.count == 1 && stack.edits.first?.original == "teh", "A same-layer edit over another folds it in")
        stack.recordPartnerEdit(replacing: NSRange(location: 4, length: 0), original: "", replacement: "cat sat.", layer: .ghostwrite)
        check(stack.edits(on: .ghostwrite).count == 1 && stack.edits(on: .copyedit).count == 1, "Ghostwrite has its own layer")
        check(stack.record(range: NSRange(location: 0, length: 1), original: "a", replacement: "b", layer: .user) == nil,
              "The person's own typing isn't recorded as a layer edit")
    }

    // MARK: Typing timelines
    let timelines: [(typed: String, expected: String)] = [
        ("1. one\n2. two\n4. three\n\nAfter", "1. one\n2. two\n3. three\n\nAfter\n\n"),
        ("#Heading\n\nText follows", "# Heading\n\nText follows\n\n"),
        ("# Title\nText follows\n\nEnd", "# Title\n\nText follows\n\nEnd\n\n"),
        ("hello  world\n\nnext", "hello world\n\nnext\n\n"),
        ("| a | b |\n|-|-|\n| long cell | x |\n\nAfter", "| a         | b   |\n| --------- | --- |\n| long cell | x   |\n\nAfter\n\n"),
        ("- [] milk\n- [X] eggs\n\nDone", "- [ ] milk\n- [x] eggs\n\nDone\n\n"),
        ("Use `hell`o here\n\nNext", "Use `hello` here\n\nNext\n\n"),
        ("```\nhello  world\n```\n\nNext", "```\nhello  world\n```\n\nNext\n\n"),
        ("1.First\n2.Second\n\nAfter", "1. First\n2. Second\n\nAfter\n\n"),
        ("1.\nFirst item\n\nAfter", "1. First item\n\nAfter\n\n"),
        ("- [ ]\nFirst item\n\nAfter", "- [ ] First item\n\nAfter\n\n"),
        ("1. one\n2. \n3. two\n\nAfter", "1. one\n2. two\n\nAfter\n\n"),
        ("- one\n- \n\nAfter", "- one\n\nAfter\n\n"),
    ]
    for timeline in timelines {
        let result = typeWithFormatting(timeline.typed)
        check(result == timeline.expected, "typing \(timeline.typed.debugDescription) gave \(result.debugDescription), expected \(timeline.expected.debugDescription)")
    }

    // MARK: Paste continuation (SWA-84)
    func expectPaste(
        _ template: String,
        pasting pasted: String,
        _ expected: String,
        expectedRules: [PunctuationRule]? = nil,
        flavor: MarkdownFlavor = .github,
        isActive: (PunctuationRule) -> Bool = { _ in true },
        line: Int = #line
    ) {
        let caretToken = template.contains("‸") ? "‸" : "|"
        let markerRange = (template as NSString).range(of: caretToken)
        guard markerRange.location != NSNotFound else {
            failures += 1
            print("FAIL (line \(line)): missing '|' caret marker in \(template.debugDescription)")
            return
        }
        let rawBefore = (template as NSString).replacingCharacters(in: markerRange, with: "")
        let rawAfterPaste = (rawBefore as NSString).replacingCharacters(
            in: NSRange(location: markerRange.location, length: 0),
            with: pasted
        )
        let pastedRange = NSRange(location: markerRange.location, length: (pasted as NSString).length)
        let document = MarkdownDocument.parse(rawAfterPaste, flavor: flavor)
        let edits = FormattingVoice.pasteEdits(
            text: rawAfterPaste,
            document: document,
            flavor: flavor,
            pastedRange: pastedRange,
            isActive: isActive
        )
        let actual = FormattingVoice.apply(edits, to: rawAfterPaste)
        if actual == expected {
            passes += 1
        } else {
            failures += 1
            print("FAIL (line \(line)): pasting \(pasted.debugDescription) into \(template.debugDescription)\n  got      \(actual.debugDescription)\n  expected \(expected.debugDescription)")
        }
        if let expectedRules {
            let actualRules = Array(Set(edits.flatMap(\.rules))).sorted { $0.rawValue < $1.rawValue }
            let wantedRules = expectedRules.sorted { $0.rawValue < $1.rawValue }
            if actualRules == wantedRules {
                passes += 1
            } else {
                failures += 1
                print("FAIL (line \(line)): rules \(actualRules) != expected \(wantedRules)")
            }
        }
    }

    // Duplicate & Unicode bullet cleanup
    expectPaste("- |", pasting: "- buy milk", "- buy milk", expectedRules: [.formatLists])
    expectPaste("  * |", pasting: "- item", "  * item", expectedRules: [.formatLists])
    expectPaste("1. |", pasting: "1. first", "1. first", expectedRules: [.formatLists])
    expectPaste("1. |", pasting: "5) first", "1. first", expectedRules: [.formatLists])
    expectPaste("- [ ] |", pasting: "- [ ] task", "- [ ] task", expectedRules: [.formatTasks])
    expectPaste("- [ ] |", pasting: "- [x] done", "- [x] done", expectedRules: [.formatTasks])
    expectPaste("- |", pasting: "- [ ] task", "- [ ] task", expectedRules: [.formatLists, .formatTasks])
    expectPaste("- |", pasting: "• milk\n◦ eggs\n▪ bread\n‣ butter\n⁃ jam", "- milk\n- eggs\n- bread\n- butter\n- jam")
    expectPaste("- Prefix: |", pasting: "- one\n- two", "- Prefix: one\n- two")
    expectPaste("- Year: |", pasting: "2026. Launch", "- Year: 2026. Launch")

    // Multi-line marked lists & nested indentation rebasing
    expectPaste("  - |", pasting: "- a\n  - a1\n- b", "  - a\n    - a1\n  - b")
    expectPaste("1. |", pasting: "- alpha\n  1. sub one\n  2. sub two\n- beta", "1. alpha\n  1. sub one\n  2. sub two\n2. beta")
    expectPaste("- one\n- |\n- four", pasting: "- two\n- three\n", "- one\n- two\n- three\n- four")

    // Multi-line plain prose onto list items (tight vs loose, task propagation, trailing text, renumbering)
    expectPaste("- |", pasting: "one\ntwo\nthree", "- one\n- two\n- three")
    expectPaste("1. First\n2. |", pasting: "Second\nThird", "1. First\n2. Second\n3. Third")
    expectPaste("- [ ] |", pasting: "milk\neggs", "- [ ] milk\n- [ ] eggs", expectedRules: [.formatTasks])
    expectPaste("- |", pasting: "one\n\ntwo", "- one\n- two")
    expectPaste("- a\n\n- |", pasting: "b\n\nc", "- a\n\n- b\n\n- c")
    expectPaste("- hello |world", pasting: "a\nb", "- hello a\n- bworld")
    expectPaste("- hello |world", pasting: "a\nb\n", "- hello a\n- b\n- world")
    expectPaste("1. First\n1. |", pasting: "Second\nThird", "1. First\n1. Second\n1. Third")
    expectPaste("1. First\n2. |\n3. Fourth", pasting: "Second\nThird", "1. First\n2. Second\n3. Third\n4. Fourth")

    // Blockquotes & callouts
    expectPaste("> |", pasting: "> quoted", "> quoted", expectedRules: [.formatSpacing])
    expectPaste("> |", pasting: "line 1\nline 2", "> line 1\n> line 2", expectedRules: [.formatSpacing])
    expectPaste("> [!NOTE]\n> |", pasting: "para 1\n\npara 2", "> [!NOTE]\n> para 1\n>\n> para 2", expectedRules: [.formatSpacing])

    // Empty ATX headings
    expectPaste("## |", pasting: "## Title", "## Title", expectedRules: [.formatHeadings])
    expectPaste("## |", pasting: "## Title\nBody", "## Title\n\nBody", expectedRules: [.formatHeadings])
    expectPaste("## |\nNext line", pasting: "## Title", "## Title\n\nNext line", expectedRules: [.formatHeadings])
    expectPaste("## Existing |", pasting: "## Extra", "## Existing ## Extra")

    // Safety exclusions & no-op cases
    expectPaste("- |", pasting: "milk", "- milk")
    expectPaste("- |", pasting: "one\ntwo", "- one\ntwo", flavor: .slack)
    expectPaste("```\n- |\n```", pasting: "one\ntwo", "```\n- one\ntwo\n```")
    expectPaste("    - |", pasting: "one\ntwo", "    - one\ntwo")
    expectPaste("- Use `|`", pasting: "- code", "- Use `- code`")
    expectPaste("- Use `open |", pasting: "- code", "- Use `open - code")
    expectPaste("$$\n- |\n$$", pasting: "one\ntwo", "$$\n- one\ntwo\n$$")
    expectPaste("- $a + |$", pasting: "b\nc", "- $a + b\nc$")
    expectPaste("---\ntitle: |\n---\n", pasting: "- item\n- two", "---\ntitle: - item\n- two\n---\n")
    expectPaste("<div>\n- |\n</div>", pasting: "one\ntwo", "<div>\n- one\ntwo\n</div>")
    expectPaste("| A | B |\n|---|---|\n| - ‸| |", pasting: "one\ntwo", "| A | B |\n|---|---|\n| - one\ntwo| |")
    expectPaste("- |", pasting: "item\n```swift\nlet x = 1\n- not item\n```", "- item\n  ```swift\n  let x = 1\n  - not item\n  ```")

    // Nested blockquotes & callouts (SWA-148)
    expectPaste("> > |", pasting: "line 1\nline 2", "> > line 1\n> > line 2", expectedRules: [.formatSpacing])
    expectPaste(">> |", pasting: "> quoted", ">> quoted", expectedRules: [.formatSpacing])
    expectPaste(">> |", pasting: "line 1\nline 2", ">> line 1\n>> line 2")
    expectPaste("> |", pasting: "> outer\n> > inner", "> outer\n> > inner")
    expectPaste("> > |", pasting: "> outer\n> > inner", "> > outer\n> > > inner")
    expectPaste("> > > |", pasting: "> outer\n> > inner", "> > > outer\n> > > > inner")
    expectPaste("> [!NOTE]\n> > |", pasting: "para 1\n\npara 2", "> [!NOTE]\n> > para 1\n> >\n> > para 2")
    expectPaste("> hello |world", pasting: "a\nb\n", "> hello a\n> b\n> world")
    expectPaste("> |", pasting: "```swift\nlet x = 1\n```", "> ```swift\nlet x = 1\n```")
    expectPaste("> |", pasting: "| A | B |\n|---|---|\n| 1 | 2 |", "> | A | B |\n|---|---|\n| 1 | 2 |")
    expectPaste("> |", pasting: "> ```swift\n> let x = 1\n> ```", "> > ```swift\n> let x = 1\n> ```")

    // Lists inside blockquotes & callouts (SWA-148)
    expectPaste("> - |", pasting: "one\ntwo", "> - one\n> - two", expectedRules: [.formatLists])
    expectPaste("> - |", pasting: "> - a\n> - b", "> - a\n> - b")
    expectPaste("> - |", pasting: "> > - a\n> > - b", "> - a\n> - b")
    expectPaste("> - |", pasting: "> one", "> - one")
    expectPaste("> - |", pasting: "> one\n> two", "> - one\n> - two")
    expectPaste("> - Check x |", pasting: "> 5", "> - Check x > 5")
    expectPaste("> If x |", pasting: "> 5", "> If x > 5")
    expectPaste("> 1. |", pasting: "one\ntwo", "> 1. one\n> 2. two")
    expectPaste("> - [ ] |", pasting: "milk\neggs", "> - [ ] milk\n> - [ ] eggs", expectedRules: [.formatTasks])
    expectPaste(">   - |", pasting: "- a\n  - a1\n- b", ">   - a\n>     - a1\n>   - b")
    expectPaste("> > - |", pasting: "> > - a\n> >   - a1\n> > - b", "> > - a\n> >   - a1\n> > - b")
    expectPaste("> > 1. |", pasting: "First\nSecond", "> > 1. First\n> > 2. Second")
    expectPaste("> [!NOTE]\n> - |", pasting: "- [ ] one\n- [x] two", "> [!NOTE]\n> - [ ] one\n> - [x] two", expectedRules: [.formatLists, .formatTasks])
    expectPaste("> [!TIP]\n> 1. First\n> 2. |\n> 3. Fourth", pasting: "Second\nThird", "> [!TIP]\n> 1. First\n> 2. Second\n> 3. Third\n> 4. Fourth")
    expectPaste("> - |\n>\n> - b", pasting: "a\n\na2", "> - a\n>\n> - a2\n>\n> - b")
    expectPaste("> - a\n>\n> - |", pasting: "b\n\nc", "> - a\n>\n> - b\n>\n> - c")
    expectPaste("> 1. First\n> 1. |", pasting: "Second\nThird", "> 1. First\n> 1. Second\n> 1. Third")
    expectPaste("> 1. First\n> 2. |\n\n> 3. Separate", pasting: "Second\nThird", "> 1. First\n> 2. Second\n> 3. Third\n\n> 3. Separate")
    expectPaste("> 1. First\n> 2. |\n>\n> 3. Fourth", pasting: "Second\nThird", "> 1. First\n> 2. Second\n> 3. Third\n>\n> 4. Fourth")
    expectPaste("> 1. First\n> 2. |\n   outside\n> 3. Separate", pasting: "Second\nThird", "> 1. First\n> 2. Second\n> 3. Third\n   outside\n> 3. Separate")
    expectPaste("> - |", pasting: "item\n```swift\nlet x = 1\n- not item\n```", "> - item\n>   ```swift\n>   let x = 1\n>   - not item\n>   ```")
    expectPaste("> - |", pasting: "> - item\n>   ```swift\n>   let x = 1\n>   ```", "> - item\n>   ```swift\n>   let x = 1\n>   ```")

    // Headings inside blockquotes (SWA-148)
    expectPaste("> ## |", pasting: "## Title\nBody", "> ## Title\n>\n> Body", expectedRules: [.formatHeadings])
    expectPaste("> ## |", pasting: "> ## Title\n> Body", "> ## Title\n>\n> Body", expectedRules: [.formatHeadings])
    expectPaste("> ## |\n>\n> Existing", pasting: "## Title", "> ## Title\n>\n> Existing", expectedRules: [.formatHeadings])
    expectPaste("> ## |\n> Next line", pasting: "## Title", "> ## Title\n>\n> Next line", expectedRules: [.formatHeadings])

    // Quote-in-list contexts (SWA-148)
    expectPaste("- > |", pasting: "line 1\nline 2", "- > line 1\n  > line 2", expectedRules: [.formatSpacing])
    expectPaste("1. > |", pasting: "line 1\nline 2", "1. > line 1\n   > line 2", expectedRules: [.formatSpacing])
    expectPaste("- > - |", pasting: "one\ntwo", "- > - one\n  > - two", expectedRules: [.formatLists])
    expectPaste("> - > |", pasting: "line 1\nline 2", "> - > line 1\n>   > line 2", expectedRules: [.formatSpacing])

    // Safety exclusions inside blockquotes (SWA-148)
    expectPaste("> ```\n> - |\n> ```", pasting: "one\ntwo", "> ```\n> - one\ntwo\n> ```")
    expectPaste("> $$\n> - |\n> $$", pasting: "one\ntwo", "> $$\n> - one\ntwo\n> $$")
    expectPaste("> $$\n> - |", pasting: "one\ntwo", "> $$\n> - one\ntwo")
    expectPaste(">     - |", pasting: "one\ntwo", ">     - one\ntwo")

    // MARK: The spec examples render the same after a tidy pass
    if let fixtures = ProcessInfo.processInfo.environment["SPEC_FIXTURES"] {
        for (file, flavor) in [("commonmark-0.31.2.json", MarkdownFlavor.commonMark), ("gfm-extensions.json", MarkdownFlavor.github)] {
            guard let data = FileManager.default.contents(atPath: fixtures + "/" + file),
                  let examples = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                failures += 1
                print("FAIL: couldn't read \(file)")
                continue
            }
            var changed: [Int] = []
            for example in examples {
                guard let markdown = example["markdown"] as? String else { continue }
                // Only the fixes that must keep the rendering: the rest change it on purpose
                // without the voice's own rendering check, so this checks the rules themselves
                let result = tidied(markdown, flavor: flavor, isActive: { ![.formatHeadings, .formatTasks, .formatLists, .formatSpans, .formatLinks, .formatTitleLines].contains($0) },
                                    verify: false).text
                if FormattingVoice.render(result, flavor: flavor) != FormattingVoice.render(markdown, flavor: flavor) {
                    changed.append(example["example"] as? Int ?? -1)
                }
            }
            check(changed.isEmpty, "\(file): a tidy pass changed the rendering of examples \(changed)")
            passes += 1
        }
    } else {
        print("SKIP: SPEC_FIXTURES not set, spec rendering check not run")
    }
}
