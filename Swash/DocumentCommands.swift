//
//  DocumentCommands.swift
//  Swash
//
//  Menu commands that act on the focused document window (copy links, outline) and the
//  focused values ContentView publishes for them.
//

import SwiftUI

extension ViewMode {
    /// Hardware-keyboard shortcut in the View menu (⌘1 Formatted, ⌘2 Source).
    var shortcutKey: KeyEquivalent {
        switch self {
        case .preview: return KeyEquivalent("1")
        case .edit: return KeyEquivalent("2")
        }
    }
}

/// The focused document's view mode and a way to switch it, for the View menu.
struct ViewModeSelection {
    let current: ViewMode
    let select: (ViewMode) -> Void

    static func binding(for mode: ViewMode, in selection: ViewModeSelection?) -> Binding<Bool> {
        Binding(
            get: { selection?.current == mode },
            set: { isOn in
                guard isOn, let selection, selection.current != mode else { return }
                selection.select(mode)
            }
        )
    }
}

struct ViewModeSelectionKey: FocusedValueKey {
    typealias Value = ViewModeSelection
}

extension FocusedValues {
    var viewModeSelection: ViewModeSelection? {
        get { self[ViewModeSelectionKey.self] }
        set { self[ViewModeSelectionKey.self] = newValue }
    }
}

/// View › Formatted (⌘1) and Source (⌘2), shared across macOS and iPadOS.
struct ViewModeCommands: Commands {
    @FocusedValue(\.viewModeSelection) private var viewMode

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            ForEach(ViewMode.menuOrder) { mode in
                Toggle(mode.rawValue, isOn: ViewModeSelection.binding(for: mode, in: viewMode))
                    .keyboardShortcut(mode.shortcutKey, modifiers: .command)
                    .disabled(viewMode == nil)
            }
            Divider()
        }
    }
}

#if os(macOS)
import AppKit
import PixerateMarkdown

enum DocumentCommand {
    case copyHeadingLink, copyMarkdownLink, copyFilePath
    case acceptSuggestion, dismissSuggestion, togglePartnerPause
    case reviewPartnerMarks, nextPartnerMark, previousPartnerMark
    case showPartnerEdits, showProPaywall
    case insertImage
}

/// The focused document's handler for its menu commands; a struct for the same reason as
/// `FormatCommandHandler` (GOTCHAS #142).
struct DocumentCommandHandler {
    let perform: (DocumentCommand) -> Void

    func callAsFunction(_ command: DocumentCommand) { perform(command) }
}

struct DocumentCommandHandlerKey: FocusedValueKey {
    typealias Value = DocumentCommandHandler
}

struct DocumentFileURLKey: FocusedValueKey {
    typealias Value = URL
}

/// Whether the focused window shows the heading outline, for View › Show Outline.
struct OutlineVisibilityKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

/// Whether the focused window shows Pixie's chat, for View › Show Pixie.
struct PixieVisibilityKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

/// Whether the writing partner is paused for the focused document (#112).
struct PartnerPausedKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

/// `PartnerMenuState` is declared in SwashTextView.swift, which the test runners compile without
/// this file.
struct PartnerMenuStateKey: FocusedValueKey {
    typealias Value = PartnerMenuState
}

/// Whether the focused document is currently in writing mode and editable (#269, #291).
struct DocumentWritingKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var documentCommandHandler: DocumentCommandHandler? {
        get { self[DocumentCommandHandlerKey.self] }
        set { self[DocumentCommandHandlerKey.self] = newValue }
    }

    var documentFileURL: URL? {
        get { self[DocumentFileURLKey.self] }
        set { self[DocumentFileURLKey.self] = newValue }
    }

    var partnerMenuState: PartnerMenuState? {
        get { self[PartnerMenuStateKey.self] }
        set { self[PartnerMenuStateKey.self] = newValue }
    }

    var outlineVisibility: Binding<Bool>? {
        get { self[OutlineVisibilityKey.self] }
        set { self[OutlineVisibilityKey.self] = newValue }
    }

    var pixieVisibility: Binding<Bool>? {
        get { self[PixieVisibilityKey.self] }
        set { self[PixieVisibilityKey.self] = newValue }
    }

    var partnerPaused: Binding<Bool>? {
        get { self[PartnerPausedKey.self] }
        set { self[PartnerPausedKey.self] = newValue }
    }

    var isDocumentWriting: Bool? {
        get { self[DocumentWritingKey.self] }
        set { self[DocumentWritingKey.self] = newValue }
    }
}

/// Edit menu "Copy …" items and the View menu's view modes and outline toggle.
struct DocumentMenuCommands: Commands {
    @FocusedValue(\.documentCommandHandler) private var handler
    @FocusedValue(\.documentFileURL) private var fileURL
    @FocusedValue(\.outlineVisibility) private var showOutline
    @FocusedValue(\.pixieVisibility) private var showPixie
    @FocusedValue(\.partnerPaused) private var partnerPaused
    @FocusedValue(\.partnerMenuState) private var partnerMenuState
    #if os(macOS)
    @FocusedValue(\.folderActions) private var folderActions
    private var hasFolderActions: Bool { folderActions != nil }
    #else
    private var hasFolderActions: Bool { false }
    #endif
    @AppStorage("statusStatistic") private var statistic: StatusStatistic = .words
    @FocusedValue(\.isDocumentWriting) private var isDocumentWriting
    /// The app-wide default; the focused document's own mode (`partnerMode`) wins (GOTCHAS #208).
    @AppStorage(WritingPartnerDefaults.mode) private var defaultPartnerMode: WritingPartnerMode = .copyedit
    @FocusedValue(\.writingPartnerMode) private var partnerMode

    private var proBridge: WritingPartnerProBridge { .shared }
    /// The focused document's mode before Swash Pro gating.
    private var storedPartnerMode: WritingPartnerMode {
        partnerMode?.storedMode(default: defaultPartnerMode) ?? defaultPartnerMode
    }
    private var effectivePartnerMode: WritingPartnerMode { proBridge.effectiveMode(for: storedPartnerMode) }
    private var partnerMenuEnabled: Bool { handler != nil && partnerMode != nil && (isDocumentWriting ?? false) }
    /// The partner is on in a document being written: the items below also need something to act on.
    private var partnerIsWorking: Bool { partnerMenuEnabled && effectivePartnerMode != .off }
    private var menuState: PartnerMenuState { partnerMenuState ?? PartnerMenuState() }

    var body: some Commands {
        CommandGroup(after: .undoRedo) {
            Divider()
            Menu("Writing Partner") {
                ForEach(WritingPartnerMode.allCases) { mode in
                    Toggle(isOn: Binding(
                        get: { effectivePartnerMode == mode },
                        set: { isOn in
                            guard isOn else { return }
                            proBridge.selectMode(mode, for: partnerMode?.model) {
                                handler?(.showProPaywall)
                            }
                        }
                    )) {
                        Text(mode.title)
                            .badge(proBridge.needsPro(mode) ? Text("Swash Pro") : nil)
                    }
                    .keyboardShortcut(KeyEquivalent(mode.shortcutDigit), modifiers: [.command, .option, .control])
                    .disabled(!partnerMenuEnabled)
                }
                if storedPartnerMode == .ghostwrite && !proBridge.isSubscribed && proBridge.hasLoadedEntitlements {
                    Text("Ghostwrite comes back with Swash Pro")
                        .foregroundStyle(.secondary)
                }
                Divider()
                Button(partnerPaused?.wrappedValue == true ? "Resume Writing Partner" : "Pause Writing Partner") {
                    if !NSApp.sendAction(#selector(SwashNSTextView.toggleWritingPartnerPause(_:)), to: nil, from: nil) {
                        handler?(.togglePartnerPause)
                    }
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(!partnerMenuEnabled || effectivePartnerMode == .off)
                Divider()
                Button("Accept Suggestion") {
                    if !NSApp.sendAction(#selector(SwashNSTextView.acceptSuggestion(_:)), to: nil, from: nil) {
                        handler?(.acceptSuggestion)
                    }
                }
                .keyboardShortcut(.return, modifiers: .option)
                .disabled(!partnerIsWorking || !menuState.hasSuggestion)
                Button("Dismiss Suggestion") {
                    if !NSApp.sendAction(#selector(SwashNSTextView.dismissSuggestion(_:)), to: nil, from: nil) {
                        handler?(.dismissSuggestion)
                    }
                }
                .disabled(!partnerIsWorking || !menuState.hasSuggestion)
                // What the partner isn't sure about (#128)
                Button("Review What to Check") {
                    if !NSApp.sendAction(#selector(SwashNSTextView.reviewPartnerMarks(_:)), to: nil, from: nil) {
                        handler?(.reviewPartnerMarks)
                    }
                }
                .keyboardShortcut("'", modifiers: [.command, .option])
                .disabled(!partnerIsWorking || menuState.markCount == 0)
                Button("Next to Check") {
                    if !NSApp.sendAction(#selector(SwashNSTextView.nextPartnerMark(_:)), to: nil, from: nil) {
                        handler?(.nextPartnerMark)
                    }
                }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(!partnerIsWorking || menuState.markCount == 0)
                Button("Previous to Check") {
                    if !NSApp.sendAction(#selector(SwashNSTextView.previousPartnerMark(_:)), to: nil, from: nil) {
                        handler?(.previousPartnerMark)
                    }
                }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(!partnerIsWorking || menuState.markCount == 0)
                Button("Show Other Choice") {
                    _ = NSApp.sendAction(#selector(SwashNSTextView.nextMarkCandidate(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("'", modifiers: [.command, .option, .shift])
                .disabled(!partnerIsWorking || !menuState.hasOtherChoice)
                Divider()
                // What the partner changed this session, on its Copyedit and Ghostwrite layers (#229)
                Button("Writing Partner Edits…") {
                    handler?(.showPartnerEdits)
                }
                .keyboardShortcut("e", modifiers: [.command, .option, .shift])
                .disabled(!partnerMenuEnabled || menuState.editCount == 0)
            }
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Heading Link") { handler?(.copyHeadingLink) }
                .keyboardShortcut("c", modifiers: [.command, .control])
                .disabled(handler == nil)
            Button("Copy as Markdown Link") { handler?(.copyMarkdownLink) }
                .disabled(handler == nil || fileURL == nil)
            Button("Copy File Path") { handler?(.copyFilePath) }
                .disabled(handler == nil || fileURL == nil)
            Divider()
            // NSTextView's find bar only answers menu items: without these, ⌘F does nothing (#271).
            Menu("Find") {
                Group {
                    Button("Find…") { TextFinderCommand.send(.showFindInterface) }
                        .keyboardShortcut("f", modifiers: .command)
                    Button("Find and Replace…") { TextFinderCommand.send(.showReplaceInterface) }
                        .keyboardShortcut("f", modifiers: [.command, .option])
                    Button("Find Next") { TextFinderCommand.send(.nextMatch) }
                        .keyboardShortcut("g", modifiers: .command)
                    Button("Find Previous") { TextFinderCommand.send(.previousMatch) }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                    // No ⌘E: it is Format › Inline Code (shared format manifest).
                    Button("Use Selection for Find") { TextFinderCommand.send(.setSearchString) }
                }
                .disabled(handler == nil)
                #if os(macOS)
                // In a folder window: the sidebar's Search, which had a toolbar button (#325)
                Divider()
                Button("Search in Folder…") { folderActions?.searchInFolder() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(folderActions == nil)
                #endif
            }
            .disabled(handler == nil && !hasFolderActions)
        }
        CommandGroup(before: .toolbar) {
            Button(showOutline?.wrappedValue == true ? "Hide Outline" : "Show Outline") { showOutline?.wrappedValue.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(showOutline == nil)
            // Only in builds that have Pixie (the open-source build's SwashPixie is a stub)
            if ContentView.pixieInspector != nil {
                Button(showPixie?.wrappedValue == true ? "Hide Pixie" : "Show Pixie") { showPixie?.wrappedValue.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .disabled(showPixie == nil)
            }
            Picker("Statistic", selection: $statistic) {
                ForEach(StatusStatistic.allCases) { item in
                    Text(item.menuTitle).tag(item)
                }
            }
            Divider()
        }
    }
}

/// The text written by the "Copy …" commands, kept free of UI so it is easy to check.
enum DocumentLinkText {
    /// `[Heading](#anchor)` for the heading whose section contains `location`.
    static func headingLink(in outline: MarkdownOutline, at location: Int) -> String? {
        guard let index = outline.headingIndex(containing: location) else { return nil }
        let heading = outline.headings[index]
        return "[\(MarkdownOutline.escapeLinkText(heading.title))](#\(heading.anchor))"
    }

    /// `[Title](file:///…)` linking to the document file.
    static func markdownLink(title: String, fileURL: URL) -> String {
        "[\(MarkdownOutline.escapeLinkText(title))](\(fileURL.absoluteString))"
    }

    static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// Sends an `NSTextFinder` action to the focused text view, the way AppKit's standard Find menu
/// items do: `performTextFinderAction(_:)` reads the action from the sender's `tag`.
enum TextFinderCommand {
    @discardableResult
    static func send(_ action: NSTextFinder.Action) -> Bool {
        // The toolbar's search field, where the window has one (#394)
        if let inline = InlineFindModel.hosted(in: NSApp.keyWindow), inline.perform(action) { return true }
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        return NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    }
}

#endif
