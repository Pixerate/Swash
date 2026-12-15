//
//  PartnerMarks.swift
//  Swash
//
//  What the writing partner isn't sure about (#128). In Automatically, a correction below its
//  confidence threshold, or one with more than one candidate, changes nothing: it leaves a quiet
//  mark on the word, to be settled when the person has finished typing. Marks live with the
//  editor's session, never in the Markdown, and move with every edit.
//

import Foundation
import CoreGraphics
import PixerateMarkdown

/// One place the partner would change, if the person agrees.
nonisolated struct PartnerUncertainMark: Equatable, Sendable {
    /// Unique within the session, so a shown candidate can find its mark after edits move it.
    var id: Int
    /// The fix for the first candidate: its range, original text, rules and bandleader ids.
    var edit: PartnerEdit
    /// What it could become, most likely first.
    var candidates: [String]
    /// Optional anchor range when the dotted mark sits somewhere different from `edit.range`
    /// (for example, on an unclosed opening quote/bracket while `edit.range` is at sentence end).
    var markRange: NSRange? = nil
    /// Optional key for `keptMarks` when `original` alone would be too broad.
    var keepKey: String? = nil
    /// Closing delimiter offered by an unmatched-mark suggestion (`"`, `”`, `’`, `)`, `]`).
    var closingMark: String? = nil

    var range: NSRange { markRange ?? edit.range }
    var original: String { edit.original }
    var confidence: Double { edit.confidence ?? 0.5 }

    /// A word the spell checker doesn't know: the partner marks these itself, because the system's
    /// red underlines are hidden while Suggestions are on (#315). Not held back by the
    /// per-paragraph cap, which the system's underlines never had either.
    var isMisspelling: Bool { edit.isUnknownWord }

    /// Whether there is anything to accept: a misspelling the spell checker has no guess for
    /// (`qwzxv`) is only marked, to fix by hand, keep or learn.
    var hasCandidates: Bool { !candidates.isEmpty }

    /// The fix for `candidates[index]`; with no candidates, the text as written.
    func edit(choosing index: Int) -> PartnerEdit {
        var chosen = edit
        if !candidates.isEmpty {
            chosen.replacement = candidates[min(max(0, index), candidates.count - 1)]
        } else {
            chosen.replacement = edit.original
        }
        chosen.alternatives = []
        return chosen
    }

    /// How VoiceOver and the rotor describe it.
    var label: String {
        if let closingMark {
            if let markRange, markRange != edit.range {
                return "Unclosed mark; suggest adding “\(closingMark)”"
            }
            return "“\(original)” could be “\(candidates.first ?? closingMark)”"
        }
        if candidates.isEmpty { return "“\(original)” isn't a word the spell checker knows" }
        let options = candidates.map { "“\($0)”" }
        let list = options.count <= 1 ? (options.first ?? "") : options.dropLast().joined(separator: ", ") + " or " + options.last!
        return "“\(original)” could be \(list)"
    }
}

nonisolated enum PartnerMarks {
    /// At most this many marks in a paragraph: beyond it the least confident go, so a rough draft
    /// isn't covered in underlines.
    static let maxPerParagraph = 3

    /// What a kept mark is remembered by: the same word or phrase isn't marked again in the document.
    static func key(_ original: String) -> String {
        original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The key used to remember a kept mark in `keptMarks`.
    static func key(for mark: PartnerUncertainMark) -> String {
        key(mark.keepKey ?? mark.original)
    }

    /// The paragraph around `location` in `text`: the lines between blank lines.
    static func paragraph(at location: Int, in text: NSString) -> NSRange {
        var start = min(max(0, location), text.length)
        while start > 0 {
            let lineEnd = start - 1
            guard text.character(at: lineEnd) == 0x0A else { start -= 1; continue }
            // A blank line just before this one ends the paragraph
            if lineEnd > 0, text.character(at: lineEnd - 1) == 0x0A { break }
            if lineEnd == 0 { break }
            start -= 1
        }
        var end = min(max(0, location), text.length)
        while end < text.length {
            if text.character(at: end) == 0x0A, end + 1 < text.length, text.character(at: end + 1) == 0x0A { break }
            if text.character(at: end) == 0x0A, end + 1 == text.length { break }
            end += 1
        }
        return NSRange(location: start, length: end - start)
    }

    /// `marks` with `new` added: kept words aren't marked again, a new mark replaces one it overlaps,
    /// and each paragraph keeps only its `maxPerParagraph` most confident, besides its misspellings
    /// (`isMisspelling`), which are all kept.
    static func adding(_ new: [PartnerUncertainMark], to marks: [PartnerUncertainMark], kept: Set<String>,
                       in text: NSString) -> [PartnerUncertainMark] {
        var result = marks
        for mark in new where !kept.contains(key(for: mark)) && (!mark.candidates.isEmpty || mark.isMisspelling) {
            // A misspelling's mark isn't replaced by a capital for the same word (`teh` → `Teh`)
            if !mark.edit.rules.contains(.spelling),
               result.contains(where: { $0.edit.rules.contains(.spelling) && NSIntersectionRange($0.range, mark.range).length > 0 }) {
                continue
            }
            result.removeAll { NSIntersectionRange($0.range, mark.range).length > 0 || NSEqualRanges($0.range, mark.range) }
            result.append(mark)
        }
        var byParagraph: [Int: [PartnerUncertainMark]] = [:]
        for mark in result { byParagraph[paragraph(at: mark.range.location, in: text).location, default: []].append(mark) }
        var capped: [PartnerUncertainMark] = []
        for (_, group) in byParagraph {
            // Most confident first; among equals, the earlier one
            let ranked = group.filter { !$0.isMisspelling }
                .sorted { ($0.confidence, -$0.range.location) > ($1.confidence, -$1.range.location) }
            capped += ranked.prefix(maxPerParagraph) + group.filter(\.isMisspelling)
        }
        return capped.sorted { $0.range.location < $1.range.location }
    }

    /// `marks` after `range` was replaced with `replacement`. Marks after it move; a mark the edit
    /// reaches into is `edited` (the person settled it their way, or the partner replaced it).
    /// Typing just before or just after a mark leaves it where it is.
    static func moved(_ marks: [PartnerUncertainMark], through range: NSRange, replacement: String)
        -> (marks: [PartnerUncertainMark], edited: [PartnerUncertainMark]) {
        let delta = (replacement as NSString).length - range.length
        var kept: [PartnerUncertainMark] = []
        var edited: [PartnerUncertainMark] = []
        for var mark in marks {
            if var mr = mark.markRange {
                if let closing = mark.closingMark,
                   !replacement.contains("\n\n"),
                   replacement.contains(closing),
                   range.location >= NSMaxRange(mr) {
                    edited.append(mark)
                    continue
                }
                let overlapsMark = !(NSMaxRange(range) <= mr.location || range.location >= NSMaxRange(mr))
                let overlapsEdit = !(NSMaxRange(range) <= mark.edit.range.location || range.location >= NSMaxRange(mark.edit.range))
                if overlapsMark || overlapsEdit {
                    edited.append(mark)
                    continue
                }
                if NSMaxRange(range) <= mr.location {
                    mr.location += delta
                    mark.markRange = mr
                    mark.edit.range.location += delta
                    kept.append(mark)
                } else if range.location >= NSMaxRange(mr) && NSMaxRange(range) <= mark.edit.range.location {
                    mark.edit.range.location += delta
                    kept.append(mark)
                } else {
                    kept.append(mark)
                }
                continue
            }

            let markRange = mark.range
            if NSMaxRange(range) <= markRange.location {
                // Wholly before the mark (an insertion at its start counts as before)
                mark.edit.range.location += delta
                kept.append(mark)
            } else if range.location >= NSMaxRange(markRange) {
                kept.append(mark)
            } else {
                edited.append(mark)
            }
        }
        return (kept, edited)
    }

    /// The mark the caret at `location` is in (between its first and last character, or just after it).
    static func index(at location: Int, in marks: [PartnerUncertainMark]) -> Int? {
        marks.firstIndex { location > $0.range.location && location <= NSMaxRange($0.range) }
    }

    /// The mark after (or, going back, before) the one at `index`, wrapping round; nil when none is left.
    static func step(from index: Int?, by offset: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return offset >= 0 ? 0 : count - 1 }
        return ((index + offset) % count + count) % count
    }
}

/// A deterministic, on-device finding for an unmatched opening quote/bracket or a mis-curled
/// closing quote in prose (#267).
nonisolated struct UnmatchedMarkFinding: Equatable, Sendable {
    var openerRange: NSRange
    var opener: String
    var closing: String
    var editRange: NSRange
    var original: String
    var replacement: String
    var keepKey: String

    func toPartnerEdit() -> PartnerEdit {
        PartnerEdit(
            range: editRange,
            original: original,
            replacement: replacement,
            rules: [.unmatchedMarks],
            spellingWords: [],
            actionName: WritingPartnerDefaults.suggestionActionName,
            layer: .copyedit
        )
    }

    func toUncertainMark(id: Int) -> PartnerUncertainMark {
        PartnerUncertainMark(
            id: id,
            edit: toPartnerEdit(),
            candidates: [replacement],
            markRange: openerRange,
            keepKey: keepKey,
            closingMark: closing
        )
    }
}

/// Detects unmatched `(`, `[`, `"`, `“`, `‘` (excluding apostrophes, multi-paragraph continued
/// quotations, code, math, links, and Markdown syntax) and mis-curled `“`/`‘` (#267).
nonisolated enum UnmatchedMarks {
    private enum DelimiterKind: Equatable {
        case paren
        case bracket
        case straightDouble
        case curlyDouble
        case curlySingle

        var opener: String {
            switch self {
            case .paren: return "("
            case .bracket: return "["
            case .straightDouble: return "\""
            case .curlyDouble: return "“"
            case .curlySingle: return "‘"
            }
        }

        var closing: String {
            switch self {
            case .paren: return ")"
            case .bracket: return "]"
            case .straightDouble: return "\""
            case .curlyDouble: return "”"
            case .curlySingle: return "’"
            }
        }

        var isQuote: Bool {
            switch self {
            case .straightDouble, .curlyDouble, .curlySingle: return true
            case .paren, .bracket: return false
            }
        }

        var isBracket: Bool { !isQuote }
    }

    private struct OpenDelimiter {
        var kind: DelimiterKind
        var range: NSRange
    }

    private struct UnclosedCandidate {
        var kind: DelimiterKind
        var openerRange: NSRange
        var enclosingCloseOffset: Int?
    }

    private struct ParagraphEntry {
        var node: MarkdownNode
        var ancestorMarkers: [NSRange]
    }

    private static let elisionWords: Set<String> = [
        "tis", "twas", "twere", "twill", "twould", "til", "cause", "bout",
        "round", "em", "n", "neath", "gainst", "mongst", "midst", "splain",
        "scuse", "fraid", "nuff", "cept", "fore", "member", "spect", "course"
    ]

    static func findings(
        in text: NSString,
        document: MarkdownDocument,
        flavor: MarkdownFlavor = .github,
        paragraphRanges: [NSRange]? = nil
    ) -> [UnmatchedMarkFinding] {
        guard flavor != .slack, text.length > 0 else { return [] }
        var entries: [ParagraphEntry] = []
        collectParagraphs(node: document.root, ancestorMarkers: [], into: &entries)
        var results: [UnmatchedMarkFinding] = []
        for entry in entries {
            if let paragraphRanges,
               !paragraphRanges.contains(where: { NSIntersectionRange($0, entry.node.range).length > 0 }) {
                continue
            }
            results.append(contentsOf: analyzeParagraph(entry, in: text))
        }
        return results.sorted { $0.openerRange.location < $1.openerRange.location }
    }

    private static func collectParagraphs(
        node: MarkdownNode,
        ancestorMarkers: [NSRange],
        into entries: inout [ParagraphEntry]
    ) {
        switch node.kind {
        case .paragraph:
            entries.append(ParagraphEntry(node: node, ancestorMarkers: ancestorMarkers))
        case .document, .blockQuote, .list, .listItem, .alert, .footnoteDefinition:
            let combined = ancestorMarkers + node.markers
            for child in node.children {
                collectParagraphs(node: child, ancestorMarkers: combined, into: &entries)
            }
        case .table, .tableHead, .tableRow, .tableCell, .codeBlock, .htmlBlock, .frontMatter,
             .linkReferenceDefinition, .heading, .thematicBreak:
            break
        default:
            break
        }
    }

    private static func analyzeParagraph(_ entry: ParagraphEntry, in ns: NSString) -> [UnmatchedMarkFinding] {
        let p = entry.node
        let pRange = p.range
        guard pRange.length > 0, NSMaxRange(pRange) <= ns.length else { return [] }
        let excluded = excludedRanges(for: entry, in: ns)

        var stack: [OpenDelimiter] = []
        var unclosed: [UnclosedCandidate] = []
        var flips: [UnmatchedMarkFinding] = []

        var i = pRange.location
        let pEnd = NSMaxRange(pRange)
        while i < pEnd {
            if let skipEnd = excludedEnd(at: i, in: excluded) {
                i = max(i + 1, skipEnd)
                continue
            }
            let c = ns.character(at: i)
            let charRange = NSRange(location: i, length: 1)

            switch c {
            case 0x0028: // (
                if !isEmoticon(at: i, minLocation: pRange.location, in: ns) {
                    stack.append(OpenDelimiter(kind: .paren, range: charRange))
                }
            case 0x0029: // )
                closeMatching(.paren, at: i, stack: &stack, unclosed: &unclosed)
            case 0x005B: // [
                if !isEmoticon(at: i, minLocation: pRange.location, in: ns) {
                    stack.append(OpenDelimiter(kind: .bracket, range: charRange))
                }
            case 0x005D: // ]
                closeMatching(.bracket, at: i, stack: &stack, unclosed: &unclosed)
            case 0x0022: // "
                if stack.contains(where: { $0.kind == .straightDouble }) {
                    closeMatching(.straightDouble, at: i, stack: &stack, unclosed: &unclosed)
                } else if !isInchMark(at: i, minLocation: pRange.location, in: ns) {
                    stack.append(OpenDelimiter(kind: .straightDouble, range: charRange))
                }
            case 0x201C: // “
                if stack.contains(where: { $0.kind == .curlyDouble }),
                   isMiscurledClose(at: i, pRange: pRange, in: ns) {
                    closeMatching(.curlyDouble, at: i, stack: &stack, unclosed: &unclosed)
                    flips.append(makeFlipFinding(opener: "“", closing: "”", at: charRange, pRange: pRange, in: ns))
                } else {
                    stack.append(OpenDelimiter(kind: .curlyDouble, range: charRange))
                }
            case 0x201D: // ”
                closeMatching(.curlyDouble, at: i, stack: &stack, unclosed: &unclosed)
            case 0x2018: // ‘
                if isIntrawordApostrophe(at: i, pRange: pRange, in: ns) {
                    break
                }
                if stack.contains(where: { $0.kind == .curlySingle }),
                   isMiscurledClose(at: i, pRange: pRange, in: ns) {
                    closeMatching(.curlySingle, at: i, stack: &stack, unclosed: &unclosed)
                    flips.append(makeFlipFinding(opener: "‘", closing: "’", at: charRange, pRange: pRange, in: ns))
                } else if !isLeadingApostropheOrElision(at: i, pRange: pRange, in: ns) {
                    stack.append(OpenDelimiter(kind: .curlySingle, range: charRange))
                }
            case 0x2019: // ’
                if isIntrawordApostrophe(at: i, pRange: pRange, in: ns) {
                    break
                }
                closeMatching(.curlySingle, at: i, stack: &stack, unclosed: &unclosed)
            default:
                break
            }
            i += 1
        }

        for item in stack {
            unclosed.append(UnclosedCandidate(kind: item.kind, openerRange: item.range, enclosingCloseOffset: nil))
        }

        var findings: [UnmatchedMarkFinding] = flips
        for candidate in unclosed {
            if candidate.kind.isQuote,
               isParagraphOpeningMark(candidate.openerRange.location, pRange: pRange, excluded: excluded, in: ns),
               nextSiblingOpensWithQuote(of: candidate.kind, after: p, in: ns) {
                continue
            }
            if let finding = buildFinding(for: candidate, pRange: pRange, excluded: excluded, in: ns) {
                findings.append(finding)
            }
        }
        return findings
    }

    private static func closeMatching(
        _ kind: DelimiterKind,
        at closeOffset: Int,
        stack: inout [OpenDelimiter],
        unclosed: inout [UnclosedCandidate]
    ) {
        guard let matchIndex = stack.lastIndex(where: { $0.kind == kind }) else { return }
        if matchIndex + 1 < stack.count {
            for inner in stack[(matchIndex + 1)...] {
                unclosed.append(UnclosedCandidate(
                    kind: inner.kind,
                    openerRange: inner.range,
                    enclosingCloseOffset: closeOffset
                ))
            }
        }
        stack.removeSubrange(matchIndex...)
    }

    // MARK: - Exclusions

    private static func excludedRanges(for entry: ParagraphEntry, in ns: NSString) -> [NSRange] {
        let p = entry.node
        let pRange = p.range
        var ranges: [NSRange] = []

        for marker in entry.ancestorMarkers + p.markers {
            let clipped = NSIntersectionRange(marker, pRange)
            if clipped.length > 0 { ranges.append(clipped) }
        }
        collectExcludedInlineRanges(node: p, into: &ranges)

        // Backslash escapes inside the paragraph
        var i = pRange.location
        let pEnd = NSMaxRange(pRange)
        while i + 1 < pEnd {
            if ns.character(at: i) == 0x005C {
                let next = ns.character(at: i + 1)
                if isASCIIPunctuation(next) {
                    ranges.append(NSRange(location: i, length: 2))
                    i += 2
                    continue
                }
            }
            i += 1
        }

        // Line-level Markdown syntax & unclosed spans
        var lineStart = pRange.location
        while lineStart < pEnd {
            var lineEnd = lineStart
            while lineEnd < pEnd, ns.character(at: lineEnd) != 0x000A {
                lineEnd += 1
            }
            let lineRange = NSRange(location: lineStart, length: lineEnd - lineStart)
            let line = ns.substring(with: lineRange)
            appendLineSyntaxExclusions(line: line, lineRange: lineRange, pEnd: pEnd, into: &ranges)
            lineStart = lineEnd + 1
        }

        // Paragraph-wide unclosed backticks, `![`, `](`
        appendParagraphUnclosedExclusions(pRange: pRange, in: ns, into: &ranges)

        return mergeRanges(ranges)
    }

    private static func collectExcludedInlineRanges(node: MarkdownNode, into ranges: inout [NSRange]) {
        for child in node.children {
            switch child.kind {
            case .code, .math, .link, .image, .htmlInline, .footnoteReference:
                if child.range.length > 0 { ranges.append(child.range) }
            case .emphasis, .strong, .strikethrough:
                for m in child.markers where m.length > 0 { ranges.append(m) }
                collectExcludedInlineRanges(node: child, into: &ranges)
            default:
                for m in child.markers where m.length > 0 { ranges.append(m) }
                collectExcludedInlineRanges(node: child, into: &ranges)
            }
        }
    }

    private static func appendLineSyntaxExclusions(
        line: String,
        lineRange: NSRange,
        pEnd: Int,
        into ranges: inout [NSRange]
    ) {
        let localNS = line as NSString
        // Bare or unspaced task markers (`[ ]`, `[x]`, `- [ ]`, `-[ ]`, `-[]`)
        if let regex = try? NSRegularExpression(pattern: "^[ \\t]*(?:[-*+][ \\t]*)?\\[[ xX]?\\](?=\\s|$)", options: []),
           let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: localNS.length)) {
            ranges.append(NSRange(location: lineRange.location + match.range.location, length: match.range.length))
        }
        // Reference link definition prefix (`[label]:`)
        if let regex = try? NSRegularExpression(pattern: "^ {0,3}\\[[^\\[\\]]+\\]:", options: []),
           let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: localNS.length)) {
            ranges.append(NSRange(location: lineRange.location + match.range.location, length: match.range.length))
        }
        // GitHub alert marker (`[!NOTE]`, etc.)
        if let regex = try? NSRegularExpression(pattern: "^[ \\t]*\\[!(?:NOTE|TIP|IMPORTANT|WARNING|CAUTION)\\]", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: localNS.length)) {
            ranges.append(NSRange(location: lineRange.location + match.range.location, length: match.range.length))
        }

        // Unclosed `<tag` or `<http...`
        if let regex = try? NSRegularExpression(pattern: "<[A-Za-z!/][^>]*$", options: []),
           let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: localNS.length)) {
            ranges.append(NSRange(location: lineRange.location + match.range.location, length: match.range.length))
        }

        // Unclosed `[^`, `[!`, `[[` on the line
        for prefix in ["[^", "[!", "[["] {
            if let r = line.range(of: prefix, options: .backwards) {
                let offset = line.utf16.distance(from: line.startIndex, to: r.lowerBound)
                let tail = line[r.lowerBound...]
                if !tail.contains("]") {
                    ranges.append(NSRange(location: lineRange.location + offset, length: lineRange.length - offset))
                }
            }
        }

        // Unclosed `$` math on the line (skip currency like `$50` followed by digit)
        var dollarPositions: [Int] = []
        var idx = 0
        while idx < localNS.length {
            let ch = localNS.character(at: idx)
            if ch == 0x005C { idx += 2; continue }
            if ch == 0x0024 {
                dollarPositions.append(idx)
            }
            idx += 1
        }
        if dollarPositions.count % 2 == 1, let lastDollar = dollarPositions.last {
            let afterDollar = lastDollar + 1 < localNS.length ? localNS.character(at: lastDollar + 1) : 0
            let isCurrency = afterDollar >= 0x0030 && afterDollar <= 0x0039
            if !isCurrency {
                ranges.append(NSRange(location: lineRange.location + lastDollar, length: lineRange.length - lastDollar))
            }
        }
    }

    private static func appendParagraphUnclosedExclusions(
        pRange: NSRange,
        in ns: NSString,
        into ranges: inout [NSRange]
    ) {
        let pText = ns.substring(with: pRange)
        let pNS = pText as NSString
        // Unclosed backtick span
        var inCode = false
        var codeOpenLen = 0
        var codeOpenStart = 0
        var i = 0
        while i < pNS.length {
            if pNS.character(at: i) == 0x005C, !inCode {
                i += 2
                continue
            }
            if pNS.character(at: i) == 0x0060 {
                var run = 1
                while i + run < pNS.length, pNS.character(at: i + run) == 0x0060 { run += 1 }
                if !inCode {
                    inCode = true
                    codeOpenLen = run
                    codeOpenStart = i
                } else if run == codeOpenLen {
                    inCode = false
                    codeOpenLen = 0
                }
                i += run
                continue
            }
            i += 1
        }
        if inCode {
            ranges.append(NSRange(location: pRange.location + codeOpenStart, length: pRange.length - codeOpenStart))
        }

        // Unclosed `![` image alt
        if let bangRange = pText.range(of: "![", options: .backwards) {
            let after = pText[bangRange.upperBound...]
            if !after.contains("]") {
                let offset = pText.utf16.distance(from: pText.startIndex, to: bangRange.lowerBound)
                ranges.append(NSRange(location: pRange.location + offset, length: pRange.length - offset))
            }
        }

        // Unclosed `](` link destination
        var inTicks = false
        var linkDepth = 0
        var linkOpenStart = 0
        var j = 0
        while j < pNS.length {
            let c = pNS.character(at: j)
            if c == 0x005C { j += 2; continue }
            if c == 0x0060 { inTicks.toggle(); j += 1; continue }
            if !inTicks {
                if linkDepth == 0, c == 0x005D, j + 1 < pNS.length, pNS.character(at: j + 1) == 0x0028 {
                    linkDepth = 1
                    linkOpenStart = j
                    j += 2
                    continue
                } else if linkDepth > 0 {
                    if c == 0x0028 { linkDepth += 1 }
                    else if c == 0x0029 { linkDepth -= 1 }
                }
            }
            j += 1
        }
        if linkDepth > 0 {
            var openBracket = linkOpenStart
            var scan = linkOpenStart - 1
            while scan >= 0 {
                let ch = pNS.character(at: scan)
                if ch == 0x005B { // [
                    if scan == 0 || pNS.character(at: scan - 1) != 0x005C {
                        openBracket = scan
                        break
                    }
                } else if ch == 0x000A {
                    break
                }
                scan -= 1
            }
            ranges.append(NSRange(location: pRange.location + openBracket, length: pRange.length - openBracket))
        }
    }

    private static func mergeRanges(_ ranges: [NSRange]) -> [NSRange] {
        let sorted = ranges.filter { $0.length > 0 }.sorted {
            if $0.location != $1.location { return $0.location < $1.location }
            return $0.length > $1.length
        }
        var merged: [NSRange] = []
        for r in sorted {
            if let last = merged.last, r.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, r)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    private static func excludedEnd(at location: Int, in excluded: [NSRange]) -> Int? {
        for r in excluded {
            if location < r.location { return nil }
            if location < NSMaxRange(r) { return NSMaxRange(r) }
        }
        return nil
    }

    // MARK: - Character Guards

    private static func isASCIIPunctuation(_ c: unichar) -> Bool {
        (c >= 0x21 && c <= 0x2F) || (c >= 0x3A && c <= 0x40) || (c >= 0x5B && c <= 0x60) || (c >= 0x7B && c <= 0x7E)
    }

    private static func isWordScalar(_ c: unichar) -> Bool {
        guard let scalar = UnicodeScalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private static func isDigit(_ c: unichar) -> Bool {
        c >= 0x0030 && c <= 0x0039
    }

    private static func isWhitespace(_ c: unichar) -> Bool {
        c == 0x0020 || c == 0x0009 || c == 0x000A || c == 0x000D || c == 0x00A0
    }

    private static func isEmoticon(at i: Int, minLocation: Int, in ns: NSString) -> Bool {
        guard i > minLocation else { return false }
        var eyeIndex = i - 1
        if ns.character(at: eyeIndex) == 0x002D { // optional nose `-`
            guard eyeIndex > minLocation else { return false }
            eyeIndex -= 1
        }
        let eye = ns.character(at: eyeIndex)
        guard eye == 0x003A || eye == 0x003B || eye == 0x003D else { return false } // : ; =
        if eyeIndex > minLocation, isWordScalar(ns.character(at: eyeIndex - 1)) {
            return false
        }
        return true
    }

    private static func isInchMark(at i: Int, minLocation: Int, in ns: NSString) -> Bool {
        i > minLocation && isDigit(ns.character(at: i - 1))
    }

    private static func isIntrawordApostrophe(at i: Int, pRange: NSRange, in ns: NSString) -> Bool {
        guard i > pRange.location, i + 1 < NSMaxRange(pRange) else { return false }
        return isWordScalar(ns.character(at: i - 1)) && isWordScalar(ns.character(at: i + 1))
    }

    private static func isLeadingApostropheOrElision(at i: Int, pRange: NSRange, in ns: NSString) -> Bool {
        let pEnd = NSMaxRange(pRange)
        guard i + 1 < pEnd else { return false }
        let next = ns.character(at: i + 1)
        if isDigit(next) { return true }
        var end = i + 1
        while end < pEnd, isWordScalar(ns.character(at: end)) { end += 1 }
        guard end > i + 1 else { return false }
        let word = ns.substring(with: NSRange(location: i + 1, length: end - (i + 1))).lowercased()
        return elisionWords.contains(word)
    }

    private static func isMiscurledClose(at i: Int, pRange: NSRange, in ns: NSString) -> Bool {
        let pEnd = NSMaxRange(pRange)
        if i + 1 < pEnd {
            let after = ns.character(at: i + 1)
            if isWordScalar(after) { return false }
        }
        guard i > pRange.location else { return false }
        let before = ns.character(at: i - 1)
        return isWhitespace(before) || before == 0x2014 || before == 0x2013
    }

    // MARK: - Multi-Paragraph Continued Quotations

    private static func isParagraphOpeningMark(
        _ location: Int,
        pRange: NSRange,
        excluded: [NSRange],
        in ns: NSString
    ) -> Bool {
        var i = pRange.location
        while i < location {
            if let skipEnd = excludedEnd(at: i, in: excluded) {
                i = max(i + 1, skipEnd)
                continue
            }
            if !isWhitespace(ns.character(at: i)) {
                return false
            }
            i += 1
        }
        return true
    }

    private static func nextSiblingOpensWithQuote(
        of kind: DelimiterKind,
        after paragraph: MarkdownNode,
        in ns: NSString
    ) -> Bool {
        guard let next = paragraph.nextSibling, case .paragraph = next.kind else { return false }
        let nextRange = next.range
        guard nextRange.length > 0, NSMaxRange(nextRange) <= ns.length else { return false }
        let nextEntry = ParagraphEntry(node: next, ancestorMarkers: [])
        let excluded = excludedRanges(for: nextEntry, in: ns)
        var i = nextRange.location
        let nextEnd = NSMaxRange(nextRange)
        while i < nextEnd {
            if let skipEnd = excludedEnd(at: i, in: excluded) {
                i = max(i + 1, skipEnd)
                continue
            }
            let c = ns.character(at: i)
            if isWhitespace(c) {
                i += 1
                continue
            }
            switch kind {
            case .straightDouble: return c == 0x0022
            case .curlyDouble: return c == 0x201C
            case .curlySingle: return c == 0x2018
            case .paren, .bracket: return false
            }
        }
        return false
    }

    // MARK: - Sentence-End Placement

    private static func makeFlipFinding(
        opener: String,
        closing: String,
        at range: NSRange,
        pRange: NSRange,
        in ns: NSString
    ) -> UnmatchedMarkFinding {
        let start = max(pRange.location, range.location - 12)
        let len = min(24, NSMaxRange(pRange) - start)
        let snippet = ns.substring(with: NSRange(location: start, length: len))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return UnmatchedMarkFinding(
            openerRange: range,
            opener: opener,
            closing: closing,
            editRange: range,
            original: opener,
            replacement: closing,
            keepKey: "flip:\(opener):\(snippet)"
        )
    }

    private static func buildFinding(
        for candidate: UnclosedCandidate,
        pRange: NSRange,
        excluded: [NSRange],
        in ns: NSString
    ) -> UnmatchedMarkFinding? {
        let scanStart = NSMaxRange(candidate.openerRange)
        let limit = min(candidate.enclosingCloseOffset ?? NSMaxRange(pRange), NSMaxRange(pRange))
        guard scanStart < limit else { return nil }

        // Require at least one prose word character after the opener
        var hasWordChar = false
        var probe = scanStart
        while probe < limit {
            if let skipEnd = excludedEnd(at: probe, in: excluded) {
                probe = max(probe + 1, skipEnd)
                continue
            }
            if isWordScalar(ns.character(at: probe)) {
                hasWordChar = true
                break
            }
            probe += 1
        }
        guard hasWordChar else { return nil }

        let sentenceEnd = findSentenceEnd(from: scanStart, limit: limit, excluded: excluded, in: ns)
        let insertOffset: Int
        if let punct = sentenceEnd.punctuationOffset {
            if candidate.kind.isQuote {
                insertOffset = punct + 1
            } else if openerStartsSentence(candidate.openerRange.location, pRange: pRange, excluded: excluded, in: ns) {
                insertOffset = punct + 1
            } else {
                insertOffset = punct
            }
        } else {
            insertOffset = trimmedEnd(upTo: sentenceEnd.fallbackOffset, minOffset: scanStart, in: ns)
        }

        // Widen backward to the final plain-text token for a natural menu label & Edit safety check
        var tokenStart = insertOffset
        while tokenStart > scanStart {
            let prev = tokenStart - 1
            if excludedEnd(at: prev, in: excluded) != nil { break }
            let ch = ns.character(at: prev)
            if isWhitespace(ch) { break }
            tokenStart = prev
        }
        let editRange = NSRange(location: tokenStart, length: insertOffset - tokenStart)
        let original = ns.substring(with: editRange)
        let closing = candidate.kind.closing
        let replacement = original + closing

        let spanLen = min(40, max(0, insertOffset - candidate.openerRange.location))
        let snippet = ns.substring(with: NSRange(location: candidate.openerRange.location, length: spanLen))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let keepKey = "unmatched:\(candidate.kind.opener):\(snippet)"

        return UnmatchedMarkFinding(
            openerRange: candidate.openerRange,
            opener: candidate.kind.opener,
            closing: closing,
            editRange: editRange,
            original: original,
            replacement: replacement,
            keepKey: keepKey
        )
    }

    private static func findSentenceEnd(
        from start: Int,
        limit: Int,
        excluded: [NSRange],
        in ns: NSString
    ) -> (punctuationOffset: Int?, fallbackOffset: Int) {
        var i = start
        while i < limit {
            if let skipEnd = excludedEnd(at: i, in: excluded) {
                i = max(i + 1, skipEnd)
                continue
            }
            let c = ns.character(at: i)
            if c == 0x0021 || c == 0x003F { // ! ?
                if isSentenceEndBoundary(after: i, limit: limit, in: ns) {
                    return (i, i + 1)
                }
            } else if c == 0x002E { // .
                if isFullStopSentenceEnd(at: i, start: start, limit: limit, in: ns) {
                    return (i, i + 1)
                }
            } else if c == 0x000A { // \n soft break
                if softBreakEndsSentence(at: i, limit: limit, in: ns) {
                    return (nil, i)
                }
            }
            i += 1
        }
        return (nil, limit)
    }

    private static func isSentenceEndBoundary(after offset: Int, limit: Int, in ns: NSString) -> Bool {
        var j = offset + 1
        while j < limit {
            let c = ns.character(at: j)
            if c == 0x0022 || c == 0x0027 || c == 0x201D || c == 0x2019 || c == 0x0029 || c == 0x005D {
                j += 1
                continue
            }
            return isWhitespace(c)
        }
        return true
    }

    private static func isFullStopSentenceEnd(at offset: Int, start: Int, limit: Int, in ns: NSString) -> Bool {
        if offset > 0, ns.character(at: offset - 1) == 0x002E { return false }
        if offset + 1 < limit, ns.character(at: offset + 1) == 0x002E { return false }
        if offset > 0, isDigit(ns.character(at: offset - 1)),
           offset + 1 < limit, isDigit(ns.character(at: offset + 1)) {
            return false
        }
        guard isSentenceEndBoundary(after: offset, limit: limit, in: ns) else { return false }

        var wordStart = offset
        while wordStart > 0 {
            let ch = ns.character(at: wordStart - 1)
            if isWordScalar(ch) || ch == 0x002E {
                wordStart -= 1
            } else {
                break
            }
        }
        let word = ns.substring(with: NSRange(location: wordStart, length: offset - wordStart)).lowercased()
        if GrammarVoice.abbreviations.contains(word) { return false }
        if word.count == 1, word != "i" { return false }
        return true
    }

    private static func softBreakEndsSentence(at newlineOffset: Int, limit: Int, in ns: NSString) -> Bool {
        var next = newlineOffset + 1
        while next < limit, ns.character(at: next) == 0x0020 || ns.character(at: next) == 0x0009 {
            next += 1
        }
        guard next < limit else { return true }
        let ch = ns.character(at: next)
        if ch == 0x002D || ch == 0x002A || ch == 0x002B || ch == 0x003E || ch == 0x0023 {
            return true
        }
        if let scalar = UnicodeScalar(ch), CharacterSet.uppercaseLetters.contains(scalar) {
            return true
        }
        return false
    }

    private static func trimmedEnd(upTo limit: Int, minOffset: Int, in ns: NSString) -> Int {
        var end = limit
        while end > minOffset, isWhitespace(ns.character(at: end - 1)) {
            end -= 1
        }
        return end
    }

    private static func openerStartsSentence(
        _ openerLocation: Int,
        pRange: NSRange,
        excluded: [NSRange],
        in ns: NSString
    ) -> Bool {
        var i = openerLocation
        while i > pRange.location {
            let prev = i - 1
            if excludedEnd(at: prev, in: excluded) != nil {
                i = prev
                continue
            }
            let c = ns.character(at: prev)
            if isWhitespace(c) || c == 0x0022 || c == 0x201C || c == 0x2018 || c == 0x0028 || c == 0x005B {
                i = prev
                continue
            }
            return c == 0x002E || c == 0x0021 || c == 0x003F
        }
        return true
    }
}

// MARK: - Stray characters after a stop

/// One or two characters from a key next to the stop typed after the end of a sentence
/// (`itself./`, `done.;`, `here..`): a suggestion to remove them, never a change on its own.
nonisolated struct StrayCharacterFinding: Equatable, Sendable {
    /// The stop and the stray characters after it.
    var range: NSRange
    var original: String
    /// The stop alone.
    var replacement: String

    func toUncertainMark(id: Int) -> PartnerUncertainMark {
        PartnerUncertainMark(
            id: id,
            edit: PartnerEdit(range: range, original: original, replacement: replacement,
                              rules: [.strayCharacters], spellingWords: [],
                              actionName: WritingPartnerDefaults.suggestionActionName,
                              confidence: 0.6, layer: .copyedit),
            candidates: [replacement],
            keepKey: "stray:" + original
        )
    }
}

extension UnmatchedMarks {
    /// Characters next to `.`, `?` and `!` on the keyboard that slip in after them.
    private static let strayKeys: Set<unichar> = [0x2F, 0x5C, 0x3B, 0x27, 0x5D, 0x5B, 0x3D] // / \ ; ' ] [ =

    /// Abbreviations a `;` can follow (`etc.;`).
    private static let abbreviationsBeforeSemicolon: Set<String> = [
        "etc", "eg", "ie", "vs", "al", "mr", "mrs", "ms", "dr", "st", "jr", "sr", "inc", "ltd", "co", "no",
    ]

    /// Stray characters after a stop at the end of a sentence in prose paragraphs: not in code, math,
    /// links, HTML, paths (`./build`, `C:\`), URLs, email addresses or Markdown syntax; not a
    /// closing quote or bracket the sentence opened, nor a backslash line break.
    static func strayCharacterFindings(
        in text: NSString,
        document: MarkdownDocument,
        flavor: MarkdownFlavor = .github,
        paragraphRanges: [NSRange]? = nil
    ) -> [StrayCharacterFinding] {
        guard flavor != .slack, text.length > 0 else { return [] }
        var entries: [ParagraphEntry] = []
        collectParagraphs(node: document.root, ancestorMarkers: [], into: &entries)
        var results: [StrayCharacterFinding] = []
        for entry in entries {
            if let paragraphRanges,
               !paragraphRanges.contains(where: { NSIntersectionRange($0, entry.node.range).length > 0 }) {
                continue
            }
            results.append(contentsOf: strayCharacters(in: entry, ns: text))
        }
        return results.sorted { $0.range.location < $1.range.location }
    }

    private static func strayCharacters(in entry: ParagraphEntry, ns: NSString) -> [StrayCharacterFinding] {
        let pRange = entry.node.range
        guard pRange.length > 1, NSMaxRange(pRange) <= ns.length else { return [] }
        let excluded = excludedRanges(for: entry, in: ns)
        let isExcluded = { (location: Int) in excluded.contains { NSLocationInRange(location, $0) } }
        let pEnd = NSMaxRange(pRange)
        var findings: [StrayCharacterFinding] = []
        var i = pRange.location + 1
        while i < pEnd - 1 {
            defer { i += 1 }
            let stop = ns.character(at: i)
            guard stop == 0x2E || stop == 0x3F || stop == 0x21, !isExcluded(i) else { continue }
            let before = ns.character(at: i - 1)
            guard isWordScalar(before) || before == 0x22 || before == 0x201D || before == 0x2019 || before == 0x29,
                  before != 0x2E else { continue }
            // An ellipsis is a choice, not a slip
            if stop == 0x2E, i + 2 < pEnd, ns.character(at: i + 1) == 0x2E, ns.character(at: i + 2) == 0x2E {
                i += 2
                continue
            }
            var j = i + 1
            if stop == 0x2E, ns.character(at: j) == 0x2E { j += 1 } // `here..`
            while j < pEnd, j - i <= 2, strayKeys.contains(ns.character(at: j)) { j += 1 }
            let strayCount = j - i - 1
            guard strayCount >= 1, strayCount <= 2,
                  j == pEnd || isWhitespace(ns.character(at: j)),
                  !(i + 1..<j).contains(where: isExcluded) else { continue }
            let stray = ns.substring(with: NSRange(location: i + 1, length: strayCount))
            // A backslash before a line break inside the paragraph is a Markdown hard break
            if stray.hasSuffix("\\"), j < pEnd, ns.character(at: j) == 0x0A { continue }

            let lineStart = lineStartOffset(before: i, minimum: pRange.location, in: ns)
            var tokenStart = i
            while tokenStart > lineStart, !isWhitespace(ns.character(at: tokenStart - 1)) { tokenStart -= 1 }
            let token = ns.substring(with: NSRange(location: tokenStart, length: i - tokenStart))
            // Paths, URLs, addresses and file names
            if token.contains("/") || token.contains("\\") || token.contains("@") || token.contains("://")
                || token.lowercased().hasPrefix("www.") || token.hasPrefix("~") { continue }
            let word = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"”’)("))
            if stray.contains(";"),
               word.contains(".") || abbreviationsBeforeSemicolon.contains(word.lowercased()) { continue }
            let lineBefore = ns.substring(with: NSRange(location: lineStart, length: i - lineStart))
            // Closing a quotation or bracket the line opened: `He said 'done.'`, `[See below.]`
            if stray.hasPrefix("'"), lineBefore.range(of: #"(^|[\s(\[])'"#, options: .regularExpression) != nil { continue }
            if stray.hasPrefix("]"), lineBefore.contains("[") { continue }

            let range = NSRange(location: i, length: j - i)
            findings.append(StrayCharacterFinding(range: range, original: ns.substring(with: range),
                                                  replacement: ns.substring(with: NSRange(location: i, length: 1))))
            i = j - 1
        }
        return findings
    }

    private static func lineStartOffset(before location: Int, minimum: Int, in ns: NSString) -> Int {
        var start = location
        while start > minimum, ns.character(at: start - 1) != 0x0A { start -= 1 }
        return start
    }
}

// MARK: - Choices for a clicked mark

/// What a click or tap on a mark (or an offered fix) shows beside the word: each candidate (the
/// one shown is what Tab accepts), keeping the text as written, and teaching the dictionary the
/// word. A click only places the caret and opens these; the text changes only when one is chosen,
/// or with Tab or ⌥⏎ (GOTCHAS #99).
nonisolated struct PartnerChoices: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// Use candidate `n` (an offered fix has only `use(0)`).
        case use(Int)
        /// Keep the text as written (a mark), or dismiss the offer.
        case keep
        /// Add the word to the person's dictionary, then keep it.
        case learnSpelling
    }

    struct Item: Equatable, Sendable {
        var title: String
        var action: Action
        /// The key that does the same from the text, shown beside the item: ⇥ for the candidate
        /// shown in place, ⎋ for keeping.
        var shortcut: String?
    }

    /// What the partner noticed, read first by VoiceOver.
    var label: String
    var items: [Item]
    /// The mark these settle; nil for an offered fix.
    var markID: Int?
    /// The raw range of the word they're about, which the callout points at.
    var range: NSRange

    static let acceptKey = "⇥"
    static let keepKey = "⎋"

    /// The choices for `mark`, with candidate `shown` the one Tab accepts.
    static func forMark(_ mark: PartnerUncertainMark, shown: Int = 0) -> PartnerChoices {
        var items = mark.candidates.enumerated().map { index, candidate in
            Item(title: "Use “\(candidate)”", action: .use(index), shortcut: index == shown ? acceptKey : nil)
        }
        items.append(Item(title: mark.markRange != nil ? "Keep as Written" : "Keep “\(mark.original)”",
                          action: .keep, shortcut: keepKey))
        if isLearnable(rules: mark.edit.rules, original: mark.original), mark.markRange == nil {
            items.append(Item(title: "Learn Spelling", action: .learnSpelling, shortcut: nil))
        }
        return PartnerChoices(label: mark.label, items: items, markID: mark.id, range: mark.range)
    }

    /// The choices for a fix offered as an underline: accept it, dismiss it, or learn the word.
    static func forOffer(_ edit: PartnerEdit, range: NSRange) -> PartnerChoices {
        var items: [Item] = []
        if edit.replacement != edit.original {
            items.append(Item(title: "Accept “\(edit.replacement)”", action: .use(0), shortcut: acceptKey))
        }
        items.append(Item(title: "Dismiss", action: .keep, shortcut: keepKey))
        if isLearnable(rules: edit.rules, original: edit.original) {
            items.append(Item(title: "Learn Spelling", action: .learnSpelling, shortcut: nil))
        }
        return PartnerChoices(label: "“\(edit.original)” could be “\(edit.replacement)”", items: items, markID: nil, range: range)
    }

    /// Learn Spelling is offered for a single misspelt word, as in the context menu.
    private static func isLearnable(rules: [PunctuationRule], original: String) -> Bool {
        rules.contains(.spelling) && !original.contains(" ") && !original.isEmpty
    }
}

// MARK: - Undo churn

/// Counts the partner's steps the person undoes (or redoes back and forth). One undo is a word put
/// back, not a sign the partner is in the way: only several in a short time are, and then the
/// reminder offers to pause it (#112).
nonisolated struct PartnerUndoChurn: Sendable {
    /// Undos (and redos) of the partner's steps within `window` that bring the reminder.
    var threshold: Int
    var window: TimeInterval
    private(set) var times: [Date] = []

    static let defaultThreshold = 3
    static let defaultWindow: TimeInterval = 120

    init(threshold: Int = defaultThreshold, window: TimeInterval = defaultWindow) {
        self.threshold = threshold
        self.window = window
    }

    /// Notes one undo or redo of a partner step at `now`; true once there have been `threshold`
    /// of them within `window`.
    mutating func note(at now: Date = Date()) -> Bool {
        times.removeAll { now.timeIntervalSince($0) > window }
        times.append(now)
        return times.count >= max(1, threshold)
    }

    mutating func reset() { times = [] }
}

// MARK: - Callout placement

/// Where the partner's notes go: next to what they're about, inside the visible text, and never over
/// the line the caret is on, so the person can keep typing and see what they type (y grows down).
nonisolated enum PartnerCallout {
    enum Edge: Equatable, Sendable { case above, below, trailing }

    /// The frame for a note of `size` about `anchor`, trying `order` in turn: the first that fits in
    /// `visible` and stays clear of `avoiding` (the caret's line, widened to the visible width).
    /// With none clear, the first edge that fits, else the one that spills out of `visible` least.
    static func place(size: CGSize, anchor: CGRect, avoiding: CGRect?, visible: CGRect,
                      order: [Edge] = [.below, .above, .trailing], gap: CGFloat = 8,
                      margin: CGFloat = 8) -> (frame: CGRect, edge: Edge) {
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - size.width - margin)
        let x = min(max(anchor.minX, minX), maxX)
        let blocked = avoiding.map { CGRect(x: visible.minX, y: $0.minY, width: visible.width, height: $0.height) }
        func frame(_ edge: Edge) -> CGRect {
            switch edge {
            case .below: return CGRect(x: x, y: anchor.maxY + gap, width: size.width, height: size.height)
            case .above: return CGRect(x: x, y: anchor.minY - gap - size.height, width: size.width, height: size.height)
            case .trailing:
                return CGRect(x: anchor.maxX + gap, y: anchor.midY - size.height / 2, width: size.width, height: size.height)
            }
        }
        func fits(_ rect: CGRect) -> Bool {
            rect.minY >= visible.minY + margin - 0.5 && rect.maxY <= visible.maxY - margin + 0.5
                && rect.minX >= visible.minX + margin - 0.5 && rect.maxX <= visible.maxX - margin + 0.5
        }
        let edges = order.isEmpty ? [Edge.below] : order
        func isClear(_ edge: Edge) -> Bool {
            guard let blocked else { return true }
            return !frame(edge).intersects(blocked)
        }
        if let clear = edges.first(where: { fits(frame($0)) && isClear($0) }) {
            return (frame(clear), clear)
        }
        if let fitting = edges.first(where: { fits(frame($0)) }) { return (frame(fitting), fitting) }
        // Nothing fits (a keyboard covers most of the text): the edge that spills out least
        func overflow(_ rect: CGRect) -> CGFloat {
            max(0, visible.minY + margin - rect.minY) + max(0, rect.maxY - (visible.maxY - margin))
        }
        let least = edges.min { overflow(frame($0)) < overflow(frame($1)) } ?? edges[0]
        return (frame(least), least)
    }
}
