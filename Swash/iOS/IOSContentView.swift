//
//  IOSContentView.swift
//  Swash
//
//  The document screen on iPhone and iPad. It offers the same modes as the Mac window:
//  Source and Formatted.
//

#if os(iOS)
import SwiftUI
import MacAppKitExtras
import UIKit
import PixerateMarkdown

struct IOSContentView: View {
    @Binding var document: SwashDocument
    let fileURL: URL?

    /// A "Split" stored before Split view was removed reads as Formatted (`ViewMode(rawValue:)`).
    @SceneStorage("viewMode") private var viewMode: ViewMode = .preview
    /// Whether the iPad split view shows the outline sidebar; the system sidebar button sets it.
    @SceneStorage("outlineColumnVisible") private var outlineVisible = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editor = IOSEditorController()
    /// Whether this document is being read or written. `@State`, not scene storage: reopening the
    /// document, or the system restoring the scene, starts again (READING_AND_WRITING.md).
    @State private var activity: DocumentActivityModel
    @State private var showingSettings = false
    @State private var distractionFree = false
    @State private var partnerPaused = false
    /// The bar's copy of `activity.isWriting`, set inside `SwashMotion.chrome` so the writing-only
    /// items fade in as writing starts (#396), without animating everything else that update
    /// touches (the editor, its insets). Starts as the activity does (`init`), so the bar never reads
    /// `activity.isWriting` directly: that read would change the bar outside the animation.
    @State private var barIsWriting: Bool
    /// Matches the find bar can't show in Formatted (in tables and images), or that Replace All
    /// skipped (#271).
    @State private var findHint: EditorFindHint?
    @State private var conflictCount = 0
    @State private var showingConflictSheet = false
    @State private var conflictError: String?
    @State private var saveFailure: SaveFailure?
    /// Where "Rename to …" moved the file, until DocumentGroup reports the new `fileURL` itself.
    @State private var renamedFileURL: URL?
    @State private var renameError: String?
    @State private var isRenaming = false
    /// The window this document was recorded for as its last document (`LastDocumentReopener`).
    @State private var lastDocumentSceneID: String?
    @State private var linkPrompt: LinkPrompt?
    @State private var showsNoHeadingsAlert = false
    @State private var dismissedFolderBanner: URL?
    /// How far the bar (and banner) overlap the editor, which extends under them.
    @State private var barInset: CGFloat = 0
    private static let documentScreenSpace = "documentScreen"
    @ObservedObject private var folderAccessManager = FolderAccessManager.shared
    private var typography = IOSTypographySettings()
    @State private var features = IOSDocumentFeaturesModel()
    @State private var sceneActions = SceneActions()

    // Explicit, because `typography` is a private stored property, which would
    // otherwise make the memberwise initializer private.
    /// `startingIn` overrides what the document opens in (`DocumentActivityModel.opening(isNew:)`:
    /// reading, or writing with the keyboard up for a document with no file or no text, or one
    /// `DocumentCreation` registered), for previews and tests. `writingDefaults` holds the writing
    /// aids' starting point (`WritingDefaults`): a suite in previews and tests.
    init(document: Binding<SwashDocument>, fileURL: URL?, startingIn: DocumentActivity? = nil,
         writingDefaults: UserDefaults = .standard) {
        _document = document
        self.fileURL = fileURL
        let model: DocumentActivityModel
        if let startingIn {
            model = DocumentActivityModel(startingIn: startingIn, defaults: writingDefaults)
        } else {
            // A file Swash just created (`DocumentCreation`) opens for writing even with text in it,
            // and so does one a shortcut opened for writing (`DocumentOpenRequests`); claimed by the
            // first `init`, whose model is the one `@State` keeps
            let isNew = DocumentCreation.claim(fileURL)
                || DocumentActivityModel.isNewDocument(text: document.wrappedValue.text, fileURL: fileURL)
            model = DocumentActivityModel.opening(isNew: isNew, request: DocumentOpenRequests.claim(fileURL),
                                                  defaults: writingDefaults)
        }
        model.fileURL = fileURL
        _activity = State(initialValue: model)
        _barIsWriting = State(initialValue: model.isWriting)
    }

    /// What the document screen shows around the editor.
    private var chrome: IOSDocumentChrome {
        IOSDocumentChrome(isWriting: activity.isWriting, distractionFree: distractionFree)
    }

    private var unreadableFolderURL: URL? {
        guard let folder = MarkdownParser.unreadableRelativeFolder(in: document.text, baseURL: currentFileURL),
              folder != dismissedFolderBanner else { return nil }
        return folder
    }

    /// The document with its title menu, sheets and alerts; split from `body` so the type checker
    /// keeps up with the chain.
    private var withDialogs: some View {
        documentLayout
        .toolbarTitleMenu {
            if let suggestion = titleSuggestion, canRenameToSuggestion {
                Button {
                    renameDocument(to: suggestion)
                } label: {
                    Label("Rename to “\(suggestion)”", systemImage: "pencil")
                }
            }
        }
        .modifier(IOSDocumentFeatures(model: features, text: document.text, editor: editor, partnerPaused: $partnerPaused,
                                        document: activity))
        .sheet(isPresented: $showingSettings) {
            IOSSettingsView()
        }
        .sheet(isPresented: $showingConflictSheet) {
            if let url = currentFileURL {
                ConflictResolutionSheet(url: url, onKeep: { version in
                    showingConflictSheet = false
                    resolveConflicts(keeping: version, at: url)
                }, onKeepBoth: {
                    showingConflictSheet = false
                    resolveConflictsKeepingBoth(at: url)
                }, onCancel: { showingConflictSheet = false })
            }
        }
        .alert("Couldn’t Rename", isPresented: Binding(
            get: { renameError != nil },
            set: { if !$0 { renameError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(renameError ?? "")
        }
        .onChange(of: fileURL) { _, newURL in
            renamedFileURL = nil
            // Saved for the first time, renamed or moved: the writing partner mode goes with it (GOTCHAS #208)
            if let newURL { activity.fileURL = newURL }
        }
        .alert("Couldn’t Resolve Conflict", isPresented: Binding(
            get: { conflictError != nil },
            set: { if !$0 { conflictError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(conflictError ?? "")
        }
        .alert(linkPrompt?.isEditing == true ? "Edit Link" : "Add Link", isPresented: Binding(
            get: { linkPrompt != nil },
            set: { if !$0 { linkPrompt = nil } }
        ), presenting: linkPrompt) { prompt in
            TextField("https://example.com", text: Binding(
                get: { linkPrompt?.url ?? "" },
                set: { linkPrompt?.url = $0 }
            ))
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .autocorrectionDisabled()
            Button(prompt.isEditing ? "Update" : "Add") { applyLink(linkPrompt?.url ?? "", selection: prompt.selection) }
            if prompt.isEditing {
                Button("Remove Link", role: .destructive) { applyLink(nil, selection: prompt.selection) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("No Headings Yet", isPresented: $showsNoHeadingsAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("A table of contents lists the document’s headings. Add a heading, such as a line starting with “## ”, then insert it again.")
        }
    }

    var body: some View {
        withDialogs
        // The same closures on every pass: a new one each body re-ran the scene's commands,
        // and so DocumentGroup's content, in a loop that left the screen blank (GOTCHAS #116)
        .focusedSceneValue(\.formatCommandHandler, sceneActions.formatCommand)
        .focusedSceneValue(\.insertCommandHandler, sceneActions.insertCommand)
        .focusedSceneValue(\.distractionFreeToggle, DistractionFreeToggle(isOn: distractionFree,
                                                                           toggle: sceneActions.toggleDistractionFree))
        .focusedSceneValue(\.viewModeSelection, ViewModeSelection(current: viewMode,
                                                                   select: sceneActions.selectViewMode))
        .focusedSceneValue(\.documentActivity, activity.activity)
        .focusedSceneValue(\.writingAids, WritingAidsControl(activity))
        // Edit › Writing Partner and its shortcuts change this document's mode (GOTCHAS #208)
        .focusedSceneValue(\.writingPartnerMode, WritingPartnerModeControl(activity))
        .focusedSceneValue(\.showProPaywall, sceneActions.showProPaywall)
        .onChange(of: partnerPaused) { _, paused in
            editor.setPartnerPaused(paused)
        }
        .onAppear {
            editor.activity = activity
            editor.onPartnerPauseChange = { partnerPaused = $0 }
            editor.onRequestProPaywall = { features.showingProPaywall = true }
            editor.onFindHintChange = { hint in
                withAnimation(SwashMotion.chrome()) { findHint = hint }
            }
            // The editor's bar and panels record the use themselves (`invokeFormatCommand`)
            editor.onFormatCommand = { handleFormatCommand($0) }
            editor.onNoHeadingsForTOC = { showsNoHeadingsAlert = true }
            sceneActions.onFormatCommand = { handleFormatCommand($0, recordsUse: true) }
            sceneActions.onInsertCommand = { handleInsertCommand($0) }
            sceneActions.onToggleDistractionFree = {
                withChromeAnimation { distractionFree.toggle() }
            }
            sceneActions.onSelectViewMode = { viewMode = $0 }
            sceneActions.onShowProPaywall = { features.showingProPaywall = true }
            editor.flavor = document.flavor
            // The partner's model warms as the document enters writing (`IOSEditorController.activity`),
            // not as it opens to be read
            refreshConflicts()
            // Relaunching Swash reopens this document until it's closed
            if let url = currentFileURL { LastDocumentReopener.documentDidOpen(url) { lastDocumentSceneID = $0 } }
        }
        .onChange(of: document.flavor) { _, flavor in
            editor.flavor = flavor
        }
        .onChange(of: activity.isWriting) { _, isWriting in
            // On the next turn of the run loop: set in the same update as the change (which UIKit
            // starts, from the text view taking focus), the bar took the new items without animating
            // (GOTCHAS #170)
            let motion = SwashMotion.chrome(reduceMotion: reduceMotion)
            DispatchQueue.main.async {
                withAnimation(motion) { barIsWriting = isWriting }
            }
        }
        .onChange(of: viewMode) { _, _ in
            findHint = nil
        }
        .onChange(of: fileURL) { _, _ in
            refreshConflicts()
        }
        .onChange(of: currentFileURL) { oldURL, newURL in
            guard oldURL?.standardizedFileURL != newURL?.standardizedFileURL else { return }
            // The old location is forgotten once the new one is recorded (a turn later), so ending
            // Swash in between never leaves nothing to reopen
            if let newURL {
                LastDocumentReopener.documentDidOpen(newURL, knownSceneID: lastDocumentSceneID) { sceneID in
                    lastDocumentSceneID = sceneID
                    if let oldURL { LastDocumentReopener.store.forget(oldURL, sceneID: sceneID) }
                }
            } else if let oldURL {
                LastDocumentReopener.store.forget(oldURL, sceneID: lastDocumentSceneID)
            }
        }
        .onDisappear {
            // Closed back to the browser: relaunching shows the browser, not this document
            if let url = currentFileURL { LastDocumentReopener.documentDidClose(url, sceneID: lastDocumentSceneID) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                editor.takeOpeningFocusIfNeeded()
                WritingPartnerActiveVoice.shared.documentFlavor = document.flavor
                editor.prewarmWritingPartner()
                refreshConflicts()
            }
        }
    }

    /// At regular width (iPad) the outline is the sidebar of a system split view, with the
    /// system's sidebar button; in compact width it's a sheet from the toolbar's Outline button.
    @ViewBuilder
    private var documentLayout: some View {
        if horizontalSizeClass == .regular {
            NavigationSplitView(columnVisibility: Binding(
                get: { chrome.showsOutline(outlineVisible) ? .all : .detailOnly },
                set: { if !chrome.hidesInterface { outlineVisible = $0 != .detailOnly } }
            )) {
                IOSOutlineSidebar(model: features, text: document.text, editor: editor,
                                  isVisible: chrome.showsOutline(outlineVisible), fileURL: currentFileURL,
                                  flavor: flavorBinding,
                                  showInfo: { features.showInfo(text: document.text, editor: editor) },
                                  showSettings: { showingSettings = true })
            } detail: {
                documentScreen
            }
            // DocumentGroup's own bar would sit above the columns' bars; the detail column's
            // bar already carries the document's back button and title menu
            .background(DocumentBarHider())
        } else {
            documentScreen
        }
    }

    /// The editor with its toolbar; the detail column on iPad.
    private var documentScreen: some View {
        // The editors fill the window, so text scrolls under the navigation bar and gets its
        // scroll-edge effect; the banner joins that bar instead of pushing the editor down
        ZStack {
            // The editor reaches up under the bar (and banner) by however far its top sits above
            // the safe area, which is this ZStack's top. Measured in the ZStack's own space, not
            // as two global positions: an iPhone Duo's fold left a stale global position behind,
            // so leaving distraction-free on the open screen put the first line under the bar
            // (GOTCHAS #135)
            content(topInset: barInset)
                .onGeometryChange(for: CGFloat.self) {
                    -$0.frame(in: .named(Self.documentScreenSpace)).minY
                } action: { barInset = max(0, $0) }
                .ignoresSafeArea(.container, edges: [.top, .bottom])
        }
        .coordinateSpace(.named(Self.documentScreenSpace))
        .overlay(alignment: .topTrailing) {
            // Distraction-free hides the bar, so its exit and the focus options float here
            if chrome.showsFloatingControl {
                distractionFreeControl
                    .padding(.trailing, 16)
                    .padding(.top, 8)
                    // Grows out of the corner the bar's items left from, and shrinks back into it
                    .transition(SwashMotion.popTransition(anchor: .topTrailing, reduceMotion: reduceMotion))
            }
        }
        .overlay(alignment: .bottom) {
            // Above the find bar, which sits over the keyboard or at the bottom of the screen
            if let findHint, viewMode == .preview {
                EditorFindHintView(hint: findHint, onShowInSource: { showInSource(findHint) },
                                   onDismiss: { withAnimation(SwashMotion.chrome(reduceMotion: reduceMotion)) { self.findHint = nil } })
                    .padding(.bottom, 8)
                    .transition(SwashMotion.edgeTransition(.bottom, reduceMotion: reduceMotion))
            }
        }
        .safeAreaBar(edge: .top) {
            if let failure = saveFailure {
                SaveFailureBanner(
                    failure: failure,
                    onSaveAs: { saveAsFromFailure() },
                    onRescueCopy: { rescueCopyFromFailure() },
                    onShare: { DocumentSaveRecovery.presentShareFallback(text: document.text) }
                )
            }
            // Conflict and folder-access banners stay visible in Focus Mode: they guard the file
            if !chrome.hidesInterface {
                if conflictCount > 0 {
                    ConflictBanner(count: conflictCount) { showingConflictSheet = true }
                }
                if let folderURL = unreadableFolderURL {
                    folderAccessBanner(for: folderURL)
                }
            }
        }
        .toolbar { toolbar }
        // Only distraction-free hides the bar: Focus dimming changes the text's colour, not the screen
        .toolbar(chrome.navigationBarHidden ? .hidden : .visible, for: .navigationBar)
        .toolbarRole(.editor)
        .background(DocumentShareBridge(source: exportSource, model: features, onSaveErrorStateChange: { hasError in
            handleSaveErrorStateChange(hasError)
        }))
        // Opening or closing an iPhone Duo: tidy up, then fold the old page into the new layout
        .background(FoldTransitionHost(onHingeMove: { prepareForDisplayChange() }))
    }

    private func handleSaveErrorStateChange(_ hasError: Bool) {
        if hasError {
            if distractionFree {
                distractionFree = false
            }
            if saveFailure == nil {
                let isOutOfSpace = Self.isLocalVolumeFull(around: currentFileURL)
                saveFailure = SaveFailure(
                    fileURL: currentFileURL,
                    title: documentTitle,
                    errorDescription: isOutOfSpace
                        ? "There isn’t enough free storage space to save this note."
                        : "The file couldn’t be saved to its current location.",
                    isPermissionError: false,
                    isOutOfSpaceError: isOutOfSpace
                )
            }
        } else {
            saveFailure = nil
        }
    }

    private static func isLocalVolumeFull(around url: URL?) -> Bool {
        let target = url?.deletingLastPathComponent() ?? FileManager.default.temporaryDirectory
        if let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage {
            return available <= 0
        }
        return false
    }

    private func saveAsFromFailure() {
        DocumentSaveRecovery.presentExportPicker(text: document.text, title: documentTitle) { exportedURL in
            guard let exportedURL else { return }
            saveFailure = nil
            DocumentOpener.open(exportedURL)
        }
    }

    private func rescueCopyFromFailure() {
        do {
            let rescuedURL = try DocumentSaveRecovery.writeEmergencyCopy(
                text: document.text,
                title: documentTitle,
                pathExtension: currentFileURL?.pathExtension ?? "md"
            )
            saveFailure = nil
            DocumentOpener.open(rescuedURL)
        } catch {
            DocumentSaveRecovery.presentShareFallback(text: document.text)
        }
    }

    /// Switches to Source and searches there for what the Formatted editor's find bar couldn't show.
    private func showInSource(_ hint: EditorFindHint) {
        findHint = nil
        editor.presentFindInNextEditor(query: hint.query, showingReplace: hint.skipped > 0)
        viewMode = .edit
    }

    /// Before the document moves to the other display: transient menus would come back in the
    /// wrong place, and the move is a natural point to save.
    private func prepareForDisplayChange() {
        (editor.textView as? StyledUITextView)?.dismissBlockMenu()
        Task { await DocumentOpener.saveOpenDocuments() }
    }

    /// Distraction-free writing's one control: tap to leave it, touch and hold for the focus
    /// options (the Writing menu's, which is hidden with the bar).
    private var distractionFreeControl: some View {
        Menu {
            IOSWritingAidsMenuItems(aids: activity.aidsBinding)
                .labelStyle(.titleOnly)
            Divider()
            Button("Exit Distraction-Free Writing") {
                exitDistractionFree()
            }
        } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 36, height: 36)
        } primaryAction: {
            exitDistractionFree()
        }
        .buttonStyle(.glass)
        .accessibilityLabel("Exit Distraction-Free Writing")
        .accessibilityHint("Touch and hold for focus options.")
        .accessibilityIdentifier("ExitDistractionFreeButton")
    }

    private func exitDistractionFree() {
        withAnimation(SwashMotion.chrome(reduceMotion: reduceMotion)) {
            distractionFree = false
        }
    }

    /// The editors ignore the top safe area so text scrolls under the bar; `topInset` is the
    /// bar's (and banner's) height, which they apply as a content inset.
    @ViewBuilder
    private func content(topInset: CGFloat) -> some View {
        if viewMode == .preview {
            styledEditor(topInset: topInset)
        } else {
            sourceEditor(topInset: topInset)
        }
    }

    /// Edit Text for every flavour: Slack mrkdwn is parsed onto the same model (SlackMarkdown).
    private func styledEditor(topInset: CGFloat) -> some View {
        StyledTextView(text: $document.text, controller: editor, flavor: document.flavor, baseURL: currentFileURL,
                       formattingEnabled: !chrome.hidesInterface, topInset: topInset,
                       writingOptions: typography.writingOptions(activity: activity.activity, aids: activity.aids,
                                                                 distractionFree: chrome.hidesInterface),
                       typography: typography.scaled,
                       reuseKey: folderAccessManager.accessGrantedTrigger)
            .id(folderAccessManager.accessGrantedTrigger)
    }

    private func sourceEditor(topInset: CGFloat) -> some View {
        SourceTextView(
            text: $document.text,
            controller: editor,
            formattingEnabled: !chrome.hidesInterface,
            topInset: topInset,
            flavor: document.flavor,
            baseURL: currentFileURL,
            textSize: typography.stored.textSize
        )
    }

    /// The Mac's default toolbar (#377): the partner switch while writing, Share and the system
    /// overflow; New Document, Undo / Redo and Find join them when there's room.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        IOSDocumentToolbar(model: features, text: document.text, editor: editor, document: activity,
                           fileURL: currentFileURL, regularWidth: horizontalSizeClass == .regular,
                           isWriting: barIsWriting, aids: activity.aidsBinding,
                           distractionFree: $distractionFree, partnerPaused: $partnerPaused,
                           viewMode: $viewMode, flavor: flavorBinding,
                           isSharing: features.exporting != nil,
                           onShare: { presentShareSheet() },
                           onShowSettings: { showingSettings = true })
    }

    /// Shares the document through the system share sheet (`IOSPresenter.shareDocument`),
    /// providing multiple representations (formatted text for Notes, plain text for Messages,
    /// Mail and Notion, the `.md` file for AirDrop and Save to Files, and a print formatter for
    /// Print) along with custom actions for Export as PDF, Export as HTML, Copy as Rich Text,
    /// and Copy HTML (GOTCHAS #55, #183). The toolbar's Share stays a primary item (GOTCHAS #55).
    private func presentShareSheet() {
        IOSPresenter.shareDocument(source: exportSource, model: features)
    }

    /// Changing flavour converts the text in place, as on the Mac.
    private var flavorBinding: Binding<MarkdownFlavor> {
        Binding(
            get: { document.flavor },
            set: { newFlavor in
                guard newFlavor != document.flavor else { return }
                var updated = document
                updated.text = MarkdownParser.convert(document.text, from: document.flavor, to: newFlavor)
                updated.flavor = newFlavor
                document = updated
            }
        )
    }

    private var exportSource: DocumentExporter.Source {
        DocumentExporter.Source(text: document.text, flavor: document.flavor, fileURL: currentFileURL, title: documentTitle)
    }

    /// The document's current location, including a rename made from the title menu.
    private var currentFileURL: URL? { renamedFileURL ?? fileURL }

    private var documentTitle: String {
        if let name = currentFileURL?.deletingPathExtension().lastPathComponent, !name.isEmpty {
            return name
        }
        return "Untitled"
    }

    private var titleSuggestion: String? {
        MarkdownTitleSuggestion.suggest(from: document.text)
    }

    private var canRenameToSuggestion: Bool {
        guard let suggestion = titleSuggestion, !suggestion.isEmpty else { return false }
        return documentTitle != suggestion
    }

    private func renameDocument(to newTitle: String) {
        guard !isRenaming, let sourceURL = currentFileURL else { return }
        let ext = sourceURL.pathExtension.isEmpty ? "md" : sourceURL.pathExtension
        let sanitized = IOSDocumentFeaturesModel.fileName(newTitle)
        let parentFolder = sourceURL.deletingLastPathComponent()
        var destinationURL = parentFolder.appendingPathComponent(sanitized).appendingPathExtension(ext)
        if destinationURL.standardizedFileURL == sourceURL.standardizedFileURL { return }

        var counter = 2
        while FileManager.default.fileExists(atPath: destinationURL.path) && destinationURL.standardizedFileURL != sourceURL.standardizedFileURL {
            destinationURL = parentFolder.appendingPathComponent("\(sanitized) \(counter)").appendingPathExtension(ext)
            counter += 1
        }

        isRenaming = true
        Task { @MainActor in
            defer { isRenaming = false }
            do {
                let movedTo = try await DocumentOpener.renameOpenDocument(from: sourceURL, to: destinationURL)
                renamedFileURL = movedTo
                // The document's writing partner mode goes with it (GOTCHAS #208)
                activity.fileURL = movedTo
            } catch {
                renameError = "“\(sourceURL.lastPathComponent)” couldn’t be renamed. \(error.localizedDescription)"
            }
        }
    }

    private func folderAccessBanner(for folderURL: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.badge.questionmark")
                .foregroundStyle(Color.accentColor)
            Text("Allow access to **\(folderURL.lastPathComponent)** to show linked images.")
                .font(.footnote)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button("Allow…") {
                FolderAccessManager.shared.promptForAccess(to: folderURL) { success in
                    if success { dismissedFolderBanner = nil }
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("GrantFolderAccessButton")
            Button {
                dismissedFolderBanner = folderURL
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("DismissFolderAccessButton")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        // The system's margin inside the safe area, which is asymmetric on the iPhone Duo's outer
        // display (camera on one side, the vertical bar on the other), not a fixed inset (#65)
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    // MARK: - Conflicts & Folder Links

    private func refreshConflicts() {
        let count = currentFileURL.map { DocumentConflicts.unresolved(at: $0).count } ?? 0
        if count != conflictCount { conflictCount = count }
    }

    private func resolveConflicts(keeping version: NSFileVersion?, at url: URL) {
        do {
            if let text = try DocumentConflicts.resolve(at: url, keeping: version) {
                commit(MarkdownEdit(text: text, selection: NSRange(location: 0, length: 0)),
                       actionName: "Keep Other Version")
            }
        } catch {
            conflictError = error.localizedDescription
        }
        refreshConflicts()
    }

    private func resolveConflictsKeepingBoth(at url: URL) {
        do {
            _ = try DocumentConflicts.resolveKeepingBoth(at: url)
        } catch {
            conflictError = error.localizedDescription
        }
        refreshConflicts()
    }

    /// Opens a relative or `file:` note link in the document's folder, if it points to one.
    private func openRelativeNoteIfPossible(_ url: URL) -> Bool {
        guard let fileURL = currentFileURL else { return false }
        let root = fileURL.deletingLastPathComponent().standardizedFileURL
        _ = FolderAccessManager.shared.ensureAccess(for: root)
        guard let resolved = NoteLinkResolver.resolve(url.absoluteString, from: fileURL, root: root) else {
            return false
        }
        DocumentOpener.open(resolved)
        return true
    }

    // MARK: - Formatting

    /// Formatting writes the document's flavour: Slack mrkdwn gets `*bold*`, `_italic_`, `~strike~`
    /// and `<url|text>` links (SlackMarkdown.swift).
    ///
    /// Every format and insert command enters writing first, focusing the editor and keeping the
    /// selection (a caret on the first fully visible line when there's none to act on).
    /// `recordsUse` counts the command for the keyboard bar (`RecentFormatCommands`), for the menus
    /// and keyboard shortcuts; the editor's own bar and panels count it themselves.
    private func handleFormatCommand(_ command: FormatCommand, recordsUse: Bool = false) {
        guard editor.enterWriting(.command, focus: true) else { return }
        if recordsUse { RecentFormatCommands.shared.record(command) }
        let selection = editor.isAttached ? editor.selection : NSRange(location: (document.text as NSString).length, length: 0)
        if command == .link {
            let current = FormatCommandEdits.activeLink(text: document.text, selection: selection, flavor: document.flavor)
            let clipboard = PlatformPasteboard.string.flatMap { URL(string: $0)?.scheme != nil ? $0 : nil }
            linkPrompt = LinkPrompt(url: current ?? clipboard ?? "", isEditing: current != nil, selection: selection)
            return
        }
        guard let edit = FormatCommandEdits.edit(for: command, text: document.text, selection: selection, flavor: document.flavor) else {
            return
        }
        commit(edit, actionName: command.actionName)
    }

    private func handleInsertCommand(_ command: InsertCommand) {
        guard editor.enterWriting(.command, focus: true) else { return }
        if let textView = editor.textView {
            switch command {
            case .block(let kind):
                textView.handleInsertBlock(kind)
            case .callout(let alertType):
                textView.handleInsertCallout(alertType)
            case .image(let source):
                textView.handleInsertImageSource(source)
            case .footnote:
                textView.handleInsertFootnote()
            case .tableOfContents:
                textView.handleInsertTableOfContents()
            }
            return
        }
        let selection = NSRange(location: (document.text as NSString).length, length: 0)
        switch command {
        case .block(let kind):
            let edit = MarkdownEditingCommands.insertBlock(kind, text: document.text, at: selection.location)
            commit(edit, actionName: "Insert \(kind.title)")
        case .callout(let alertType):
            let edit = MarkdownEditingCommands.insertBlock(.callout, calloutType: alertType, text: document.text, at: selection.location)
            let actionName = alertType == .note ? "Insert Callout" : "Insert \(alertType.title) Callout"
            commit(edit, actionName: actionName)
        case .image:
            let edit = MarkdownEditingCommands.insertBlock(.image, text: document.text, at: selection.location)
            commit(edit, actionName: "Insert Image")
        case .footnote:
            guard let edit = MarkdownFormatting(text: document.text, flavor: document.flavor).insertFootnote(selection: selection) else { return }
            commit(edit, actionName: "Insert Footnote")
        case .tableOfContents:
            guard let edit = MarkdownEditingCommands.insertTableOfContents(text: document.text, selection: selection, flavor: document.flavor) else {
                showsNoHeadingsAlert = true
                return
            }
            commit(edit, actionName: "Insert Table of Contents")
        }
    }

    private func applyLink(_ url: String?, selection: NSRange) {
        let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed = trimmed, trimmed.isEmpty { return }
        guard let edit = FormatCommandEdits.link(trimmed, text: document.text, selection: selection, flavor: document.flavor) else { return }
        commit(edit, actionName: trimmed == nil ? "Remove Link" : "Link")
    }

    /// Edits go through the live text view so they can be undone (GOTCHAS #10).
    private func commit(_ edit: MarkdownEdit, actionName: String) {
        if editor.isAttached {
            editor.apply(edit, actionName: actionName)
            document.text = edit.text
            editor.focus()
        } else {
            document.text = edit.text
        }
    }

    /// The closures the scene's menu commands call, made once per view. Focused values aren't
    /// Equatable, so SwiftUI compares them by their bits: a closure created in `body` differs every
    /// time, re-running the commands that read it, then DocumentGroup's content closure, which hands
    /// this view a new `document` binding and runs `body` again (GOTCHAS #116).
    @MainActor
    private final class SceneActions {
        var onFormatCommand: (FormatCommand) -> Void = { _ in }
        var onInsertCommand: (InsertCommand) -> Void = { _ in }
        var onToggleDistractionFree: () -> Void = {}
        var onSelectViewMode: (ViewMode) -> Void = { _ in }
        var onShowProPaywall: () -> Void = {}

        /// A struct, not a bare closure: passing a closure to the generic `focusedSceneValue` wraps
        /// it in a new thunk each time, so even a stored one looked new on every pass.
        private(set) lazy var formatCommand = FormatCommandHandler { [unowned self] in
            onFormatCommand($0)
        }
        private(set) lazy var insertCommand = InsertCommandHandler { [unowned self] in
            onInsertCommand($0)
        }
        private(set) lazy var toggleDistractionFree: () -> Void = { [unowned self] in
            onToggleDistractionFree()
        }
        private(set) lazy var selectViewMode: (ViewMode) -> Void = { [unowned self] in
            onSelectViewMode($0)
        }
        private(set) lazy var showProPaywall = ProPaywallAction { [unowned self] in
            onShowProPaywall()
        }
    }

    private struct LinkPrompt {
        var url: String
        let isEditing: Bool
        let selection: NSRange
    }
}

/// Hides the bar of the navigation controller DocumentGroup puts the document in, while the
/// iPad split view is on screen. SwiftUI repeats the document's back button and title menu in
/// the detail column's bar, but ignores `.toolbar(.hidden, for: .navigationBar)` for its own
/// bar, so both showed (GOTCHAS #76). Removing the view (compact width) brings the bar back.
private struct DocumentBarHider: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.hideBar() }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.restoreBar() }

    final class Controller: UIViewController {
        private weak var hiddenIn: UINavigationController?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            parent == nil ? restoreBar() : hideBar()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            hideBar()
        }

        func hideBar() {
            guard let navigation = navigationController else { return }
            hiddenIn = navigation
            if !navigation.isNavigationBarHidden { navigation.setNavigationBarHidden(true, animated: false) }
        }

        func restoreBar() {
            hiddenIn?.setNavigationBarHidden(false, animated: false)
            hiddenIn = nil
        }
    }
}

private extension FormatCommand {
    /// The Undo menu's name for the edit: the manifest label ("Undo Heading 2"), without a
    /// trailing ellipsis. Only Swash's own commands are named here.
    var actionName: String {
        if let label = label {
            return label.hasSuffix("…") ? String(label.dropLast()) : label
        }
        switch self {
        case .callout: return "Callout"
        case .footnote: return "Footnote"
        case .tableOfContents: return "Table of Contents"
        default: return "Format"
        }
    }
}
/// What the iOS document screen shows around the editor (docs/READING_AND_WRITING.md, principles 2
/// and 5). Distraction-free writing is the only thing that hides the interface, and only while the
/// document is being written; Focus dimming changes the text's colour, never the screen.
struct IOSDocumentChrome: Equatable {
    var isWriting: Bool
    var distractionFree: Bool

    /// Distraction-free writing in effect: the bar, outline, banners and formatting bar are hidden.
    var hidesInterface: Bool { isWriting && distractionFree }
    var navigationBarHidden: Bool { hidesInterface }
    /// The top-right control (exit distraction-free, focus options) replaces the hidden bar.
    var showsFloatingControl: Bool { hidesInterface }

    /// Whether the outline sidebar shows, given whether the person has it open.
    func showsOutline(_ requested: Bool) -> Bool { requested && !hidesInterface }
}

#Preview("iOS Editor") {
    @Previewable @State var document = SwashSampleDocument.standard
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil)
    }
}

/// A new document opens for writing with the editor focused, so the keyboard comes up (with a
/// hardware keyboard, just the caret), READING_AND_WRITING_PLAN.md section 1.3.
#Preview("iOS Editor - New Document") {
    @Previewable @State var document = SwashDocument(text: "")
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil)
    }
}

/// Focus dimming keeps the navigation bar and the outline: only distraction-free writing hides them.
#Preview("iOS Editor - Focus Mode") {
    @Previewable @State var document = SwashSampleDocument.standard
    let defaults: UserDefaults = {
        let suite = UserDefaults(suiteName: "focus-mode-preview")!
        suite.set(true, forKey: WritingDefaults.focusMode)
        return suite
    }()
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil, startingIn: .writing, writingDefaults: defaults)
    }
    .defaultAppStorage(defaults)
}

/// A document with its own writing aids: the starting point has none, and this document turned
/// Typewriter on. The next document opened starts with Typewriter on too (plan section 4).
#Preview("iOS Editor - Writing Aids per Document") {
    @Previewable @State var document = SwashSampleDocument.standard
    let defaults: UserDefaults = {
        let suite = UserDefaults(suiteName: "writing-aids-per-document-preview")!
        WritingDefaults.choose(WritingAids(focusMode: false, focusUnit: .sentence, typewriter: true), in: suite)
        return suite
    }()
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil, startingIn: .writing, writingDefaults: defaults)
    }
    .defaultAppStorage(defaults)
}

/// Reading: no caret, keyboard, formatting bar or insert affordance, and read-only tables laid out
/// as they are while writing. A tap, a typed key, Paste, a Format command, a checkbox or a table
/// cell enters writing; scrolling, selecting and Find don't.
#Preview("iOS Editor - Reading") {
    @Previewable @State var document = SwashSampleDocument.tablesAndMath
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil, startingIn: .reading)
    }
}

/// Reading shows no marks on the text: no spelling underlines, and no writing partner or its
/// pause item (READING_AND_WRITING_PLAN.md, PR 9). Tap into the text: the system's underlines come
/// back, and the partner introduces itself at the first keystroke, not before.
#Preview("iOS Editor - Reading, Misspelt Text") {
    @Previewable @State var document = SwashSampleDocument.misspelt
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil, startingIn: .reading)
    }
}

/// Reading with Focus and Typewriter chosen: scroll, then tap. Writing starts without moving the
/// text (Typewriter's inset is made up by the scroll offset, the caret isn't centred) and the
/// dimming cross-dissolves in; centring starts with the first edit or caret move (plan section 3).
#Preview("iOS Editor - Reading, Focus and Typewriter") {
    @Previewable @State var document = SwashSampleDocument.standard
    let defaults: UserDefaults = {
        let suite = UserDefaults(suiteName: "reading-writing-switch-preview")!
        suite.set(true, forKey: WritingDefaults.focusMode)
        suite.set(true, forKey: WritingDefaults.typewriterScrolling)
        return suite
    }()
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil, startingIn: .reading, writingDefaults: defaults)
    }
    .defaultAppStorage(defaults)
}

#Preview("iOS Editor - Dark Mode") {
    @Previewable @State var document = SwashSampleDocument.tablesAndMath
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil)
    }
    .preferredColorScheme(.dark)
}

#Preview("iOS Editor - iPad", traits: .landscapeLeft) {
    @Previewable @State var document = SwashSampleDocument.standard
    NavigationStack {
        IOSContentView(document: $document, fileURL: nil)
    }
}
#endif
