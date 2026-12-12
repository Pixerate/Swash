//
//  HiddenMarkerCaret.swift
//  Swash
//
//  In Formatted mode the caret never rests inside a line's hidden prefix: placed at the start of a
//  line that opens with `**Bold**`, it lands after the hidden `**`. Return there would split the
//  line after the marker, leaving `**` behind and moving `Bold** …` down. The Return commands on
//  macOS and iOS move such a caret back before the hidden inline opener first, so the whole line
//  moves down, formatting intact.
//

import Foundation
import PixerateMarkdown

enum HiddenMarkerCaret {
    /// Characters that open inline formatting: emphasis and bold (`*`, `_`), strikethrough (`~`),
    /// code (`` ` ``) and highlight (`=`).
    private static let inlineOpeners: Set<unichar> = [0x2A, 0x5F, 0x7E, 0x60, 0x3D]

    /// Where Return should split the line when the caret looks to be at its start (everything before
    /// it on the line is hidden): before a hidden inline opener such as `**`, and before a hidden
    /// heading prefix (`## `) too, so the whole line moves down. List and quote prefixes stay before
    /// the caret, for their own Return handling. Otherwise `selection` as given.
    static func beforeHiddenInlineOpener(
        _ selection: NSRange, in text: NSString, isHidden: (Int) -> Bool
    ) -> NSRange {
        guard selection.length == 0, selection.location > 0, selection.location <= text.length else { return selection }
        var lineStart = selection.location
        while lineStart > 0, text.character(at: lineStart - 1) != 0x0A {
            guard isHidden(lineStart - 1) else { return selection }
            lineStart -= 1
        }
        var start = selection.location
        while start > lineStart, inlineOpeners.contains(text.character(at: start - 1)) { start -= 1 }
        let prefix = text.substring(with: NSRange(location: lineStart, length: start - lineStart))
        if prefix.range(of: "^ {0,3}#{1,6} +$", options: .regularExpression) != nil { start = lineStart }
        return NSRange(location: start, length: 0)
    }

    /// A plain newline inserted at `selection` in raw Markdown, with the caret after it.
    static func newline(in raw: String, at selection: NSRange) -> MarkdownEdit {
        MarkdownEdit(text: (raw as NSString).replacingCharacters(in: selection, with: "\n"),
                     selection: NSRange(location: selection.location + 1, length: 0))
    }
}
