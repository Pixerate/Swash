//
//  BlockConfigurationWizard.swift
//  Swash
//
//  Configuration models, Markdown generators, and interactive SwiftUI wizards
//  for complex block insertions (tables, callouts, and fenced code blocks).
//

import SwiftUI
import PixerateMarkdown

// MARK: - Configuration Models

/// Interactive configuration for inserting a Markdown table.
public struct TableConfiguration: Equatable, Sendable {
    public static let columnRange = 1...8
    public static let rowRange = 1...12

    public var columns: Int
    public var rows: Int
    public var includeHeaders: Bool
    public var alignment: TableAlignment

    public init(
        columns: Int = 3,
        rows: Int = 2,
        includeHeaders: Bool = true,
        alignment: TableAlignment = .defaultAlignment
    ) {
        self.columns = min(max(columns, Self.columnRange.lowerBound), Self.columnRange.upperBound)
        self.rows = min(max(rows, Self.rowRange.lowerBound), Self.rowRange.upperBound)
        self.includeHeaders = includeHeaders
        self.alignment = alignment
    }

    /// Generates the GFM table Markdown and the UTF-16 caret offset within it.
    public func markdownAndCaretOffset(prefix: String = "") -> (text: String, caret: Int) {
        let cols = min(max(columns, Self.columnRange.lowerBound), Self.columnRange.upperBound)
        let dataRows = min(max(rows, Self.rowRange.lowerBound), Self.rowRange.upperBound)

        let headerCells: [String] = includeHeaders
            ? (1...cols).map { "Column \($0)" }
            : Array(repeating: "", count: cols)
        let headerLine = prefix + "| " + headerCells.joined(separator: " | ") + " |"

        let separatorCell: String
        switch alignment {
        case .defaultAlignment: separatorCell = "---"
        case .left: separatorCell = ":---"
        case .center: separatorCell = ":---:"
        case .right: separatorCell = "---:"
        }
        let separatorLine = prefix + "| " + Array(repeating: separatorCell, count: cols).joined(separator: " | ") + " |"

        let emptyRow = prefix + "| " + Array(repeating: "", count: cols).joined(separator: " | ") + " |"
        let bodyLines = Array(repeating: emptyRow, count: dataRows)
        let allLines = [headerLine, separatorLine] + bodyLines
        let fullText = allLines.joined(separator: "\n")

        let caretPrefix: String
        if includeHeaders {
            caretPrefix = headerLine + "\n" + separatorLine + "\n" + prefix + "| "
        } else {
            caretPrefix = prefix + "| "
        }
        return (fullText, (caretPrefix as NSString).length)
    }
}

/// Interactive configuration for inserting a GitHub-style callout (admonition).
public struct CalloutConfiguration: Equatable, Sendable {
    public var alertType: AlertType
    public var bodyText: String

    public init(alertType: AlertType = .note, bodyText: String = "") {
        self.alertType = alertType
        self.bodyText = bodyText
    }

    /// Generates the callout Markdown and the UTF-16 caret offset within it.
    public func markdownAndCaretOffset(prefix: String = "") -> (text: String, caret: Int) {
        let marker = alertType.rawValue.uppercased()
        let header = prefix + "> [!\(marker)]"
        let trimmedBody = bodyText.trimmingCharacters(in: .newlines)
        if trimmedBody.isEmpty {
            let open = header + "\n" + prefix + "> "
            return (open, (open as NSString).length)
        }
        let bodyLines = trimmedBody
            .components(separatedBy: .newlines)
            .map { line in
                line.isEmpty ? prefix + ">" : prefix + "> " + line
            }
        let full = ([header] + bodyLines).joined(separator: "\n")
        return (full, (full as NSString).length)
    }
}

/// Interactive configuration for inserting a fenced code block.
public struct CodeBlockConfiguration: Equatable, Sendable {
    public var language: String

    public init(language: String = "") {
        self.language = language
    }

    /// Generates the fenced code block Markdown and the UTF-16 caret offset within it.
    public func markdownAndCaretOffset(prefix: String = "", continuation: String? = nil) -> (text: String, caret: Int) {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let cont = continuation ?? prefix
        let open = prefix + "```" + trimmed + "\n" + cont
        let full = open + "\n" + cont + "```"
        return (full, (open as NSString).length)
    }
}

/// Complex block types that support an interactive configuration wizard.
public enum BlockWizardKind: String, Identifiable, Sendable {
    case table
    case callout
    case codeBlock

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .table: return "Insert Table"
        case .callout: return "Insert Callout"
        case .codeBlock: return "Insert Code Block"
        }
    }
}

// MARK: - MarkdownEditingCommands Support

extension MarkdownEditingCommands {
    /// Inserts a configured table at the line holding `location`, preserving quote/indent prefixes
    /// and ensuring blank-line separation from surrounding paragraphs.
    static func insertConfiguredTable(
        _ config: TableConfiguration,
        text: String,
        at location: Int
    ) -> MarkdownEdit {
        insertConfiguredBlock(text: text, at: location) { prefix in
            config.markdownAndCaretOffset(prefix: prefix)
        }
    }

    /// Inserts a configured callout at the line holding `location`.
    static func insertConfiguredCallout(
        _ config: CalloutConfiguration,
        text: String,
        at location: Int
    ) -> MarkdownEdit {
        insertConfiguredBlock(text: text, at: location) { prefix in
            config.markdownAndCaretOffset(prefix: prefix)
        }
    }

    /// Inserts a configured code block at the line holding `location`.
    static func insertConfiguredCodeBlock(
        _ config: CodeBlockConfiguration,
        text: String,
        at location: Int
    ) -> MarkdownEdit {
        insertConfiguredBlock(text: text, at: location) { prefix in
            config.markdownAndCaretOffset(prefix: prefix)
        }
    }

    /// Replaces the line holding the "/" at `slashLocation` with a configured table.
    static func insertConfiguredTable(
        _ config: TableConfiguration,
        text: String,
        slashLocation: Int
    ) -> MarkdownEdit? {
        insertConfiguredSlashBlock(text: text, slashLocation: slashLocation) { prefix, continuation in
            let (blockText, caret) = config.markdownAndCaretOffset(prefix: prefix)
            return (blockText + "\n\n" + continuation, caret)
        }
    }

    /// Replaces the line holding the "/" at `slashLocation` with a configured callout.
    static func insertConfiguredCallout(
        _ config: CalloutConfiguration,
        text: String,
        slashLocation: Int
    ) -> MarkdownEdit? {
        insertConfiguredSlashBlock(text: text, slashLocation: slashLocation) { prefix, _ in
            config.markdownAndCaretOffset(prefix: prefix)
        }
    }

    /// Replaces the line holding the "/" at `slashLocation` with a configured code block.
    static func insertConfiguredCodeBlock(
        _ config: CodeBlockConfiguration,
        text: String,
        slashLocation: Int
    ) -> MarkdownEdit? {
        insertConfiguredSlashBlock(text: text, slashLocation: slashLocation) { prefix, continuation in
            config.markdownAndCaretOffset(prefix: prefix, continuation: continuation)
        }
    }

    private static func insertConfiguredBlock(
        text: String,
        at location: Int,
        build: (String) -> (text: String, caret: Int)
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
        let separator = structure.quotePrefix.trimmingCharacters(in: .whitespaces)

        let (blockText, caretOffset) = build(prefix)

        let isHeading: Bool
        if case .heading = structure.format { isHeading = true } else { isHeading = false }
        let replacesLine = isWizardBlankLine(lineText) || (structure.content.trimmingCharacters(in: .whitespaces).isEmpty && !isHeading)

        let target: NSRange
        var leading = ""
        if replacesLine {
            target = NSRange(location: lineStart, length: contentsEnd - lineStart)
            if lineStart > 0 {
                let prevRange = ns.lineRange(for: NSRange(location: lineStart - 1, length: 0))
                let prevLine = ns.substring(with: prevRange).trimmingCharacters(in: .newlines)
                if !isWizardBlankLine(prevLine) {
                    leading = separator + "\n"
                }
            }
        } else {
            target = NSRange(location: contentsEnd, length: 0)
            leading = "\n" + separator + "\n"
        }

        var trailing = ""
        if lineEnd < ns.length {
            var nextEnd = 0
            var nextContentsEnd = 0
            ns.getLineStart(nil, end: &nextEnd, contentsEnd: &nextContentsEnd, for: NSRange(location: lineEnd, length: 0))
            let nextLine = ns.substring(with: NSRange(location: lineEnd, length: nextContentsEnd - lineEnd))
            if !isWizardBlankLine(nextLine) {
                trailing = "\n" + separator
            }
        }

        let inserted = leading + blockText + trailing
        let edited = ns.replacingCharacters(in: target, with: inserted)
        let caret = target.location + (leading as NSString).length + caretOffset
        return MarkdownEdit(text: edited, selection: NSRange(location: caret, length: 0))
    }

    private static func insertConfiguredSlashBlock(
        text: String,
        slashLocation: Int,
        build: (_ prefix: String, _ continuation: String) -> (text: String, caret: Int)
    ) -> MarkdownEdit? {
        let ns = text as NSString
        guard slashLocation >= 0, slashLocation < ns.length, ns.character(at: slashLocation) == 0x2F else { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: slashLocation, length: 0))
        var contentsEnd = 0
        ns.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: slashLocation, length: 0))
        let contentRange = NSRange(location: lineRange.location, length: contentsEnd - lineRange.location)
        let lineText = ns.substring(with: contentRange)
        let structure = MarkdownFormatting.structure(of: lineText)
        let prefix = structure.quotePrefix + structure.indent
        let trimmedQuote = structure.quotePrefix.trimmingCharacters(in: .whitespaces)
        let continuationPrefix = (structure.quotePrefix.isEmpty || trimmedQuote.isEmpty) ? "" : structure.quotePrefix
        let continuation = continuationPrefix + structure.indent

        let (blockText, caretOffset) = build(prefix, continuation)
        let edited = ns.replacingCharacters(in: contentRange, with: blockText)
        let caret = contentRange.location + caretOffset
        return MarkdownEdit(text: edited, selection: NSRange(location: caret, length: 0))
    }

    private static func isWizardBlankLine(_ line: String) -> Bool {
        let structure = MarkdownFormatting.structure(of: line)
        return structure.marker.trimmingCharacters(in: .whitespaces).isEmpty
            && structure.content.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

// MARK: - SwiftUI Configuration Wizard

/// Interactive configuration sheet/popover for complex block insertions.
public struct BlockConfigurationWizardView: View {
    public let kind: BlockWizardKind
    public let onInsertTable: (TableConfiguration) -> Void
    public let onInsertCallout: (CalloutConfiguration) -> Void
    public let onInsertCodeBlock: (CodeBlockConfiguration) -> Void
    public let onCancel: () -> Void

    @State private var tableConfig = TableConfiguration()
    @State private var calloutConfig = CalloutConfiguration()
    @State private var codeBlockConfig = CodeBlockConfiguration()

    public init(
        kind: BlockWizardKind,
        onInsertTable: @escaping (TableConfiguration) -> Void = { _ in },
        onInsertCallout: @escaping (CalloutConfiguration) -> Void = { _ in },
        onInsertCodeBlock: @escaping (CodeBlockConfiguration) -> Void = { _ in },
        onCancel: @escaping () -> Void = {}
    ) {
        self.kind = kind
        self.onInsertTable = onInsertTable
        self.onInsertCallout = onInsertCallout
        self.onInsertCodeBlock = onInsertCodeBlock
        self.onCancel = onCancel
    }

    public var body: some View {
        #if os(iOS)
        NavigationStack {
            ScrollView {
                wizardContent
                    .padding(16)
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insert", action: commitInsert)
                        .fontWeight(.semibold)
                }
            }
        }
        #else
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(kind.title)
                    .font(.headline)
                Spacer()
            }
            wizardContent
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Insert", action: commitInsert)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 340)
        #endif
    }

    @ViewBuilder
    private var wizardContent: some View {
        switch kind {
        case .table:
            TableConfigurationWizardBody(config: $tableConfig)
        case .callout:
            CalloutConfigurationWizardBody(config: $calloutConfig)
        case .codeBlock:
            CodeBlockConfigurationWizardBody(config: $codeBlockConfig)
        }
    }

    private func commitInsert() {
        switch kind {
        case .table:
            onInsertTable(tableConfig)
        case .callout:
            onInsertCallout(calloutConfig)
        case .codeBlock:
            onInsertCodeBlock(codeBlockConfig)
        }
    }
}

// MARK: - Table Wizard Body

private struct TableConfigurationWizardBody: View {
    @Binding var config: TableConfiguration

    private var alignmentLabel: String {
        switch config.alignment {
        case .defaultAlignment: return "Default"
        case .left: return "Left"
        case .center: return "Center"
        case .right: return "Right"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 10) {
                Stepper(value: $config.columns, in: TableConfiguration.columnRange) {
                    HStack {
                        Label("Columns", systemImage: "rectangle.split.3x1")
                        Spacer()
                        Text("\(config.columns)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .accessibilityLabel("Columns: \(config.columns)")

                Stepper(value: $config.rows, in: TableConfiguration.rowRange) {
                    HStack {
                        Label("Rows", systemImage: "rectangle.split.1x2")
                        Spacer()
                        Text("\(config.rows)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .accessibilityLabel("Rows: \(config.rows)")

                Toggle(isOn: $config.includeHeaders) {
                    Label("Include Header Titles", systemImage: "textformat")
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 8) {
                Text("Alignment")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Picker("Alignment", selection: $config.alignment) {
                    Text("Default").tag(TableAlignment.defaultAlignment)
                    Text("Left").tag(TableAlignment.left)
                    Text("Center").tag(TableAlignment.center)
                    Text("Right").tag(TableAlignment.right)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Preview")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(config.columns) × \(config.rows) (\(alignmentLabel))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                tableGridPreview
            }

            markdownPreviewBox(config.markdownAndCaretOffset().text)
        }
    }

    private var tableGridPreview: some View {
        let previewRows = min(config.rows, 5)
        let previewCols = min(config.columns, 6)
        return VStack(spacing: 2) {
            // Header row
            HStack(spacing: 2) {
                ForEach(0..<previewCols, id: \.self) { col in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(config.includeHeaders ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.14))
                        .frame(height: 20)
                        .overlay {
                            if config.includeHeaders {
                                Text("C\(col + 1)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                }
            }
            // Body rows
            ForEach(0..<previewRows, id: \.self) { _ in
                HStack(spacing: 2) {
                    ForEach(0..<previewCols, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.secondary.opacity(0.12))
                            .frame(height: 16)
                    }
                }
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Callout Wizard Body

private struct CalloutConfigurationWizardBody: View {
    @Binding var config: CalloutConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Admonition Type")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                VStack(spacing: 6) {
                    ForEach(AlertType.allCases, id: \.self) { type in
                        calloutOptionRow(for: type)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Initial Text (Optional)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Add callout content…", text: $config.bodyText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...4)
            }

            markdownPreviewBox(config.markdownAndCaretOffset().text)
        }
    }

    private func calloutOptionRow(for type: AlertType) -> some View {
        let isSelected = config.alertType == type
        let tint = calloutColor(for: type)
        return Button {
            config.alertType = type
        } label: {
            HStack(spacing: 10) {
                Image(systemName: type.symbolName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 22)
                Text(type.title)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(tint)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? tint.opacity(0.14) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? tint.opacity(0.6) : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func calloutColor(for type: AlertType) -> Color {
        switch type {
        case .note: return .blue
        case .tip: return .green
        case .important: return .purple
        case .warning: return .orange
        case .caution: return .red
        }
    }
}

// MARK: - Code Block Wizard Body

private struct CodeBlockConfigurationWizardBody: View {
    @Binding var config: CodeBlockConfiguration

    private let quickLanguages = ["", "swift", "python", "javascript", "typescript", "json", "bash", "html", "css", "sql"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Language")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Plain text (leave empty) or language…", text: $config.language)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                ForEach(quickLanguages, id: \.self) { lang in
                    let isSelected = config.language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lang
                    Button {
                        config.language = lang
                    } label: {
                        Text(lang.isEmpty ? "Plain" : lang)
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1))
                            )
                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            markdownPreviewBox(config.markdownAndCaretOffset().text)
        }
    }
}

// MARK: - Shared Preview Helper

private func markdownPreviewBox(_ markdown: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text("Markdown")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        ScrollView(.horizontal, showsIndicators: false) {
            Text(markdown)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Previews

#Preview("Table Wizard") {
    BlockConfigurationWizardView(kind: .table)
}

#Preview("Callout Wizard") {
    BlockConfigurationWizardView(kind: .callout)
}

#Preview("Code Block Wizard") {
    BlockConfigurationWizardView(kind: .codeBlock)
}
