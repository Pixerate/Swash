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

/// Active page within the Insert panel.
public enum InsertPanelPage: Equatable, Sendable {
    case grid
    case calloutSubmenu
    case imageSubmenu
}

/// Keyboard navigation state for `InsertPanelView`.
@MainActor
@Observable
public final class InsertPanelNavigator {
    public var page: InsertPanelPage
    public var selectedGridIndex: Int?
    public var selectedSubmenuIndex: Int
    public var columnCount: Int

    nonisolated deinit {} // Avoids swift_task_deinitOnExecutorImpl crash on iOS 26.3 simulator (GOTCHAS)

    public init(
        page: InsertPanelPage = .grid,
        selectedGridIndex: Int? = nil,
        selectedSubmenuIndex: Int = 0,
        columnCount: Int = 2
    ) {
        self.page = page
        self.selectedGridIndex = selectedGridIndex
        self.selectedSubmenuIndex = selectedSubmenuIndex
        self.columnCount = max(1, columnCount)
    }

    public var selectedKind: BlockInsertKind? {
        guard let index = selectedGridIndex,
              BlockInsertKind.allCases.indices.contains(index) else { return nil }
        return BlockInsertKind.allCases[index]
    }

    public var selectedCalloutType: AlertType? {
        guard page == .calloutSubmenu,
              AlertType.allCases.indices.contains(selectedSubmenuIndex) else { return nil }
        return AlertType.allCases[selectedSubmenuIndex]
    }

    public var selectedImageSource: ImageInsertSource? {
        guard page == .imageSubmenu,
              ImageInsertSource.allCases.indices.contains(selectedSubmenuIndex) else { return nil }
        return ImageInsertSource.allCases[selectedSubmenuIndex]
    }

    public func moveUp() {
        switch page {
        case .grid:
            guard let index = selectedGridIndex else {
                selectedGridIndex = 0
                return
            }
            let count = BlockInsertKind.allCases.count
            let cols = max(1, columnCount)
            if index - cols >= 0 {
                selectedGridIndex = index - cols
            } else {
                let col = index % cols
                var target = ((count - 1) / cols) * cols + col
                if target >= count { target -= cols }
                selectedGridIndex = target
            }
        case .calloutSubmenu, .imageSubmenu:
            let count = submenuCount
            guard count > 0 else { return }
            selectedSubmenuIndex = (selectedSubmenuIndex - 1 + count) % count
        }
    }

    public func moveDown() {
        switch page {
        case .grid:
            guard let index = selectedGridIndex else {
                selectedGridIndex = 0
                return
            }
            let count = BlockInsertKind.allCases.count
            let cols = max(1, columnCount)
            selectedGridIndex = index + cols < count ? index + cols : index % cols
        case .calloutSubmenu, .imageSubmenu:
            let count = submenuCount
            guard count > 0 else { return }
            selectedSubmenuIndex = (selectedSubmenuIndex + 1) % count
        }
    }

    public func moveLeft() {
        switch page {
        case .grid:
            guard let index = selectedGridIndex else {
                selectedGridIndex = 0
                return
            }
            let count = BlockInsertKind.allCases.count
            selectedGridIndex = (index - 1 + count) % count
        case .calloutSubmenu, .imageSubmenu:
            page = .grid
        }
    }

    public func moveRight() {
        switch page {
        case .grid:
            guard let index = selectedGridIndex else {
                selectedGridIndex = 0
                return
            }
            let count = BlockInsertKind.allCases.count
            selectedGridIndex = (index + 1) % count
        case .calloutSubmenu, .imageSubmenu:
            break
        }
    }

    public func confirm(
        onSelect: (BlockInsertKind) -> Void,
        onSelectCallout: (AlertType) -> Void,
        onSelectImageSource: (ImageInsertSource) -> Void
    ) {
        switch page {
        case .grid:
            guard let kind = selectedKind else { return }
            switch kind {
            case .callout:
                page = .calloutSubmenu
                selectedSubmenuIndex = 0
            case .image:
                page = .imageSubmenu
                selectedSubmenuIndex = 0
            default:
                onSelect(kind)
            }
        case .calloutSubmenu:
            if let alertType = selectedCalloutType {
                onSelectCallout(alertType)
            }
        case .imageSubmenu:
            if let source = selectedImageSource {
                onSelectImageSource(source)
            }
        }
    }

    /// Returns `true` when Escape backed out of a submenu, or `false` when already on the root grid.
    @discardableResult
    public func handleEscape() -> Bool {
        guard page != .grid else { return false }
        page = .grid
        return true
    }

    private var submenuCount: Int {
        switch page {
        case .grid: return 0
        case .calloutSubmenu: return AlertType.allCases.count
        case .imageSubmenu: return ImageInsertSource.allCases.count
        }
    }
}

/// The insert panel shown in place of the keyboard (on iPhone and iPad alike), matching
/// FormatPanel's glass background styling (`.ultraThinMaterial`).
public struct InsertPanelView: View {
    public let navigator: InsertPanelNavigator
    public let onSelect: (BlockInsertKind) -> Void
    public let onSelectCallout: (AlertType) -> Void
    public let onSelectImageSource: (ImageInsertSource) -> Void
    public let close: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    /// The icon's square, growing with the titles' text size.
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 28

    /// Two columns, or one at accessibility text sizes, where two leave no room for the titles.
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    public init(
        navigator: InsertPanelNavigator? = nil,
        onSelect: @escaping (BlockInsertKind) -> Void = { _ in },
        onSelectCallout: @escaping (AlertType) -> Void = { _ in },
        onSelectImageSource: @escaping (ImageInsertSource) -> Void = { _ in },
        close: @escaping () -> Void = {}
    ) {
        self.navigator = navigator ?? InsertPanelNavigator()
        self.onSelect = onSelect
        self.onSelectCallout = onSelectCallout
        self.onSelectImageSource = onSelectImageSource
        self.close = close
    }

    private var headerTitle: String {
        switch navigator.page {
        case .grid: return "Insert"
        case .calloutSubmenu: return "Callout"
        case .imageSubmenu: return "Image"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if navigator.page != .grid {
                    Button {
                        navigator.page = .grid
                    } label: {
                        Image(systemName: "chevron.left")
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Back to Insert Grid")
                }
                Text(headerTitle)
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

            ScrollViewReader { proxy in
                ScrollView {
                    switch navigator.page {
                    case .grid:
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(Array(BlockInsertKind.allCases.enumerated()), id: \.element) { index, kind in
                                gridTile(for: kind, isKeyboardSelected: navigator.selectedGridIndex == index)
                                    .id(kind)
                            }
                        }
                        .padding(2)
                        .padding(.bottom, 12)
                    case .calloutSubmenu:
                        VStack(spacing: 6) {
                            ForEach(Array(AlertType.allCases.enumerated()), id: \.element) { index, alertType in
                                submenuRow(
                                    title: alertType.title,
                                    symbolName: alertType.symbolName,
                                    isKeyboardSelected: navigator.selectedSubmenuIndex == index
                                ) {
                                    onSelectCallout(alertType)
                                }
                                .id(index)
                            }
                        }
                        .padding(2)
                        .padding(.bottom, 12)
                    case .imageSubmenu:
                        VStack(spacing: 6) {
                            ForEach(Array(ImageInsertSource.allCases.enumerated()), id: \.element) { index, source in
                                submenuRow(
                                    title: source.title,
                                    symbolName: source.symbolName,
                                    isKeyboardSelected: navigator.selectedSubmenuIndex == index
                                ) {
                                    onSelectImageSource(source)
                                }
                                .id(index)
                            }
                        }
                        .padding(2)
                        .padding(.bottom, 12)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: navigator.selectedGridIndex) { _, newValue in
                    guard navigator.page == .grid,
                          let index = newValue,
                          BlockInsertKind.allCases.indices.contains(index) else { return }
                    proxy.scrollTo(BlockInsertKind.allCases[index], anchor: .center)
                }
                .onChange(of: navigator.selectedSubmenuIndex) { _, newValue in
                    guard navigator.page != .grid else { return }
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .background(.ultraThinMaterial)
        .onAppear {
            navigator.columnCount = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        }
        .onChange(of: dynamicTypeSize) { _, newValue in
            navigator.columnCount = newValue.isAccessibilitySize ? 1 : 2
        }
    }

    @ViewBuilder
    private func gridTile(for kind: BlockInsertKind, isKeyboardSelected: Bool) -> some View {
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
            .modifier(KeyboardSelectionModifier(isSelected: isKeyboardSelected, highContrast: colorSchemeContrast == .increased))
            .accessibilityLabel(kind.title)
            .accessibilityAddTraits(isKeyboardSelected ? .isSelected : [])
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
            .modifier(KeyboardSelectionModifier(isSelected: isKeyboardSelected, highContrast: colorSchemeContrast == .increased))
            .accessibilityLabel(kind.title)
            .accessibilityAddTraits(isKeyboardSelected ? .isSelected : [])
        default:
            Button {
                onSelect(kind)
            } label: {
                tileLabel(for: kind)
            }
            .buttonStyle(.glass)
            .modifier(KeyboardSelectionModifier(isSelected: isKeyboardSelected, highContrast: colorSchemeContrast == .increased))
            .accessibilityLabel(kind.title)
            .accessibilityAddTraits(isKeyboardSelected ? .isSelected : [])
        }
    }

    private func submenuRow(
        title: String,
        symbolName: String,
        isKeyboardSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbolName)
                    .font(.body.weight(.medium))
                    .frame(width: iconSize, height: iconSize)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)
        .modifier(KeyboardSelectionModifier(isSelected: isKeyboardSelected, highContrast: colorSchemeContrast == .increased))
        .accessibilityLabel(title)
        .accessibilityAddTraits(isKeyboardSelected ? .isSelected : [])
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

private struct KeyboardSelectionModifier: ViewModifier {
    let isSelected: Bool
    let highContrast: Bool

    func body(content: Content) -> some View {
        if isSelected {
            content
                .background(
                    Capsule()
                        .fill(Color.accentColor.opacity(highContrast ? 0.28 : 0.16))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.accentColor, lineWidth: highContrast ? 2.5 : 2)
                )
        } else {
            content
        }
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

#Preview("Insert Panel - Keyboard Selected") {
    @Previewable @State var navigator = InsertPanelNavigator(selectedGridIndex: 0)
    InsertPanelView(navigator: navigator)
        .frame(width: 393, height: 260)
}

#Preview("Insert Panel - Callout Submenu") {
    @Previewable @State var navigator = InsertPanelNavigator(page: .calloutSubmenu, selectedGridIndex: 1, selectedSubmenuIndex: 0)
    InsertPanelView(navigator: navigator)
        .frame(width: 393, height: 260)
}

#Preview("Insert Panel - Image Submenu") {
    @Previewable @State var navigator = InsertPanelNavigator(page: .imageSubmenu, selectedGridIndex: 5, selectedSubmenuIndex: 0)
    InsertPanelView(navigator: navigator)
        .frame(width: 393, height: 260)
}
#endif
