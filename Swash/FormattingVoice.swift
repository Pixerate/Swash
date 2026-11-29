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
    private static func mayChangeRendering(_ edit: PunctuationEdit) -> Bool {
        edit.rules.contains {
            $0 == .formatHeadings || $0 == .formatTasks || $0 == .formatLists || $0 == .formatSpans
                || $0 == .formatLinks || $0 == .formatTitleLines
        }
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

        for (index, block) in blocks.enumerated() where index != caretBlock && touched(index) {
            if case .frontMatter = block.kind { continue }
            if case .htmlBlock = block.kind { continue }
            if isActive(.formatHeadings) { found += headingEdits(block, ns: ns) }
            if isActive(.formatLists) { found += listEdits(block, ns: ns, siblings: blocks, index: index, caretBlock: caretBlock, caret: caret) }
            if isActive(.formatTasks) { found += taskEdits(block, ns: ns, siblings: blocks, index: index, caret: caret) }
            if isActive(.formatSpacing) { found += spacingEdits(block, ns: ns) }
            if isActive(.formatSpans) { found += spanEdits(block, ns: ns) }
            if isActive(.formatEmphasis), let emphasisMarker { found += emphasisEdits(block, ns: ns, marker: emphasisMarker) }
            if isActive(.formatTables) { found += tableEdits(block, ns: ns) }
            if isActive(.formatLinks) { found += linkEdits(block, ns: ns, flavor: flavor) }
            if isActive(.formatTitleLines), let edit = titleLineEdit(blocks, index: index, ns: ns) { found.append(edit) }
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
        let before = render(text, flavor: flavor)
        let preserving = edits.filter { !mayChangeRendering($0) }
        // Usually every fix keeps the rendering: check them together, then one by one only if not
        if preserving.isEmpty || render(apply(preserving, to: text), flavor: flavor) == before { return edits }
        return edits.filter { mayChangeRendering($0) || render(apply([$0], to: text), flavor: flavor) == before }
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
    private static func titleLineEdit(_ blocks: [MarkdownNode], index: Int, ns: NSString) -> PunctuationEdit? {
        let block = blocks[index]
        guard case .paragraph = block.kind, index + 1 < blocks.count,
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
        guard !openers.contains(lower) else { return nil }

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
    private static func hasBlankLine(between a: MarkdownNode, and b: MarkdownNode, ns: NSString) -> Bool {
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

    private static func isBrokenListOrTaskLine(_ line: NSRange, in ns: NSString, under prose: MarkdownNode) -> Bool {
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

    private static func spacingEdits(_ block: MarkdownNode, ns: NSString) -> [PunctuationEdit] {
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
            // Runs of spaces between words in the text itself
            for text in descendants(of: prose) where isPlainText(text) {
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
    private static func node(at location: Int, under root: MarkdownNode) -> MarkdownNode {
        var node = root
        descend: while true {
            for child in node.children where NSLocationInRange(location, child.range) {
                node = child
                continue descend
            }
            return node
        }
    }
}
