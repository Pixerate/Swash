//
//  FormatCommands.swift
//  Swash
//
//  Keyboard shortcuts and the Format menu. Commands are delivered to the focused document's
//  ContentView, which applies them with the same logic as the bubble menu.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif
import PixerateMarkdown

#if os(macOS)
extension FormatCommand {
    /// Maps a key-down event to a command, using the manifest's shortcuts (letters by character,
    /// digits and punctuation by key code, so shifted keys work on any layout).
    static func command(for event: NSEvent) -> FormatCommand? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: FormatShortcut.Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        return FormatManifest.command(charactersIgnoringModifiers: event.charactersIgnoringModifiers, keyCode: event.keyCode, modifiers: modifiers)
    }
}
#endif

extension FormatShortcut {
    var keyEquivalent: KeyEquivalent { KeyEquivalent(key) }

    var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if modifiers.contains(.command) { result.insert(.command) }
        if modifiers.contains(.shift) { result.insert(.shift) }
        if modifiers.contains(.option) { result.insert(.option) }
        if modifiers.contains(.control) { result.insert(.control) }
        return result
    }
}

/// The focused editor's handler for Format menu commands. A struct, not a bare closure: a closure
/// passed straight to a generic such as `focusedSceneValue(_:_:)` is wrapped in a new reabstraction
/// thunk on every call, so its bits differ each pass even when it's stored once, and SwiftUI, which
/// compares focused values by their bits, re-ran DocumentGroup in a loop (GOTCHAS #142). Make it
/// once and publish the same value.
struct FormatCommandHandler {
    let perform: (FormatCommand) -> Void

    func callAsFunction(_ command: FormatCommand) { perform(command) }
}

struct FormatCommandHandlerKey: FocusedValueKey {
    typealias Value = FormatCommandHandler
}

extension FocusedValues {
    var formatCommandHandler: FormatCommandHandler? {
        get { self[FormatCommandHandlerKey.self] }
        set { self[FormatCommandHandlerKey.self] = newValue }
    }
}

#if os(iOS)
/// Block and reference insertions offered by the iPadOS Format › Insert menu.
enum InsertCommand: Hashable, Sendable {
    case block(BlockInsertKind)
    case callout(AlertType)
    case image(ImageInsertSource)
    case footnote
    case tableOfContents
}

/// The focused editor's handler for Insert submenu commands on iOS/iPadOS.
struct InsertCommandHandler {
    let perform: (InsertCommand) -> Void

    func callAsFunction(_ command: InsertCommand) { perform(command) }
}

struct InsertCommandHandlerKey: FocusedValueKey {
    typealias Value = InsertCommandHandler
}

extension FocusedValues {
    var insertCommandHandler: InsertCommandHandler? {
        get { self[InsertCommandHandlerKey.self] }
        set { self[InsertCommandHandlerKey.self] = newValue }
    }
}
#endif

#if os(macOS)
/// Opens the focused document's image picker from the Format menu. A key of its own rather than
/// `documentCommandHandler`, so this file still builds without DocumentCommands.swift in
/// scripts/run_rich_render_tests.sh; a struct for the same reason as `FormatCommandHandler`.
struct InsertImageAction {
    let perform: () -> Void

    func callAsFunction() { perform() }
}

struct InsertImageActionKey: FocusedValueKey {
    typealias Value = InsertImageAction
}

extension FocusedValues {
    var insertImageAction: InsertImageAction? {
        get { self[InsertImageActionKey.self] }
        set { self[InsertImageActionKey.self] = newValue }
    }
}

/// Inserts a starter table in the focused document from the Format menu (the slash menu's table
/// wizard needs a "/" to anchor to). A key of its own for the same reason as `InsertImageAction`.
struct InsertTableAction {
    let perform: () -> Void

    func callAsFunction() { perform() }
}

struct InsertTableActionKey: FocusedValueKey {
    typealias Value = InsertTableAction
}

extension FocusedValues {
    var insertTableAction: InsertTableAction? {
        get { self[InsertTableActionKey.self] }
        set { self[InsertTableActionKey.self] = newValue }
    }
}
#endif

/// The focused document's Markdown flavor and a request to switch it (ContentView asks how to convert).
struct MarkdownFlavorSelection {
    let current: MarkdownFlavor
    let select: (MarkdownFlavor) -> Void
}

struct MarkdownFlavorSelectionKey: FocusedValueKey {
    typealias Value = MarkdownFlavorSelection
}

extension FocusedValues {
    var markdownFlavorSelection: MarkdownFlavorSelection? {
        get { self[MarkdownFlavorSelectionKey.self] }
        set { self[MarkdownFlavorSelectionKey.self] = newValue }
    }
}

/// The Format menu; shortcuts mirror the editor's key handling (both come from FormatManifest).
struct FormatMenuCommands: Commands {
    @FocusedValue(\.formatCommandHandler) private var handler
    #if os(iOS)
    @FocusedValue(\.insertCommandHandler) private var insertHandler
    #endif
    #if os(macOS)
    @FocusedValue(\.insertImageAction) private var insertImage
    @FocusedValue(\.insertTableAction) private var insertTable
    #endif
    @FocusedValue(\.markdownFlavorSelection) private var flavorSelection
    
    var body: some Commands {
        CommandMenu("Format") {
            // Commands, labels, order and shortcuts come from the shared manifest (FormatManifest.generated.swift)
            ForEach(Array(Self.menuGroups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(Array(group.enumerated()), id: \.offset) { _, entry in
                    item(entry)
                }
            }
            #if os(iOS)
            Divider()
            Menu("Insert") {
                iosInsertMenuContent
            }
            .disabled(insertHandler == nil)
            #endif
            #if os(macOS)
            // Swash's own commands, which only the Mac editor applies (the iPadOS menu is the manifest's)
            Menu("Callout") {
                ForEach(AlertType.allCases, id: \.self) { type in
                    Button(type.title) { handler?(.callout(type)) }
                }
                Divider()
                Button("Plain Quote") { handler?(.callout(nil)) }
            }
            .disabled(handler == nil)
            Divider()
            Button("Insert Image…") { insertImage?() }
                .disabled(handler == nil || flavorSelection?.current == .slack)
            Button("Insert Table") { insertTable?() }
                .disabled(insertTable == nil)
            Button("Insert Footnote") { handler?(.footnote) }
                .disabled(handler == nil)
            Picker("Markdown Flavor", selection: Binding(
                get: { flavorSelection?.current ?? .github },
                set: { flavorSelection?.select($0) }
            )) {
                ForEach(MarkdownFlavor.allCases) { flavor in
                    Text(flavor.displayName).tag(flavor)
                }
            }
            .disabled(flavorSelection == nil)
            Divider()
            Button("Insert Table of Contents") { handler?(.tableOfContents) }
                .disabled(handler == nil)
            #endif
        }
    }
    
    /// The manifest's menu commands, split into its groups (in order of first appearance).
    private static let menuGroups: [[FormatMenuEntry]] = {
        var groups: [[FormatMenuEntry]] = []
        #if os(iOS)
        let entries = FormatManifest.entries(for: .menu).filter(\.command.isAvailableOnIOS)
        #else
        let entries = FormatManifest.entries(for: .menu)
        #endif
        for entry in entries {
            if let last = groups.last?.last, last.group == entry.group {
                groups[groups.count - 1].append(entry)
            } else {
                groups.append([entry])
            }
        }
        return groups
    }()

    @ViewBuilder
    private func item(_ entry: FormatMenuEntry) -> some View {
        if let shortcut = entry.shortcut {
            Button(entry.label) { handler?(entry.command) }
                .keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.eventModifiers)
                .disabled(handler == nil)
        } else {
            Button(entry.label) { handler?(entry.command) }
                .disabled(handler == nil)
        }
    }

    #if os(iOS)
    @ViewBuilder
    private var iosInsertMenuContent: some View {
        Button("Table") { insertHandler?(.block(.table)) }
            .keyboardShortcut("t", modifiers: [.command, .option])
        Menu("Callout") {
            ForEach(AlertType.allCases, id: \.self) { type in
                Button(type.title) { insertHandler?(.callout(type)) }
            }
        }
        Button("Code Block") { insertHandler?(.block(.codeBlock)) }
        Button("Math") { insertHandler?(.block(.math)) }
            .keyboardShortcut("m", modifiers: [.command, .option])
        Button("Divider") { insertHandler?(.block(.divider)) }
            .keyboardShortcut("-", modifiers: [.command, .option])
        Menu("Image") {
            ForEach(ImageInsertSource.allCases) { source in
                Button(source.title) { insertHandler?(.image(source)) }
            }
        }
        Button("Mermaid") { insertHandler?(.block(.mermaid)) }
            .keyboardShortcut("g", modifiers: [.command, .option])
        Divider()
        Button("Footnote") { insertHandler?(.footnote) }
            .keyboardShortcut("6", modifiers: [.command, .option])
        Button("Table of Contents") { insertHandler?(.tableOfContents) }
            .keyboardShortcut("o", modifiers: [.command, .option])
    }
    #endif
}
