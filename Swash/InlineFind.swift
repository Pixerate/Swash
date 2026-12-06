//
//  InlineFind.swift
//  Swash
//
//  Find in the toolbar (#394), as Notes does: the toolbar's Find button turns into a search field
//  that finds in the document, rather than opening the find bar. Typing highlights every match
//  and the current one; Return and ↓ (or ⌘G) go to the next, ⇧Return and ↑ (or ⇧⌘G) to the
//  previous; Escape or the clear button ends the search, putting the caret on the current match.
//  Replace is in the field's menu: it opens the find bar (GOTCHAS #126) on the same search.
//
//  Matching is `EditorFind.matches`, as in the find bar. Each platform's text view is the
//  `InlineFindTarget`, and draws the highlights: UITextView's found-text decorations on iOS,
//  temporary attributes and the find indicator on the Mac. Neither changes the selection while
//  the search runs, so the bubble menu and the writing partner see nothing until it ends.
//
//  The field is only offered where the toolbar shows it: `InlineFindModel.isHosted` counts the
//  field views on screen. Elsewhere (compact width on iOS, a Mac toolbar without Find, distraction
//  free) ⌘F and Find open the find bar as before. See GOTCHAS #171.
//

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The editor an inline search finds in.
@MainActor
protocol InlineFindTarget: AnyObject {
    /// The text matched: the storage, as the find bar matches it.
    var inlineFindString: NSString { get }
    /// Where the search starts from: the first match at or after it is the current one.
    var inlineFindSelection: NSRange { get }
    /// Whether the editor has the keyboard focus, so ending the search gives it back.
    var inlineFindHasFocus: Bool { get }
    /// Highlights `matches`, `current` more strongly, scrolling it into view when `reveal`.
    func showInlineFindMatches(_ matches: [NSRange], current: Int?, reveal: Bool)
    /// Removes the highlights, selects `range` if given, and takes the focus when `focus`.
    func finishInlineFind(selecting range: NSRange?, focus: Bool)
}

/// One document's inline search, owned by its editor controller so it outlives editor rebuilds.
@MainActor
@Observable
final class InlineFindModel {
    /// Whether the toolbar shows the search field rather than the Find button.
    private(set) var isActive = false
    var query = "" {
        didSet {
            if query != oldValue { search(reveal: true) }
        }
    }
    private(set) var matches: [NSRange] = []
    /// Index into `matches` of the current match.
    private(set) var current: Int?
    /// Bumped to put the keyboard focus in the field (⌘F while it's already open).
    private(set) var focusRequest = 0

    /// The editor on screen; set by the controller.
    @ObservationIgnored var resolveTarget: () -> InlineFindTarget? = { nil }
    /// Opens the find bar, with Replace, searching for the given text.
    @ObservationIgnored var presentReplace: (String) -> Void = { _ in }
    /// Opens the find bar, searching for the given text: the search moves there when the field
    /// leaves the toolbar while it runs (an iPhone Duo closing, say).
    @ObservationIgnored var presentFindBar: (String) -> Void = { _ in }

    @ObservationIgnored private var hosts = 0
    @ObservationIgnored private var anchor = 0
    @ObservationIgnored private var editorHadFocus = false
    @ObservationIgnored private var isRefreshScheduled = false

    /// Whether a search field for this document is in a toolbar on screen.
    var isHosted: Bool { hosts > 0 }

    init() {}

    /// Opens the field (or focuses it if it's open), searching for `query` if given.
    func begin(query newQuery: String? = nil) {
        if !isActive {
            let target = resolveTarget()
            anchor = target?.inlineFindSelection.location ?? 0
            editorHadFocus = target?.inlineFindHasFocus ?? false
            isActive = true
        }
        if let newQuery, !newQuery.isEmpty, newQuery != query {
            query = newQuery
        } else {
            search(reveal: true)
        }
        focusRequest &+= 1
    }

    func next() { step(by: 1) }
    func previous() { step(by: -1) }

    /// Ends the search: the highlights go, and the caret goes to the current match. `focusEditor`
    /// gives the editor the keyboard back if it had it when the search began.
    func end(focusEditor: Bool = true) {
        guard isActive else { return }
        isActive = false
        let selected = current.map { matches[$0] }
        matches = []
        current = nil
        resolveTarget()?.finishInlineFind(selecting: selected, focus: focusEditor && editorHadFocus)
    }

    /// Ends the search and opens the find bar with Replace on the same text.
    func showReplace() {
        let text = query
        end(focusEditor: false)
        presentReplace(text)
    }

    /// The text changed: search again once the edit has landed.
    func textDidChange() {
        guard isActive, !isRefreshScheduled else { return }
        isRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isRefreshScheduled = false
            self.search(reveal: false)
        }
    }

    /// Another editor came on screen (Formatted and Source): it has no highlights yet.
    func targetDidChange() {
        guard isActive else { return }
        DispatchQueue.main.async { [weak self] in self?.search(reveal: true) }
    }

    // MARK: Hosting

    func fieldAppeared() {
        hosts += 1
        noteHostingChanged()
    }

    private func noteHostingChanged() {
        #if os(macOS)
        Self.noteHosted(self)
        #endif
    }

    /// The field left the toolbar. Toolbars rebuild their items, so wait a moment before deciding
    /// it's gone; if it is, the search moves to the find bar.
    func fieldDisappeared() {
        hosts = max(0, hosts - 1)
        noteHostingChanged()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.isActive, self.hosts == 0 else { return }
            let text = self.query
            self.end(focusEditor: false)
            if !text.isEmpty { self.presentFindBar(text) }
        }
    }

    // MARK: Searching

    private func search(reveal: Bool) {
        guard isActive, let target = resolveTarget() else { return }
        let previous = current.map { matches[$0].location }
        matches = query.isEmpty ? [] : EditorFind.matches(of: query, in: target.inlineFindString)
        if matches.isEmpty {
            current = nil
        } else {
            // While typing, the first match from where the search began; after an edit, the
            // match at or after the one that was current
            let from = previous ?? anchor
            current = matches.firstIndex { $0.location >= from } ?? 0
        }
        target.showInlineFindMatches(matches, current: current, reveal: reveal)
    }

    private func step(by delta: Int) {
        guard isActive, !matches.isEmpty else { return }
        let index = current.map { ($0 + delta + matches.count) % matches.count } ?? 0
        current = index
        resolveTarget()?.showInlineFindMatches(matches, current: index, reveal: true)
    }

    /// "3 of 12", or "Not Found".
    var status: String? {
        guard !query.isEmpty else { return nil }
        guard let current else { return "Not Found" }
        return "\(current + 1) of \(matches.count)"
    }

    #if DEBUG
    /// For previews: a model searching `text` without an editor.
    static func preview(text: String, query: String) -> InlineFindModel {
        let model = InlineFindModel()
        let target = PreviewTarget(text: text)
        model.previewTarget = target
        model.resolveTarget = { [weak target] in target }
        model.begin()
        model.query = query
        return model
    }

    @ObservationIgnored private var previewTarget: PreviewTarget?

    private final class PreviewTarget: InlineFindTarget {
        let inlineFindString: NSString
        init(text: String) { inlineFindString = text as NSString }
        var inlineFindSelection: NSRange { NSRange(location: 0, length: 0) }
        var inlineFindHasFocus: Bool { false }
        func showInlineFindMatches(_ matches: [NSRange], current: Int?, reveal: Bool) {}
        func finishInlineFind(selecting range: NSRange?, focus: Bool) {}
    }
    #endif
}

/// The toolbar's Find: a button, which turns into a search field while a search runs (#394).
// TextField(selection:) needs macOS 15; the app targets 15.7, the headless test scripts 14
@available(macOS 15.0, iOS 18.0, *)
struct InlineFindToolbarField: View {
    @Bindable var model: InlineFindModel
    /// Whether Replace is offered (the document can be written).
    var canReplace: Bool
    var isDisabled = false

    @FocusState private var isFocused: Bool
    /// Selects the last search as the field opens, so typing replaces it.
    @State private var selection: TextSelection?

    var body: some View {
        Group {
            if model.isActive {
                field
            } else {
                Button {
                    model.begin()
                } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }
                #if os(macOS)
                .help("Find text in this document (⌘F)")
                #endif
                .disabled(isDisabled)
            }
        }
        .onAppear { model.fieldAppeared() }
        .onDisappear { model.fieldDisappeared() }
    }

    private var field: some View {
        HStack(spacing: 6) {
            fieldMenu
            TextField("Find", text: $model.query, selection: $selection)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
                .onSubmit {
                    model.next()
                    // Return ends editing on iOS: keep the field's keyboard
                    isFocused = true
                }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    model.previous()
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    model.next()
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    model.previous()
                    return .handled
                }
                .onKeyPress(.escape) {
                    model.end()
                    return .handled
                }
                #if os(macOS)
                .onExitCommand { model.end() }
                #endif
                .accessibilityIdentifier("InlineFindField")
            if let status = model.status {
                Text(status)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("InlineFindStatus")
                Button(action: model.previous) {
                    Image(systemName: "chevron.up")
                }
                .accessibilityLabel("Previous Match")
                .disabled(model.matches.isEmpty)
                #if os(iOS)
                .keyboardShortcut("g", modifiers: [.command, .shift])
                #endif
                Button(action: model.next) {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel("Next Match")
                .disabled(model.matches.isEmpty)
                #if os(iOS)
                .keyboardShortcut("g", modifiers: .command)
                #endif
            }
            Button {
                model.end()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Done")
            .accessibilityIdentifier("InlineFindDone")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(width: fieldWidth)
        .background(.quaternary.opacity(0.5), in: Capsule())
        .onAppear { focusSoon() }
        .onChange(of: model.focusRequest) { focusSoon() }
    }

    /// The magnifying glass, with Replace in its menu when the document can be written.
    @ViewBuilder
    private var fieldMenu: some View {
        if canReplace {
            Menu {
                Button("Find and Replace…") { model.showReplace() }
            } label: {
                #if os(iOS)
                // The bar draws no menu indicator: a small chevron says there's a menu
                HStack(spacing: 1) {
                    Image(systemName: "magnifyingglass")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                #else
                Image(systemName: "magnifyingglass")
                #endif
            }
            .menuIndicator(.visible)
            .fixedSize()
            .accessibilityLabel("Find Options")
            .accessibilityIdentifier("InlineFindOptions")
        } else {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var fieldWidth: CGFloat {
        #if os(macOS)
        240
        #else
        260
        #endif
    }

    /// A toolbar item's field can't take the focus in the pass that adds it. The last search is
    /// selected, so typing replaces it.
    private func focusSoon() {
        DispatchQueue.main.async {
            isFocused = true
            let query = model.query
            selection = TextSelection(range: query.startIndex..<query.endIndex)
        }
    }
}

// Debug only: the preview model only exists in Debug builds, and the test scripts build for macOS 14
#if DEBUG
#Preview("Inline Find - Matches", traits: .sizeThatFitsLayout) {
    @Previewable @State var model = InlineFindModel.preview(text: "The cat sat on the mat with another cat.", query: "cat")
    InlineFindToolbarField(model: model, canReplace: true)
        .padding()
}

#Preview("Inline Find - Reading, Not Found", traits: .sizeThatFitsLayout) {
    @Previewable @State var model = InlineFindModel.preview(text: "Nothing to see here.", query: "zebra")
    InlineFindToolbarField(model: model, canReplace: false)
        .padding()
}

#Preview("Inline Find - Button") {
    @Previewable @State var model = InlineFindModel()
    NavigationStack {
        Text("Document")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    InlineFindToolbarField(model: model, canReplace: true)
                }
            }
    }
}
#endif
