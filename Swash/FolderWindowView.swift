//
//  FolderWindowView.swift
//  Swash
//
//  A window for a whole folder: a sidebar lists its Markdown files and subfolders as a tree,
//  filters them by name and searches their text, and the editor shows the selected file. Links to
//  other notes in the folder open in the same window. Opened by choosing a folder in File › Open… (⌘O).
//

#if os(macOS)
import SwiftUI
import MacAppKitExtras
import AppKit
import Combine
import PixerateMarkdown

struct FolderWindowView: View {
    let folderURL: URL

    @State private var hasAccess: Bool

    init(folderURL: URL) {
        self.folderURL = folderURL
        _hasAccess = State(initialValue: FolderAccessManager.shared.ensureAccess(for: folderURL))
    }

    var body: some View {
        if hasAccess {
            FolderBrowserView(folderURL: folderURL)
        } else {
            // A restored window whose folder bookmark is gone (moved, or access revoked)
            ContentUnavailableView {
                Label("Can’t Open “\(folderURL.lastPathComponent)”", systemImage: "folder.badge.questionmark")
            } description: {
                Text("Swash needs permission to read this folder.")
            } actions: {
                Button("Grant Access…") {
                    FolderAccessManager.shared.promptForAccess(to: folderURL) { granted in
                        hasAccess = granted && FolderAccessManager.shared.hasAccess(to: folderURL)
                    }
                }
            }
            .frame(minWidth: 600, minHeight: 400)
            .navigationTitle(folderURL.lastPathComponent)
        }
    }

    /// Opens `url`, a folder the person chose, in a folder window. Keeps a bookmark so the window
    /// can be restored after a relaunch.
    static func open(_ url: URL, openWindow: OpenWindowAction) {
        FolderAccessManager.shared.grantAccess(to: url) { _ in
            openWindow(id: Self.windowID, value: url.standardizedFileURL)
        }
    }

    static let windowID = "folder"
}

private struct FolderBrowserView: View {
    @StateObject private var workspace: FolderWorkspace
    @StateObject private var toolbarSlot: FolderToolbarSlot
    @State private var window: NSWindow?

    /// What the sidebar shows: the file tree (filtered by name), full-text search results or the
    /// open file's heading outline.
    enum SidebarMode: Hashable { case files, search, outline }
    @State private var mode: SidebarMode = .files
    /// Whether the sidebar is shown, kept with the window's scene so it comes back as it was left.
    @SceneStorage("folderSidebarShown") private var sidebarShown = true
    private var columnVisibility: NavigationSplitViewVisibility {
        get { sidebarShown ? .all : .detailOnly }
        nonmutating set { sidebarShown = newValue != .detailOnly }
    }
    @State private var outline = DocumentOutlineState()
    @State private var query = ""
    @FocusState private var queryFocused: Bool
    @State private var expanded: Set<URL> = []
    @State private var selectedResult: String?

    @State private var renameTarget: FolderNode?
    @State private var renameText = ""
    @State private var trashTarget: FolderNode?

    init(folderURL: URL) {
        _workspace = StateObject(wrappedValue: FolderWorkspace(folderURL: folderURL))
        _toolbarSlot = StateObject(wrappedValue: FolderToolbarSlot(folderURL: folderURL))
    }

    /// The split view with its title and sidebar button, apart from `body` so it type-checks quickly.
    private var splitView: some View {
        NavigationSplitView(columnVisibility: splitViewVisibility) {
            sidebar
        } detail: {
            detail
        }
        .toolbar(id: toolbarSlot.identifier) { sidebarToggle }
        .navigationTitle(workspace.folderURL.lastPathComponent)
        .navigationSubtitle(workspace.selectedFile.map { workspace.relativePath(of: $0) } ?? "")
    }

    var body: some View {
        splitView
        .background(WindowAccessor(window: $window))
        .onChange(of: window, initial: true) { _, newWindow in
            workspace.hostWindow = newWindow
        }
        .onAppear { workspace.open() }
        .onDisappear { workspace.close() }
        .focusedSceneValue(\.folderActions, FolderActions(
            newFile: { workspace.createFile(in: newFileFolder) },
            searchInFolder: searchInFolder
        ))
        .focusedSceneValue(\.outlineVisibility, Binding(
            get: { mode == .outline && columnVisibility != .detailOnly },
            set: { shown in
                withAnimation {
                    mode = shown ? .outline : .files
                    if shown { columnVisibility = .all }
                }
            }
        ))
        .onChange(of: workspace.selectedFile) { _, file in
            // Undo actions belong to the previous file's editor
            window?.undoManager?.removeAllActions()
            if let file { expandAncestors(of: file) } else { outline.outline = MarkdownOutline(text: "") }
        }
        .onChange(of: workspace.hasUnsavedChanges) { _, unsaved in
            window?.isDocumentEdited = unsaved
        }
        .onChange(of: query) { _, newQuery in
            if mode == .search { workspace.search(newQuery) }
        }
        .onChange(of: mode) { _, newMode in
            workspace.search(newMode == .search ? query : "")
            selectedResult = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            workspace.saveBeforeClosing()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            if (notification.object as? NSWindow) === window { workspace.save(prompting: false) }
        }
        .alert("Swash", isPresented: Binding(
            get: { workspace.errorMessage != nil },
            set: { if !$0 { workspace.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(workspace.errorMessage ?? "")
        }
        .modifier(SaveFailureAlertModifier(
            workspace: workspace,
            onSaveAs: saveAsFromFailure,
            onRescueCopy: saveRescueCopyFromFailure,
            onGrantAccess: grantAccessFromFailure
        ))
        .alert(
            "Conflict in “\(workspace.activeConflict?.file.lastPathComponent ?? "File")”",
            isPresented: Binding(
                get: { workspace.activeConflict != nil },
                set: { if !$0 { workspace.dismissConflict() } }
            ),
            presenting: workspace.activeConflict
        ) { conflict in
            Button("Keep Mine") {
                workspace.resolveConflict(keeping: .mine)
            }
            Button("Keep Theirs", role: .destructive) {
                workspace.resolveConflict(keeping: .theirs)
            }
            Button("Save Mine as a Copy") {
                workspace.resolveConflict(keeping: .copy)
            }
            Button("Cancel", role: .cancel) {
                workspace.dismissConflict()
            }
        } message: { conflict in
            Text("Another application changed this file on disk. Do you want to keep your changes or the changes made by the other application?")
        }
        .modifier(FileActionDialogs(workspace: workspace, renameTarget: $renameTarget, renameText: $renameText, trashTarget: $trashTarget))
    }

    /// The sidebar button in the same place as a document window's (#324). Swash's own, declared on
    /// the window's root where it never comes and goes: SwiftUI's would share an identifier with
    /// every other window's "mainToolbar" (GOTCHAS #62). It has its own toolbar and item identifiers:
    /// an item without one gets a new random identifier on every update, and AppKit then crashes
    /// sizing the replaced item ("min/max size is nan", #323, GOTCHAS #174).
    private var sidebarToggle: some CustomizableToolbarContent {
        ToolbarItem(id: "folderSidebar", placement: .navigation) {
            Toggle(isOn: isSidebarShown) {
                Label("Sidebar", systemImage: "sidebar.left")
            }
            .help(columnVisibility != .detailOnly ? "Hide the sidebar" : "Show the sidebar")
        }
        .customizationBehavior(.disabled)
    }

    /// What the split view sees. Only the Sidebar button and menu actions show the sidebar; a value
    /// SwiftUI writes back (after a resize or a display waking) only records a collapse, so the
    /// sidebar never opens by itself (GOTCHAS #218).
    private var splitViewVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { columnVisibility },
            set: { visibility in if visibility == .detailOnly { sidebarShown = false } }
        )
    }

    private var isSidebarShown: Binding<Bool> {
        Binding(
            get: { columnVisibility != .detailOnly },
            set: { shown in withAnimation { columnVisibility = shown ? .all : .detailOnly } }
        )
    }

    @ViewBuilder
    private var detail: some View {
        if let file = workspace.selectedFile {
            VStack(spacing: 0) {
                if let failure = workspace.saveFailure {
                    SaveFailureBanner(
                        failure: failure,
                        onSaveAs: { saveAsFromFailure(failure) },
                        onRescueCopy: { saveRescueCopyFromFailure() },
                        onGrantAccess: failure.isPermissionError ? { grantAccessFromFailure(failure) } : nil
                    )
                }
                // Not `.id(file)`: rebuilding ContentView also rebuilds its customizable toolbar,
                // and AppKit throws while removing the old items. `documentID` resets only the editor.
                ContentView(
                    document: $workspace.document,
                    fileURL: file,
                    documentID: file,
                    hostedOutline: outline,
                    recreatedFileURL: workspace.recreatedFile == file ? file : nil,
                    onDismissRecreatedFile: { [weak workspace] in workspace?.dismissRecreatedFileBanner() }
                )
                    .environment(\.noteLinkHandler, { [weak workspace] url in workspace?.openLink(url) ?? false })
                    .environment(\.textRevealRequest, workspace.revealRequest)
                    // Links opened through SwiftUI's `openURL`
                    .environment(\.openURL, OpenURLAction { [weak workspace] url in
                        workspace?.openLink(url) == true ? .handled : .systemAction
                    })
            }
        } else if workspace.isLoading {
            ProgressView()
                .frame(minWidth: 600, minHeight: 600)
        } else {
            ContentUnavailableView(
                "No Markdown Files",
                systemImage: "doc.text",
                description: Text("“\(workspace.folderURL.lastPathComponent)” has no Markdown files yet.")
            )
            .frame(minWidth: 600, minHeight: 600)
        }
    }

    private func saveAsFromFailure(_ failure: SaveFailure) {
        DocumentSaveRecovery.runSaveAsPanel(
            text: workspace.document.text,
            title: failure.title,
            originalURL: failure.fileURL,
            window: window
        ) { result in
            switch result {
            case .success(let targetURL):
                do {
                    try workspace.rescueCurrentDocument(to: targetURL)
                } catch {
                    workspace.errorMessage = "“\(targetURL.lastPathComponent)” couldn’t be saved. \(error.localizedDescription)"
                }
            case .failure(let error):
                workspace.errorMessage = "“\(failure.title)” couldn’t be saved. \(error.localizedDescription)"
            case nil:
                break
            }
        }
    }

    private func saveRescueCopyFromFailure() {
        do {
            _ = try workspace.rescueToEmergencyFile(revealInFinder: true)
        } catch {
            workspace.errorMessage = "A rescue copy couldn’t be created. \(error.localizedDescription)"
        }
    }

    private func grantAccessFromFailure(_ failure: SaveFailure) {
        let targetFolder = failure.fileURL?.deletingLastPathComponent() ?? workspace.folderURL
        FolderAccessManager.shared.promptForAccess(to: targetFolder, window: window) { granted in
            if granted {
                workspace.save(prompting: true)
            }
        }
    }

    // MARK: Sidebar

    private var isQueryEmpty: Bool {
        query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var sidebar: some View {
        Group {
            if mode == .outline {
                DocumentOutlineView(state: outline)
            } else if mode == .search && !isQueryEmpty {
                searchResultsList
            } else {
                fileTree
            }
        }
        .navigationSplitViewColumnWidth(min: SidebarMetrics.minWidth, ideal: SidebarMetrics.idealWidth, max: SidebarMetrics.maxWidth)
        .safeAreaInset(edge: .top, spacing: 0) { sidebarHeader }
        .toolbar(removing: .sidebarToggle)
        // New File lives at the bottom of the sidebar, not in the window toolbar (#325): items
        // the sidebar adds to the shared "mainToolbar" come and go as it shows and hides, the
        // pattern behind the AppKit toolbar exceptions in GOTCHAS #59 (#323).
        .safeAreaInset(edge: .bottom, spacing: 0) { sidebarFooter }
    }

    /// The folder new files go in: the selected file's folder, or the folder itself.
    private var newFileFolder: URL {
        workspace.selectedFile?.deletingLastPathComponent() ?? workspace.folderURL
    }

    private var sidebarFooter: some View {
        HStack(spacing: 0) {
            Button {
                workspace.createFile(in: newFileFolder)
            } label: {
                Image(systemName: "plus")
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("New File (⌥⌘N)")
            .accessibilityLabel("New File")
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .overlay(alignment: .top) { Divider() }
    }

    private func searchInFolder() {
        mode = .search
        columnVisibility = .all
        queryFocused = true
    }

    private var sidebarHeader: some View {
        SidebarHeader {
            Picker("Sidebar", selection: $mode) {
                Text("Files").tag(SidebarMode.files)
                Text("Search").tag(SidebarMode.search)
                Text("Outline").tag(SidebarMode.outline)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(minHeight: SidebarMetrics.headerRowHeight)
            if mode != .outline {
                HStack(spacing: 4) {
                    Image(systemName: mode == .files ? "line.3.horizontal.decrease" : "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(mode == .files ? "Filter by Name" : "Search in Notes", text: $query)
                        .textFieldStyle(.plain)
                        .focused($queryFocused)
                        .onSubmit {
                            if mode == .search, let first = workspace.searchResults.first { open(first) }
                        }
                        .onExitCommand { query = "" }
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Clear")
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var isFiltering: Bool {
        mode == .files && !isQueryEmpty
    }

    private var fileTree: some View {
        let nodes = isFiltering ? FolderScanner.filter(workspace.tree, query: query) : workspace.tree
        return List(selection: Binding(
            get: { workspace.selectedFile },
            set: { if let url = $0 { workspace.select(url) } }
        )) {
            FolderTreeRows(nodes: nodes, expanded: $expanded, showsAll: isFiltering, actions: rowActions)
        }
        .contextMenu {
            Button("New File") { workspace.createFile(in: newFileFolder) }
        }
        .overlay {
            if workspace.isLoading {
                ProgressView().controlSize(.small)
            } else if nodes.isEmpty {
                Text(isFiltering ? "No Matching Files" : "No Markdown Files")
                    .foregroundStyle(.secondary)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if workspace.isTruncated {
                Text("This folder is too large to list completely.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(6)
            }
        }
    }

    private var rowActions: FolderRowActions {
        FolderRowActions(
            newFile: { folder in workspace.createFile(in: folder) },
            rename: { node in
                renameText = node.isFolder ? node.url.lastPathComponent : node.displayName
                renameTarget = node
            },
            trash: { node in trashTarget = node },
            reveal: { node in NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
        )
    }

    private var searchResultsList: some View {
        let results = workspace.searchResults
        let groups = Dictionary(grouping: results, by: \.file)
        // Files in the order their results came in
        let order = results.map(\.file).reduce(into: [URL]()) { if $0.last != $1 { $0.append($1) } }
        return List(selection: $selectedResult) {
            ForEach(order, id: \.self) { file in
                Section {
                    ForEach(groups[file] ?? []) { match in
                        SearchResultRow(match: match).tag(match.id)
                    }
                } header: {
                    Text(workspace.relativePath(of: file))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .onChange(of: selectedResult) { _, id in
            if let id, let match = workspace.searchResults.first(where: { $0.id == id }) { open(match) }
        }
        .overlay {
            if results.isEmpty {
                if workspace.isSearching {
                    ProgressView().controlSize(.small)
                } else {
                    Text("No Results").foregroundStyle(.secondary)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !results.isEmpty {
                let count = results.count >= FolderSearch.maximumResults ? "\(results.count)+" : "\(results.count)"
                Text("\(count) \(results.count == 1 ? "result" : "results") in \(order.count) \(order.count == 1 ? "note" : "notes")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(6)
            }
        }
    }

    private func open(_ match: FolderSearchMatch) {
        workspace.select(match.file, revealing: match.range)
    }

    /// Shows the folders holding `file`, so a file opened from a link or search is visible in the tree.
    private func expandAncestors(of file: URL) {
        var folder = file.deletingLastPathComponent().standardizedFileURL
        var ancestors: Set<URL> = []
        while folder != workspace.folderURL, FolderScanner.contains(workspace.folderURL, folder) {
            ancestors.insert(folder)
            folder = folder.deletingLastPathComponent().standardizedFileURL
        }
        if !ancestors.isSubset(of: expanded) { expanded.formUnion(ancestors) }
    }
}

/// What a sidebar row's context menu can do.
private struct FolderRowActions {
    let newFile: (URL) -> Void
    let rename: (FolderNode) -> Void
    let trash: (FolderNode) -> Void
    let reveal: (FolderNode) -> Void
}

/// The rows of a folder tree: folders as disclosure groups, files as selectable rows.
private struct FolderTreeRows: View {
    let nodes: [FolderNode]
    @Binding var expanded: Set<URL>
    /// While filtering, every folder is open so the matches are visible.
    let showsAll: Bool
    let actions: FolderRowActions

    var body: some View {
        ForEach(nodes) { node in
            if node.isFolder {
                DisclosureGroup(isExpanded: isExpanded(node.url)) {
                    FolderTreeRows(nodes: node.children, expanded: $expanded, showsAll: showsAll, actions: actions)
                } label: {
                    Label(node.displayName, systemImage: "folder")
                        .contextMenu { menu(for: node) }
                }
            } else {
                Label(node.displayName, systemImage: "doc.text")
                    .help(node.url.lastPathComponent)
                    .tag(node.url)
                    .contextMenu { menu(for: node) }
            }
        }
    }

    private func isExpanded(_ url: URL) -> Binding<Bool> {
        Binding(
            get: { showsAll || expanded.contains(url) },
            set: { open in
                if open { expanded.insert(url) } else { expanded.remove(url) }
            }
        )
    }

    @ViewBuilder
    private func menu(for node: FolderNode) -> some View {
        if node.isFolder {
            Button("New File") { actions.newFile(node.url) }
            Divider()
        }
        Button("Rename…") { actions.rename(node) }
        Button("Show in Finder") { actions.reveal(node) }
        Divider()
        Button("Move to Trash…") { actions.trash(node) }
    }
}

/// A search result: the matching line with the match in bold, and its line number.
private struct SearchResultRow: View {
    let match: FolderSearchMatch

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(highlighted)
                .lineLimit(2)
            Text("Line \(match.line)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var highlighted: AttributedString {
        let snippet = match.snippet as NSString
        let range = match.snippetRange
        guard NSMaxRange(range) <= snippet.length else { return AttributedString(match.snippet) }
        var text = AttributedString(snippet.substring(to: range.location))
        var found = AttributedString(snippet.substring(with: range))
        found.inlinePresentationIntent = .stronglyEmphasized
        text.append(found)
        text.append(AttributedString(snippet.substring(from: NSMaxRange(range))))
        return text
    }
}

/// The rename and move-to-Trash dialogs, kept out of the browser's long modifier chain.
private struct FileActionDialogs: ViewModifier {
    @ObservedObject var workspace: FolderWorkspace
    @Binding var renameTarget: FolderNode?
    @Binding var renameText: String
    @Binding var trashTarget: FolderNode?

    func body(content: Content) -> some View {
        content
            .alert(
                renameTarget.map { "Rename “\($0.url.lastPathComponent)”" } ?? "Rename",
                isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } }),
                presenting: renameTarget
            ) { node in
                TextField("Name", text: $renameText)
                Button("Rename") { workspace.rename(node.url, to: renameText) }
                Button("Cancel", role: .cancel) {}
            } message: { node in
                Text(node.isFolder
                     ? "Enter a new name for the folder."
                     : "Enter a new name for the note. Links to it from other notes aren’t updated.")
            }
            .alert(
                trashTarget.map { "Move “\($0.url.lastPathComponent)” to the Trash?" } ?? "Move to the Trash?",
                isPresented: Binding(get: { trashTarget != nil }, set: { if !$0 { trashTarget = nil } }),
                presenting: trashTarget
            ) { node in
                Button("Move to Trash", role: .destructive) { workspace.moveToTrash(node.url) }
                Button("Cancel", role: .cancel) {}
            } message: { node in
                Text(node.isFolder
                     ? "The folder and everything in it are moved to the Trash. You can put them back from the Trash in the Finder."
                     : "You can put it back from the Trash in the Finder.")
            }
    }
}

private struct SaveFailureAlertModifier: ViewModifier {
    @ObservedObject var workspace: FolderWorkspace
    let onSaveAs: (SaveFailure) -> Void
    let onRescueCopy: () -> Void
    let onGrantAccess: (SaveFailure) -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                "Couldn’t Save “\(workspace.saveFailure?.title ?? "File")”",
                isPresented: $workspace.shouldPresentSaveFailureAlert,
                presenting: workspace.saveFailure
            ) { failure in
                Button("Save As…") { onSaveAs(failure) }
                Button("Save Rescue Copy") { onRescueCopy() }
                if failure.isPermissionError {
                    Button("Grant Access…") { onGrantAccess(failure) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { failure in
                Text("\(failure.errorDescription)\n\nYour edits haven’t been lost. Choose “Save As…” to pick another folder, or “Save Rescue Copy” to write a local backup.")
            }
    }
}

/// Folders open through File › Open…, Finder and the Dock (`DocumentOpener`); this hands it
/// SwiftUI's `openWindow`, which only views and commands can read. Also File › New File in Folder.
struct OpenFolderCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.folderActions) private var folderActions

    var body: some Commands {
        let _ = (DocumentOpener.shared.folderHandler = { [openWindow] url in
            FolderWindowView.open(url, openWindow: openWindow)
        })
        CommandGroup(after: .newItem) {
            // In a folder window: a Markdown file beside the selected one (#325)
            Button("New File in Folder") { folderActions?.newFile() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(folderActions == nil)
        }
    }
}

/// What a folder window offers the menus: File › New File in Folder and Edit › Find › Search in
/// Folder (#325).
struct FolderActions {
    let newFile: () -> Void
    let searchInFolder: () -> Void
}

struct FolderActionsKey: FocusedValueKey {
    typealias Value = FolderActions
}

extension FocusedValues {
    var folderActions: FolderActions? {
        get { self[FolderActionsKey.self] }
        set { self[FolderActionsKey.self] = newValue }
    }
}

/// A folder window's toolbar identifier, unique among open windows (GOTCHAS #176). AppKit keeps
/// toolbars that share an identifier in step, adding and removing items in every window at the same
/// index, but a folder window's items change with its state: only the sidebar button while it loads
/// or has no file open, plus the editor's items once one is. With one "folderToolbar" for all of
/// them, opening a second folder window crashed AppKit (`index>=0 && index<[_currentItems count]`).
/// The first window on a folder uses the folder's path, so its toolbar customizations are kept for
/// that folder; another window on the same folder (state restoration can make one) gets a number.
final class FolderToolbarSlot: ObservableObject {
    private static var claimed: Set<String> = []
    let identifier: String

    init(folderURL: URL) {
        let base = "folderToolbar." + folderURL.standardizedFileURL.path
        var candidate = base
        var number = 2
        while Self.claimed.contains(candidate) {
            candidate = "\(base).\(number)"
            number += 1
        }
        Self.claimed.insert(candidate)
        identifier = candidate
    }

    deinit {
        let identifier = identifier
        MainActor.assumeIsolated { _ = Self.claimed.remove(identifier) }
    }
}

// MARK: - Previews

#Preview("Folder Window - Access Required") {
    FolderWindowView(folderURL: URL(fileURLWithPath: "/tmp/SampleFolder"))
}

#Preview("Search Result Row") {
    SearchResultRow(
        match: FolderSearchMatch(
            file: URL(fileURLWithPath: "/tmp/SampleFolder/README.md"),
            line: 42,
            range: NSRange(location: 0, length: 100),
            snippet: "Swash supports GitHub Flavored Markdown tables and task lists.",
            snippetRange: NSRange(location: 15, length: 24)
        )
    )
    .padding()
    .frame(width: 320)
}
#endif
