import Foundation
import PixerateMarkdown

/// Rewrites made in the Formatted view as a character is typed, on raw Markdown, shared by the
/// macOS (`SwashTextView`) and iOS (`StyledTextView`) editors. Each returns `nil` when the
/// character should simply be inserted.
enum TypingShortcuts {
    /// The edit for typing `typed` over `selection` in `text`, or `nil` to type it as it is.
    static func edit(typing typed: String, text: String, selection: NSRange) -> MarkdownEdit? {
        guard selection.length == 0, (typed as NSString).length == 1 else { return nil }
        switch typed {
        case " ": return taskBox(text: text, caret: selection.location)
        case "`": return closingFence(text: text, caret: selection.location) ?? taskText(typed, text: text, caret: selection.location)
        default:
            guard typed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
            return taskText(typed, text: text, caret: selection.location)
        }
    }

    /// A cheap check on the editor's own text (storage offsets) before building the raw Markdown:
    /// whether the characters before `location` could make `typed` a shortcut (`]` before a space,
    /// two backticks before a backtick).
    static func mayApply(typing typed: String, before location: Int, in text: NSString) -> Bool {
        guard (typed as NSString).length == 1, location >= 2, location <= text.length else { return false }
        let previous = text.character(at: location - 1)
        if typed == "`", previous == 0x60, text.character(at: location - 2) == 0x60 { return true }
        return previous == 0x5D && typed.rangeOfCharacter(from: .newlines) == nil
    }

    // MARK: - `-[]` → `- [ ] `

    /// Quote and indentation prefixes, an optional bullet, then `[]`, `[ ]` or `[x]` and nothing more.
    private static let unspacedTask = try! NSRegularExpression(pattern: "^((?:[ \\t]{0,3}>[ \\t]?)*[ \\t]*)([-*+]?)\\[([ xX]?)\\]$")

    /// A space typed after a line-start `-[]`, `[]`, `-[x]` or `*[ ]` makes it a task item, `- [ ] `
    /// (keeping the bullet that was typed), as Markdown needs the spaces to see one.
    static func taskBox(text: String, caret: Int) -> MarkdownEdit? {
        let ns = text as NSString
        guard caret <= ns.length else { return nil }
        let lineStart = ns.lineRange(for: NSRange(location: caret, length: 0)).location
        let head = NSRange(location: lineStart, length: caret - lineStart)
        guard head.length >= 2, head.length <= 40,
              let m = unspacedTask.firstMatch(in: text, range: head) else { return nil }
        guard !isInCode(text: text, line: head) else { return nil }
        let bullet = m.range(at: 2).length > 0 ? ns.substring(with: m.range(at: 2)) : "-"
        let mark = ns.substring(with: m.range(at: 3)).lowercased() == "x" ? "x" : " "
        let replacement = bullet + " [" + mark + "] "
        let marker = NSRange(location: NSMaxRange(m.range(at: 1)), length: caret - NSMaxRange(m.range(at: 1)))
        let edited = ns.replacingCharacters(in: marker, with: replacement)
        return MarkdownEdit(text: edited, selection: NSRange(location: marker.location + (replacement as NSString).length, length: 0))
    }

    /// A task marker with no space after it yet, `- [ ]`, with only quote and indent prefixes before it.
    private static let bareTask = try! NSRegularExpression(pattern: "^(?:[ \\t]{0,3}>[ \\t]?)*[ \\t]*(?:[-*+]|[0-9]{1,9}[.)])[ \\t]+\\[[ xX]\\]$")

    /// Text typed straight after an empty task's `[ ]` (a file saved without the space after it, where
    /// the caret rests after the hidden marker) gets the space first, so it stays the task's text.
    static func taskText(_ typed: String, text: String, caret: Int) -> MarkdownEdit? {
        let ns = text as NSString
        guard caret <= ns.length else { return nil }
        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        guard contentsEnd == caret else { return nil }
        let head = NSRange(location: lineStart, length: caret - lineStart)
        guard head.length >= 5, head.length <= 60, bareTask.firstMatch(in: text, range: head) != nil,
              !isInCode(text: text, line: head) else { return nil }
        let inserted = " " + typed
        let edited = ns.replacingCharacters(in: NSRange(location: caret, length: 0), with: inserted)
        return MarkdownEdit(text: edited, selection: NSRange(location: caret + (inserted as NSString).length, length: 0))
    }

    // MARK: - ``` → a closed code block

    /// The third backtick of a line-start ``` (after any quote, indent or list marker), with nothing
    /// after the caret on its line and outside code, opens a code block and closes it: an empty line
    /// for the code, then the closing fence, each with the line's continuation prefix. The caret goes
    /// on the empty line. Otherwise the opening fence would turn everything after it into code.
    static func closingFence(text: String, caret: Int) -> MarkdownEdit? {
        let ns = text as NSString
        guard caret <= ns.length else { return nil }
        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        guard contentsEnd == caret, caret - lineStart >= 2 else { return nil }
        let head = ns.substring(with: NSRange(location: lineStart, length: caret - lineStart))
        let s = MarkdownFormatting.structure(of: head)
        guard s.content == "``" else { return nil }
        switch s.format {
        case .paragraph, .quote, .bulletList, .numberedList: break
        default: return nil
        }
        // Four columns of indentation (outside a list) is already indented code
        if s.marker.isEmpty, s.indent.reduce(0, { $0 + ($1 == "\t" ? 4 : 1) }) >= 4 { return nil }
        guard !isInCode(text: text, line: NSRange(location: lineStart, length: caret - lineStart)) else { return nil }
        let continuation = s.quotePrefix + s.indent + String(repeating: " ", count: (s.marker as NSString).length)
        let open = "`\n" + continuation
        let inserted = open + "\n" + continuation + "```"
        let edited = ns.replacingCharacters(in: NSRange(location: caret, length: 0), with: inserted)
        return MarkdownEdit(text: edited, selection: NSRange(location: caret + (open as NSString).length, length: 0))
    }

    /// Whether `line` is inside a fenced or indented code block, or its start is in a code span.
    private static func isInCode(text: String, line: NSRange) -> Bool {
        let code = MarkdownParser.codeRanges(in: text)
        return code.blockIntersects(line) || code.spanContains(line.location)
    }
}
