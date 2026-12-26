//
//  InsertPanelView.swift
//  Swash
//
//  The Insert panel (tables, callouts, code, math, Mermaid, images, dividers) for iOS and iPadOS, and
//  the Markdown it inserts.
//

#if os(iOS)
import SwiftUI
import UIKit
import PixerateMarkdown

/// Block insert types available in the Insert panel.
public enum BlockInsertKind: String, CaseIterable, Identifiable, Sendable {
    case table
    case callout
    case codeBlock
    case math
    // Above the fold of an iPhone's panel; Mermaid, used least, takes the row that scrolls
    case divider
    case image
    case mermaid

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .table: return "Table"
        case .callout: return "Callout"
        case .codeBlock: return "Code Block"
        case .math: return "Math"
        case .mermaid: return "Mermaid"
        case .image: return "Image"
        case .divider: return "Divider"
        }
    }

    public var symbolName: String {
        switch self {
        case .table: return "tablecells"
        case .callout: return "info.circle"
        case .codeBlock: return "curlybraces"
        case .math: return "function"
        case .mermaid: return "point.3.connected.trianglepath.dotted"
        case .image: return "photo"
        case .divider: return "minus"
        }
    }

    /// The interactive configuration wizard for complex blocks, or `nil` for direct-insert blocks.
    public var wizardKind: BlockWizardKind? {
        switch self {
        case .table: return .table
        case .callout: return .callout
        case .codeBlock: return .codeBlock
        case .math, .mermaid, .image, .divider: return nil
        }
    }
}

/// Source options for inserting an image block from the Insert panel.
public enum ImageInsertSource: String, CaseIterable, Identifiable, Sendable {
    case photoLibrary
    case file
    case markdownTemplate

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .photoLibrary: return "Photo Library"
        case .file: return "Choose File"
        case .markdownTemplate: return "Markdown Link"
        }
    }

    public var symbolName: String {
        switch self {
        case .photoLibrary: return "photo.on.rectangle"
        case .file: return "folder"
        case .markdownTemplate: return "link"
        }
    }
}

// MARK: - Block Insertion Command

extension MarkdownEditingCommands {
    /// Inserts a block template of the given kind at the line holding `location`. A blank line is
    /// replaced by the block; after a line with text, the block goes below it, so nothing is lost.
    /// Blank lines separate the block from text above and below it, so a table or callout doesn't
    /// take the next paragraph in as a row or a lazy continuation, and an image isn't inline.
    ///
    /// The Insert panel's own kinds rather than `BlockInsert` (the "/" menu's): that one has no
    /// math, Mermaid or image, and `insertBlock(_:text:slashLocation:)` needs a typed "/".
    static func insertBlock(
        _ kind: BlockInsertKind,
        calloutType: AlertType = .note,
        imageAlt: String = "Image",
        imageURL: String = "",
        text: String,
        at location: Int
    ) -> MarkdownEdit {
        let ns = text as NSString
        let boundedLocation = max(0, min(location, ns.length))
        var lineStart = 0
        var lineEnd = 0
        var contentsEnd = 0
        ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: boundedLocation, length: 0))
        let lineText = ns.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
        let structure = MarkdownFormatting.structure(of: lineText)
        let prefix = structure.quotePrefix + structure.indent
        // A blank line inside a quote keeps its ">" so the block stays in the quote
        let separator = structure.quotePrefix.trimmingCharacters(in: .whitespaces)

        let (blockText, caretOffset) = template(kind, calloutType: calloutType, imageAlt: imageAlt, imageURL: imageURL, prefix: prefix)

        let replacesLine = isBlank(lineText) || (structure.content.trimmingCharacters(in: .whitespaces).isEmpty && !isHeading(structure))
        let target: NSRange
        var leading = ""
        if replacesLine {
            target = NSRange(location: lineStart, length: contentsEnd - lineStart)
            if lineStart > 0, !isBlank(line(before: lineStart, in: ns)) { leading = separator + "\n" }
        } else {
            // Below the line, after a blank one
            target = NSRange(location: contentsEnd, length: 0)
            leading = "\n" + separator + "\n"
        }
        // The line after the target, if any: a blank one already separates the block
        var trailing = ""
        if lineEnd < ns.length {
            var nextEnd = 0, nextContentsEnd = 0
            ns.getLineStart(nil, end: &nextEnd, contentsEnd: &nextContentsEnd, for: NSRange(location: lineEnd, length: 0))
            let next = ns.substring(with: NSRange(location: lineEnd, length: nextContentsEnd - lineEnd))
            if !isBlank(next) { trailing = "\n" + separator }
        }

        let inserted = leading + blockText + trailing
        let edited = ns.replacingCharacters(in: target, with: inserted)
        let caret = target.location + (leading as NSString).length + caretOffset
        return MarkdownEdit(text: edited, selection: NSRange(location: caret, length: 0))
    }

    /// Inserts a linked list of the document's headings at `selection`, separated by blank lines.
    /// Returns `nil` when the document has no headings to list.
    static func insertTableOfContents(
        text: String,
        selection: NSRange,
        flavor: MarkdownFlavor = .github
    ) -> MarkdownEdit? {
        let document = MarkdownFormatting(text: text, flavor: flavor).document
        let toc = MarkdownOutline(document: document).tableOfContents()
        guard !toc.isEmpty else { return nil }
        let ns = text as NSString
        var bounded = selection
        if NSMaxRange(bounded) > ns.length {
            bounded = NSRange(location: ns.length, length: 0)
        }
        let before = ns.substring(to: bounded.location)
        let after = ns.substring(from: NSMaxRange(bounded))
        let leading = before.isEmpty || before.hasSuffix("\n\n") ? "" : (before.hasSuffix("\n") ? "\n" : "\n\n")
        let trailing = after.hasPrefix("\n\n") ? "" : (after.hasPrefix("\n") || after.isEmpty ? "\n" : "\n\n")
        let inserted = leading + toc + trailing
        let newText = ns.replacingCharacters(in: bounded, with: inserted)
        let caret = bounded.location + (leading as NSString).length + (toc as NSString).length
        return MarkdownEdit(text: newText, selection: NSRange(location: caret, length: 0))
    }

    /// The block's Markdown, each line starting with `prefix`, and the caret's offset in it.
    private static func template(
        _ kind: BlockInsertKind,
        calloutType: AlertType = .note,
        imageAlt: String = "Image",
        imageURL: String = "",
        prefix: String
    ) -> (text: String, caret: Int) {
        func length(_ string: String) -> Int { (string as NSString).length }
        switch kind {
        case .table:
            let header = prefix + "| Column 1 | Column 2 |"
            let separator = prefix + "| --- | --- |"
            let row = prefix + "|  |  |"
            return ("\(header)\n\(separator)\n\(row)", length(header + "\n" + separator + "\n" + prefix + "| "))
        case .callout:
            let marker = calloutType.rawValue.uppercased()
            let open = prefix + "> [!\(marker)]\n" + prefix + "> "
            return (open, length(open))
        case .codeBlock:
            let open = prefix + "```\n" + prefix
            return (open + "\n" + prefix + "```", length(open))
        case .math:
            let open = prefix + "$$\n" + prefix
            return (open + "\n" + prefix + "$$", length(open))
        case .mermaid:
            let open = prefix + "```mermaid\n" + prefix + "graph TD\n" + prefix + "    "
            return (open + "\n" + prefix + "```", length(open))
        case .image:
            let alt = imageAlt.isEmpty ? "Image" : imageAlt
            let markdown = prefix + "![\(alt)](\(imageURL))"
            let caret = imageURL.isEmpty ? length(prefix + "![\(alt)](") : length(markdown)
            return (markdown, caret)
        case .divider:
            // A thematic break, with the caret on the line below it so typing goes on under the rule.
            // The blank line `insertBlock` keeps above it stops `---` turning the text above into a heading.
            let rule = prefix + "---\n" + prefix
            return (rule, length(rule))
        }
    }

    /// Blank, or only a quote marker: a line that already separates blocks.
    private static func isBlank(_ line: String) -> Bool {
        let structure = MarkdownFormatting.structure(of: line)
        return structure.marker.trimmingCharacters(in: .whitespaces).isEmpty
            && structure.content.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func isHeading(_ structure: MarkdownFormatting.LineStructure) -> Bool {
        if case .heading = structure.format { return true }
        return false
    }

    /// The line ending just before `lineStart`.
    private static func line(before lineStart: Int, in ns: NSString) -> String {
        let previous = ns.lineRange(for: NSRange(location: lineStart - 1, length: 0))
        return ns.substring(with: previous).trimmingCharacters(in: .newlines)
    }
}

/// The insert panel shown in place of the keyboard (on iPhone and iPad alike), matching
/// FormatPanel's glass background styling (`.ultraThinMaterial`).
public struct InsertPanelView: View {
    public let onSelect: (BlockInsertKind) -> Void
    public let onSelectCallout: (AlertType) -> Void
    public let onSelectImageSource: (ImageInsertSource) -> Void
    public let close: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The icon's square, growing with the titles' text size.
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 28

    /// Two columns, or one at accessibility text sizes, where two leave no room for the titles.
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    public init(
        onSelect: @escaping (BlockInsertKind) -> Void = { _ in },
        onSelectCallout: @escaping (AlertType) -> Void = { _ in },
        onSelectImageSource: @escaping (ImageInsertSource) -> Void = { _ in },
        close: @escaping () -> Void = {}
    ) {
        self.onSelect = onSelect
        self.onSelectCallout = onSelectCallout
        self.onSelectImageSource = onSelectImageSource
        self.close = close
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Insert")
                    .font(.headline)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Close Insert Panel")
            }

            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(BlockInsertKind.allCases) { kind in
                        gridTile(for: kind)
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private func gridTile(for kind: BlockInsertKind) -> some View {
        switch kind {
        case .callout:
            Menu {
                ForEach(AlertType.allCases, id: \.self) { alertType in
                    Button {
                        onSelectCallout(alertType)
                    } label: {
                        Label(alertType.title, systemImage: alertType.symbolName)
                    }
                }
            } label: {
                tileLabel(for: kind)
            } primaryAction: {
                onSelect(.callout)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(kind.title)
        case .image:
            Menu {
                ForEach(ImageInsertSource.allCases) { source in
                    Button {
                        onSelectImageSource(source)
                    } label: {
                        Label(source.title, systemImage: source.symbolName)
                    }
                }
            } label: {
                tileLabel(for: kind)
            } primaryAction: {
                onSelect(.image)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(kind.title)
        default:
            Button {
                onSelect(kind)
            } label: {
                tileLabel(for: kind)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(kind.title)
        }
    }

    private func tileLabel(for kind: BlockInsertKind) -> some View {
        HStack(spacing: 10) {
            Image(systemName: kind.symbolName)
                .font(.title3.weight(.medium))
                .frame(width: iconSize, height: iconSize)
                .foregroundStyle(Color.accentColor)
            // At iPhone width a title such as "Code Block" doesn't fit on one
            // line: it wraps to a second, and shrinks a little beyond that
            Text(kind.title)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 48)
    }
}

// MARK: - Previews

#Preview("Insert Panel - iPhone Light") {
    InsertPanelView()
        .frame(width: 393, height: 260)
        .preferredColorScheme(.light)
}

#Preview("Insert Panel - iPhone Dark") {
    InsertPanelView()
        .frame(width: 393, height: 260)
        .preferredColorScheme(.dark)
}

#Preview("Insert Panel - iPad Light") {
    InsertPanelView()
        .frame(width: 360, height: 260)
        .preferredColorScheme(.light)
}

#Preview("Insert Panel - iPad Dark") {
    InsertPanelView()
        .frame(width: 360, height: 260)
        .preferredColorScheme(.dark)
}

#Preview("Insert Panel - Narrow iPhone") {
    InsertPanelView()
        .frame(width: 320, height: 260)
}

#Preview("Insert Panel - Large Text", traits: .fixedLayout(width: 393, height: 300)) {
    InsertPanelView()
        .dynamicTypeSize(.xxxLarge)
}

#Preview("Insert Panel - Accessibility Text", traits: .fixedLayout(width: 393, height: 300)) {
    InsertPanelView()
        .dynamicTypeSize(.accessibility3)
}
#endif
