//
//  FormattingVoice.swift
//  Swash
//
//  The writing partner's Formatting voice (#113): tidies Markdown that is safe to fix the way a full
//  stop is, without changing what the document says. It runs on this device, only on blocks the
//  person has finished with (never the block the caret is in), and never inside code, math, HTML or
//  front matter. Each fix is its own undo step and learns from ⌘Z, like the Punctuate voice's.
//
//  Structural changes that alter how a document reads (turning lines into a list, reordering) are
//  not made here: they stay suggestions (#101). The one exception is Copyedit's auto-formatting
//  (#229): a short title line on its own, followed by the text it introduces, becomes a heading.
//

import Foundation
import PixerateMarkdown

nonisolated enum FormattingVoice {
    /// The Formatting voice's rules, in the order Settings › Writing lists them.
    static let rules: [PunctuationRule] = [
        .formatLists, .formatHeadings, .formatSpacing, .formatSpans,
        .formatEmphasis, .formatTasks, .formatTables, .formatLinks, .formatTitleLines,
    ]

    /// Rules whose fixes are meant to change what a document renders (a `#Heading` that wasn't a
    /// heading, a `[]` that wasn't a task, two lists that differ only by bullet). Every other fix
    /// must leave the rendered document exactly as it was, and is dropped if it wouldn't.
    private static func mayChangeRendering(_ edit: PunctuationEdit, in ns: NSString) -> Bool {
        if edit.rules.contains(where: {
            $0 == .formatHeadings || $0 == .formatTasks || $0 == .formatLists || $0 == .formatSpans
                || $0 == .formatLinks || $0 == .formatTitleLines
        }) {
            return true
        }
        if edit.rules.contains(.formatSpacing) {
            let original = ns.substring(with: edit.range)
            if original.contains(where: { ",.;:?!".contains($0) }) || edit.replacement.contains(where: { ",.;:?!".contains($0) }) {
                return true
            }
        }
        return false
    }

    /// The fixes for the top-level blocks that `region` touches (the whole document when it's nil),
    /// leaving alone the block the caret is in and the gaps next to it. Edits are in raw-Markdown
    /// UTF-16 offsets of `text`, don't overlap, and are sorted left to right.
    static func edits(
        text: String,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        regions: [NSRange]? = nil,
        caret: Int? = nil,
        isActive: (PunctuationRule) -> Bool = { _ in true },
        verify: Bool = true
    ) -> [PunctuationEdit] {
        guard flavor != .slack, !text.contains("\r") else { return [] }
        let ns = text as NSString
        let blocks = document.root.children
        guard !blocks.isEmpty else { return [] }

        let caretBlock = caret.flatMap { caretBlockIndex(blocks, caret: $0, ns: ns) }
        let touched: (Int) -> Bool = { index in
            guard let regions else { return true }
            let lines = lineSpan(of: blocks[index].range, in: ns)
            // A region that ends where a block starts (or starts where it ends) still touches it
            return regions.contains { $0.location <= NSMaxRange(lines) && NSMaxRange($0) >= lines.location }
        }

        var found: [PunctuationEdit] = []
        let emphasisMarker = documentEmphasisMarker(document.root, ns: ns)
        let isFrench = isActive(.formatSpacing) && PunctuationSpacing.isFrench(in: text)

        for (index, block) in blocks.enumerated() where index != caretBlock && touched(index) {
            if case .frontMatter = block.kind { continue }
            if case .htmlBlock = block.kind { continue }
            if isActive(.formatHeadings) { found += headingEdits(block, ns: ns) }
            if isActive(.formatLists) { found += listEdits(block, ns: ns, siblings: blocks, index: index, caretBlock: caretBlock, caret: caret) }
            if isActive(.formatTasks) { found += taskEdits(block, ns: ns, siblings: blocks, index: index, caret: caret) }
            if isActive(.formatSpacing) { found += spacingEdits(block, ns: ns, isFrench: isFrench) }
            if isActive(.formatSpans) { found += spanEdits(block, ns: ns) }
            if isActive(.formatEmphasis), let emphasisMarker { found += emphasisEdits(block, ns: ns, marker: emphasisMarker) }
            if isActive(.formatTables) { found += tableEdits(block, ns: ns) }
            if isActive(.formatLinks) { found += linkEdits(block, ns: ns, flavor: flavor) }
            if isActive(.formatTitleLines), let edit = titleLineEdit(blocks, index: index, caretBlock: caretBlock, ns: ns) { found.append(edit) }
        }
        if isActive(.formatLists) {
            for index in 0..<(blocks.count - 1) {
                guard index != caretBlock, index + 1 != caretBlock, touched(index) || touched(index + 1) else { continue }
                found += crossBlockListEdits(between: blocks[index], and: blocks[index + 1], ns: ns, caret: caret)
            }
        }
        if isActive(.formatSpacing) {
            for index in 0..<(blocks.count - 1) {
                guard index != caretBlock, index + 1 != caretBlock, touched(index) || touched(index + 1) else { continue }
                if let edit = gapEdit(between: blocks[index], and: blocks[index + 1], ns: ns, caret: caret) { found.append(edit) }
            }
        }

        // One fix per place: the first that reaches it wins, and the rest wait for the next pass
        var chosen: [PunctuationEdit] = []
        for edit in found.sorted(by: { $0.range.location < $1.range.location }) where edit.replacement != ns.substring(with: edit.range) {
            if let last = chosen.last, edit.range.location < NSMaxRange(last.range) || (edit.range.location == NSMaxRange(last.range) && edit.range.length == 0 && last.range.length == 0) {
                continue
            }
            chosen.append(edit)
        }
        return verify ? verified(chosen, text: text, flavor: flavor) : chosen
    }

    /// The top-level block the caret is in, which includes the line just after it: one Enter hasn't
    /// left it yet (the next line may continue the list or paragraph). A blank line in between has.
    private static func caretBlockIndex(_ blocks: [MarkdownNode], caret: Int, ns: NSString) -> Int? {
        let caretLine = lineSpan(of: NSRange(location: min(caret, ns.length), length: 0), in: ns)
        return blocks.lastIndex { block in
            let lines = lineSpan(of: block.range, in: ns)
            return caretLine.location >= lines.location && caretLine.location <= NSMaxRange(lines) + 1
        }
    }

    /// The text the caret's block spans (with the line after it), which a tidy waits to leave alone.
    static func caretSpan(text: String, document: MarkdownDocument, caret: Int) -> NSRange? {
        let ns = text as NSString
        let blocks = document.root.children
        guard let index = caretBlockIndex(blocks, caret: caret, ns: ns) else { return nil }
        let lines = lineSpan(of: blocks[index].range, in: ns)
        let end = min(ns.length, max(NSMaxRange(lines) + 1, NSMaxRange(lineSpan(of: NSRange(location: min(caret, ns.length), length: 0), in: ns))))
        return NSRange(location: lines.location, length: end - lines.location)
    }

    // MARK: - Checking a tidy leaves the rendering alone

    /// Drops any fix (other than those meant to change it) after which the document would render
    /// differently. Tidying must never change what the Markdown means.
    private static func verified(_ edits: [PunctuationEdit], text: String, flavor: MarkdownFlavor) -> [PunctuationEdit] {
        guard !edits.isEmpty else { return [] }
        let ns = text as NSString
        let before = render(text, flavor: flavor)
        let preserving = edits.filter { !mayChangeRendering($0, in: ns) }
        // Usually every fix keeps the rendering: check them together, then one by one only if not
        if preserving.isEmpty || render(apply(preserving, to: text), flavor: flavor) == before { return edits }
        return edits.filter { mayChangeRendering($0, in: ns) || render(apply([$0], to: text), flavor: flavor) == before }
    }

    static func render(_ text: String, flavor: MarkdownFlavor) -> String {
        let html = MarkdownHTMLRenderer.render(MarkdownDocument.parse(text, flavor: flavor))
        // Whitespace between words collapses in HTML, so runs of it don't change what's shown
        return html.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " ?\\n ?", with: "\n", options: .regularExpression)
    }

    /// `text` with `edits` applied (non-overlapping, any order).
    static func apply(_ edits: [PunctuationEdit], to text: String) -> String {
        var ns = text as NSString
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            ns = ns.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        }
        return ns as String
    }

    // MARK: - Lines

    /// The whole lines `range` covers, without the final newline.
    static func lineSpan(of range: NSRange, in ns: NSString) -> NSRange {
        var start = min(range.location, ns.length)
        while start > 0, ns.character(at: start - 1) != newline { start -= 1 }
        var end = max(start, min(NSMaxRange(range), ns.length))
        if end > start, ns.character(at: end - 1) == newline { end -= 1 }
        while end < ns.length, ns.character(at: end) != newline { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// Each line of `span` (without newlines).
    static func lines(in span: NSRange, of ns: NSString) -> [NSRange] {
        var result: [NSRange] = []
        var start = span.location
        var i = span.location
        while i < NSMaxRange(span) {
            if ns.character(at: i) == newline {
                result.append(NSRange(location: start, length: i - start))
                start = i + 1
            }
            i += 1
        }
        result.append(NSRange(location: start, length: NSMaxRange(span) - start))
        return result
    }

    private static let newline: unichar = 0x0A
    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09

    private static func isBlank(_ line: NSRange, in ns: NSString) -> Bool {
        (0..<line.length).allSatisfy { let c = ns.character(at: line.location + $0); return c == space || c == tab }
    }

    private static func isLetter(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.letters.contains(scalar)
    }

    private static func isWordCharacter(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// Every node under `node`, depth first.
    private static func descendants(of node: MarkdownNode) -> [MarkdownNode] {
        var out: [MarkdownNode] = []
        var stack = Array(node.children.reversed())
        while let next = stack.popLast() {
            out.append(next)
            stack.append(contentsOf: next.children.reversed())
        }
        return out
    }

    /// Paragraphs and headings in `block`, the only places prose fixes go.
    private static func proseBlocks(in block: MarkdownNode) -> [MarkdownNode] {
        ([block] + descendants(of: block)).filter {
            switch $0.kind {
            case .paragraph, .heading: return !$0.ancestors.contains { if case .table = $0.kind { return true }; return false }
            default: return false
            }
        }
    }

    // MARK: - Headings

    private static func headingEdits(_ block: MarkdownNode, ns: NSString) -> [PunctuationEdit] {
        let line = lineSpan(of: block.range, in: ns)
        let source = ns.substring(with: line)
        switch block.kind {
        case .heading(_, let setext) where !setext:
            // "#  Title ##" or "# Title." → "# Title"
            guard let match = source.range(of: "^( {0,3})(#{1,6})[ \\t]+(.*?)[ \\t]*$", options: .regularExpression) else { return [] }
            let parts = source[match]
            guard let hashes = parts.range(of: "#{1,6}", options: .regularExpression) else { return [] }
            let indent = String(parts[parts.startIndex..<hashes.lowerBound])
            var content = String(parts[hashes.upperBound...]).trimmingCharacters(in: .whitespaces)
            // Closing sequence: spaces then only #s
            if let closing = content.range(of: "(^|[ \\t]+)#+$", options: .regularExpression) {
                content.removeSubrange(closing)
            }
            if content.hasSuffix("."), !content.hasSuffix(".."), !endsWithAbbreviation(content) {
                content.removeLast()
            }
            guard !content.isEmpty else { return [] }
            let replacement = indent + String(parts[hashes]) + " " + content
            guard replacement != source else { return [] }
            return [PunctuationEdit(range: line, replacement: replacement, rules: [.formatHeadings])]
        case .paragraph:
            // "#Heading" on a line of its own was meant as a heading; "#tag" is left alone
            guard !source.contains("\n"),
                  let match = source.range(of: "^#{1,6}(?=[\\p{L}])", options: .regularExpression) else { return [] }
            let hashes = source[match]
            let rest = source[match.upperBound...]
            guard hashes.count > 1 || rest.first?.isUppercase == true, rest.contains(" ") || rest.count > 1,
                  !rest.contains("#") else { return [] }
            return [PunctuationEdit(range: NSRange(location: line.location + (String(hashes) as NSString).length, length: 0),
                                    replacement: " ", rules: [.formatHeadings])]
        default:
            return []
        }
    }

    /// Copyedit's auto-formatting (#229): a top-level paragraph that is one short line with no
    /// closing punctuation and no markup, set apart by blank lines, and followed by a longer
    /// paragraph or list that it introduces, becomes a heading. Its level follows the nearest
    /// heading before it (a sibling section, or `##` under a `#` title), else `#` at the top of the
    /// document and `##` below.
    /// Greetings and sign-offs ("Hi Sam", "Thanks") are left alone.
    private static func titleLineEdit(_ blocks: [MarkdownNode], index: Int, caretBlock: Int?, ns: NSString) -> PunctuationEdit? {
        let block = blocks[index]
        // The block the caret is in is still being written (`Title\n\n- ` and the caret): it isn't yet
        // the text the line introduces. Typed a keystroke at a time, the line is tidied before that
        // block exists; tidied later, once a fix has played word by word, it would be a heading.
        guard case .paragraph = block.kind, index + 1 < blocks.count, index + 1 != caretBlock,
              block.children.allSatisfy(isPlainText) else { return nil }
        let line = lineSpan(of: block.range, in: ns)
        let source = ns.substring(with: line)
        let title = source.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, !source.hasPrefix(" "), !title.contains("\n"), title.count <= 60,
              let first = title.first, first.isUppercase,
              let last = title.unicodeScalars.last,
              !CharacterSet(charactersIn: ".,:;!?…)]\"'”’-–—*_`").contains(last) else { return nil }
        let words = title.split(separator: " ")
        guard (1...8).contains(words.count), !title.contains(","),
              !title.contains(where: \.isNumber) || words.count > 1 else { return nil }
        let lower = words.first.map { $0.lowercased() } ?? ""
        let openers: Set<String> = ["hi", "hello", "hey", "dear", "thanks", "thank", "cheers", "best", "regards",
                                    "love", "sincerely", "yours", "kind", "warm", "ok", "okay", "yes", "no", "sure"]
        guard !openers.contains(lower), !PunctuateVoice.isGreetingOrSignOff(title) else { return nil }
        if index > 0, case .paragraph = blocks[index - 1].kind,
           PunctuateVoice.endsWithSentencePunctuation(ns.substring(with: blocks[index - 1].range)),
           PunctuateVoice.isShortSentenceCandidate(title) {
            return nil
        }

        // Blank lines on both sides: a line straight after a paragraph is part of it
        let next = blocks[index + 1]
        guard hasBlankLine(between: block, and: next, ns: ns),
              index == 0 || hasBlankLine(between: blocks[index - 1], and: block, ns: ns) else { return nil }
        // What follows is the text it introduces, longer than it
        switch next.kind {
        case .paragraph:
            let body = ns.substring(with: next.range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.count >= max(2 * title.count, 24) else { return nil }
        case .list:
            break
        default:
            return nil
        }

        let level: Int
        if let previous = blocks[..<index].last(where: { if case .heading = $0.kind { return true }; return false }),
           case .heading(let previousLevel, _) = previous.kind {
            // Under the document's title (`#`) a section is `##`; otherwise a sibling of the last one
            level = previousLevel == 1 ? 2 : previousLevel
        } else {
            level = index == 0 ? 1 : 2
        }
        return PunctuationEdit(range: NSRange(location: line.location, length: 0),
                               replacement: String(repeating: "#", count: level) + " ", rules: [.formatTitleLines])
    }

    /// Whether a blank line separates `a` and `b`.
    static func hasBlankLine(between a: MarkdownNode, and b: MarkdownNode, ns: NSString) -> Bool {
        let start = NSMaxRange(lineSpan(of: a.range, in: ns))
        let end = lineSpan(of: b.range, in: ns).location
        guard end > start else { return false }
        return ns.substring(with: NSRange(location: start, length: end - start)).filter { $0 == "\n" }.count >= 2
    }

    private static func endsWithAbbreviation(_ text: String) -> Bool {
        let word = text.split(separator: " ").last.map { String($0).lowercased() } ?? ""
        return ["etc.", "e.g.", "i.e.", "inc.", "ltd.", "co.", "vs.", "st.", "dr.", "mr.", "mrs.", "ms.", "jr.", "sr."].contains(word)
            || word.range(of: "^([a-z]\\.)+$", options: .regularExpression) != nil
    }

    // MARK: - Lists

    private struct ItemMarker {
        var item: MarkdownNode
        var line: NSRange
        var indent: Int
        /// The bullet or number with its delimiter.
        var marker: NSRange
    }

    private static func itemMarkers(_ list: MarkdownNode, ns: NSString) -> [ItemMarker] {
        list.children.compactMap { item in
            let line = lineSpan(of: NSRange(location: item.range.location, length: 0), in: ns)
            var i = line.location
            while i < NSMaxRange(line), ns.character(at: i) == space { i += 1 }
            let indentStart = i
            var j = i
            while j < NSMaxRange(line) {
                let c = ns.character(at: j)
                if c >= 0x30 && c <= 0x39 { j += 1; continue }
                if c == 0x2D || c == 0x2A || c == 0x2B { j += 1; break }
                if (c == 0x2E || c == 0x29) && j > i { j += 1; break }
                return nil
            }
            guard j > i, j <= NSMaxRange(line) else { return nil }
            return ItemMarker(item: item, line: line, indent: indentStart - line.location, marker: NSRange(location: i, length: j - i))
        }
    }

    /// One line per item, with nothing nested under it.
    private static func isSingleLine(_ item: MarkdownNode, ns: NSString) -> Bool {
        let span = lineSpan(of: item.range, in: ns)
        return !ns.substring(with: span).contains("\n")
    }

    private static func listEdits(_ block: MarkdownNode, ns: NSString, siblings: [MarkdownNode], index: Int, caretBlock: Int?, caret: Int?) -> [PunctuationEdit] {
        var edits: [PunctuationEdit] = []
        let lists = ([block] + descendants(of: block)).filter { if case .list = $0.kind { return true }; return false }
        for list in lists {
            guard case .list(let ordered, let start, let delimiter, _, _) = list.kind else { continue }
            let markers = itemMarkers(list, ns: ns)
            guard markers.count == list.children.count, !markers.isEmpty else { continue }

            // Remove empty stub list items ("- ", "2. "), keeping a trailing empty item while it
            // immediately precedes the caret's block or a paragraph that crossBlockListEdits will join.
            let protectTrailingStub: Bool = {
                guard list === block, index + 1 < siblings.count,
                      !hasBlankLine(between: block, and: siblings[index + 1], ns: ns) else { return false }
                return index + 1 == caretBlock || isDanglingJoinTarget(siblings[index + 1], after: block, ns: ns)
            }()
            var liveMarkers: [ItemMarker] = []
            var stubIndices: [Int] = []
            for (markerIndex, marker) in markers.enumerated() {
                let isLastMarker = markerIndex == markers.count - 1
                if isEmptyStub(marker.item), !(protectTrailingStub && isLastMarker) {
                    stubIndices.append(markerIndex)
                } else {
                    liveMarkers.append(marker)
                }
            }

            if liveMarkers.isEmpty {
                // Every item in this top-level list is an empty stub left behind after exiting a list
                if list === block {
                    let listSpan = lineSpan(of: list.range, in: ns)
                    if let caret, caret >= listSpan.location, caret <= NSMaxRange(listSpan) { continue }
                    if index > 0 {
                        let prevEnd = NSMaxRange(lineSpan(of: siblings[index - 1].range, in: ns))
                        edits.append(PunctuationEdit(range: NSRange(location: prevEnd, length: NSMaxRange(listSpan) - prevEnd),
                                                     replacement: "", rules: [.formatLists]))
                    } else {
                        var end = NSMaxRange(listSpan)
                        let limit = siblings.count > 1 ? lineSpan(of: siblings[1].range, in: ns).location : ns.length
                        while end < limit, ns.character(at: end) == newline { end += 1 }
                        edits.append(PunctuationEdit(range: NSRange(location: 0, length: end),
                                                     replacement: "", rules: [.formatLists]))
                    }
                }
                continue
            }

            if !stubIndices.isEmpty {
                var runStart = stubIndices[0]
                var runEnd = stubIndices[0]
                let emitStubRun: (Int, Int) -> Void = { startIdx, endIdx in
                    if endIdx + 1 < markers.count {
                        let startLoc = markers[startIdx].line.location
                        let endLoc = markers[endIdx + 1].line.location
                        edits.append(PunctuationEdit(range: NSRange(location: startLoc, length: endLoc - startLoc),
                                                     replacement: "", rules: [.formatLists]))
                    } else if startIdx > 0 {
                        let prevEnd = NSMaxRange(lineSpan(of: markers[startIdx - 1].item.range, in: ns))
                        let stubEnd = NSMaxRange(markers[endIdx].line)
                        edits.append(PunctuationEdit(range: NSRange(location: prevEnd, length: stubEnd - prevEnd),
                                                     replacement: "", rules: [.formatLists]))
                    }
                }
                for idx in stubIndices.dropFirst() {
                    if idx == runEnd + 1 {
                        runEnd = idx
                    } else {
                        emitStubRun(runStart, runEnd)
                        runStart = idx
                        runEnd = idx
                    }
                }
                emitStubRun(runStart, runEnd)
            }

            guard let first = liveMarkers.first else { continue }

            // Consistent indentation: an item a space or two out of line with the first, on a line of its own
            for marker in liveMarkers.dropFirst() where marker.indent != first.indent && marker.indent <= 3 && first.indent <= 3
                && isSingleLine(marker.item, ns: ns) {
                edits.append(PunctuationEdit(range: NSRange(location: marker.line.location, length: marker.indent),
                                             replacement: String(repeating: " ", count: first.indent), rules: [.formatLists]))
            }

            // Extra or stray blank lines inside the list
            var gaps: [(range: NSRange, blankLines: Int)] = []
            if liveMarkers.count >= 2 {
                for k in 0..<(liveMarkers.count - 1) {
                    let gapStart = NSMaxRange(lineSpan(of: liveMarkers[k].item.range, in: ns))
                    let gapEnd = liveMarkers[k + 1].line.location
                    guard gapEnd >= gapStart else { continue }
                    let gap = NSRange(location: gapStart, length: gapEnd - gapStart)
                    let gapText = ns.substring(with: gap)
                    let blankLines = gapText.allSatisfy({ $0 == "\n" || $0 == " " || $0 == "\t" })
                        ? gapText.filter({ $0 == "\n" }).count - 1
                        : -1
                    gaps.append((gap, blankLines))
                }
            }

            let numbers = ordered
                ? liveMarkers.map { Int(ns.substring(with: NSRange(location: $0.marker.location, length: $0.marker.length - 1))) ?? -1 }
                : []
            let allSingleLine = liveMarkers.allSatisfy { isSingleLine($0.item, ns: ns) }
            let isDoubleEnterOrderedRestart = ordered && allSingleLine && liveMarkers.count == 2
                && numbers == [1, 1] && gaps.first?.blankLines ?? 0 >= 1
            let hasStrayBlankInTightList = allSingleLine && liveMarkers.count >= 3
                && gaps.contains(where: { $0.blankLines == 0 })
                && gaps.contains(where: { $0.blankLines >= 1 })
            let shouldTighten = isDoubleEnterOrderedRestart || hasStrayBlankInTightList

            for (gap, blankLines) in gaps where blankLines >= 1 {
                if let caret, caret >= gap.location, caret <= NSMaxRange(gap) { continue }
                if shouldTighten {
                    edits.append(PunctuationEdit(range: gap, replacement: "\n", rules: [.formatLists]))
                } else if blankLines >= 2 {
                    edits.append(PunctuationEdit(range: gap, replacement: "\n\n", rules: [.formatLists]))
                }
            }

            // If this top-level ordered list immediately follows another ordered list with a different
            // delimiter ("1. First\n2) Second"), crossBlockListEdits rewrites its markers in full.
            let hasAdjacentOrderedDelimiterMismatch: Bool = {
                guard ordered, list === block, index > 0,
                      !hasBlankLine(between: siblings[index - 1], and: block, ns: ns),
                      case .list(true, _, let prevDelim, _, true) = siblings[index - 1].kind else { return false }
                return prevDelim != delimiter
            }()

            if ordered, !hasAdjacentOrderedDelimiterMismatch {
                // Renumber after an insert or a delete; "1. 1. 1." is deliberate and stays
                let effectiveStart = isDoubleEnterOrderedRestart ? 1 : start
                let allSame = Set(numbers).count == 1 && !isDoubleEnterOrderedRestart
                let sequential = numbers.enumerated().allSatisfy { $0.element == effectiveStart + $0.offset }
                if !allSame, !sequential {
                    for (offset, marker) in liveMarkers.enumerated() {
                        let wanted = effectiveStart + offset
                        guard numbers[offset] != wanted else { continue }
                        let digits = String(wanted)
                        let old = marker.marker.length - 1
                        if digits.count != old, !isSingleLine(marker.item, ns: ns) { continue }
                        edits.append(PunctuationEdit(range: NSRange(location: marker.marker.location, length: old),
                                                     replacement: digits, rules: [.formatLists]))
                    }
                }
            }
        }

        edits += brokenListMarkerEdits(in: block, ns: ns, siblings: siblings, index: index)
        return edits
    }

    private static func isEmptyStub(_ item: MarkdownNode) -> Bool {
        if case .listItem(task: nil) = item.kind {
            return item.children.isEmpty
        }
        return false
    }

    private static func isDanglingJoinTarget(_ b: MarkdownNode, after a: MarkdownNode, ns: NSString) -> Bool {
        guard case .paragraph = b.kind else { return false }
        let aEnd = NSMaxRange(lineSpan(of: a.range, in: ns))
        let bStart = lineSpan(of: NSRange(location: b.range.location, length: 0), in: ns).location
        guard bStart == aEnd + 1, bStart == b.range.location else { return false }
        let firstLine = lineSpan(of: NSRange(location: b.range.location, length: 0), in: ns)
        return !isBrokenListOrTaskLine(firstLine, in: ns, under: b)
    }

    private static func crossBlockListEdits(between a: MarkdownNode, and b: MarkdownNode, ns: NSString, caret: Int?) -> [PunctuationEdit] {
        let aEnd = NSMaxRange(lineSpan(of: a.range, in: ns))
        let bStart = lineSpan(of: NSRange(location: b.range.location, length: 0), in: ns).location
        guard aEnd < bStart else { return [] }
        if let caret, caret >= aEnd, caret <= bStart { return [] }
        guard bStart == aEnd + 1 else { return [] }

        // Dangling empty marker followed immediately by an unindented paragraph ("1.\nFirst item")
        if case .list = a.kind, case .paragraph = b.kind, bStart == b.range.location {
            let markers = itemMarkers(a, ns: ns)
            if let lastMarker = markers.last, lastMarker.item === a.lastChild,
               isEmptyStub(lastMarker.item), isDanglingJoinTarget(b, after: a, ns: ns) {
                let markerEnd = NSMaxRange(lastMarker.marker)
                if b.range.location > markerEnd {
                    return [PunctuationEdit(range: NSRange(location: markerEnd, length: b.range.location - markerEnd),
                                            replacement: " ", rules: [.formatLists])]
                }
            }
        }

        // A bullet list right after one with another bullet, with no blank line between, is
        // the same list to the person: give it the first list's bullet
        if case .list(false, _, _, let previousBullet, true) = a.kind,
           case .list(false, _, _, let bullet, true) = b.kind,
           previousBullet != bullet {
            let prevLive = itemMarkers(a, ns: ns).filter { !isEmptyStub($0.item) }
            guard !prevLive.isEmpty else { return [] }
            return itemMarkers(b, ns: ns).filter { !isEmptyStub($0.item) }.map { marker in
                PunctuationEdit(range: marker.marker, replacement: String(previousBullet), rules: [.formatLists])
            }
        }

        // Adjacent ordered lists with mismatched delimiters ("1. First\n2) Second")
        if case .list(true, let prevStart, let prevDelim, _, true) = a.kind,
           case .list(true, _, let nextDelim, _, true) = b.kind,
           prevDelim != nextDelim {
            let prevLiveCount = itemMarkers(a, ns: ns).filter { !isEmptyStub($0.item) }.count
            guard prevLiveCount > 0 else { return [] }
            let nextMarkers = itemMarkers(b, ns: ns).filter { !isEmptyStub($0.item) }
            return nextMarkers.enumerated().map { offset, marker in
                PunctuationEdit(range: marker.marker, replacement: "\(prevStart + prevLiveCount + offset)\(prevDelim)",
                                rules: [.formatLists])
            }
        }

        return []
    }

    private static let missingOrderedSpacePattern = try! NSRegularExpression(
        pattern: "^( {0,3})(\\d{1,3})([.)])(?=\\p{L}|\\[[ xX]?\\]|[`*_~]\\p{L})")
    private static let missingBulletSpacePattern = try! NSRegularExpression(
        pattern: "^( {0,3})([-*+])(?=\\p{L})")
    private static let unicodeBulletPattern = try! NSRegularExpression(
        pattern: "^( {0,3})([•◦▪‣])[ \\t]*(?=\\S)")
    private static let orderedNonInterruptPattern = try! NSRegularExpression(
        pattern: "^( {0,3})(\\d{1,2})([.)])[ \\t]+(?=\\S)")
    private static let unspacedBulletTaskPattern = try! NSRegularExpression(
        pattern: "^( {0,3})([-*+])\\[([ xX]?)\\][ \\t]*(?=[\\p{L}\\p{N}`*_~\"'])")
    private static let bareTaskPattern = try! NSRegularExpression(
        pattern: "^( {0,3})\\[([ xX]?)\\][ \\t]+(?=[\\p{L}\\p{N}`*_~\"'])")

    private static func isPlainTextStart(_ location: Int, under prose: MarkdownNode) -> Bool {
        let hit = node(at: location, under: prose)
        guard isPlainText(hit) else { return false }
        return !hit.ancestors.contains { ancestor in
            switch ancestor.kind {
            case .emphasis, .strong, .strikethrough: return true
            default: return false
            }
        }
    }

    static func isBrokenListOrTaskLine(_ line: NSRange, in ns: NSString, under prose: MarkdownNode) -> Bool {
        let str = ns as String
        if let m = missingOrderedSpacePattern.firstMatch(in: str, range: line),
           isPlainTextStart(line.location + m.range(at: 1).length, under: prose) { return true }
        if let m = missingBulletSpacePattern.firstMatch(in: str, range: line),
           isPlainTextStart(line.location + m.range(at: 1).length, under: prose) {
            let marker = ns.substring(with: m.range(at: 2))
            if marker != "*" || !ns.substring(with: NSRange(location: NSMaxRange(m.range(at: 2)),
                                                            length: NSMaxRange(line) - NSMaxRange(m.range(at: 2)))).contains("*") {
                return true
            }
        }
        if let m = unicodeBulletPattern.firstMatch(in: str, range: line),
           isPlainTextStart(line.location + m.range(at: 1).length, under: prose) {
            let tail = ns.substring(with: NSRange(location: NSMaxRange(m.range), length: NSMaxRange(line) - NSMaxRange(m.range)))
            if tail.rangeOfCharacter(from: .alphanumerics) != nil { return true }
        }
        if let m = unspacedBulletTaskPattern.firstMatch(in: str, range: line),
           isPlainTextStart(line.location + m.range(at: 1).length, under: prose) { return true }
        if let m = bareTaskPattern.firstMatch(in: str, range: line),
           isPlainTextStart(line.location + m.range(at: 1).length, under: prose) { return true }
        return false
    }

    private static func ancestorItemLineStarts(for prose: MarkdownNode, in ns: NSString) -> Set<Int> {
        var starts = Set<Int>()
        for ancestor in prose.ancestors {
            if case .listItem = ancestor.kind {
                starts.insert(lineSpan(of: NSRange(location: ancestor.range.location, length: 0), in: ns).location)
            }
        }
        return starts
    }

    private static func adjacentListContext(for block: MarkdownNode, siblings: [MarkdownNode], index: Int, ns: NSString) -> MarkdownNode? {
        if index > 0, !hasBlankLine(between: siblings[index - 1], and: block, ns: ns), case .list = siblings[index - 1].kind {
            return siblings[index - 1]
        }
        if index + 1 < siblings.count, !hasBlankLine(between: block, and: siblings[index + 1], ns: ns), case .list = siblings[index + 1].kind {
            return siblings[index + 1]
        }
        return nil
    }

    private static func brokenListMarkerEdits(in block: MarkdownNode, ns: NSString, siblings: [MarkdownNode], index: Int) -> [PunctuationEdit] {
        var edits: [PunctuationEdit] = []
        let str = ns as String
        for prose in proseBlocks(in: block) {
            guard case .paragraph = prose.kind else { continue }
            let span = lineSpan(of: prose.range, in: ns)
            let proseLines = lines(in: span, of: ns)
            let itemStarts = ancestorItemLineStarts(for: prose, in: ns)
            let enclosingList = prose.ancestors.first(where: { if case .list = $0.kind { return true }; return false })
            let adjacentList = (prose === block) ? adjacentListContext(for: block, siblings: siblings, index: index, ns: ns) : nil
            let contextList = enclosingList ?? adjacentList

            var contextOrderedDelim: Character?
            var contextBulletChar: Character?
            if let contextList, case .list(let isOrd, _, let delim, let bullet, _) = contextList.kind {
                if isOrd { contextOrderedDelim = delim } else { contextBulletChar = bullet }
            }

            struct OrderedCandidate {
                var line: NSRange
                var digitsRange: NSRange
                var delimRange: NSRange
                var number: Int
                var delim: String
                var firstAfter: Character?
            }
            struct BulletCandidate {
                var markerRange: NSRange
            }
            struct UnicodeCandidate {
                var replaceRange: NSRange
            }

            var orderedCandidates: [OrderedCandidate] = []
            var bulletCandidates: [BulletCandidate] = []
            var unicodeCandidates: [UnicodeCandidate] = []

            for line in proseLines where !itemStarts.contains(line.location) {
                if let m = missingOrderedSpacePattern.firstMatch(in: str, range: line),
                   isPlainTextStart(line.location + m.range(at: 1).length, under: prose) {
                    let digitsRange = m.range(at: 2)
                    let delimRange = m.range(at: 3)
                    let number = Int(ns.substring(with: digitsRange)) ?? -1
                    let delim = ns.substring(with: delimRange)
                    let afterLoc = NSMaxRange(delimRange)
                    let firstAfter = afterLoc < NSMaxRange(line)
                        ? ns.substring(with: NSRange(location: afterLoc, length: 1)).first
                        : nil
                    orderedCandidates.append(OrderedCandidate(
                        line: line, digitsRange: digitsRange, delimRange: delimRange,
                        number: number, delim: delim, firstAfter: firstAfter
                    ))
                    continue
                }
                if let m = missingBulletSpacePattern.firstMatch(in: str, range: line),
                   isPlainTextStart(line.location + m.range(at: 1).length, under: prose) {
                    let markerRange = m.range(at: 2)
                    let marker = ns.substring(with: markerRange)
                    let tail = ns.substring(with: NSRange(location: NSMaxRange(markerRange),
                                                          length: NSMaxRange(line) - NSMaxRange(markerRange)))
                    if marker == "*" && tail.contains("*") { continue }
                    bulletCandidates.append(BulletCandidate(markerRange: markerRange))
                    continue
                }
                if let m = unicodeBulletPattern.firstMatch(in: str, range: line),
                   isPlainTextStart(line.location + m.range(at: 1).length, under: prose) {
                    let tail = ns.substring(with: NSRange(location: NSMaxRange(m.range), length: NSMaxRange(line) - NSMaxRange(m.range)))
                    if tail.rangeOfCharacter(from: .alphanumerics) != nil {
                        let startLoc = m.range(at: 2).location
                        unicodeCandidates.append(UnicodeCandidate(replaceRange: NSRange(location: startLoc, length: NSMaxRange(m.range) - startLoc)))
                    }
                }
            }

            var addedMissingSpaceEdit = false
            for candidate in orderedCandidates {
                let qualifies = candidate.number == 1
                    || candidate.firstAfter?.isUppercase == true
                    || candidate.firstAfter == "["
                    || orderedCandidates.count >= 2
                    || contextOrderedDelim != nil
                guard qualifies else { continue }
                addedMissingSpaceEdit = true
                if let enclosingList, case .list(true, _, let listDelim, _, _) = enclosingList.kind,
                   String(listDelim) != candidate.delim {
                    let fullMarker = NSUnionRange(candidate.digitsRange, candidate.delimRange)
                    edits.append(PunctuationEdit(range: fullMarker,
                                                 replacement: "\(ns.substring(with: candidate.digitsRange))\(listDelim) ",
                                                 rules: [.formatLists]))
                } else {
                    edits.append(PunctuationEdit(range: NSRange(location: NSMaxRange(candidate.delimRange), length: 0),
                                                 replacement: " ", rules: [.formatLists]))
                }
            }

            let bulletOrUnicodeCount = bulletCandidates.count + unicodeCandidates.count
            if bulletOrUnicodeCount >= 2 || contextBulletChar != nil {
                for candidate in bulletCandidates {
                    if let targetBullet = contextBulletChar {
                        edits.append(PunctuationEdit(range: candidate.markerRange,
                                                     replacement: "\(targetBullet) ", rules: [.formatLists]))
                    } else {
                        edits.append(PunctuationEdit(range: NSRange(location: NSMaxRange(candidate.markerRange), length: 0),
                                                     replacement: " ", rules: [.formatLists]))
                    }
                    addedMissingSpaceEdit = true
                }
                let targetBullet = String(contextBulletChar ?? "-")
                for candidate in unicodeCandidates {
                    edits.append(PunctuationEdit(range: candidate.replaceRange,
                                                 replacement: "\(targetBullet) ", rules: [.formatLists]))
                    addedMissingSpaceEdit = true
                }
            }

            // Ordered marker > 1 immediately after a paragraph line ("Intro:\n2. Second")
            if prose === block, proseLines.count >= 2, !addedMissingSpaceEdit {
                for k in 1..<proseLines.count {
                    let line = proseLines[k]
                    guard !itemStarts.contains(line.location),
                          let m = orderedNonInterruptPattern.firstMatch(in: str, range: line),
                          isPlainTextStart(line.location + m.range(at: 1).length, under: prose) else { continue }
                    let number = Int(ns.substring(with: m.range(at: 2))) ?? -1
                    guard number > 1 else { continue }
                    let delim = ns.substring(with: m.range(at: 3))
                    let prevTrimmed = ns.substring(with: proseLines[k - 1]).trimmingCharacters(in: .whitespaces)
                    let nextContinues = k + 1 < proseLines.count
                        && ns.substring(with: proseLines[k + 1]).range(of: "^ {0,3}\(number + 1)\\\(delim)[ \\t]+", options: .regularExpression) != nil
                    if prevTrimmed.hasSuffix(":") || nextContinues {
                        edits.append(PunctuationEdit(range: NSRange(location: line.location, length: 0),
                                                     replacement: "\n", rules: [.formatLists]))
                        break
                    }
                }
            }
        }
        return edits
    }

    // MARK: - Tasks

    private static func taskEdits(_ block: MarkdownNode, ns: NSString, siblings: [MarkdownNode], index: Int, caret: Int?) -> [PunctuationEdit] {
        var edits: [PunctuationEdit] = []
        let lists = ([block] + descendants(of: block)).filter { if case .list(false, _, _, _, _) = $0.kind { return true }; return false }
        for list in lists {
            guard case .list(_, _, _, let bullet, _) = list.kind else { continue }
            let markers = itemMarkers(list, ns: ns)
            guard markers.count == list.children.count else { continue }
            var allTasks = true
            for marker in markers {
                // "[]", "[ ]", "[x]" or "[X]" just after the bullet (with or without space after "]")
                let after = NSMaxRange(marker.marker)
                let rest = ns.substring(with: NSRange(location: after, length: NSMaxRange(marker.line) - after))
                guard let match = rest.range(of: "^ +\\[( *|x|X)\\](?= |$|\\p{L}|\\p{N}|[`*_~\"'])", options: .regularExpression) else {
                    allTasks = false
                    continue
                }
                let matchedStr = String(rest[match])
                let box = matchedStr.trimmingCharacters(in: .whitespaces)
                let wantedBox = box == "[X]" || box == "[x]" ? "[x]" : "[ ]"
                let boxStartOffset = (String(rest[rest.startIndex..<match.lowerBound]) as NSString).length
                    + (matchedStr as NSString).length - (box as NSString).length
                let boxRange = NSRange(location: after + boxStartOffset, length: (box as NSString).length)
                let afterMatchEnd = match.upperBound
                let hasSpaceAfter = afterMatchEnd < rest.endIndex && (rest[afterMatchEnd] == " " || rest[afterMatchEnd] == "\t")
                let atEndOfLine = afterMatchEnd == rest.endIndex

                // Dangling empty task marker before an unindented line ("- [ ]\nFirst item" or "- []\nFirst item")
                if atEndOfLine, marker.item.children.count == 1,
                   let child = marker.item.firstChild, case .paragraph = child.kind {
                    let lineEnd = NSMaxRange(marker.line)
                    var joined = false
                    if case .listItem(task: .some) = marker.item.kind, child.range.location == lineEnd + 1 {
                        if caret == nil || caret! < lineEnd || caret! > child.range.location {
                            edits.append(PunctuationEdit(range: NSRange(location: after, length: child.range.location - after),
                                                         replacement: " \(wantedBox) ", rules: [.formatTasks]))
                            joined = true
                        }
                    } else if case .listItem(task: nil) = marker.item.kind {
                        let pLines = lines(in: lineSpan(of: child.range, in: ns), of: ns)
                        if pLines.count >= 2, pLines[1].location == lineEnd + 1,
                           ns.character(at: pLines[1].location) != space,
                           !isBrokenListOrTaskLine(pLines[1], in: ns, under: child),
                           (caret == nil || caret! < lineEnd || caret! > pLines[1].location) {
                            edits.append(PunctuationEdit(range: NSRange(location: after, length: pLines[1].location - after),
                                                         replacement: " \(wantedBox) ", rules: [.formatTasks]))
                            joined = true
                        }
                    }
                    if joined { continue }
                }

                if !hasSpaceAfter && !atEndOfLine {
                    edits.append(PunctuationEdit(range: boxRange, replacement: wantedBox + " ", rules: [.formatTasks]))
                } else if box != wantedBox {
                    edits.append(PunctuationEdit(range: boxRange, replacement: wantedBox, rules: [.formatTasks]))
                }
            }
            // A task list takes "-" bullets, unless that would join it to a neighbouring list
            guard allTasks, bullet != "-" else { continue }
            let neighbours = [list.previousSibling, list.nextSibling].compactMap { $0 }
            if neighbours.contains(where: { if case .list(false, _, _, _, _) = $0.kind { return true }; return false }) { continue }
            for marker in markers {
                edits.append(PunctuationEdit(range: marker.marker, replacement: "-", rules: [.formatTasks]))
            }
        }

        // Unspaced bullet-task prefixes ("-[ ] milk", "-[] milk", "-[x]milk") and bare "[ ] milk" lines
        let str = ns as String
        for prose in proseBlocks(in: block) {
            guard case .paragraph = prose.kind else { continue }
            let span = lineSpan(of: prose.range, in: ns)
            let proseLines = lines(in: span, of: ns)
            let itemStarts = ancestorItemLineStarts(for: prose, in: ns)
            let enclosingTaskList: Bool = prose.ancestors.contains {
                if case .list(false, _, _, _, _) = $0.kind {
                    return $0.children.contains { if case .listItem(task: .some) = $0.kind { return true }; return false }
                }
                return false
            }
            let adjacentTaskList: Bool = {
                guard prose === block, let neighbour = adjacentListContext(for: block, siblings: siblings, index: index, ns: ns) else { return false }
                return neighbour.children.contains { if case .listItem(task: .some) = $0.kind { return true }; return false }
            }()

            var bareTaskMatches: [(replaceRange: NSRange, wantedBox: String)] = []
            for line in proseLines where !itemStarts.contains(line.location) {
                if let m = unspacedBulletTaskPattern.firstMatch(in: str, range: line),
                   isPlainTextStart(line.location + m.range(at: 1).length, under: prose) {
                    let state = ns.substring(with: m.range(at: 3))
                    let wantedBox = (state == "x" || state == "X") ? "[x]" : "[ ]"
                    let startLoc = m.range(at: 2).location
                    edits.append(PunctuationEdit(range: NSRange(location: startLoc, length: NSMaxRange(m.range) - startLoc),
                                                 replacement: "- \(wantedBox) ", rules: [.formatTasks]))
                    continue
                }
                if let m = bareTaskPattern.firstMatch(in: str, range: line),
                   isPlainTextStart(line.location + m.range(at: 1).length, under: prose) {
                    let state = ns.substring(with: m.range(at: 2))
                    let wantedBox = (state == "x" || state == "X") ? "[x]" : "[ ]"
                    let startLoc = m.range(at: 1).location + m.range(at: 1).length
                    bareTaskMatches.append((NSRange(location: startLoc, length: NSMaxRange(m.range) - startLoc), wantedBox))
                }
            }

            if bareTaskMatches.count >= 2 || (!bareTaskMatches.isEmpty && (enclosingTaskList || adjacentTaskList)) {
                for match in bareTaskMatches {
                    edits.append(PunctuationEdit(range: match.replaceRange, replacement: "- \(match.wantedBox) ", rules: [.formatTasks]))
                }
            }
        }
        return edits
    }

    // MARK: - Spacing

    /// The gap between two top-level blocks: runs of blank lines become one, and headings, lists,
    /// quotes and code blocks get a blank line before and after.
    private static func gapEdit(between a: MarkdownNode, and b: MarkdownNode, ns: NSString, caret: Int?) -> PunctuationEdit? {
        let aEnd = NSMaxRange(lineSpan(of: a.range, in: ns))
        let bStart = lineSpan(of: NSRange(location: b.range.location, length: 0), in: ns).location
        guard aEnd < bStart, aEnd < ns.length else { return nil }
        let gap = NSRange(location: aEnd, length: bStart - aEnd)
        if let caret, caret >= gap.location, caret <= NSMaxRange(gap) { return nil }
        let gapText = ns.substring(with: gap)
        guard gapText.allSatisfy({ $0 == "\n" || $0 == " " || $0 == "\t" }) else { return nil }
        let blankLines = gapText.filter { $0 == "\n" }.count - 1
        let kinds = [a.kind, b.kind]
        if kinds.contains(where: { if case .frontMatter = $0 { return true }; if case .htmlBlock = $0 { return true }
            if case .linkReferenceDefinition = $0 { return true }; return false }) { return nil }
        let wantsBlank = kinds.contains { kind in
            switch kind {
            case .heading, .list, .blockQuote, .alert, .codeBlock, .table: return true
            default: return false
            }
        }
        // Two lists side by side are one list in waiting (see listEdits), not a gap to open
        if case .list = a.kind, case .list = b.kind, blankLines == 0 { return nil }
        // A dangling empty list marker followed by a paragraph ("1.\nFirst item") is joined by
        // crossBlockListEdits rather than widened into a loose break
        if blankLines == 0, case .list = a.kind, case .paragraph = b.kind,
           let last = a.lastChild, isEmptyStub(last) {
            return nil
        }
        if blankLines == 0, wantsBlank {
            return PunctuationEdit(range: gap, replacement: "\n\n", rules: [.formatSpacing])
        }
        if blankLines >= 1, gapText != "\n\n" {
            return PunctuationEdit(range: gap, replacement: "\n\n", rules: [.formatSpacing])
        }
        return nil
    }

    private static func spacingEdits(_ block: MarkdownNode, ns: NSString, isFrench: Bool) -> [PunctuationEdit] {
        var edits: [PunctuationEdit] = []
        for prose in proseBlocks(in: block) {
            let span = lineSpan(of: prose.range, in: ns)
            let proseLines = lines(in: span, of: ns)
            for (offset, line) in proseLines.enumerated() {
                // Trailing spaces, keeping a deliberate two-space line break inside a paragraph
                var end = NSMaxRange(line)
                while end > line.location, ns.character(at: end - 1) == space || ns.character(at: end - 1) == tab { end -= 1 }
                let trailing = NSMaxRange(line) - end
                let isLast = offset == proseLines.count - 1
                let inSpan = node(at: end, under: prose).ancestors.contains { ancestor in
                    switch ancestor.kind {
                    case .code, .math, .htmlInline: return true
                    default: return false
                    }
                } || { if case .code = node(at: end, under: prose).kind { return true }; return false }()
                if trailing > 0, end > line.location, isLast || trailing == 1, !inSpan {
                    edits.append(PunctuationEdit(range: NSRange(location: end, length: trailing), replacement: "", rules: [.formatSpacing]))
                }
            }
            // Punctuation spacing and doubled punctuation (#264), then runs of spaces between words
            for text in descendants(of: prose) where isPlainText(text) {
                edits += PunctuationSpacing.edits(in: text.range, ns: ns, isFrench: isFrench)
                var i = text.range.location
                let limit = min(NSMaxRange(text.range), ns.length)
                while i < limit {
                    guard ns.character(at: i) == space else { i += 1; continue }
                    var j = i
                    while j < limit, ns.character(at: j) == space { j += 1 }
                    if j - i >= 2, i > 0, j < ns.length,
                       ns.character(at: i - 1) != space, ns.character(at: i - 1) != newline, ns.character(at: i - 1) != tab,
                       ns.character(at: j) != newline, ns.character(at: j) != space {
                        edits.append(PunctuationEdit(range: NSRange(location: i, length: j - i), replacement: " ", rules: [.formatSpacing]))
                    }
                    i = j
                }
            }
        }
        return edits
    }

    private static func isPlainText(_ node: MarkdownNode) -> Bool {
        guard case .text = node.kind else { return false }
        return !node.ancestors.contains { ancestor in
            switch ancestor.kind {
            case .code, .codeBlock, .math, .htmlInline, .htmlBlock, .link, .image, .table, .tableCell, .frontMatter: return true
            default: return false
            }
        }
    }

    private static let strayMarkerPattern = try! NSRegularExpression(
        pattern: "(?<![\\\\*_~\\p{L}\\p{N}])(\\*\\*|__|~~)( *)([^\\s*_~](?:[^*_~\\n]*?[^\\s*_~])?)( *)\\1(?![*_~\\p{L}\\p{N}])")

    private static func strayMarkerSpaceEdits(line: NSRange, ns: NSString, prose: MarkdownNode) -> [PunctuationEdit] {
        var edits: [PunctuationEdit] = []
        for match in strayMarkerPattern.matches(in: ns as String, range: line) {
            let leading = match.range(at: 2)
            let trailing = match.range(at: 4)
            guard leading.length > 0 || trailing.length > 0 else { continue }
            let inner = ns.substring(with: match.range(at: 3))
            guard inner.rangeOfCharacter(from: .letters) != nil else { continue }
            // Only where the markers are plain text (they didn't parse as emphasis)
            let node = node(at: match.range.location, under: prose)
            guard case .text = node.kind, isPlainText(node) else { continue }
            let marker = ns.substring(with: match.range(at: 1))
            edits.append(PunctuationEdit(range: match.range, replacement: marker + inner + marker, rules: [.formatSpans]))
        }
        return edits
    }

    // MARK: - Span wrapping

    private static func spanEdits(_ block: MarkdownNode, ns: NSString) -> [PunctuationEdit] {
        var edits: [PunctuationEdit] = []
        for prose in proseBlocks(in: block) {
            for node in descendants(of: prose) {
                switch node.kind {
                case .code, .emphasis, .strong, .strikethrough: break
                default: continue
                }
                guard !node.ancestors.contains(where: { if case .link = $0.kind { return true }; if case .image = $0.kind { return true }; return false }),
                      NSMaxRange(node.range) <= ns.length, node.range.length >= 3 else { continue }
                let open = openingMarker(of: node, ns: ns)
                let close = closingMarker(of: node, ns: ns)
                guard open.length > 0, close.length > 0, NSMaxRange(open) <= close.location else { continue }
                let markerChar = ns.character(at: node.range.location)
                if markerChar == 0x5F { continue } // "_" emphasis can't be inside a word
                let inner = NSRange(location: NSMaxRange(open), length: close.location - NSMaxRange(open))
                guard inner.length > 0 else { continue }
                if let edit = wrapEdit(span: node.range, open: open, inner: inner, close: close, ns: ns,
                                       isCode: { if case .code = node.kind { return true }; return false }()) {
                    edits.append(edit)
                }
            }
            edits += htmlWrapEdits(prose, ns: ns)
            // Spaces just inside ** … **, __ … __ and ~~ … ~~ that kept them from being markers
            for line in lines(in: lineSpan(of: prose.range, in: ns), of: ns) {
                edits += strayMarkerSpaceEdits(line: line, ns: ns, prose: prose)
            }
        }
        return edits
    }

    private static func openingMarker(of node: MarkdownNode, ns: NSString) -> NSRange {
        let first = ns.character(at: node.range.location)
        var end = node.range.location
        while end < NSMaxRange(node.range), ns.character(at: end) == first { end += 1 }
        return NSRange(location: node.range.location, length: end - node.range.location)
    }

    private static func closingMarker(of node: MarkdownNode, ns: NSString) -> NSRange {
        let last = ns.character(at: NSMaxRange(node.range) - 1)
        var start = NSMaxRange(node.range)
        while start > node.range.location, ns.character(at: start - 1) == last { start -= 1 }
        return NSRange(location: start, length: NSMaxRange(node.range) - start)
    }

    /// A span that splits a word (`` `hell`o ``, `h**ello**`) widened to wrap the whole word, keeping
    /// deliberate suffixes outside (`` `int`s ``, `` `foo`'s ``, `` `foo`-bar ``).
    private static func wrapEdit(span: NSRange, open: NSRange, inner: NSRange, close: NSRange, ns: NSString, isCode: Bool) -> PunctuationEdit? {
        var after = NSMaxRange(span)
        while after < ns.length, isLetter(ns.character(at: after)) { after += 1 }
        var before = span.location
        while before > 0, isLetter(ns.character(at: before - 1)) { before -= 1 }
        let suffix = NSRange(location: NSMaxRange(span), length: after - NSMaxRange(span))
        let prefix = NSRange(location: before, length: span.location - before)
        let openText = ns.substring(with: open)
        let innerText = ns.substring(with: inner)
        let closeText = ns.substring(with: close)
        if suffix.length > 0, prefix.length == 0 {
            let tail = ns.substring(with: suffix)
            guard !["s", "es"].contains(tail), isLetter(ns.character(at: NSMaxRange(inner) - 1)) else { return nil }
            // Not "word"s' or similar: the word must end after the suffix
            if after < ns.length, ns.character(at: after) == 0x27 || ns.character(at: after) == 0x2019 || isWordCharacter(ns.character(at: after)) { return nil }
            if isCode, innerText.contains(" ") { return nil }
            return PunctuationEdit(range: NSUnionRange(span, suffix), replacement: openText + innerText + tail + closeText, rules: [.formatSpans])
        }
        if prefix.length > 0, suffix.length == 0 {
            let head = ns.substring(with: prefix)
            guard isLetter(ns.character(at: inner.location)) else { return nil }
            if before > 0, isWordCharacter(ns.character(at: before - 1)) || ns.character(at: before - 1) == 0x27 { return nil }
            if NSMaxRange(span) < ns.length, isWordCharacter(ns.character(at: NSMaxRange(span))) { return nil }
            if isCode, innerText.contains(" ") { return nil }
            return PunctuationEdit(range: NSUnionRange(prefix, span), replacement: openText + head + innerText + closeText, rules: [.formatSpans])
        }
        return nil
    }

    private static let htmlSpanPattern = try! NSRegularExpression(
        pattern: "<(em|strong|b|i|u|s|del|ins|mark|code|kbd|sub|sup|small)>([^<>\\n]+)</\\1>", options: [.caseInsensitive])

    private static func htmlWrapEdits(_ prose: MarkdownNode, ns: NSString) -> [PunctuationEdit] {
        let span = lineSpan(of: prose.range, in: ns)
        var edits: [PunctuationEdit] = []
        for match in htmlSpanPattern.matches(in: ns as String, range: span) {
            // Both tags must be inline HTML in this paragraph, not text in code
            let openTag = descendants(of: prose).first { if case .htmlInline = $0.kind { return $0.range.location == match.range.location }; return false }
            guard openTag != nil else { continue }
            let tag = ns.substring(with: match.range(at: 1))
            let open = NSRange(location: match.range.location, length: (tag as NSString).length + 2)
            let close = NSRange(location: NSMaxRange(match.range) - (tag as NSString).length - 3, length: (tag as NSString).length + 3)
            if let edit = wrapEdit(span: match.range, open: open, inner: match.range(at: 2), close: close, ns: ns, isCode: tag.lowercased() == "code") {
                edits.append(edit)
            }
        }
        return edits
    }

    // MARK: - Emphasis

    /// The emphasis marker the document already uses most: `*` or `_`, or nil when it has none.
    static func documentEmphasisMarker(_ root: MarkdownNode, ns: NSString) -> unichar? {
        var stars = 0
        var underscores = 0
        for node in descendants(of: root) {
            guard case .emphasis = node.kind, node.range.location < ns.length else { continue }
            if node.ancestors.contains(where: { if case .codeBlock = $0.kind { return true }; return false }) { continue }
            let c = ns.character(at: node.range.location)
            if c == 0x2A { stars += 1 } else if c == 0x5F { underscores += 1 }
        }
        if stars == 0 && underscores == 0 { return nil }
        return underscores > stars ? 0x5F : 0x2A
    }

    private static func emphasisEdits(_ block: MarkdownNode, ns: NSString, marker: unichar) -> [PunctuationEdit] {
        var edits: [PunctuationEdit] = []
        let wanted = String(utf16CodeUnits: [marker], count: 1)
        for node in descendants(of: block) {
            guard case .emphasis = node.kind, node.range.length >= 3, NSMaxRange(node.range) <= ns.length else { continue }
            let first = ns.character(at: node.range.location)
            let last = ns.character(at: NSMaxRange(node.range) - 1)
            guard first == last, first != marker, first == 0x2A || first == 0x5F else { continue }
            // A single marker each side (not "***both***"), and no wanted marker inside to pair with
            guard ns.character(at: node.range.location + 1) != first, ns.character(at: NSMaxRange(node.range) - 2) != first else { continue }
            let inner = ns.substring(with: NSRange(location: node.range.location + 1, length: node.range.length - 2))
            guard !inner.contains(wanted) else { continue }
            // Nor one just outside, which would join it into a strong marker ("*_foo_*")
            if node.range.location > 0, ns.character(at: node.range.location - 1) == marker { continue }
            if NSMaxRange(node.range) < ns.length, ns.character(at: NSMaxRange(node.range)) == marker { continue }
            if marker == 0x5F {
                // "_" can't open or close inside a word
                if node.range.location > 0, isWordCharacter(ns.character(at: node.range.location - 1)) { continue }
                if NSMaxRange(node.range) < ns.length, isWordCharacter(ns.character(at: NSMaxRange(node.range))) { continue }
            }
            edits.append(PunctuationEdit(range: node.range, replacement: wanted + inner + wanted, rules: [.formatEmphasis]))
        }
        return edits
    }

    // MARK: - Tables

    private static func tableEdits(_ block: MarkdownNode, ns: NSString) -> [PunctuationEdit] {
        guard case .table(let alignments) = block.kind else { return [] }
        let span = lineSpan(of: block.range, in: ns)
        let rows = lines(in: span, of: ns).map { ns.substring(with: $0) }
        guard rows.count >= 2, rows.allSatisfy({ !$0.hasPrefix(" ") && !$0.hasPrefix("\t") }) else { return [] }
        let cells = rows.map(splitRow)
        let columns = alignments.count
        guard columns > 0, cells[1].count == columns, cells.allSatisfy({ $0.count <= columns }), cells[0].count == columns else { return [] }
        var widths = Array(repeating: 3, count: columns)
        for (index, row) in cells.enumerated() where index != 1 {
            for (column, cell) in row.enumerated() { widths[column] = max(widths[column], cell.count) }
        }
        func pad(_ cell: String, _ column: Int) -> String {
            let room = widths[column] - cell.count
            switch alignments[column] {
            case .right: return String(repeating: " ", count: room) + cell
            case .center: return String(repeating: " ", count: room / 2) + cell + String(repeating: " ", count: room - room / 2)
            default: return cell + String(repeating: " ", count: room)
            }
        }
        var out: [String] = []
        for (index, row) in cells.enumerated() {
            if index == 1 {
                let delimiters = (0..<columns).map { column -> String in
                    let width = widths[column]
                    switch alignments[column] {
                    case .left: return ":" + String(repeating: "-", count: width - 1)
                    case .right: return String(repeating: "-", count: width - 1) + ":"
                    case .center: return ":" + String(repeating: "-", count: width - 2) + ":"
                    case .defaultAlignment: return String(repeating: "-", count: width)
                    }
                }
                out.append("| " + delimiters.joined(separator: " | ") + " |")
            } else {
                let filled = row + Array(repeating: "", count: columns - row.count)
                out.append("| " + filled.enumerated().map { pad($0.element, $0.offset) }.joined(separator: " | ") + " |")
            }
        }
        let replacement = out.joined(separator: "\n")
        guard replacement != ns.substring(with: span) else { return [] }
        return [PunctuationEdit(range: span, replacement: replacement, rules: [.formatTables])]
    }

    /// A table row's cells, trimmed, split at pipes that aren't escaped.
    static func splitRow(_ row: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in row {
            if escaped { current.append(character); escaped = false; continue }
            if character == "\\" { current.append(character); escaped = true; continue }
            if character == "|" { cells.append(current); current = ""; continue }
            current.append(character)
        }
        cells.append(current)
        var trimmed = cells.map { $0.trimmingCharacters(in: .whitespaces) }
        if trimmed.first == "", row.trimmingCharacters(in: .whitespaces).hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.last == "", row.trimmingCharacters(in: .whitespaces).hasSuffix("|"), !row.trimmingCharacters(in: .whitespaces).hasSuffix("\\|") { trimmed.removeLast() }
        return trimmed
    }

    // MARK: - Links

    private static func linkEdits(_ block: MarkdownNode, ns: NSString, flavor: MarkdownFlavor) -> [PunctuationEdit] {
        var edits: [PunctuationEdit] = []
        for prose in proseBlocks(in: block) {
            guard case .paragraph = prose.kind else { continue }
            let span = lineSpan(of: prose.range, in: ns)
            let line = ns.substring(with: span)
            guard let match = line.range(of: "(?<=^|[ >*+-]|\\d[.)])\\s*https?://[^\\s<>]+$", options: .regularExpression) else { continue }
            let url = line[match].trimmingCharacters(in: .whitespaces)
            // The paragraph is the URL alone
            guard prose.range.location == span.location + (String(line[line.startIndex..<match.lowerBound]) as NSString).length
                    + (String(line[match]) as NSString).length - (url as NSString).length,
                  let last = url.unicodeScalars.last, !CharacterSet(charactersIn: ".,:;!?)'\"*_~").contains(last) else { continue }
            let location = NSMaxRange(span) - (url as NSString).length
            edits.append(PunctuationEdit(range: NSRange(location: location, length: (url as NSString).length),
                                         replacement: "<\(url)>", rules: [.formatLinks]))
        }
        return edits
    }

    /// The deepest node at `location` under `root`.
    static func node(at location: Int, under root: MarkdownNode) -> MarkdownNode {
        var node = root
        descend: while true {
            for child in node.children where NSLocationInRange(location, child.range) {
                node = child
                continue descend
            }
            return node
        }
    }

    // MARK: - Paste Continuation (SWA-84)

    /// Paste-aware formatting cleanup and continuation for text just pasted into `pastedRange`
    /// (raw-Markdown UTF-16 offsets of `text`). Runs immediately after paste so multi-line pastes,
    /// duplicate markers, Unicode bullets, quotes, and empty headings stay intact.
    static func pasteEdits(
        text: String,
        document: MarkdownDocument,
        flavor: MarkdownFlavor,
        pastedRange: NSRange,
        isActive: (PunctuationRule) -> Bool = { _ in true }
    ) -> [PunctuationEdit] {
        guard flavor != .slack, !text.contains("\r"),
              pastedRange.location >= 0, pastedRange.length > 0 else { return [] }
        let ns = text as NSString
        guard NSMaxRange(pastedRange) <= ns.length else { return [] }

        let prePasteText = ns.replacingCharacters(in: pastedRange, with: "")
        let preNS = prePasteText as NSString
        let preDoc = MarkdownDocument.parse(prePasteText, flavor: flavor)
        let preFormatting = MarkdownFormatting(text: prePasteText, document: preDoc)
        let caret = NSRange(location: pastedRange.location, length: 0)

        guard preFormatting.codeBlock(containing: caret) == nil,
              preFormatting.codeSpan(containing: caret) == nil,
              !preFormatting.isInTable(caret),
              !GrammarVoice.insideUnclosedSpan(before: pastedRange.location, ns: preNS),
              !isExcludedPasteLocation(pastedRange.location, in: preDoc, preNS: preNS) else {
            return []
        }

        let hostLineRange = lineSpan(of: caret, in: preNS)
        let hostLine = preNS.substring(with: hostLineRange)
        let hostPrefix = CompoundPastePrefix.parse(hostLine)
        let caretInLine = pastedRange.location - hostLineRange.location
        guard caretInLine >= hostPrefix.contentOffset else { return [] }

        let beforeContent = preNS.substring(with: NSRange(location: hostLineRange.location + hostPrefix.contentOffset,
                                                          length: caretInLine - hostPrefix.contentOffset))
        let suffixAfterPaste = preNS.substring(with: NSRange(location: pastedRange.location,
                                                             length: NSMaxRange(hostLineRange) - pastedRange.location))
        let pastedText = ns.substring(with: pastedRange)
        let replaceSpan = NSRange(location: hostLineRange.location, length: caretInLine + pastedRange.length)
        let hasNewlineAfterHostLine = NSMaxRange(hostLineRange) < preNS.length
            && preNS.character(at: NSMaxRange(hostLineRange)) == newline

        let rawLines = pastedText.components(separatedBy: "\n")
        let beforeEmpty = beforeContent.trimmingCharacters(in: .whitespaces).isEmpty
        let nonEmptyRawLines = rawLines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let skipSingleLineQuoteStrip = !beforeEmpty && nonEmptyRawLines.count <= 1
        let commonQuoteDepth = (hostPrefix.totalQuoteDepth > 0 && !skipSingleLineQuoteStrip)
            ? commonLeadingQuoteDepth(in: rawLines)
            : 0
        let stripDepth: Int
        switch hostPrefix.format {
        case .bulletList, .numberedList, .taskList:
            stripDepth = commonQuoteDepth
        case .quote:
            stripDepth = min(commonQuoteDepth, hostPrefix.totalQuoteDepth)
        case .heading:
            stripDepth = min(commonQuoteDepth, hostPrefix.outerQuoteDepth)
        case .paragraph:
            stripDepth = 0
        }
        let strippedRawLines = stripDepth > 0
            ? rawLines.map { stripQuoteMarkers($0, maxDepth: stripDepth) }
            : rawLines

        if let first = strippedRawLines.first {
            let trimmedFirst = first.trimmingCharacters(in: .whitespaces)
            if trimmedFirst.hasPrefix("```") || trimmedFirst.hasPrefix("~~~") || trimmedFirst.hasPrefix("|") {
                return []
            }
        }

        switch hostPrefix.format {
        case .bulletList, .numberedList, .taskList:
            return pasteListEdits(
                ns: ns,
                preNS: preNS,
                preDoc: preDoc,
                hostLineRange: hostLineRange,
                hostPrefix: hostPrefix,
                beforeContent: beforeContent,
                suffixAfterPaste: suffixAfterPaste,
                rawLines: strippedRawLines,
                strippedQuoteDepth: stripDepth,
                replaceSpan: replaceSpan,
                hasNewlineAfterHostLine: hasNewlineAfterHostLine,
                isActive: isActive
            )
        case .quote:
            guard isActive(.formatSpacing) else { return [] }
            return pasteQuoteEdits(
                ns: ns,
                hostPrefix: hostPrefix,
                beforeContent: beforeContent,
                suffixAfterPaste: suffixAfterPaste,
                rawLines: strippedRawLines,
                replaceSpan: replaceSpan,
                hasNewlineAfterHostLine: hasNewlineAfterHostLine
            )
        case .heading(let level):
            guard isActive(.formatHeadings) else { return [] }
            return pasteHeadingEdits(
                ns: ns,
                hostPrefix: hostPrefix,
                level: level,
                beforeContent: beforeContent,
                suffixAfterPaste: suffixAfterPaste,
                rawLines: strippedRawLines,
                replaceSpan: replaceSpan,
                hasNewlineAfterHostLine: hasNewlineAfterHostLine
            )
        case .paragraph:
            return []
        }
    }

    private enum PasteLineFormat: Equatable {
        case bulletList, numberedList, taskList, quote, heading(Int), paragraph
    }

    private enum PasteContainerLayer {
        case quote(raw: String)
        case list(indent: String, marker: String, format: PasteLineFormat)
    }

    private struct CompoundPastePrefix {
        var line0OuterPrefix: String
        var continuationOuterPrefix: String
        var blankOuterPrefix: String
        var outerQuoteDepth: Int
        var totalQuoteDepth: Int
        var innerIndent: String
        var innerMarker: String
        var format: PasteLineFormat
        var markerOffset: Int
        var contentOffset: Int

        private static let taskRegex = try! NSRegularExpression(
            pattern: "^([ \\t]*)([-*+][ \\t]+\\[[ xX]\\][ \\t]+)")
        private static let bulletRegex = try! NSRegularExpression(
            pattern: "^([ \\t]*)([-*+][ \\t]+)")
        private static let orderedRegex = try! NSRegularExpression(
            pattern: "^([ \\t]*)([0-9]{1,9}[.)][ \\t]+)")
        private static let headingRegex = try! NSRegularExpression(
            pattern: "^([ \\t]*)(#{1,6}[ \\t]+)")

        static func parse(_ line: String) -> CompoundPastePrefix {
            let ns = line as NSString
            var pos = 0
            var layers: [PasteContainerLayer] = []
            var terminalHeading: (indent: String, marker: String, level: Int, markerOffset: Int, contentOffset: Int)?

            while pos < ns.length {
                let remainingRange = NSRange(location: pos, length: ns.length - pos)
                if let m = pasteQuoteLineRegex.firstMatch(in: line, range: remainingRange), m.range.location == pos {
                    let raw = ns.substring(with: m.range)
                    layers.append(.quote(raw: raw))
                    pos = NSMaxRange(m.range)
                    continue
                }
                if let m = taskRegex.firstMatch(in: line, range: remainingRange), m.range.location == pos {
                    let indent = ns.substring(with: m.range(at: 1))
                    if columnIndentWidth(indent) < 4 {
                        let marker = ns.substring(with: m.range(at: 2))
                        layers.append(.list(indent: indent, marker: marker, format: .taskList))
                        pos = NSMaxRange(m.range)
                        continue
                    }
                }
                if let m = bulletRegex.firstMatch(in: line, range: remainingRange), m.range.location == pos {
                    let indent = ns.substring(with: m.range(at: 1))
                    if columnIndentWidth(indent) < 4 {
                        let marker = ns.substring(with: m.range(at: 2))
                        layers.append(.list(indent: indent, marker: marker, format: .bulletList))
                        pos = NSMaxRange(m.range)
                        continue
                    }
                }
                if let m = orderedRegex.firstMatch(in: line, range: remainingRange), m.range.location == pos {
                    let indent = ns.substring(with: m.range(at: 1))
                    if columnIndentWidth(indent) < 4 {
                        let marker = ns.substring(with: m.range(at: 2))
                        layers.append(.list(indent: indent, marker: marker, format: .numberedList))
                        pos = NSMaxRange(m.range)
                        continue
                    }
                }
                if let m = headingRegex.firstMatch(in: line, range: remainingRange), m.range.location == pos {
                    let indent = ns.substring(with: m.range(at: 1))
                    if columnIndentWidth(indent) < 4 {
                        let marker = ns.substring(with: m.range(at: 2))
                        let level = marker.prefix(while: { $0 == "#" }).count
                        terminalHeading = (indent, marker, level, pos + (indent as NSString).length, NSMaxRange(m.range))
                    }
                }
                break
            }

            func buildOuter(_ outerLayers: ArraySlice<PasteContainerLayer>) -> (line0: String, cont: String, blank: String, quoteDepth: Int) {
                var line0 = ""
                var cont = ""
                var quoteDepth = 0
                for layer in outerLayers {
                    switch layer {
                    case .quote(let raw):
                        line0 += raw
                        cont += raw
                        quoteDepth += 1
                    case .list(let indent, let marker, _):
                        line0 += indent + marker
                        let width = columnIndentWidth(indent) + columnIndentWidth(marker)
                        cont += String(repeating: " ", count: width)
                    }
                }
                let blank = cont.replacingOccurrences(of: "[ \\t]+$", with: "", options: .regularExpression)
                return (line0, cont, blank, quoteDepth)
            }

            if let heading = terminalHeading {
                let outer = buildOuter(layers[...])
                return CompoundPastePrefix(
                    line0OuterPrefix: outer.line0,
                    continuationOuterPrefix: outer.cont,
                    blankOuterPrefix: outer.blank,
                    outerQuoteDepth: outer.quoteDepth,
                    totalQuoteDepth: outer.quoteDepth,
                    innerIndent: heading.indent,
                    innerMarker: heading.marker,
                    format: .heading(heading.level),
                    markerOffset: heading.markerOffset,
                    contentOffset: heading.contentOffset
                )
            }

            if let last = layers.last {
                let outer = buildOuter(layers.dropLast())
                switch last {
                case .quote(let raw):
                    return CompoundPastePrefix(
                        line0OuterPrefix: outer.line0,
                        continuationOuterPrefix: outer.cont,
                        blankOuterPrefix: outer.blank,
                        outerQuoteDepth: outer.quoteDepth,
                        totalQuoteDepth: outer.quoteDepth + 1,
                        innerIndent: "",
                        innerMarker: raw,
                        format: .quote,
                        markerOffset: (outer.line0 as NSString).length,
                        contentOffset: pos
                    )
                case .list(let indent, let marker, let format):
                    let outerLen = (outer.line0 as NSString).length
                    return CompoundPastePrefix(
                        line0OuterPrefix: outer.line0,
                        continuationOuterPrefix: outer.cont,
                        blankOuterPrefix: outer.blank,
                        outerQuoteDepth: outer.quoteDepth,
                        totalQuoteDepth: outer.quoteDepth,
                        innerIndent: indent,
                        innerMarker: marker,
                        format: format,
                        markerOffset: outerLen + (indent as NSString).length,
                        contentOffset: pos
                    )
                }
            }

            return CompoundPastePrefix(
                line0OuterPrefix: "",
                continuationOuterPrefix: "",
                blankOuterPrefix: "",
                outerQuoteDepth: 0,
                totalQuoteDepth: 0,
                innerIndent: "",
                innerMarker: "",
                format: .paragraph,
                markerOffset: 0,
                contentOffset: 0
            )
        }
    }

    private static func commonLeadingQuoteDepth(in lines: [String]) -> Int {
        var minDepth: Int?
        for line in lines where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            var remaining = line
            var depth = 0
            while true {
                let ns = remaining as NSString
                guard let m = pasteQuoteLineRegex.firstMatch(in: remaining, range: NSRange(location: 0, length: ns.length)) else {
                    break
                }
                depth += 1
                remaining = ns.substring(from: m.range.length)
            }
            minDepth = minDepth.map { min($0, depth) } ?? depth
            if minDepth == 0 { return 0 }
        }
        return minDepth ?? 0
    }

    private static func isExcludedPasteLocation(_ location: Int, in document: MarkdownDocument, preNS: NSString) -> Bool {
        var excluded = false
        document.root.walk { node in
            if excluded || node === document.root { return }
            let r = node.range
            switch node.kind {
            case .codeBlock, .frontMatter, .htmlBlock, .table, .tableRow, .tableCell, .thematicBreak, .linkReferenceDefinition:
                if location >= r.location && location <= NSMaxRange(r) {
                    excluded = true
                }
            case .code, .math, .htmlInline:
                if location > r.location && location < NSMaxRange(r) {
                    excluded = true
                }
            default:
                break
            }
        }
        if excluded { return true }

        // Unclosed `$$` display-math block (not yet closed as a fenced codeBlock)
        let hostLineRange = lineSpan(of: NSRange(location: min(location, preNS.length), length: 0), in: preNS)
        let hostLineStr = preNS.substring(with: hostLineRange)
        let hostQuoteDepth = CompoundPastePrefix.parse(hostLineStr).totalQuoteDepth
        let hostStripped = stripQuoteMarkers(hostLineStr, maxDepth: hostQuoteDepth)
        if hostStripped.trimmingCharacters(in: .whitespaces).hasPrefix("$$") {
            return true
        }
        var mathFences = 0
        var pos = 0
        while pos < hostLineRange.location {
            let line = lineSpan(of: NSRange(location: pos, length: 0), in: preNS)
            let lineStr = preNS.substring(with: line)
            let lineQuoteDepth = CompoundPastePrefix.parse(lineStr).totalQuoteDepth
            if lineQuoteDepth < hostQuoteDepth {
                mathFences = 0
            } else {
                let stripped = stripQuoteMarkers(lineStr, maxDepth: hostQuoteDepth)
                let trimmed = stripped.trimmingCharacters(in: .whitespaces)
                if trimmed == "$$" || (trimmed.hasPrefix("$$") && trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces).isEmpty) {
                    mathFences += 1
                }
            }
            pos = NSMaxRange(line) + 1
        }
        return mathFences % 2 == 1
    }

    private enum PastedLineMarker {
        case bullet(String)
        case unicodeBullet
        case ordered(number: Int, digitsCount: Int, delimiter: Character)
        case task(checked: Bool)

        var isTask: Bool {
            if case .task = self { return true }
            return false
        }
    }

    private struct ParsedPastedLine {
        var rawLine: String
        var indentWidth: Int
        var marker: PastedLineMarker?
        var body: String
        var isInsideProtectedBlock: Bool
    }

    private static let pasteTaskRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*)([-*+])[ \\t]+\\[([ xX]?)\\](?:[ \\t]+(.*))?$")
    private static let pasteBareTaskRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*)\\[([ xX])\\][ \\t]+(.*)$")
    private static let pasteBulletRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*)([-*+])[ \\t]+(.*)$")
    private static let pasteUnicodeBulletRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*)([•◦▪‣⁃])[ \\t]*(?=\\S)(.*)$")
    private static let pasteOrderedRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*)([0-9]{1,9})([.)])[ \\t]+(.*)$")
    private static let pasteThematicBreakRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*(?:(?:\\*[ \\t]*){3,}|(?:-[ \\t]*){3,}|(?:_[ \\t]*){3,})$")
    private static let pasteQuoteLineRegex = try! NSRegularExpression(
        pattern: "^([ \\t]{0,3}>[ \\t]?)")
    private static let pasteHeadingPrefixRegex = try! NSRegularExpression(
        pattern: "^[ \\t]{0,3}(#{1,6})[ \\t]+")

    private static func columnIndentWidth(_ whitespace: String) -> Int {
        var cols = 0
        for ch in whitespace {
            if ch == "\t" { cols += 4 - (cols % 4) } else { cols += 1 }
        }
        return cols
    }

    private static func leadingWhitespaceWidth(_ line: String) -> Int {
        let ws = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
        return columnIndentWidth(ws)
    }

    private static func parsePastedLine(_ line: String, insideProtectedBlock: Bool) -> ParsedPastedLine {
        if insideProtectedBlock {
            return ParsedPastedLine(rawLine: line, indentWidth: leadingWhitespaceWidth(line),
                                    marker: nil, body: line, isInsideProtectedBlock: true)
        }
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        if pasteThematicBreakRegex.firstMatch(in: line, range: full) != nil {
            return ParsedPastedLine(rawLine: line, indentWidth: leadingWhitespaceWidth(line),
                                    marker: nil, body: line, isInsideProtectedBlock: false)
        }
        if let m = pasteTaskRegex.firstMatch(in: line, range: full) {
            let indent = ns.substring(with: m.range(at: 1))
            let state = ns.substring(with: m.range(at: 3)).lowercased()
            let body = m.range(at: 4).location != NSNotFound ? ns.substring(with: m.range(at: 4)) : ""
            return ParsedPastedLine(rawLine: line, indentWidth: columnIndentWidth(indent),
                                    marker: .task(checked: state == "x"), body: body, isInsideProtectedBlock: false)
        }
        if let m = pasteBareTaskRegex.firstMatch(in: line, range: full) {
            let indent = ns.substring(with: m.range(at: 1))
            let state = ns.substring(with: m.range(at: 2)).lowercased()
            let body = ns.substring(with: m.range(at: 3))
            return ParsedPastedLine(rawLine: line, indentWidth: columnIndentWidth(indent),
                                    marker: .task(checked: state == "x"), body: body, isInsideProtectedBlock: false)
        }
        if let m = pasteBulletRegex.firstMatch(in: line, range: full) {
            let indent = ns.substring(with: m.range(at: 1))
            let bullet = ns.substring(with: m.range(at: 2))
            let body = ns.substring(with: m.range(at: 3))
            return ParsedPastedLine(rawLine: line, indentWidth: columnIndentWidth(indent),
                                    marker: .bullet(bullet), body: body, isInsideProtectedBlock: false)
        }
        if let m = pasteUnicodeBulletRegex.firstMatch(in: line, range: full) {
            let indent = ns.substring(with: m.range(at: 1))
            let body = ns.substring(with: m.range(at: 3))
            return ParsedPastedLine(rawLine: line, indentWidth: columnIndentWidth(indent),
                                    marker: .unicodeBullet, body: body, isInsideProtectedBlock: false)
        }
        if let m = pasteOrderedRegex.firstMatch(in: line, range: full) {
            let indent = ns.substring(with: m.range(at: 1))
            let digits = ns.substring(with: m.range(at: 2))
            let delim = ns.substring(with: m.range(at: 3)).first ?? "."
            let body = ns.substring(with: m.range(at: 4))
            return ParsedPastedLine(rawLine: line, indentWidth: columnIndentWidth(indent),
                                    marker: .ordered(number: Int(digits) ?? 1, digitsCount: digits.count, delimiter: delim),
                                    body: body, isInsideProtectedBlock: false)
        }
        return ParsedPastedLine(rawLine: line, indentWidth: leadingWhitespaceWidth(line),
                                marker: nil, body: line, isInsideProtectedBlock: false)
    }

    /// Annotates pasted lines, marking lines inside embedded fenced code blocks or GFM tables as protected.
    private static func parsePastedLines(_ lines: [String]) -> [ParsedPastedLine] {
        var result: [ParsedPastedLine] = []
        var openFence: (char: Character, count: Int)?
        var inTable = false

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = openFence {
                result.append(parsePastedLine(line, insideProtectedBlock: true))
                let closingCount = trimmed.prefix(while: { $0 == fence.char }).count
                if closingCount >= fence.count && trimmed.dropFirst(closingCount).trimmingCharacters(in: .whitespaces).isEmpty {
                    openFence = nil
                }
                continue
            }

            if let first = trimmed.first, (first == "`" || first == "~") {
                let count = trimmed.prefix(while: { $0 == first }).count
                let rest = trimmed.dropFirst(count)
                if count >= 3 && (first == "~" || !rest.contains("`")) {
                    openFence = (first, count)
                    inTable = false
                    result.append(parsePastedLine(line, insideProtectedBlock: true))
                    continue
                }
            }

            if inTable {
                if trimmed.contains("|") && !trimmed.isEmpty {
                    result.append(parsePastedLine(line, insideProtectedBlock: true))
                    continue
                }
                inTable = false
            } else if trimmed.contains("|"), index + 1 < lines.count {
                let nextTrimmed = lines[index + 1].trimmingCharacters(in: .whitespaces)
                if nextTrimmed.range(of: "^\\|?(?:[ \\t]*:?-{1,}:?[ \\t]*\\|)+[ \\t]*:?-{1,}:?[ \\t]*\\|?$", options: .regularExpression) != nil {
                    inTable = true
                    result.append(parsePastedLine(line, insideProtectedBlock: true))
                    continue
                }
            }

            result.append(parsePastedLine(line, insideProtectedBlock: false))
        }
        return result
    }

    private static func enclosingListNode(at location: Int, in document: MarkdownDocument) -> MarkdownNode? {
        var found: MarkdownNode?
        document.root.walk { node in
            if case .list = node.kind, location >= node.range.location && location <= NSMaxRange(node.range) {
                found = node
            }
        }
        return found
    }

    private static func pasteListEdits(
        ns: NSString,
        preNS: NSString,
        preDoc: MarkdownDocument,
        hostLineRange: NSRange,
        hostPrefix: CompoundPastePrefix,
        beforeContent: String,
        suffixAfterPaste: String,
        rawLines: [String],
        strippedQuoteDepth: Int,
        replaceSpan: NSRange,
        hasNewlineAfterHostLine: Bool,
        isActive: (PunctuationRule) -> Bool
    ) -> [PunctuationEdit] {
        let primaryRule: PunctuationRule = hostPrefix.format == .taskList ? .formatTasks : .formatLists
        guard isActive(primaryRule) else { return [] }

        let trimmedMarker = hostPrefix.innerMarker.trimmingCharacters(in: .whitespaces)
        let hostBullet = String(trimmedMarker.first ?? "-")
        let hostDigits = String(trimmedMarker.prefix(while: { $0.isNumber }))
        let hostNumber = Int(hostDigits) ?? 1
        let hostDelim: String = {
            if let d = trimmedMarker.dropFirst(hostDigits.count).first, d == "." || d == ")" {
                return String(d)
            }
            return "."
        }()
        let hostTaskChecked = trimmedMarker.contains("x") || trimmedMarker.contains("X")

        let enclosingList = enclosingListNode(at: hostLineRange.location + hostPrefix.markerOffset, in: preDoc)
        let hostIsTight: Bool = {
            guard let enclosingList, case .list(_, _, _, _, let tight) = enclosingList.kind else { return true }
            return tight
        }()
        let isDeliberateSameOrdered: Bool = {
            guard hostPrefix.format == .numberedList, let enclosingList else { return false }
            var numbers: [Int] = []
            for child in enclosingList.children {
                guard case .listItem = child.kind else { continue }
                let itemLineRange = lineSpan(of: NSRange(location: child.range.location, length: 0), in: preNS)
                let itemLine = preNS.substring(with: itemLineRange)
                let itemPrefix = CompoundPastePrefix.parse(itemLine)
                guard itemPrefix.format == .numberedList else { return false }
                let digits = itemPrefix.innerMarker.trimmingCharacters(in: .whitespaces).prefix(while: { $0.isNumber })
                guard let num = Int(digits) else { return false }
                numbers.append(num)
            }
            return numbers.count >= 2 && Set(numbers).count == 1
        }()

        var lines = rawLines
        var droppedTrailingNewline = false
        if suffixAfterPaste.isEmpty && lines.count >= 2 && lines.last == "" {
            lines.removeLast()
            droppedTrailingNewline = true
        }
        if beforeContent.trimmingCharacters(in: .whitespaces).isEmpty {
            while lines.count >= 2, lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                lines.removeFirst()
            }
        }

        let parsed = parsePastedLines(lines)
        guard !parsed.isEmpty else { return [] }
        let beforeEmpty = beforeContent.trimmingCharacters(in: .whitespaces).isEmpty
        let suffixEmpty = suffixAfterPaste.trimmingCharacters(in: .whitespaces).isEmpty
        let hostEmpty = beforeEmpty && suffixEmpty

        func hostMarkerString(checkedOverride: Bool? = nil, forceTask: Bool = false) -> String {
            if hostPrefix.format == .taskList || forceTask {
                let checked = checkedOverride ?? hostTaskChecked
                return "\(hostBullet) [\(checked ? "x" : " ")] "
            }
            if hostPrefix.format == .numberedList {
                return "\(hostNumber)\(hostDelim) "
            }
            return "\(hostBullet) "
        }

        // Single-line paste: strip duplicate marker (or stripped quote prefix) or return [] for plain prose
        if parsed.count == 1 {
            let line0 = parsed[0]
            if line0.marker == nil && strippedQuoteDepth == 0 {
                return []
            }
            if let marker0 = line0.marker, !hostEmpty, case .ordered(_, let digitsCount, _) = marker0, digitsCount >= 3 {
                return []
            }
            var rules = [primaryRule]
            var promoteToTask = false
            var checkedOverride: Bool?
            if hostEmpty, let marker0 = line0.marker, case .task(let checked) = marker0 {
                if hostPrefix.format == .taskList {
                    checkedOverride = checked
                } else if hostPrefix.format == .bulletList && isActive(.formatTasks) {
                    promoteToTask = true
                    checkedOverride = checked
                    if !rules.contains(.formatTasks) { rules.append(.formatTasks) }
                }
            }
            let effectiveHostMarker = hostMarkerString(checkedOverride: checkedOverride, forceTask: promoteToTask)
            let line0Body = line0.marker != nil ? line0.body : line0.rawLine
            var replacement = hostPrefix.line0OuterPrefix + hostPrefix.innerIndent + effectiveHostMarker + beforeContent + line0Body
            if droppedTrailingNewline && !hasNewlineAfterHostLine {
                replacement += "\n"
            }
            guard replacement != ns.substring(with: replaceSpan) else { return [] }
            return [PunctuationEdit(range: replaceSpan, replacement: replacement, rules: rules)]
        }

        // Multi-line paste
        let nonBlankLines = parsed.dropFirst().filter { !$0.isInsideProtectedBlock && !$0.rawLine.trimmingCharacters(in: .whitespaces).isEmpty }
        let isMarkedPaste = nonBlankLines.contains { $0.marker != nil }
            || (parsed[0].marker != nil && nonBlankLines.allSatisfy { $0.marker != nil || $0.indentWidth > parsed[0].indentWidth })

        let markedLines = parsed.filter { $0.marker != nil }
        let minMarkedIndent = markedLines.map(\.indentWidth).min() ?? 0
        let plainCommonIndent = parsed.dropFirst()
            .filter { !$0.isInsideProtectedBlock && !$0.rawLine.trimmingCharacters(in: .whitespaces).isEmpty }
            .map(\.indentWidth).min() ?? 0

        var editRules = [primaryRule]
        let topLevelMarkedTasks = parsed.filter { $0.marker != nil && $0.indentWidth == minMarkedIndent }
        let shouldPromoteHostToTask = hostEmpty && hostPrefix.format == .bulletList && isActive(.formatTasks)
            && !topLevelMarkedTasks.isEmpty && topLevelMarkedTasks.allSatisfy { $0.marker?.isTask == true }
        if shouldPromoteHostToTask && !editRules.contains(.formatTasks) {
            editRules.append(.formatTasks)
        }

        var line0CheckedOverride: Bool?
        if hostEmpty, let marker0 = parsed[0].marker, case .task(let checked) = marker0 {
            if hostPrefix.format == .taskList || shouldPromoteHostToTask {
                line0CheckedOverride = checked
            }
        }
        let effectiveHostMarker = hostMarkerString(checkedOverride: line0CheckedOverride, forceTask: shouldPromoteHostToTask)
        let line0Body = parsed[0].marker != nil ? parsed[0].body : parsed[0].rawLine
        var outLines = [hostPrefix.line0OuterPrefix + hostPrefix.innerIndent + effectiveHostMarker + beforeContent + line0Body]

        let contLinePrefix = hostPrefix.continuationOuterPrefix + hostPrefix.innerIndent
        let blankQuotePrefix = hostPrefix.blankOuterPrefix
        let continuationIndentPad = String(repeating: " ", count: (effectiveHostMarker as NSString).length)
        var topLevelAddedCount = 0
        var nestedOrderedCounters: [Int: Int] = [:]
        var lastWasBlank = false

        for (offset, item) in parsed.dropFirst().enumerated() {
            if item.isInsideProtectedBlock {
                if isMarkedPaste && item.indentWidth - minMarkedIndent >= continuationIndentPad.count {
                    let dropCount = min(item.rawLine.count, minMarkedIndent)
                    outLines.append(contLinePrefix + String(item.rawLine.dropFirst(dropCount)))
                } else {
                    outLines.append(contLinePrefix + continuationIndentPad + item.rawLine)
                }
                lastWasBlank = false
                continue
            }

            let trimmed = item.rawLine.trimmingCharacters(in: .whitespaces)
            let isTrailingSyntheticEmpty = !suffixEmpty && offset == parsed.count - 2 && item.rawLine == ""
            if trimmed.isEmpty && !isTrailingSyntheticEmpty {
                if !hostIsTight && !lastWasBlank {
                    outLines.append(blankQuotePrefix)
                    lastWasBlank = true
                }
                continue
            }
            lastWasBlank = false

            if isMarkedPaste {
                if let marker = item.marker {
                    let relativeIndent = max(0, item.indentWidth - minMarkedIndent)
                    if relativeIndent > 0 {
                        let indentSpaces = String(repeating: " ", count: relativeIndent)
                        // Reset deeper nested counters when returning to a shallower level
                        nestedOrderedCounters = nestedOrderedCounters.filter { $0.key <= relativeIndent }
                        let nestedMarker: String
                        switch marker {
                        case .bullet(let b):
                            nestedOrderedCounters.removeValue(forKey: relativeIndent)
                            nestedMarker = hostPrefix.format == .bulletList ? "\(hostBullet) " : "\(b) "
                        case .unicodeBullet:
                            nestedOrderedCounters.removeValue(forKey: relativeIndent)
                            nestedMarker = hostPrefix.format == .bulletList ? "\(hostBullet) " : "- "
                        case .task(let checked):
                            nestedOrderedCounters.removeValue(forKey: relativeIndent)
                            let taskBullet = hostPrefix.format == .bulletList || hostPrefix.format == .taskList ? hostBullet : "-"
                            nestedMarker = "\(taskBullet) [\(checked ? "x" : " ")] "
                            if isActive(.formatTasks) && !editRules.contains(.formatTasks) { editRules.append(.formatTasks) }
                        case .ordered(_, _, let delim):
                            let nextNum = (nestedOrderedCounters[relativeIndent] ?? 0) + 1
                            nestedOrderedCounters[relativeIndent] = nextNum
                            nestedMarker = "\(nextNum)\(delim) "
                        }
                        outLines.append(contLinePrefix + indentSpaces + nestedMarker + item.body)
                    } else {
                        nestedOrderedCounters.removeAll()
                        topLevelAddedCount += 1
                        let topMarker: String
                        if hostPrefix.format == .numberedList {
                            let num = isDeliberateSameOrdered ? hostNumber : hostNumber + topLevelAddedCount
                            topMarker = "\(num)\(hostDelim) "
                        } else if hostPrefix.format == .taskList || shouldPromoteHostToTask {
                            let checked = if case .task(let c) = marker { c } else { false }
                            topMarker = "\(hostBullet) [\(checked ? "x" : " ")] "
                        } else if case .task(let checked) = marker, isActive(.formatTasks) {
                            topMarker = "\(hostBullet) [\(checked ? "x" : " ")] "
                            if !editRules.contains(.formatTasks) { editRules.append(.formatTasks) }
                        } else {
                            topMarker = "\(hostBullet) "
                        }
                        outLines.append(contLinePrefix + topMarker + item.body)
                    }
                } else {
                    // Unmarked continuation line inside a marked paste
                    let relativeIndent = item.indentWidth - minMarkedIndent
                    if relativeIndent >= 2 {
                        let indentSpaces = String(repeating: " ", count: relativeIndent)
                        outLines.append(contLinePrefix + indentSpaces + trimmed)
                    } else {
                        nestedOrderedCounters.removeAll()
                        topLevelAddedCount += 1
                        let topMarker: String
                        if hostPrefix.format == .numberedList {
                            let num = isDeliberateSameOrdered ? hostNumber : hostNumber + topLevelAddedCount
                            topMarker = "\(num)\(hostDelim) "
                        } else if hostPrefix.format == .taskList || shouldPromoteHostToTask {
                            topMarker = "\(hostBullet) [ ] "
                        } else {
                            topMarker = "\(hostBullet) "
                        }
                        outLines.append(contLinePrefix + topMarker + trimmed)
                    }
                }
            } else {
                // Plain prose multi-line paste
                topLevelAddedCount += 1
                let body: String
                if isTrailingSyntheticEmpty {
                    body = ""
                } else if plainCommonIndent > 0 && item.indentWidth >= plainCommonIndent {
                    let dropCount = min(item.rawLine.count, plainCommonIndent)
                    body = String(item.rawLine.dropFirst(dropCount))
                } else {
                    body = trimmed
                }
                let topMarker: String
                if hostPrefix.format == .numberedList {
                    let num = isDeliberateSameOrdered ? hostNumber : hostNumber + topLevelAddedCount
                    topMarker = "\(num)\(hostDelim) "
                } else if hostPrefix.format == .taskList {
                    topMarker = "\(hostBullet) [ ] "
                } else {
                    topMarker = "\(hostBullet) "
                }
                outLines.append(contLinePrefix + topMarker + body)
            }
        }

        while outLines.count >= 2 && outLines.last == blankQuotePrefix && suffixEmpty {
            outLines.removeLast()
        }

        var replacement = outLines.joined(separator: "\n")
        if droppedTrailingNewline && !hasNewlineAfterHostLine {
            replacement += "\n"
        }

        var edits: [PunctuationEdit] = []
        if replacement != ns.substring(with: replaceSpan) {
            edits.append(PunctuationEdit(range: replaceSpan, replacement: replacement, rules: editRules))
        }

        // Renumber trailing sibling items in an ordered list (unless deliberate 1. 1. 1.)
        if hostPrefix.format == .numberedList, !isDeliberateSameOrdered, topLevelAddedCount > 0,
           NSMaxRange(replaceSpan) < ns.length, ns.character(at: NSMaxRange(replaceSpan)) == newline {
            let targetPrefix = hostPrefix.continuationOuterPrefix + hostPrefix.innerIndent
            var expectedNext = hostNumber + topLevelAddedCount + 1
            var scan = NSMaxRange(replaceSpan) + 1
            while scan < ns.length {
                let lineRange = lineSpan(of: NSRange(location: scan, length: 0), in: ns)
                let lineStr = ns.substring(with: lineRange)
                let candidate = CompoundPastePrefix.parse(lineStr)
                let candidatePrefix = candidate.continuationOuterPrefix + candidate.innerIndent
                if candidatePrefix == targetPrefix && candidate.format == .numberedList {
                    let markerTrimmed = candidate.innerMarker.trimmingCharacters(in: .whitespaces)
                    let digits = String(markerTrimmed.prefix(while: { $0.isNumber }))
                    let wanted = String(expectedNext)
                    if !digits.isEmpty && digits != wanted {
                        let digitsRange = NSRange(location: lineRange.location + candidate.markerOffset,
                                                  length: (digits as NSString).length)
                        edits.append(PunctuationEdit(range: digitsRange, replacement: wanted, rules: [.formatLists]))
                    }
                    expectedNext += 1
                } else if candidate.outerQuoteDepth >= hostPrefix.outerQuoteDepth,
                          !lineStr.trimmingCharacters(in: .whitespaces).isEmpty,
                          (candidate.outerQuoteDepth > hostPrefix.outerQuoteDepth || candidatePrefix.count > targetPrefix.count) {
                    // Nested content under the previous item
                } else if !hostIsTight,
                          candidate.totalQuoteDepth == hostPrefix.outerQuoteDepth,
                          lineStr.trimmingCharacters(in: CharacterSet(charactersIn: " \t>")).isEmpty {
                    // Loose list blank line: check next line if still in the same ordered list
                    let nextScan = NSMaxRange(lineRange) + 1
                    if nextScan < ns.length {
                        let peekLine = ns.substring(with: lineSpan(of: NSRange(location: nextScan, length: 0), in: ns))
                        let peekCandidate = CompoundPastePrefix.parse(peekLine)
                        if peekCandidate.continuationOuterPrefix + peekCandidate.innerIndent != targetPrefix
                            || peekCandidate.format != .numberedList {
                            break
                        }
                    } else {
                        break
                    }
                } else {
                    break
                }
                scan = NSMaxRange(lineRange) + 1
            }
        }

        return edits
    }

    private static func stripQuoteMarkers(_ line: String, maxDepth: Int) -> String {
        var remaining = line
        for _ in 0..<maxDepth {
            let ns = remaining as NSString
            guard let m = pasteQuoteLineRegex.firstMatch(in: remaining, range: NSRange(location: 0, length: ns.length)) else {
                break
            }
            remaining = ns.substring(from: m.range.length)
        }
        return remaining
    }

    private static func pasteQuoteEdits(
        ns: NSString,
        hostPrefix: CompoundPastePrefix,
        beforeContent: String,
        suffixAfterPaste: String,
        rawLines: [String],
        replaceSpan: NSRange,
        hasNewlineAfterHostLine: Bool
    ) -> [PunctuationEdit] {
        guard hostPrefix.totalQuoteDepth > 0 else { return [] }
        let nonBlankInner = hostPrefix.innerMarker.hasSuffix(" ") || hostPrefix.innerMarker.hasSuffix("\t")
            ? hostPrefix.innerMarker
            : hostPrefix.innerMarker + " "
        let blankInner = nonBlankInner.replacingOccurrences(of: "[ \\t]+$", with: "", options: .regularExpression)
        let line0Prefix = hostPrefix.line0OuterPrefix + nonBlankInner
        let contPrefix = hostPrefix.continuationOuterPrefix + nonBlankInner
        let blankPrefix = hostPrefix.continuationOuterPrefix + blankInner

        var lines = rawLines
        var droppedTrailingNewline = false
        if suffixAfterPaste.isEmpty && lines.count >= 2 && lines.last == "" {
            lines.removeLast()
            droppedTrailingNewline = true
        }
        guard !lines.isEmpty else { return [] }

        let suffixEmpty = suffixAfterPaste.trimmingCharacters(in: .whitespaces).isEmpty
        var outLines = [line0Prefix + beforeContent + lines[0]]
        for (offset, line) in lines.dropFirst().enumerated() {
            let isTrailingSyntheticEmpty = !suffixEmpty && offset == lines.count - 2 && line == ""
            if isTrailingSyntheticEmpty {
                outLines.append(contPrefix)
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                outLines.append(blankPrefix)
            } else {
                outLines.append(contPrefix + line)
            }
        }

        var replacement = outLines.joined(separator: "\n")
        if droppedTrailingNewline && !hasNewlineAfterHostLine {
            replacement += "\n"
        }
        guard replacement != ns.substring(with: replaceSpan) else { return [] }
        return [PunctuationEdit(range: replaceSpan, replacement: replacement, rules: [.formatSpacing])]
    }

    private static func pasteHeadingEdits(
        ns: NSString,
        hostPrefix: CompoundPastePrefix,
        level: Int,
        beforeContent: String,
        suffixAfterPaste: String,
        rawLines: [String],
        replaceSpan: NSRange,
        hasNewlineAfterHostLine: Bool
    ) -> [PunctuationEdit] {
        guard columnIndentWidth(hostPrefix.innerIndent) <= 3,
              beforeContent.trimmingCharacters(in: .whitespaces).isEmpty,
              suffixAfterPaste.trimmingCharacters(in: .whitespaces).isEmpty else {
            return []
        }

        var lines = rawLines
        var droppedTrailingNewline = false
        if lines.count >= 2 && lines.last == "" {
            lines.removeLast()
            droppedTrailingNewline = true
        }
        while lines.count >= 2, lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            lines.removeFirst()
        }
        guard !lines.isEmpty else { return [] }

        var line0 = lines[0]
        let line0NS = line0 as NSString
        if let m = pasteHeadingPrefixRegex.firstMatch(in: line0, range: NSRange(location: 0, length: line0NS.length)) {
            line0 = line0NS.substring(from: m.range.length)
            if let closing = line0.range(of: "(^|[ \\t]+)#+[ \\t]*$", options: .regularExpression) {
                line0.removeSubrange(closing)
            }
        }
        line0 = line0.trimmingCharacters(in: .whitespaces)
        guard !line0.isEmpty else { return [] }

        let hashes = String(repeating: "#", count: level)
        let headingLine = hostPrefix.line0OuterPrefix + hostPrefix.innerIndent + hashes + " " + line0
        let contPrefix = hostPrefix.continuationOuterPrefix
        let blankPrefix = hostPrefix.blankOuterPrefix

        var rest = Array(lines.dropFirst())
        while rest.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            rest.removeFirst()
        }

        var replacement = headingLine
        if !rest.isEmpty {
            replacement += "\n" + blankPrefix
            for bodyLine in rest {
                if bodyLine.trimmingCharacters(in: .whitespaces).isEmpty {
                    replacement += "\n" + blankPrefix
                } else {
                    replacement += "\n" + contPrefix + bodyLine
                }
            }
        }
        if droppedTrailingNewline && !hasNewlineAfterHostLine {
            replacement += "\n"
        }

        var edits: [PunctuationEdit] = []
        if replacement != ns.substring(with: replaceSpan) {
            edits.append(PunctuationEdit(range: replaceSpan, replacement: replacement, rules: [.formatHeadings]))
        }

        if rest.isEmpty, NSMaxRange(replaceSpan) + 1 < ns.length,
           ns.character(at: NSMaxRange(replaceSpan)) == newline {
            let nextLineRange = lineSpan(of: NSRange(location: NSMaxRange(replaceSpan) + 1, length: 0), in: ns)
            let nextLine = ns.substring(with: nextLineRange)
            let nextAfterQuotes = stripQuoteMarkers(nextLine, maxDepth: hostPrefix.outerQuoteDepth)
            if !nextAfterQuotes.trimmingCharacters(in: .whitespaces).isEmpty {
                edits.append(PunctuationEdit(range: NSRange(location: NSMaxRange(replaceSpan) + 1, length: 0),
                                             replacement: blankPrefix + "\n", rules: [.formatHeadings]))
            }
        }
        return edits
    }
}
