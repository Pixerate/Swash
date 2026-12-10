//
//  DocumentToolbar.swift
//  Swash
//
//  Customizable toolbar items for the macOS document window (ContentView,
//  .toolbar(id: "mainToolbar")). Every item stays declared unconditionally so
//  Customize Toolbar always offers the full set and transitioning from reading to
//  writing never reshuffles the bar. All but Find are opt-in (.defaultCustomization(.hidden)).
//

#if os(macOS)
import SwiftUI
import PixerateMarkdown

/// Writing aids and Writing Partner Edits toolbar items.
struct WritingAidsToolbarContent: CustomizableToolbarContent {
    @Binding var focusMode: Bool
    @Binding var typewriterScrolling: Bool
    let canEdit: Bool
    let onToggleDistractionFree: () -> Void
    let onShowPartnerEdits: () -> Void

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "focusMode", placement: .primaryAction) {
            Toggle(isOn: $focusMode) {
                Label("Focus Mode", systemImage: "viewfinder")
            }
            .help("Dim everything outside the current paragraph or sentence (⇧⌘D)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "typewriterScrolling", placement: .primaryAction) {
            Toggle(isOn: $typewriterScrolling) {
                Label("Typewriter", systemImage: "arrow.up.and.down.text.horizontal")
            }
            .help("Keep the line you’re editing centred (⌃⌘T)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "distractionFree", placement: .primaryAction) {
            Button(action: onToggleDistractionFree) {
                Label("Distraction-Free", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help("Write in full screen without distractions (⌃⇧⌘F)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "writingPartnerEdits", placement: .primaryAction) {
            Button(action: onShowPartnerEdits) {
                Label("Partner Edits", systemImage: "square.3.layers.3d")
            }
            .help("Review edits made by the writing partner (⇧⌥⌘E)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)
    }
}

/// Find and Find & Replace toolbar items. Find turns into a search field in the toolbar (#394).
struct FindToolbarContent: CustomizableToolbarContent {
    let canEdit: Bool
    let distractionFree: Bool
    let inlineFind: InlineFindModel
    let onFind: (Bool) -> Void

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "find", placement: .primaryAction) {
            if #available(macOS 26.0, *) {
                InlineFindToolbarField(model: inlineFind, canReplace: canEdit, isDisabled: distractionFree)
            } else {
                // macOS 15 shows no search field, from the button or ⌘F (GOTCHAS #193): it opens
                // the find bar there instead. With no field on screen, ⌘F does too.
                Button { onFind(false) } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }
                .help("Find text in this document (⌘F)")
                .disabled(distractionFree)
            }
        }
        // In the default toolbar, at the trailing end as in Notes: clicking it opens the search
        // field in place (#394). Find & Replace stays opt-in; the field's menu offers it.

        ToolbarItem(id: "findAndReplace", placement: .primaryAction) {
            Button { onFind(true) } label: {
                Label("Find & Replace", systemImage: "text.magnifyingglass")
            }
            .help("Find and replace text in this document (⌥⌘F)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)
    }
}

/// Inline and heading formatting toolbar items.
struct FormatToolbarContent: CustomizableToolbarContent {
    let canEdit: Bool
    let flavor: MarkdownFlavor
    let onFormat: (FormatCommand) -> Void

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "bold", placement: .primaryAction) {
            Button { onFormat(.bold) } label: {
                Label("Bold", systemImage: "bold")
            }
            .help("Bold (⌘B)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "italic", placement: .primaryAction) {
            Button { onFormat(.italic) } label: {
                Label("Italic", systemImage: "italic")
            }
            .help("Italic (⌘I)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "link", placement: .primaryAction) {
            Button { onFormat(.link) } label: {
                Label("Link", systemImage: "link")
            }
            .help("Add or edit a link (⌘K)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "heading", placement: .primaryAction) {
            Menu {
                Button("Paragraph") { onFormat(.paragraph) }
                Divider()
                ForEach(1...6, id: \.self) { level in
                    Button("Heading \(level)") { onFormat(.heading(level)) }
                }
            } label: {
                Label("Heading", systemImage: "textformat.size")
            }
            .help("Change paragraph or heading level (⌥⌘0–6)")
            .disabled(!canEdit || flavor == .slack)
        }
        .defaultCustomization(.hidden)
    }
}

/// Block insertion toolbar items (separate item per command).
struct InsertToolbarContent: CustomizableToolbarContent {
    let canEdit: Bool
    let flavor: MarkdownFlavor
    let onFormat: (FormatCommand) -> Void
    let onInsertImage: () -> Void

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "insertTable", placement: .primaryAction) {
            Button { onFormat(.table) } label: {
                Label("Table", systemImage: "tablecells")
            }
            .help("Insert a table")
            .disabled(!canEdit || flavor == .slack)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "insertImage", placement: .primaryAction) {
            Button(action: onInsertImage) {
                Label("Image", systemImage: "photo")
            }
            .help("Insert an image…")
            .disabled(!canEdit || flavor == .slack)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "insertCallout", placement: .primaryAction) {
            Menu {
                ForEach(AlertType.allCases, id: \.self) { type in
                    Button { onFormat(.callout(type)) } label: {
                        Label(type.title, systemImage: type.symbolName)
                    }
                }
                Divider()
                Button("Plain Quote") { onFormat(.callout(nil)) }
            } label: {
                Label("Callout", systemImage: "exclamationmark.bubble")
            }
            .help("Insert a callout or quote")
            .disabled(!canEdit || flavor == .slack)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "insertCodeBlock", placement: .primaryAction) {
            Button { onFormat(.codeBlock) } label: {
                Label("Code Block", systemImage: "curlybraces")
            }
            .help("Insert a code block (⌥⌘C)")
            .disabled(!canEdit)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "insertFootnote", placement: .primaryAction) {
            Button { onFormat(.footnote) } label: {
                Label("Footnote", systemImage: "textformat.superscript")
            }
            .help("Insert a footnote")
            .disabled(!canEdit || flavor == .slack)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "insertTableOfContents", placement: .primaryAction) {
            Button { onFormat(.tableOfContents) } label: {
                Label("Table of Contents", systemImage: "list.bullet.indent")
            }
            .help("Insert a table of contents")
            .disabled(!canEdit || flavor == .slack)
        }
        .defaultCustomization(.hidden)
    }
}

/// Export, Print, and Copy As toolbar items.
struct ExportToolbarContent: CustomizableToolbarContent {
    let distractionFree: Bool
    let onExportPDF: () -> Void
    let onExportHTML: () -> Void
    let onPrint: () -> Void
    let onCopyRichText: () -> Void
    let onCopyHTML: () -> Void

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "exportPDF", placement: .primaryAction) {
            Button(action: onExportPDF) {
                Label("Export PDF", systemImage: "doc.richtext")
            }
            .help("Export as PDF…")
            .disabled(distractionFree)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "exportHTML", placement: .primaryAction) {
            Button(action: onExportHTML) {
                Label("Export HTML", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            .help("Export as HTML…")
            .disabled(distractionFree)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "print", placement: .primaryAction) {
            Button(action: onPrint) {
                Label("Print", systemImage: "printer")
            }
            .help("Print… (⌘P)")
            .disabled(distractionFree)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "copyRichText", placement: .primaryAction) {
            Button(action: onCopyRichText) {
                Label("Copy Rich Text", systemImage: "doc.on.clipboard")
            }
            .help("Copy as Rich Text")
            .disabled(distractionFree)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "copyHTML", placement: .primaryAction) {
            Button(action: onCopyHTML) {
                Label("Copy HTML", systemImage: "ellipsis.curlybraces")
            }
            .help("Copy as HTML")
            .disabled(distractionFree)
        }
        .defaultCustomization(.hidden)
    }
}

/// Document statistics and Markdown flavor toolbar items.
struct DocumentInfoToolbarContent: CustomizableToolbarContent {
    let isEditable: Bool
    let distractionFree: Bool
    let flavor: MarkdownFlavor
    let statistics: MarkdownStatistics
    let selectionStatistics: MarkdownStatistics?
    let onSelectFlavor: (MarkdownFlavor) -> Void
    @AppStorage("statusStatistic") private var statistic: StatusStatistic = .words

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "statistics", placement: .primaryAction) {
            Menu {
                Picker("Show", selection: $statistic) {
                    ForEach(StatusStatistic.allCases) { item in
                        Text("\(item.menuTitle): \(item.label(document: statistics, selection: selectionStatistics))")
                            .tag(item)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label {
                    Text(statistic.label(document: statistics, selection: selectionStatistics))
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "chart.bar.doc.horizontal")
                }
            }
            .help("Word count and reading time")
            .disabled(distractionFree)
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "markdownFlavor", placement: .primaryAction) {
            Menu {
                Picker("Markdown Flavor", selection: Binding(
                    get: { flavor },
                    set: { onSelectFlavor($0) }
                )) {
                    ForEach(MarkdownFlavor.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Markdown Flavor", systemImage: "textformat")
            }
            .help("Markdown flavor: \(flavor.displayName)")
            .disabled(!isEditable || distractionFree)
        }
        .defaultCustomization(.hidden)
    }
}

/// Composes all opt-in customizable toolbar groups so `ContentView` stays within `@ToolbarContentBuilder`'s arity limit.
struct DocumentCustomizableToolbarContent: CustomizableToolbarContent {
    @Binding var focusMode: Bool
    @Binding var typewriterScrolling: Bool
    let isEditable: Bool
    let canEdit: Bool
    let distractionFree: Bool
    let flavor: MarkdownFlavor
    let statistics: MarkdownStatistics
    let selectionStatistics: MarkdownStatistics?
    let onToggleDistractionFree: () -> Void
    let onShowPartnerEdits: () -> Void
    let inlineFind: InlineFindModel
    let onFind: (Bool) -> Void
    let onFormat: (FormatCommand) -> Void
    let onInsertImage: () -> Void
    let onExportPDF: () -> Void
    let onExportHTML: () -> Void
    let onPrint: () -> Void
    let onCopyRichText: () -> Void
    let onCopyHTML: () -> Void
    let onSelectFlavor: (MarkdownFlavor) -> Void

    var body: some CustomizableToolbarContent {
        WritingAidsToolbarContent(
            focusMode: $focusMode,
            typewriterScrolling: $typewriterScrolling,
            canEdit: canEdit,
            onToggleDistractionFree: onToggleDistractionFree,
            onShowPartnerEdits: onShowPartnerEdits
        )
        FindToolbarContent(
            canEdit: canEdit,
            distractionFree: distractionFree,
            inlineFind: inlineFind,
            onFind: onFind
        )
        FormatToolbarContent(
            canEdit: canEdit,
            flavor: flavor,
            onFormat: onFormat
        )
        InsertToolbarContent(
            canEdit: canEdit,
            flavor: flavor,
            onFormat: onFormat,
            onInsertImage: onInsertImage
        )
        ExportToolbarContent(
            distractionFree: distractionFree,
            onExportPDF: onExportPDF,
            onExportHTML: onExportHTML,
            onPrint: onPrint,
            onCopyRichText: onCopyRichText,
            onCopyHTML: onCopyHTML
        )
        DocumentInfoToolbarContent(
            isEditable: isEditable,
            distractionFree: distractionFree,
            flavor: flavor,
            statistics: statistics,
            selectionStatistics: selectionStatistics,
            onSelectFlavor: onSelectFlavor
        )
    }
}

// MARK: - Previews

private struct DocumentToolbarPreview: View {
    @Binding var focusMode: Bool
    @Binding var typewriterScrolling: Bool
    @Binding var flavor: MarkdownFlavor
    let isWriting: Bool

    private let sampleStats = MarkdownStatistics(text: String(repeating: "word ", count: 340))
    @State private var inlineFind = InlineFindModel()

    var body: some View {
        Text(isWriting ? "Writing mode (all items enabled)" : "Reading mode (writing items disabled)")
            .foregroundStyle(.secondary)
            .frame(width: 780, height: 120)
            .toolbar(id: "previewToolbar") {
                WritingAidsToolbarContent(
                    focusMode: $focusMode,
                    typewriterScrolling: $typewriterScrolling,
                    canEdit: isWriting,
                    onToggleDistractionFree: {},
                    onShowPartnerEdits: {}
                )
                FindToolbarContent(canEdit: isWriting, distractionFree: false, inlineFind: inlineFind, onFind: { _ in })
                FormatToolbarContent(canEdit: isWriting, flavor: flavor, onFormat: { _ in })
                InsertToolbarContent(canEdit: isWriting, flavor: flavor, onFormat: { _ in }, onInsertImage: {})
                ExportToolbarContent(distractionFree: false, onExportPDF: {}, onExportHTML: {}, onPrint: {}, onCopyRichText: {}, onCopyHTML: {})
                DocumentInfoToolbarContent(
                    isEditable: true,
                    distractionFree: false,
                    flavor: flavor,
                    statistics: sampleStats,
                    selectionStatistics: nil,
                    onSelectFlavor: { flavor = $0 }
                )
            }
    }
}

#Preview("Toolbar - Writing") {
    @Previewable @State var focusMode = true
    @Previewable @State var typewriterScrolling = false
    @Previewable @State var flavor: MarkdownFlavor = .github
    DocumentToolbarPreview(focusMode: $focusMode, typewriterScrolling: $typewriterScrolling, flavor: $flavor, isWriting: true)
}

#Preview("Toolbar - Reading (Dark)") {
    @Previewable @State var focusMode = false
    @Previewable @State var typewriterScrolling = false
    @Previewable @State var flavor: MarkdownFlavor = .github
    DocumentToolbarPreview(focusMode: $focusMode, typewriterScrolling: $typewriterScrolling, flavor: $flavor, isWriting: false)
        .preferredColorScheme(.dark)
}
#endif
