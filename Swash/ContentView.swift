//
//  ContentView.swift
//  Swash
//
//  Created by Jack James on 13/07/2026.
//

#if os(macOS)
import SwiftUI
import MacAppKitExtras
import UniformTypeIdentifiers
import PixerateMarkdown

struct BubbleMenuSizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}

struct WindowAccessor: NSViewRepresentable {
    @Binding var window: NSWindow?
    
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            self.window = view.window
        }
        return view
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {
        if self.window != nsView.window {
            DispatchQueue.main.async {
                self.window = nsView.window
            }
        }
    }
}

/// One `ScrollSync` per file, so a window that switches files doesn't carry the scroll position over.
/// A plain class, so asking for the current sync during a view update changes no SwiftUI state.
@MainActor
final class ScrollSyncStore {
    private var key: URL?
    private var sync = ScrollSync()

    func sync(for key: URL?) -> ScrollSync {
        if key != self.key {
            self.key = key
            sync = ScrollSync()
        }
        return sync
    }
}

struct ContentView: View {
    @Binding var document: SwashDocument
    var fileURL: URL? = nil
    /// Identifies the file shown, in windows that switch between files. Changing it gives the
    /// editor a fresh text view, selection and scroll position, while the window's toolbar stays.
    var documentID: URL? = nil
    /// The outline shown by a sidebar outside this view (a folder window's). Without one, the
    /// view shows its own outline in a leading split view column.
    var hostedOutline: DocumentOutlineState? = nil
    /// False for documents SwiftUI opened read-only (a locked file, a version being browsed).
    /// Agent tools then only read (#49).
    var isEditable: Bool = true
    /// What the document opens in; nil for the app's default (`DocumentActivityModel.openingActivity(isNew:)`:
    /// reading, or writing for an untitled or empty document). Previews and tests set it.
    var startingIn: DocumentActivity? = nil
    /// Where the writing aids' starting point is read and remembered (`WritingDefaults`); a suite in
    /// previews and tests.
    var writingDefaults: UserDefaults = .standard
    /// Set by `FolderWorkspace` when an open file was deleted externally and recreated on disk.
    var recreatedFileURL: URL? = nil
    var onDismissRecreatedFile: (() -> Void)? = nil
    
    @State private var viewMode: ViewMode = .preview
    /// Matches the find bar can't show in Formatted (in tables and images), or that Replace All
    /// skipped (#271).
    @State private var findHint: EditorFindHint?
    @State private var selectedRange: NSRange? = nil
    @State private var selectionRect: NSRect? = nil
    @State private var cellSelectionRect: NSRect? = nil
    @State private var cellActiveFormats: Set<FormatAction> = []
    @State private var bubbleMenuSize: CGSize = CGSize(width: 414, height: 40)
    
    @State private var window: NSWindow? = nil
    @State private var scrollSyncs = ScrollSyncStore()
    private var scrollSync: ScrollSync { scrollSyncs.sync(for: documentID) }

    @ObservedObject private var folderAccessManager = FolderAccessManager.shared
    @State private var editor = SwashEditorController()
    /// Whether the file shown is being read or written: a new model for each file a folder window
    /// shows, and for a document that becomes read-only (READING_AND_WRITING.md).
    @State private var activities = DocumentActivityStore()
    private var activity: DocumentActivityModel {
        let model = activities.model(for: documentID, canWrite: isEditable, startingIn: startingIn,
                         isNew: DocumentCreation.claim(documentID ?? fileURL)
                            || DocumentActivityModel.isNewDocument(text: document.text, fileURL: fileURL ?? documentID),
                         request: DocumentOpenRequests.claim(documentID ?? fileURL),
                         defaults: writingDefaults)
        // So a shortcut can find the open document (not observed, so this changes no view state)
        if model.fileURL == nil { model.fileURL = documentID ?? fileURL ?? windowDocumentURL }
        return model
    }
    /// The document's agent tools, shared by MCP agents (`AgentToolsHookup`) and Pixie.
    @State private var agentSession = AgentDocumentSession()
    /// Whether the Pixie inspector is open (View › Show Pixie, ⌥⌘I).
    @State private var showPixie = false

    /// Pixie's chat for a document window, set by the app at launch. Nil where Pixie isn't built in
    /// (the Quick Look extension compiles this view too), which hides her toggle and menu item.
    nonisolated(unsafe) static var pixieInspector: (@MainActor (AgentDocumentSession, String, @escaping () -> Void) -> AnyView)?
    @State private var focusedActions = FocusedActions()
    @State private var dismissedFolderBanner: URL? = nil
    /// Per window, so each document keeps its own outline open or closed (and it's restored with
    /// the window).
    @SceneStorage("showOutline") private var showOutline = false
    @State private var ownOutline = DocumentOutlineState()
    private var outlineState: DocumentOutlineState { hostedOutline ?? ownOutline }
    @State private var conflictCount = 0
    /// Outline and statistics of `insightsText`, refreshed once typing pauses so keystrokes don't
    /// pay for an extra whole-document parse.
    @State private var statistics = MarkdownStatistics.empty
    @State private var insightsText: String? = nil
    @State private var showConflictSheet = false
    @State private var saveFailure: SaveFailure? = nil

    /// Full screen without the toolbar, outline or status bar, with the text in a readable column.
    @State private var distractionFree = false
    @State private var enteredFullScreenForWriting = false
    /// Whether the writing partner is paused for the current document (#112).
    @State private var isPartnerPaused = false
    /// How many of the partner's marks are left to check (#128), for the status bar.
    @State private var partnerMarkCount = 0
    /// What the Edit menu's writing partner items can act on (#318).
    @State private var partnerMenuState = PartnerMenuState()
    /// Writing Partner Edits (#229): the partner's edit layers for this document.
    @State private var showPartnerEdits = false
    /// Swash Pro paywall sheet when choosing a Pro-gated partner mode (#268, #269).
    @State private var showProPaywall = false

    @AppStorage(EditorTypography.Keys.font) private var typographyFont: TypographyFont = .system
    @AppStorage(EditorTypography.Keys.textSize) private var typographyTextSize: Double = Double(EditorTypography.defaultTextSize)
    @AppStorage(EditorTypography.Keys.lineWidth) private var typographyLineWidth: TypographyLineWidth = .full
    @AppStorage(EditorTypography.Keys.theme) private var typographyTheme: EditorTheme = .system

    /// Settings › Appearance; changes restyle open documents live.
    private var typography: EditorTypography {
        EditorTypography(font: typographyFont, textSize: EditorTypography.clampedSize(typographyTextSize),
                         lineWidth: typographyLineWidth, theme: typographyTheme)
    }

    /// This document's Focus dimming and typewriter scrolling, only while it's being written.
    private var writingOptions: WritingOptions {
        WritingOptions(activity: activity.activity, focus: activity.aids.focus,
                       typewriter: activity.aids.typewriter,
                       readableColumn: distractionFree || typographyLineWidth == .readable,
                       columnWidth: typography.readableColumnWidth)
    }

    /// The window's document file when SwiftUI hasn't passed `fileURL`, looked up when the window
    /// attaches or becomes key rather than on every evaluation of `body`.
    @State private var windowDocumentURL: URL? = nil
    
    private var effectiveBaseURL: URL? {
        fileURL ?? windowDocumentURL
    }
    
    private func claimSeededTextIfNeeded() {
        guard fileURL == nil, document.text.isEmpty, let window = window else { return }
        if let seed = NewDocumentSeed.take(for: window) {
            document.text = seed
        }
    }

    /// A document that opened for writing because it's new (untitled, empty, or just created by a
    /// folder window) gets the keyboard once its window is known, after any seeded text.
    private func focusNewDocumentIfNeeded() {
        guard window != nil else { return }
        editor.takeOpeningFocusIfNeeded(waitingForText: !document.text.isEmpty)
    }

    private func refreshWindowDocumentURL() {
        let url = window?.representedURL ?? window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL }
        if url != windowDocumentURL { windowDocumentURL = url }
    }

    private func updateDraftName() {
        guard effectiveBaseURL == nil, let window = window,
              let doc = NSDocumentController.shared.document(for: window) else { return }
        doc.swashSuggestedDraftName = MarkdownTitleSuggestion.draftName(for: document.text)
    }

    /// Folder whose images can't be read, refreshed off the keystroke path (see `refreshFolderBanner`).
    @State private var unreadableFolder: URL? = nil
    @State private var bannerScannedText: String? = nil
    
    private var unreadableFolderURL: URL? {
        guard let unreadable = unreadableFolder, dismissedFolderBanner != unreadable else { return nil }
        return unreadable
    }
    
    /// Scans for unreadable relative images (a file-system check per image) once typing pauses,
    /// when the document's location changes and when folder access is granted.
    private func refreshFolderBanner() {
        let folder = MarkdownParser.unreadableRelativeFolder(in: document.text, baseURL: effectiveBaseURL)
        if folder != unreadableFolder { unreadableFolder = folder }
    }

    // The body is split into stages so each modifier chain type-checks on its own: as one
    // expression it exceeded the compiler's type-checking time limit on CI.
    var body: some View {
        withLifecycle
        .modifier(AgentToolsHookup(text: $document.text, editor: editor, name: documentTitle,
                                   readOnlyReason: isEditable ? nil : "the file is locked or can't be saved",
                                   flavor: document.flavor, documentID: documentID, session: agentSession))
        .inspector(isPresented: $showPixie) {
            Group {
                if let make = Self.pixieInspector {
                    make(agentSession, documentTitle) { showPixie = false }
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 340, max: 460)
        }
        .onChange(of: window) { _, window in
            if window?.isKeyWindow == true { documentWindowBecameKey() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if let window = window, notification.object as? NSWindow === window { documentWindowBecameKey() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            guard let window = window, notification.object as? NSWindow === window else { return }
            if let url = effectiveBaseURL { RecentlyClosedDocuments.shared.push(url) }
            if QuickCaptureController.shared.target?.window === window { QuickCaptureController.shared.target = nil }
            DocumentSaveRecovery.unregisterWindow(window)
            SwashEditorWindowRegistry.unregister(window: window)
        }
        .sheet(isPresented: $showConflictSheet) {
            if let url = effectiveBaseURL {
                ConflictResolutionSheet(url: url, onKeep: { version in
                    showConflictSheet = false
                    resolveConflicts(keeping: version, at: url)
                }, onKeepBoth: {
                    showConflictSheet = false
                    resolveConflictsKeepingBoth(at: url)
                }, onCancel: { showConflictSheet = false })
            }
        }
        .sheet(isPresented: $showPartnerEdits) {
            WritingPartnerEditsView(load: { editor.partnerLayerEdits() },
                                    revert: { editor.revertPartnerEdits($0) },
                                    onDone: { showPartnerEdits = false })
        }
        .sheet(isPresented: $showProPaywall) {
            if let makeSheet = WritingPartnerProBridge.shared.makePaywallSheet {
                makeSheet()
            }
        }
    }

    /// The outline and document layout with the toolbar.
    private var layoutWithToolbar: some View {
        let canWriteInToolbar = isEditable && activity.isWriting && !distractionFree
        return Group {
            if hostedOutline != nil {
                documentPane
            } else {
                NavigationSplitView(columnVisibility: outlineColumnVisibility) {
                    DocumentOutlineView(state: outlineState)
                        // The same header and widths as a folder window's sidebar (#324)
                        .safeAreaInset(edge: .top, spacing: 0) {
                            SidebarHeader {
                                Text("Outline")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, minHeight: SidebarMetrics.headerRowHeight, alignment: .leading)
                                    .padding(.leading, 4)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                        .navigationSplitViewColumnWidth(min: SidebarMetrics.minWidth, ideal: SidebarMetrics.idealWidth, max: SidebarMetrics.maxWidth)
                        // SwiftUI's own sidebar button gets the same identifier in every window, and
                        // AppKit throws when windows sharing "mainToolbar" both add it. See GOTCHAS.
                        .toolbar(removing: .sidebarToggle)
                } detail: {
                    documentPane
                }
            }
        }
        .toolbar(id: "mainToolbar") {
            if hostedOutline == nil {
                ToolbarItem(id: "outline", placement: .navigation) {
                    Toggle(isOn: $showOutline.animation()) {
                        Label("Outline", systemImage: "sidebar.left")
                    }
                    .help(showOutline ? "Hide the heading outline" : "Show the heading outline")
                    .disabled(distractionFree)
                }
            }
            
            ToolbarItem(id: "flexibleSpace", placement: .automatic) {
                Spacer()
            }

            ToolbarItem(id: "pixie", placement: .primaryAction) {
                if Self.pixieInspector != nil {
                Toggle(isOn: $showPixie) {
                    Label("Pixie", image: "pixie")
                }
                .help(showPixie ? "Hide Pixie" : "Ask Pixie to write or edit with you")
                .disabled(distractionFree)
                }
            }
            
            ToolbarItem(id: "viewMode", placement: .primaryAction) {
                Picker("View", selection: $viewMode) {
                    ForEach(ViewMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.icon)
                            .help(mode.tooltip)
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .help("Choose how the document is shown")
            }
            // Not in the default toolbar (docs/READING_AND_WRITING.md, principle 4): the View
            // menu switches with ⌘1 / ⌘2, and Customize Toolbar can add the switch back
            .defaultCustomization(.hidden)
            
            ToolbarItem(id: "writingPartner", placement: .primaryAction) {
                WritingPartnerToolbarMenu(
                    document: activity,
                    isPaused: $isPartnerPaused,
                    isEnabled: isEditable && activity.isWriting && !distractionFree,
                    onPauseToggle: {
                        if !NSApp.sendAction(#selector(SwashNSTextView.toggleWritingPartnerPause(_:)), to: nil, from: nil) {
                            handleDocumentCommand(.togglePartnerPause)
                        }
                    },
                    onShowEdits: { showPartnerEdits = true },
                    onShowPaywall: { showProPaywall = true }
                )
            }
            // In the default toolbar: since #269 this is where the mode is switched (it used to be
            // in Settings), with Edit › Writing Partner in the menu bar too. READING_AND_WRITING.md's
            // principle 4 hides only the Formatted/Source switch.

            ToolbarItem(id: "share", placement: .primaryAction) {
                ShareLink(
                    item: document.text,
                    subject: Text(documentTitle),
                    message: Text(document.text),
                    preview: SharePreview(Text(documentTitle), image: sharePreviewImage)
                ) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .help("Share raw Markdown text with other apps")
            }

            DocumentCustomizableToolbarContent(
                focusMode: activity.aidsBinding.focusMode,
                typewriterScrolling: activity.aidsBinding.typewriter,
                isEditable: isEditable,
                canEdit: canWriteInToolbar,
                distractionFree: distractionFree,
                flavor: document.flavor,
                statistics: statistics,
                selectionStatistics: selectionStatistics,
                onToggleDistractionFree: { toggleDistractionFree() },
                onShowPartnerEdits: { showPartnerEdits = true },
                inlineFind: editor.inlineFind,
                onFind: { showingReplace in
                    if showingReplace {
                        guard editor.enterWriting(.command, focus: false) else { return }
                    }
                    editor.presentFind(showingReplace: showingReplace)
                },
                onFormat: { handleFormatCommand($0) },
                onInsertImage: { chooseImageToInsert() },
                onExportPDF: { exportAction(.pdf) },
                onExportHTML: { exportAction(.html) },
                onPrint: { exportAction(.print) },
                onCopyRichText: { exportAction(.richText) },
                onCopyHTML: { exportAction(.htmlText) },
                onSelectFlavor: { requestFlavorChange(to: $0) }
            )
        }
    }

    /// Table-cell selection and window tracking.
    private var withSelectionTracking: some View {
        layoutWithToolbar
        .onReceive(NotificationCenter.default.publisher(for: .cellSelectionDidChange)) { notification in
            // Editing a table cell ends the text selection: the bubble menu belongs to the cell now
            if selectionRect != nil { selectionRect = nil }
            if selectedRange != nil { selectedRange = nil }
            if let userInfo = notification.userInfo, let rect = userInfo["rect"] as? NSRect {
                self.cellSelectionRect = rect
                if let formats = userInfo["formats"] as? Set<FormatAction> {
                    self.cellActiveFormats = formats
                } else {
                    self.cellActiveFormats = []
                }
            } else {
                self.cellSelectionRect = nil
                self.cellActiveFormats = []
            }
        }
        .background(WindowAccessor(window: $window))
        .onChange(of: window) { _, _ in
            claimSeededTextIfNeeded()
            focusNewDocumentIfNeeded()
            refreshWindowDocumentURL()
            updateDraftName()
            registerSaveRecoveryIfNeeded()
            if let window {
                SwashEditorWindowRegistry.register(window: window, editor: editor)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if let window = window, notification.object as? NSWindow === window {
                refreshWindowDocumentURL()
                updateDraftName()
            }
        }
        .onChange(of: document.text) { _, _ in
            updateDraftName()
        }
    }

    /// Values the menu commands read from the focused document.
    /// The closures come from `focusedActions`, made once: a new closure each pass counts as a
    /// changed value, re-running the commands and the document's scene in a loop (GOTCHAS #116).
    private var withFocusedValues: some View {
        let actions = focusedActions
        // Point the stable closures at this pass's view, which may now show another document
        actions.onFormatCommand = { handleFormatCommand($0) }
        actions.onDocumentCommand = { handleDocumentCommand($0) }
        actions.onSelectViewMode = { viewMode = $0 }
        actions.onSelectFlavor = { requestFlavorChange(to: $0) }
        actions.onToggleDistractionFree = { toggleDistractionFree() }
        actions.onExport = { exportAction($0) }
        let withCommands = withSelectionTracking
            .focusedSceneValue(\.formatCommandHandler, isEditable ? actions.formatCommand : nil)
            .modifier(exportAndWritingCommands)
            .modifier(WritingPartnerModeIntroductionModifier(document: activity))
            .focusedSceneValue(\.documentCommandHandler, actions.documentCommand)
            .focusedSceneValue(\.insertImageAction, isEditable ? InsertImageAction { handleDocumentCommand(.insertImage) } : nil)
            .focusedSceneValue(\.insertTableAction, isEditable ? InsertTableAction { insertTable() } : nil)
            .focusedSceneValue(\.documentFileURL, effectiveBaseURL)
            .alert("No Headings Yet", isPresented: $showsNoHeadingsAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("A table of contents lists the document’s headings. Add a heading, such as a line starting with “## ”, then insert it again.")
            }
        return withCommands
            .focusedSceneValue(\.outlineVisibility, hostedOutline == nil ? $showOutline.animation() : nil)
            .focusedSceneValue(\.pixieVisibility, Self.pixieInspector == nil ? nil : $showPixie)
            .focusedSceneValue(\.viewModeSelection, ViewModeSelection(current: viewMode, select: actions.selectViewMode))
            .focusedSceneValue(\.markdownFlavorSelection, isEditable ? MarkdownFlavorSelection(current: document.flavor, select: actions.selectFlavor) : nil)
            .focusedSceneValue(\.documentActivity, activity.activity)
            .focusedSceneValue(\.writingAids, WritingAidsControl(activity))
            .focusedSceneValue(\.writingPartnerMode, WritingPartnerModeControl(activity))
    }

    /// Mode changes, insights, the folder banner and first appearance.
    private var withLifecycle: some View {
        withFocusedValues
        // A document window's file saved for the first time, renamed or moved: the writing partner
        // mode goes with it (GOTCHAS #208). Folder windows switch documents through `documentID`.
        .onChange(of: fileURL ?? windowDocumentURL) { _, newURL in
            if documentID == nil, let newURL { activity.fileURL = newURL }
        }
        .onChange(of: documentID) {
            editor.activity = activity
            focusNewDocumentIfNeeded()
            selectedRange = nil
            selectionRect = nil
            cellSelectionRect = nil
            cellActiveFormats = []
            isPartnerPaused = false
        }
        .onChange(of: viewMode) { _, _ in
            findHint = nil
        }
        .task(id: document.text) {
            // The first pass (document just opened) is immediate; edits wait for a pause in typing
            if insightsText != nil {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            }
            refreshInsights()
        }
        .task(id: FolderBannerInputs(text: document.text, baseURL: effectiveBaseURL, access: folderAccessManager.accessGrantedTrigger)) {
            // Only edits wait for a pause; opening, moving the file or granting access refresh at once
            if let scanned = bannerScannedText, scanned != document.text {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            }
            bannerScannedText = document.text
            refreshFolderBanner()
        }
        .onChange(of: isEditable) {
            editor.activity = activity
        }
        .onAppear {
            editor.activity = activity
            outlineState.select = { heading in editor.reveal(rawLocation: heading.range.location) }
            editor.onPartnerMarksChange = { partnerMarkCount = $0 }
            editor.onPartnerMenuStateChange = { partnerMenuState = $0 }
            editor.onFindHintChange = { hint in
                withAnimation(SwashMotion.chrome()) { findHint = hint }
            }
            // An untitled document created for a quick note or an import starts with its text
            claimSeededTextIfNeeded()
            updateDraftName()
            focusNewDocumentIfNeeded()
        }
    }
    
    private func registerSaveRecoveryIfNeeded() {
        guard hostedOutline == nil, let window else { return }
        DocumentSaveRecovery.registerWindow(
            window,
            textProvider: { document.text },
            onSaveFailure: { failure in
                saveFailure = failure
            }
        )
    }

    /// Banners, the editor and the status bar: the detail column of the document's split view.
    private var documentPane: some View {
        VStack(spacing: 0) {
            if let failure = saveFailure {
                SaveFailureBanner(
                    failure: failure,
                    onSaveAs: {
                        if let window, let doc = NSDocumentController.shared.document(for: window) {
                            doc.saveAs(nil)
                        } else {
                            DocumentSaveRecovery.runSaveAsPanel(
                                text: document.text,
                                title: documentTitle,
                                originalURL: effectiveBaseURL,
                                window: window
                            ) { result in
                                if case .success(let url) = result {
                                    saveFailure = nil
                                    DocumentOpener.shared.open([url])
                                }
                            }
                        }
                    },
                    onRescueCopy: {
                        let ext = effectiveBaseURL?.pathExtension ?? "md"
                        _ = try? DocumentSaveRecovery.writeEmergencyCopy(
                            text: document.text,
                            title: documentTitle,
                            pathExtension: ext,
                            revealInFinder: true
                        )
                    },
                    onGrantAccess: failure.isPermissionError ? {
                        guard let folderURL = failure.fileURL?.deletingLastPathComponent() else { return }
                        FolderAccessManager.shared.promptForAccess(to: folderURL, window: window) { granted in
                            if granted, let window, let doc = NSDocumentController.shared.document(for: window) {
                                doc.save(nil)
                            }
                        }
                    } : nil
                )
            }
            if conflictCount > 0 {
                ConflictBanner(count: conflictCount) { showConflictSheet = true }
            }
            if let recreatedFileURL, !distractionFree {
                RecreatedFileBanner(fileName: recreatedFileURL.lastPathComponent) {
                    onDismissRecreatedFile?()
                }
            }
            if let folderURL = unreadableFolderURL, !distractionFree {
                folderAccessBanner(for: folderURL)
            }
            
            ZStack(alignment: .topLeading) {
                if viewMode == .preview {
                    SwashTextView(
                        text: $document.text,
                        selectedRange: $selectedRange,
                        selectionRect: $selectionRect,
                        scrollSync: scrollSync,
                        isStyled: true,
                        flavor: document.flavor,
                        baseURL: effectiveBaseURL,
                        controller: editor,
                        onFormatCommand: { handleFormatCommand($0) },
                        onCaretMove: { updateCurrentHeading(caret: $0) },
                        writingOptions: writingOptions,
                        typography: typography,
                        isPartnerPaused: isPartnerPaused,
                        onPartnerPauseChange: { isPartnerPaused = $0 },
                        onRequestProPaywall: { showProPaywall = true }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(bubbleMenuOverlay)
                } else if viewMode == .edit {
                    SwashTextView(
                        text: $document.text,
                        selectedRange: $selectedRange,
                        selectionRect: $selectionRect,
                        scrollSync: scrollSync,
                        isStyled: false,
                        flavor: document.flavor,
                        baseURL: effectiveBaseURL,
                        controller: editor,
                        onFormatCommand: { handleFormatCommand($0) },
                        onCaretMove: { updateCurrentHeading(caret: $0) },
                        writingOptions: writingOptions,
                        typography: typography,
                        isPartnerPaused: isPartnerPaused,
                        onPartnerPauseChange: { isPartnerPaused = $0 },
                        onRequestProPaywall: { showProPaywall = true }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(bubbleMenuOverlay)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(documentID)
            .overlay(alignment: .bottom) {
                // Matches the find bar can't show in Formatted (#271)
                if let findHint, viewMode == .preview {
                    EditorFindHintView(hint: findHint, onShowInSource: { showInSource(findHint) },
                                       onDismiss: { withChromeAnimation { self.findHint = nil } })
                        .padding(.bottom, 12)
                        .transition(SwashMotion.edgeTransition(.bottom))
                }
            }
            
            // Premium Bottom Status Bar
            if !distractionFree {
                statusView
            }
        }
        .frame(minWidth: 600, idealWidth: 800, minHeight: 600, idealHeight: 750)
    }

    // MARK: - Window Focus, Quick Notes & Conflicts
    
    /// Remembers this document as the quick-note target and checks for iCloud conflicts.
    private func documentWindowBecameKey() {
        WritingPartnerActiveVoice.shared.documentFlavor = document.flavor
        QuickCaptureController.shared.target = QuickCaptureTarget(title: documentTitle, window: window) { note in
            let updated = QuickCaptureText.appending(note, to: document.text)
            let end = NSRange(location: (updated as NSString).length, length: 0)
            commitEdit(updated, selection: end, actionName: "Quick Note")
            editor.reveal(rawLocation: end.location)
        }
        refreshConflicts()
    }
    
    private func refreshConflicts() {
        let count = effectiveBaseURL.map { DocumentConflicts.unresolved(at: $0).count } ?? 0
        if count != conflictCount { conflictCount = count }
    }
    
    private func resolveConflicts(keeping version: NSFileVersion?, at url: URL) {
        do {
            if let text = try DocumentConflicts.resolve(at: url, keeping: version) {
                commitEdit(text, selection: NSRange(location: 0, length: 0), actionName: "Keep Other Version")
            }
        } catch {
            NSApp.presentError(error)
        }
        refreshConflicts()
    }

    private func resolveConflictsKeepingBoth(at url: URL) {
        do {
            _ = try DocumentConflicts.resolveKeepingBoth(at: url)
        } catch {
            NSApp.presentError(error)
        }
        refreshConflicts()
    }
    
    private var documentTitle: String {
        if let fileURL {
            // Folder windows are titled with the folder, not the file
            return fileURL.deletingPathExtension().lastPathComponent
        }
        if let title = window?.title, !title.isEmpty {
            let cleaned = title
                .components(separatedBy: " — ").first?
                .components(separatedBy: " - ").first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !cleaned.isEmpty && cleaned != "Untitled" {
                return cleaned
            }
        }
        if let url = window?.representedURL {
            let name = url.deletingPathExtension().lastPathComponent
            if !name.isEmpty {
                return name
            }
        }
        // First "# " heading, stopping as soon as one is found
        var headingTitle: String? = nil
        document.text.enumerateLines { line, stop in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                let title = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty {
                    headingTitle = title
                    stop = true
                }
            }
        }
        if let title = headingTitle {
            return title
        }
        if let title = window?.title, !title.isEmpty {
            let cleaned = title
                .components(separatedBy: " — ").first?
                .components(separatedBy: " - ").first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return "Untitled"
    }

    // MARK: - Distraction-Free Writing

    /// Export and writing-mode menu actions, kept out of `body`'s modifier chain so it type-checks quickly.
    private var exportAndWritingCommands: some ViewModifier {
        ExportAndWritingCommandsModifier(
            exportActions: focusedActions.exportActions,
            distractionFree: DistractionFreeToggle(isOn: distractionFree, toggle: focusedActions.toggleDistractionFree),
            partnerPaused: $isPartnerPaused,
            partnerMenuState: partnerMenuState,
            isDocumentWriting: isEditable && activity.isWriting,
            window: window,
            onExitFullScreen: {
                // Leaving full screen (Esc, the green button) ends distraction-free writing too
                enteredFullScreenForWriting = false
                if distractionFree { toggleDistractionFree() }
            }
        )
    }

    private func toggleDistractionFree() {
        distractionFree.toggle()
        guard let window else { return }
        window.toolbar?.isVisible = !distractionFree
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if distractionFree && !isFullScreen {
            enteredFullScreenForWriting = true
            window.toggleFullScreen(nil)
        } else if !distractionFree && isFullScreen && enteredFullScreenForWriting {
            enteredFullScreenForWriting = false
            window.toggleFullScreen(nil)
        }
    }

    // MARK: - Export and Print

    private var exportSource: DocumentExporter.Source {
        DocumentExporter.Source(text: document.text, flavor: document.flavor, fileURL: effectiveBaseURL, title: documentTitle)
    }

    /// File › Export, Print and the Copy As commands (`focusedActions.exportActions` calls this).
    private func exportAction(_ action: FocusedActions.Export) {
        switch action {
        case .pdf: export(as: .pdf)
        case .html: export(as: .html)
        case .print:
            let source = exportSource
            Task {
                do { try await DocumentExporter.print(source, window: window) } catch { presentExportError(error) }
            }
        case .richText: DocumentExporter.copyRichText(exportSource)
        case .htmlText: DocumentExporter.copyHTML(exportSource)
        }
    }

    /// Asks where to save, then writes a PDF or a self-contained HTML file.
    private func export(as type: UTType) {
        let source = exportSource
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = source.title
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    if type == .pdf {
                        try await DocumentExporter.exportPDF(source, to: url)
                    } else {
                        try await DocumentExporter.standaloneHTML(for: source).write(to: url, atomically: true, encoding: .utf8)
                    }
                } catch {
                    presentExportError(error)
                }
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    private func presentExportError(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.messageText = "“\(documentTitle)” couldn’t be exported."
        alert.informativeText = error.localizedDescription
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private var sharePreviewImage: Image { ContentView.sharePreviewIcon }
    
    /// The Markdown document icon, drawn once rather than on every evaluation of `body`.
    private static let sharePreviewIcon: Image = {
        let size = NSSize(width: 64, height: 64)
        let image = NSImage(size: size)
        image.isTemplate = false
        
        image.lockFocus()
        let docIcon = NSWorkspace.shared.icon(for: UTType(filenameExtension: "md") ?? .plainText)
        docIcon.isTemplate = false
        docIcon.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        image.unlockFocus()
        
        return Image(nsImage: image)
    }()
    
    /// False for the one update after switching files, before the old selection is cleared.
    private var selectionFitsText: Bool {
        guard let range = selectedRange else { return true }
        return NSMaxRange(range) <= (document.text as NSString).length
    }
    
    // Bubble menu overlay positioned relatively in local coordinates. Only while writing: selecting
    // text to read or copy shows no menu (READING_AND_WRITING.md, principle 2).
    @ViewBuilder
    private var bubbleMenuOverlay: some View {
        GeometryReader { geometry in
            if activity.isWriting, let rect = selectionRect ?? cellSelectionRect, selectionFitsText {
                let activeCodeFormat = determineActiveCodeFormat()
                let activeHeadingLevel = determineActiveHeadingLevel()
                let bubbleContext = determineBubbleMenuContext()
                let activeLink = determineActiveLink()
                let selectedImage = cellSelectionRect == nil ? determineSelectedImage() : nil
                let measuredWidth = bubbleMenuSize.width > 0 ? bubbleMenuSize.width : (activeCodeFormat != nil ? 426 : 380)
                let measuredHeight = bubbleMenuSize.height > 0 ? bubbleMenuSize.height : 40
                let menuFrame = Self.bubbleMenuFrame(around: rect, size: CGSize(width: measuredWidth, height: measuredHeight), in: geometry.size)
                
                BubbleMenuView(
                    activeFormats: cellSelectionRect != nil ? cellActiveFormats : determineActiveFormats(),
                    activeCodeFormat: activeCodeFormat,
                    activeHeadingLevel: activeHeadingLevel,
                    activeLink: activeLink,
                    context: bubbleContext,
                    onAction: { action in
                        if cellSelectionRect != nil {
                            if action == .table {
                                NotificationCenter.default.post(name: .removeCurrentTable, object: nil)
                                cellSelectionRect = nil
                            } else {
                                NotificationCenter.default.post(name: .applyCellFormatting, object: nil, userInfo: ["action": action])
                            }
                        } else {
                            applyFormatting(action)
                        }
                    },
                    onSelectCodeFormat: { format in
                        applyCodeFormat(format)
                    },
                    onSelectHeadingLevel: { level in
                        applyHeadingLevel(level)
                    },
                    onApplyLink: { url in
                        applyLink(url: url, activeLink: activeLink)
                    },
                    onRemoveLink: {
                        removeLink(activeLink: activeLink)
                    },
                    translatableText: cellSelectionRect == nil && bubbleContext != .codeBlock && bubbleContext != .image ? selectedPlainText : nil,
                    onReplaceWithTranslation: { replaceSelection(with: $0) },
                    onSelectCalloutType: document.flavor == .slack ? nil : { applyCalloutType($0) },
                    image: selectedImage?.source,
                    imageActions: selectedImage.map { imageMenuActions(range: $0.range, image: $0.source) },
                    onInsertFootnote: document.flavor == .slack || cellSelectionRect != nil ? nil : { insertFootnote() },
                    footnoteActions: cellSelectionRect == nil ? footnoteMenuActions() : nil
                )
                .background(
                    GeometryReader { menuGeo in
                        Color.clear.preference(key: BubbleMenuSizePreferenceKey.self, value: menuGeo.size)
                    }
                )
                .onPreferenceChange(BubbleMenuSizePreferenceKey.self) { newSize in
                    if newSize.width > 0 && newSize.height > 0 && newSize != bubbleMenuSize {
                        bubbleMenuSize = newSize
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                .position(x: menuFrame.midX, y: menuFrame.midY)
                .onAppear { editor.bubbleMenuFrame = menuFrame }
                .onChange(of: menuFrame) { _, frame in editor.bubbleMenuFrame = frame }
                .onDisappear { editor.bubbleMenuFrame = nil }
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: selectionRect)
                .animation(.spring(response: 0.24, dampingFraction: 0.72), value: activeCodeFormat)
            }
        }
    }
    
    /// Where the bubble menu goes: centred above `rect` (below it when there's no room), kept
    /// inside `container` with a small margin.
    static func bubbleMenuFrame(around rect: NSRect, size: CGSize, in container: CGSize) -> CGRect {
        let padding: CGFloat = 12
        let x: CGFloat
        if container.width <= size.width + padding * 2 {
            x = container.width / 2
        } else {
            x = max(size.width / 2 + padding, min(rect.midX, container.width - size.width / 2 - padding))
        }
        let spacing: CGFloat = 8
        let verticalPadding: CGFloat = 8
        let showBelow = (rect.minY - size.height - spacing) < verticalPadding
        let calculatedY = showBelow ? rect.maxY + size.height / 2 + spacing : rect.minY - size.height / 2 - spacing
        let y = max(size.height / 2 + verticalPadding, min(calculatedY, container.height - size.height / 2 - verticalPadding))
        return CGRect(x: x - size.width / 2, y: y - size.height / 2, width: size.width, height: size.height)
    }
    
    // Status panel rendering word/character count stats
    private var statusView: some View {
        HStack {
            HStack(spacing: 8) {
                // Formatted is the usual way to see a document, so only Source is named: its
                // switch isn't in the default toolbar
                if viewMode == .edit {
                    Text(viewMode.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)

                    Text("•")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.5))
                }

                Text(document.flavor.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)

                // The partner's status is writing-only: reading shows nothing of it (PR 9)
                if isPartnerPaused && activity.isWriting {
                    Text("•")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.5))

                    Button {
                        isPartnerPaused = false
                        editor.setPartnerPaused(false)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pause.circle.fill")
                                .font(.system(size: 10))
                            Text("Writing Partner Paused")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Resume the writing partner for this document (⌥⌘P)")
                    .accessibilityIdentifier("WritingPartnerPausedStatusButton")
                }

                if partnerMarkCount > 0 && activity.isWriting {
                    Text("•")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.5))
                    Button {
                        editor.reviewPartnerMarks()
                    } label: {
                        Text("\(partnerMarkCount) to check")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Review what the writing partner isn't sure about (⌥⌘')")
                    .accessibilityIdentifier("WritingPartnerMarksStatusButton")
                }
            }
            
            Spacer()
            
            StatisticsMenu(document: statistics, selection: selectionStatistics)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(NSColor.windowBackgroundColor).opacity(0.8))
        .overlay(
            Divider(), alignment: .top
        )
    }
    
    private func folderAccessBanner(for folderURL: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.accentColor)
            
            Text("Swash needs permission to access files in **\(folderURL.lastPathComponent)** to display linked images.")
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .lineLimit(1)
            
            Spacer()
            
            Button("Grant Access…") {
                FolderAccessManager.shared.promptForAccess(to: folderURL, window: window) { success in
                    if success {
                        dismissedFolderBanner = nil
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("GrantFolderAccessButton")
            
            Button(action: {
                dismissedFolderBanner = folderURL
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityIdentifier("DismissFolderAccessButton")
            .padding(.leading, 4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color(NSColor.separatorColor)),
            alignment: .bottom
        )
    }
    
    // Determine active formats for current selection
    private func determineActiveFormats() -> Set<FormatAction> {
        guard let range = selectedRange else { return [] }
        let formatting = astFormatting
        var active = Set<FormatAction>()
        if formatting.isActive(.strong, selection: range) { active.insert(.bold) }
        if formatting.isActive(.emphasis, selection: range) { active.insert(.italic) }
        if formatting.isActive(.strikethrough, selection: range) { active.insert(.strikethrough) }
        if determineActiveCodeFormat() != nil { active.insert(.code) }
        switch formatting.activeBlockFormat(selection: range) {
        case .bulletList?: active.insert(.bulletList)
        case .numberedList?: active.insert(.numberedList)
        case .heading(let level)?:
            active.insert(.heading)
            let levels: [FormatAction] = [.h1, .h2, .h3, .h4, .h5, .h6]
            if (1...6).contains(level) { active.insert(levels[level - 1]) }
        default: break
        }
        if formatting.isQuoted(selection: range) { active.insert(.quote) }
        return active
    }
    
    // MARK: - Line & Block Helpers
    
    struct LinePrefixInfo {
        let leadingSpaces: String
        let rawPrefix: String
        let cleanLine: String
        let kind: Kind
        
        enum Kind: Equatable {
            case none
            case heading(level: Int)
            case quote
            case bulletList
            case numberedList
            case taskList
        }
    }
    
    private func parseLinePrefix(_ line: String) -> LinePrefixInfo {
        let leadingSpacesCount = line.prefix(while: { $0 == " " || $0 == "\t" }).count
        let leadingSpaces = String(line.prefix(leadingSpacesCount))
        let trimmed = String(line.dropFirst(leadingSpacesCount))
        
        if trimmed.hasPrefix("###### ") {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: "###### ", cleanLine: String(trimmed.dropFirst(7)), kind: .heading(level: 6))
        } else if trimmed.hasPrefix("##### ") {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: "##### ", cleanLine: String(trimmed.dropFirst(6)), kind: .heading(level: 5))
        } else if trimmed.hasPrefix("#### ") {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: "#### ", cleanLine: String(trimmed.dropFirst(5)), kind: .heading(level: 4))
        } else if trimmed.hasPrefix("### ") {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: "### ", cleanLine: String(trimmed.dropFirst(4)), kind: .heading(level: 3))
        } else if trimmed.hasPrefix("## ") {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: "## ", cleanLine: String(trimmed.dropFirst(3)), kind: .heading(level: 2))
        } else if trimmed.hasPrefix("# ") {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: "# ", cleanLine: String(trimmed.dropFirst(2)), kind: .heading(level: 1))
        } else if trimmed.hasPrefix("> ") {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: "> ", cleanLine: String(trimmed.dropFirst(2)), kind: .quote)
        } else if let taskRange = trimmed.range(of: "^[-*+]\\s+\\[[ xX]\\]\\s+", options: .regularExpression) {
            let prefixStr = String(trimmed[taskRange])
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: prefixStr, cleanLine: String(trimmed[taskRange.upperBound...]), kind: .taskList)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: String(trimmed.prefix(2)), cleanLine: String(trimmed.dropFirst(2)), kind: .bulletList)
        } else if let matchRange = trimmed.range(of: "^[0-9]+[.)]\\s+", options: .regularExpression) {
            let matchLen = trimmed[matchRange].count
            let prefixStr = String(trimmed.prefix(matchLen))
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: prefixStr, cleanLine: String(trimmed.dropFirst(matchLen)), kind: .numberedList)
        } else {
            return LinePrefixInfo(leadingSpaces: leadingSpaces, rawPrefix: "", cleanLine: trimmed, kind: .none)
        }
    }
    
    struct SelectedBlock {
        let lines: [String]
        let hasTrailingNewline: Bool
        let fullLineRange: Range<String.Index>
    }
    
    private func extractSelectedBlockLines(from fullText: String, range: NSRange) -> SelectedBlock? {
        let lineRange = (fullText as NSString).lineRange(for: range)
        guard let fullLineRange = Range(lineRange, in: fullText) else { return nil }
        
        var selectedSubstring = String(fullText[fullLineRange])
        let hasTrailingNewline = selectedSubstring.hasSuffix("\n")
        if hasTrailingNewline {
            selectedSubstring.removeLast()
            if selectedSubstring.hasSuffix("\r") {
                selectedSubstring.removeLast()
            }
        }
        
        let lines = selectedSubstring.components(separatedBy: "\n").map { line -> String in
            if line.hasSuffix("\r") { return String(line.dropLast()) }
            return line
        }
        
        return SelectedBlock(lines: lines, hasTrailingNewline: hasTrailingNewline, fullLineRange: fullLineRange)
    }
    
    private func determineActiveHeadingLevel() -> Int? {
        guard let range = selectedRange else { return nil }
        let formatting = astFormatting
        if case .heading(let level)? = formatting.activeBlockFormat(selection: range) { return level }
        return nil
    }
    
    private func determineSmartHeadingLevel() -> Int {
        guard let range = selectedRange else { return 1 }
        let fullText = document.text as NSString
        let location = range.location
        guard location > 0 && fullText.length > 0 else { return 1 }
        
        let precedingText = fullText.substring(to: min(location, fullText.length))
        let lines = precedingText.components(separatedBy: .newlines)
        
        for line in lines.reversed() {
            let info = parseLinePrefix(line)
            if case .heading(let level) = info.kind {
                if level == 1 { return 2 }
                return level
            }
        }
        return 1
    }
    
    private func determineBubbleMenuContext() -> BubbleMenuContext {
        if cellSelectionRect == nil, determineSelectedImage() != nil {
            return .image
        }
        if determineActiveCodeFormat() != nil || isSelectionInsideCodeBlock().inside {
            return .codeBlock
        }
        guard let range = selectedRange else { return .standard }
        let formatting = astFormatting
        if formatting.isInTable(range) { return .tableCell }
        let containers = formatting.inlineContainers(intersecting: range)
        guard !containers.isEmpty else { return .standard }
        func isHeading(_ n: MarkdownNode) -> Bool { if case .heading = n.kind { return true }; return false }
        func inList(_ n: MarkdownNode) -> Bool { n.ancestors.contains { if case .listItem = $0.kind { return true }; return false } }
        func inQuote(_ n: MarkdownNode) -> Bool {
            n.ancestors.contains { switch $0.kind { case .blockQuote, .alert: return true; default: return false } }
        }
        if containers.allSatisfy(isHeading) { return .heading }
        if containers.contains(where: inList) { return .listItem }
        if containers.contains(where: isHeading) { return .heading }
        if containers.contains(where: inQuote) {
            if let type = formatting.alertType(at: range) { return .callout(type) }
            return .blockquote
        }
        return .standard
    }
    
    private func applyHeadingLevel(_ level: Int) {
        guard let range = selectedRange else { return }
        let formatting = astFormatting
        if let edit = formatting.toggleBlock(.heading(level), selection: range) {
            commitEdit(edit.text, selection: edit.selection, actionName: "Heading \(level)")
        }
    }
    
    private func convertSelectedTextToTableMarkdown(_ text: String) -> String {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            return """
            | Header 1 | Header 2 |
            | :--- | :--- |
            | Cell 1 | Cell 2 |
            """
        }
        
        let rawLines = cleanText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !rawLines.isEmpty else {
            return """
            | Header 1 | Header 2 |
            | :--- | :--- |
            | Cell 1 | Cell 2 |
            """
        }
        
        var parsedRows: [[String]] = []
        for line in rawLines {
            var cells: [String] = []
            if line.contains("|") {
                cells = line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else if line.contains("\t") {
                cells = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else {
                if let regex = try? NSRegularExpression(pattern: "\\s{2,}") {
                    let nsLine = line as NSString
                    let matches = regex.matches(in: line, options: [], range: NSRange(location: 0, length: nsLine.length))
                    var lastIndex = 0
                    for match in matches {
                        let cellRange = NSRange(location: lastIndex, length: match.range.location - lastIndex)
                        let cellText = nsLine.substring(with: cellRange).trimmingCharacters(in: .whitespaces)
                        if !cellText.isEmpty {
                            cells.append(cellText)
                        }
                        lastIndex = match.range.location + match.range.length
                    }
                    if lastIndex < nsLine.length {
                        let remaining = nsLine.substring(from: lastIndex).trimmingCharacters(in: .whitespaces)
                        if !remaining.isEmpty {
                            cells.append(remaining)
                        }
                    }
                }
                if cells.isEmpty {
                    cells = [line]
                }
            }
            if !cells.isEmpty {
                parsedRows.append(cells)
            }
        }
        
        guard !parsedRows.isEmpty else {
            return """
            | Header 1 | Header 2 |
            | :--- | :--- |
            | Cell 1 | Cell 2 |
            """
        }
        
        let maxCols = max(2, parsedRows.map { $0.count }.max() ?? 2)
        
        var headers = parsedRows.removeFirst()
        while headers.count < maxCols {
            headers.append("Header \(headers.count + 1)")
        }
        
        var rows: [[String]] = []
        if parsedRows.isEmpty {
            rows.append(Array(repeating: "", count: maxCols))
        } else {
            for var row in parsedRows {
                while row.count < maxCols {
                    row.append("")
                }
                rows.append(row)
            }
        }
        
        var markdownLines: [String] = []
        markdownLines.append("| " + headers.joined(separator: " | ") + " |")
        markdownLines.append("| " + Array(repeating: ":---", count: maxCols).joined(separator: " | ") + " |")
        for row in rows {
            markdownLines.append("| " + row.joined(separator: " | ") + " |")
        }
        
        return markdownLines.joined(separator: "\n")
    }

    // MARK: - Keyboard & Format Menu Commands
    
    /// Handles shortcuts and Format menu items using the live editor selection (carets included).
    /// Every format and insert command edits, so a document being read enters writing first, with
    /// the editor focused and its selection kept (READING_AND_WRITING_PLAN.md section 1.2); a
    /// read-only document ignores them.
    private func handleFormatCommand(_ command: FormatCommand) {
        guard editor.enterWriting(.command, focus: true) else { return }
        if command == .tableOfContents {
            insertTableOfContents()
            return
        }
        if let live = editor.currentRawSelection {
            selectedRange = live
        }
        guard let range = selectedRange else { return }
        // Commands from the shared manifest use the same engine as the conformance corpus
        // (scripts/run_conformance_tests.sh), including its enabledWhen conditions.
        if command.manifestInvocation != nil, command != .link, command != .table {
            let formatting = astFormatting
            if let edit = FormatCommandEdits.edit(for: command, formatting: formatting, selection: range, flavor: document.flavor) {
                commitEdit(edit.text, selection: edit.selection, actionName: command.label ?? "Format")
            }
            return
        }
        switch command {
        case .tableOfContents: break
        case .table: applyFormatting(.table)
        case .bold: applyFormatting(.bold)
        case .italic: applyFormatting(.italic)
        case .strikethrough: applyFormatting(.strikethrough)
        case .code: applyFormatting(.code)
        case .codeBlock: applyCodeFormat(.plainBlock)
        case .heading(let level): applyHeadingLevel(level)
        case .quote: applyFormatting(.quote)
        case .bulletList: applyFormatting(.bulletList)
        case .numberedList: applyFormatting(.numberedList)
        case .paragraph, .taskList:
            let formatting = astFormatting
            let format: MarkdownBlockFormat = command == .paragraph ? .paragraph : .taskList
            if let edit = formatting.toggleBlock(format, selection: range) {
                commitEdit(edit.text, selection: edit.selection, actionName: command == .paragraph ? "Paragraph" : "To-do List")
            }
        case .link:
            promptForLink()
        case .callout(let type):
            applyCalloutType(type)
        case .footnote:
            insertFootnote()
        }
    }
    
    // MARK: - Callouts, Footnotes & Images
    
    /// Makes the selection a callout of `type`, or a plain quote when nil.
    private func applyCalloutType(_ type: AlertType?) {
        let formatting = astFormatting
        guard let range = selectedRange ?? editor.currentRawSelection,
              let edit = formatting.setAlertType(type, selection: range) else { return }
        commitEdit(edit.text, selection: edit.selection, actionName: type.map { "\($0.title) Callout" } ?? "Plain Quote")
    }
    
    /// Adds a footnote after the selection and puts the caret in its definition.
    private func insertFootnote() {
        let formatting = astFormatting
        guard let range = editor.currentRawSelection ?? selectedRange,
              let edit = formatting.insertFootnote(selection: range) else { return }
        commitEdit(edit.text, selection: edit.selection, actionName: "Insert Footnote")
        editor.reveal(rawLocation: edit.selection.location)
    }
    
    /// Jump and delete actions for the footnote the selection is on.
    private func footnoteMenuActions() -> FootnoteMenuActions? {
        let formatting = astFormatting
        guard let range = selectedRange,
              let footnote = formatting.footnote(at: range) else { return nil }
        return FootnoteMenuActions(
            isDefinition: footnote.isDefinition,
            goToCounterpart: { editor.revealFootnote(footnote) },
            delete: {
                guard let edit = formatting.deleteFootnote(label: footnote.label, selection: range) else { return }
                commitEdit(edit.text, selection: edit.selection, actionName: "Delete Footnote")
            }
        )
    }
    
    /// The image whose whole source is selected (a clicked image in the Formatted view).
    private func determineSelectedImage() -> (range: NSRange, source: MarkdownImageSource)? {
        let formatting = astFormatting
        guard let range = selectedRange, range.length > 0,
              formatting.image(exactly: range) != nil, NSMaxRange(range) <= (document.text as NSString).length,
              let image = MarkdownImageSource(markdown: (document.text as NSString).substring(with: range)) else { return nil }
        return (range, image)
    }
    
    private func imageMenuActions(range: NSRange, image: MarkdownImageSource) -> ImageMenuActions {
        let text = document.text
        func rewrite(_ actionName: String, _ change: (inout MarkdownImageSource) -> Void) {
            guard text == document.text else { return }
            var updated = image
            change(&updated)
            guard updated != image else { return }
            let markdown = updated.markdown
            let newText = (text as NSString).replacingCharacters(in: range, with: markdown)
            commitEdit(newText, selection: NSRange(location: range.location, length: (markdown as NSString).length), actionName: actionName)
        }
        let fileURL = localImageURL(image.source)
        return ImageMenuActions(
            setAlt: { alt in rewrite("Edit Alt Text") { $0.alt = alt } },
            setWidth: { width in rewrite("Resize Image") { $0.width = width } },
            replace: {
                chooseReplacementImage(near: fileURL) { source in rewrite("Replace Image") { $0.source = source } }
            },
            reveal: fileURL.map { url in { NSWorkspace.shared.activateFileViewerSelecting([url]) } },
            copyPath: { DocumentLinkText.copy(fileURL?.path ?? image.source) }
        )
    }
    
    /// The file a local image source refers to, if it exists.
    private func localImageURL(_ source: String) -> URL? {
        let cleaned = MarkdownParser.cleanImageURLAndTitle(source).url
        guard !cleaned.isEmpty, URL(string: cleaned)?.scheme.map({ $0 == "file" }) ?? true else { return nil }
        guard let path = MarkdownParser.resolveImageFile(urlString: cleaned, baseURL: effectiveBaseURL, windowURL: window?.representedURL)?.path else { return nil }
        return URL(fileURLWithPath: path)
    }
    
    /// Asks for a new image file and reports its source: a path relative to the document when
    /// it is in the document's folder (or below), otherwise a file URL.
    private func chooseReplacementImage(near current: URL?, completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Replace"
        panel.message = "Choose an image to show instead"
        panel.directoryURL = current?.deletingLastPathComponent() ?? effectiveBaseURL?.deletingLastPathComponent()
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            completion(MarkdownImageSource.source(for: url, relativeTo: effectiveBaseURL))
        }
        if let window = window {
            panel.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(panel.runModal())
        }
    }

    /// Presents an open panel to choose image file(s) and inserts them at the live selection.
    private func chooseImageToInsert() {
        guard isEditable, document.flavor != .slack else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Insert"
        panel.message = "Choose an image to insert"
        panel.directoryURL = effectiveBaseURL?.deletingLastPathComponent()
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            guard editor.enterWriting(.command, focus: true) else { return }
            let items = panel.urls.map(ImageInsertion.Item.file)
            if let textView = editor.textView, let coordinator = editor.coordinator {
                ImageInsertion.insert(items, documentURL: effectiveBaseURL, in: textView) { markdown in
                    coordinator.insertMarkdown(markdown, in: textView, actionName: items.count == 1 ? "Add Image" : "Add Images")
                }
            } else if let markdown = try? ImageInsertion.markdown(for: items, documentURL: effectiveBaseURL) {
                let ns = document.text as NSString
                let selection = editor.currentRawSelection ?? selectedRange ?? NSRange(location: ns.length, length: 0)
                let safeRange = NSMaxRange(selection) <= ns.length ? selection : NSRange(location: ns.length, length: 0)
                let updated = ns.replacingCharacters(in: safeRange, with: markdown)
                let caret = NSRange(location: safeRange.location + (markdown as NSString).length, length: 0)
                commitEdit(updated, selection: caret, actionName: items.count == 1 ? "Add Image" : "Add Images")
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(panel.runModal())
        }
    }

    
    /// Format ▸ Markdown Flavor: asks whether to rewrite the text so its formatting carries over,
    /// or keep the raw text and read it with the new flavor's rules.
    private func requestFlavorChange(to newFlavor: MarkdownFlavor) {
        let oldFlavor = document.flavor
        guard newFlavor != oldFlavor else { return }
        let converted = MarkdownParser.convert(document.text, from: oldFlavor, to: newFlavor)
        guard converted != document.text else {
            changeFlavor(to: newFlavor, convertedText: nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Switch to \(newFlavor.displayName)?"
        alert.informativeText = "Keep Formatting rewrites the Markdown so bold, links and other formatting look the same in \(newFlavor.displayName). Keep Raw Text leaves the text unchanged and reads it with \(newFlavor.displayName) rules."
        alert.addButton(withTitle: "Keep Formatting")
        alert.addButton(withTitle: "Keep Raw Text")
        alert.addButton(withTitle: "Cancel")
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            switch response {
            case .alertFirstButtonReturn:
                changeFlavor(to: newFlavor, convertedText: converted)
            case .alertSecondButtonReturn:
                changeFlavor(to: newFlavor, convertedText: nil)
            default:
                break
            }
        }
        if let window = window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }
    
    /// Switches the flavor (and optionally rewrites the text) as a single undoable step. The text edit
    /// goes through the live text view's undo; the flavor is restored by an action in the same group.
    private func changeFlavor(to newFlavor: MarkdownFlavor, convertedText: String?) {
        // Rewriting the text is an edit: a document being read enters writing, or the read-only
        // editor would refuse the rewrite. Keeping the raw text only changes how it's read.
        if convertedText != nil, !editor.enterWriting(.command, focus: false) { return }
        let undoManager = editor.textView?.undoManager ?? window?.undoManager
        let actionName = convertedText == nil ? "Change Markdown Flavor" : "Convert to \(newFlavor.displayName)"
        undoManager?.beginUndoGrouping()
        registerFlavorUndo(restoring: document.flavor, text: nil, undoManager: undoManager)
        document.flavor = newFlavor
        if let convertedText = convertedText, !editor.apply(newText: convertedText, selection: nil, actionName: actionName) {
            // No live editor: the text has to be restored by the flavor undo action too
            registerFlavorUndo(restoring: newFlavor, text: document.text, undoManager: undoManager)
            document.text = convertedText
        }
        undoManager?.setActionName(actionName)
        undoManager?.endUndoGrouping()
    }
    
    /// Registers an undo that restores `flavor` (and `text`, if given), re-registering itself for redo.
    private func registerFlavorUndo(restoring flavor: MarkdownFlavor, text: String?, undoManager: UndoManager?) {
        let binding = $document
        undoManager?.registerUndo(withTarget: editor) { _ in
            registerFlavorUndo(restoring: binding.wrappedValue.flavor, text: text == nil ? nil : binding.wrappedValue.text, undoManager: undoManager)
            binding.wrappedValue.flavor = flavor
            if let text = text { binding.wrappedValue.text = text }
        }
    }
    
    /// ⌘K: asks for a URL (pre-filled from the current link or a URL on the clipboard) and applies it.
    private func promptForLink() {
        let current = determineActiveLink()
        let alert = NSAlert()
        alert.messageText = current == nil ? "Add Link" : "Edit Link"
        alert.addButton(withTitle: current == nil ? "Add" : "Update")
        alert.addButton(withTitle: "Cancel")
        if current != nil { alert.addButton(withTitle: "Remove Link") }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "https://example.com"
        if let url = current?.url {
            field.stringValue = url
        } else if let clip = NSPasteboard.general.string(forType: .string), let url = URL(string: clip), url.scheme != nil {
            field.stringValue = clip
        }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            let url = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            switch response {
            case .alertFirstButtonReturn where !url.isEmpty: applyLink(url: url, activeLink: current)
            case .alertThirdButtonReturn: removeLink(activeLink: current)
            default: break
            }
        }
        if let window = window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }
    
    // MARK: - AST Formatting
    
    /// The parsed document, in the document's flavour (Slack mrkdwn has its own inline syntax,
    /// SlackMarkdown.swift).
    private var astFormatting: MarkdownFormatting {
        editor.formatting(for: document.text, flavor: document.flavor)
    }
    
    private func determineActiveLink() -> DetectedLink? {
        let formatting = astFormatting
        guard let range = selectedRange, let node = formatting.link(at: range),
              case .link(let destination, _, let kind) = node.kind, kind != .extendedAutolink else { return nil }
        let textRange = formatting.linkTextRange(node)
        let text = (document.text as NSString).substring(with: textRange)
        return DetectedLink(fullRange: node.range, textRange: textRange, urlRange: node.range, text: text, url: destination, isBareURL: false)
    }
    
    /// Applies inline and block actions through the AST engine; returns false for actions it does not handle.
    private func applyASTFormatting(_ action: FormatAction, formatting: MarkdownFormatting, range: NSRange) -> Bool {
        var edit: MarkdownEdit? = nil
        switch action {
        case .bold: edit = FormatCommandEdits.edit(for: .bold, formatting: formatting, selection: range, flavor: document.flavor)
        case .italic: edit = FormatCommandEdits.edit(for: .italic, formatting: formatting, selection: range, flavor: document.flavor)
        case .strikethrough: edit = FormatCommandEdits.edit(for: .strikethrough, formatting: formatting, selection: range, flavor: document.flavor)
        case .code:
            // Code blocks and existing spans use the code-format path; multi-line text becomes a block
            if determineActiveCodeFormat() != nil { return false }
            if formatting.segments(in: range).count > 1 {
                applyCodeFormat(.plainBlock)
                return true
            }
            edit = formatting.toggle(.code, selection: range)
        case .quote: edit = formatting.toggleBlock(.quote, selection: range)
        case .bulletList: edit = formatting.toggleBlock(.bulletList, selection: range)
        case .numberedList: edit = formatting.toggleBlock(.numberedList, selection: range)
        case .heading:
            if determineActiveHeadingLevel() != nil {
                edit = formatting.toggleBlock(.paragraph, selection: range)
            } else {
                applyHeadingLevel(determineSmartHeadingLevel())
                return true
            }
        case .h1, .h2, .h3, .h4, .h5, .h6, .table:
            return false
        }
        if let edit = edit {
            commitEdit(edit.text, selection: edit.selection, actionName: actionName(for: action))
        }
        return true
    }
    
    // MARK: - Editing Helpers
    
    /// Applies a bubble-menu edit. In the live editor this is a minimal, undoable text-view edit;
    /// without an attached editor (e.g. Preview-only) the document text is replaced directly.
    private func commitEdit(_ newText: String, selection: NSRange?, actionName: String) {
        if !editor.apply(newText: newText, selection: selection, actionName: actionName) {
            document.text = newText
        }
        if let selection = selection, selection.location >= 0 {
            selectedRange = selection
        } else {
            selectedRange = nil
            selectionRect = nil
        }
    }
    
    /// Selection with leading/trailing whitespace removed, so wrapping a double-clicked word
    /// (which includes its trailing space) produces valid emphasis such as `**word** `.
    private func trimmedInlineRange(_ range: NSRange) -> NSRange {
        let nsText = document.text as NSString
        guard range.location + range.length <= nsText.length else { return range }
        var start = range.location
        var end = range.location + range.length
        let whitespace = CharacterSet.whitespacesAndNewlines
        func isSpace(_ i: Int) -> Bool {
            guard let scalar = UnicodeScalar(nsText.character(at: i)) else { return false }
            return whitespace.contains(scalar)
        }
        while start < end && isSpace(start) { start += 1 }
        while end > start && isSpace(end - 1) { end -= 1 }
        return start == end ? range : NSRange(location: start, length: end - start)
    }
    
    /// The non-empty, whitespace-trimmed part of each selected line, excluding block markers
    /// (`- `, `> `, `## `…) for lines selected from their start.
    private func inlineLineSegments(in range: NSRange) -> [NSRange] {
        let nsText = document.text as NSString
        guard range.length > 0, range.location + range.length <= nsText.length else { return [] }
        var segments: [NSRange] = []
        let selectionEnd = range.location + range.length
        var lineStart = nsText.lineRange(for: NSRange(location: range.location, length: 0)).location
        while lineStart < selectionEnd {
            var contentsEnd = 0
            var lineEnd = 0
            nsText.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
            let line = nsText.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
            let info = parseLinePrefix(line)
            let markerEnd = lineStart + (info.leadingSpaces + info.rawPrefix).utf16.count
            let segStart = max(range.location, markerEnd)
            let segEnd = min(selectionEnd, contentsEnd)
            if segEnd > segStart {
                let trimmed = trimmedInlineRange(NSRange(location: segStart, length: segEnd - segStart))
                let text = nsText.substring(with: trimmed)
                if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    segments.append(trimmed)
                }
            }
            if lineEnd <= lineStart { break }
            lineStart = lineEnd
        }
        return segments
    }
    
    /// The span an inline format applies to: the selection's line segment (markers and
    /// surrounding whitespace excluded), or the raw selection for a caret.
    private func inlineTargetRange(_ range: NSRange) -> NSRange {
        inlineLineSegments(in: range).first ?? trimmedInlineRange(range)
    }
    
    private func inlineMarkers(for action: FormatAction, selectedText: String) -> (String, String) {
        let isSlack = document.flavor == .slack
        switch action {
        case .bold: return isSlack ? ("*", "*") : ("**", "**")
        case .strikethrough: return isSlack ? ("~", "~") : ("~~", "~~")
        case .italic:
            if isSlack { return ("_", "_") }
            return selectedText.hasPrefix("_") && selectedText.hasSuffix("_") ? ("_", "_") : ("*", "*")
        default: return ("", "")
        }
    }
    
    // Apply formatting or toggle it off if already active
    private func applyFormatting(_ action: FormatAction) {
        guard let range = selectedRange,
              Range(range, in: document.text) != nil else { return }
        if applyASTFormatting(action, formatting: astFormatting, range: range) {
            return
        }
        
        let fullText = document.text
        let activeFormats = determineActiveFormats()
        let isActive = activeFormats.contains(action)
        
        var newText: String? = nil
        var newSelectedRange: NSRange? = nil
        
        switch action {
        case .heading:
            if determineActiveHeadingLevel() != nil {
                // Toggle heading OFF
                guard let block = extractSelectedBlockLines(from: fullText, range: range) else { return }
                var newLines: [String] = []
                var firstLineShift = 0
                for (index, line) in block.lines.enumerated() {
                    let info = parseLinePrefix(line)
                    newLines.append("\(info.leadingSpaces)\(info.cleanLine)")
                    if index == 0 {
                        firstLineShift = -info.rawPrefix.utf16.count
                    }
                }
                var formatted = newLines.joined(separator: "\n")
                if block.hasTrailingNewline { formatted += "\n" }
                
                newText = fullText.replacingCharacters(in: block.fullLineRange, with: formatted)
                
                let oldNSRange = NSRange(block.fullLineRange, in: fullText)
                if range.length == 0 {
                    newSelectedRange = NSRange(location: max(0, range.location + firstLineShift), length: 0)
                } else {
                    let newLen = (formatted as NSString).length - (block.hasTrailingNewline ? 1 : 0)
                    newSelectedRange = NSRange(location: oldNSRange.location, length: max(0, newLen))
                }
            } else {
                // Toggle heading ON with smart level based on context
                applyHeadingLevel(determineSmartHeadingLevel())
                return
            }
            
        case .h1: applyHeadingLevel(1); return
        case .h2: applyHeadingLevel(2); return
        case .h3: applyHeadingLevel(3); return
        case .h4: applyHeadingLevel(4); return
        case .h5: applyHeadingLevel(5); return
        case .h6: applyHeadingLevel(6); return
            
        case .bold, .italic, .strikethrough:
            let segments = inlineLineSegments(in: range)
            if segments.count > 1 {
                // Emphasis cannot span lines: wrap (or unwrap) each line's segment separately
                let nsText = NSMutableString(string: fullText)
                let (prefix, suffix) = inlineMarkers(for: action, selectedText: "")
                for segment in segments.reversed() {
                    let text = nsText.substring(with: segment)
                    if isActive {
                        let inner = String(text.dropFirst(prefix.count).dropLast(suffix.count))
                        nsText.replaceCharacters(in: segment, with: inner)
                    } else {
                        nsText.replaceCharacters(in: segment, with: "\(prefix)\(text)\(suffix)")
                    }
                }
                newText = nsText as String
                let totalDelta = (nsText.length - (fullText as NSString).length)
                newSelectedRange = NSRange(location: range.location, length: max(0, range.length + totalDelta))
                break
            }
            
            let inlineRange = inlineTargetRange(range)
            guard let textRange = Range(inlineRange, in: fullText) else { return }
            let selectedText = String(fullText[textRange])
            var (prefix, suffix) = inlineMarkers(for: action, selectedText: selectedText)
            
            if action == .italic && document.flavor != .slack && !(selectedText.hasPrefix("_") && selectedText.hasSuffix("_")) {
                // Selection sits directly inside `_…_`?
                if textRange.lowerBound > fullText.startIndex, textRange.upperBound < fullText.endIndex,
                   fullText[fullText.index(before: textRange.lowerBound)] == "_",
                   fullText[textRange.upperBound] == "_" {
                    prefix = "_"
                    suffix = "_"
                }
            }
            
            if isActive {
                // UNTOGGLE (remove formatting)
                if selectedText.hasPrefix(prefix) && selectedText.hasSuffix(suffix) && selectedText.count >= (prefix.count + suffix.count) {
                    let start = selectedText.index(selectedText.startIndex, offsetBy: prefix.count)
                    let end = selectedText.index(selectedText.endIndex, offsetBy: -suffix.count)
                    newText = fullText.replacingCharacters(in: textRange, with: String(selectedText[start..<end]))
                    newSelectedRange = NSRange(location: inlineRange.location, length: inlineRange.length - prefix.utf16.count - suffix.utf16.count)
                } else if let prefixStart = fullText.index(textRange.lowerBound, offsetBy: -prefix.count, limitedBy: fullText.startIndex),
                          let suffixEnd = fullText.index(textRange.upperBound, offsetBy: suffix.count, limitedBy: fullText.endIndex),
                          String(fullText[prefixStart..<textRange.lowerBound]) == prefix,
                          String(fullText[textRange.upperBound..<suffixEnd]) == suffix {
                    newText = fullText.replacingCharacters(in: prefixStart..<suffixEnd, with: selectedText)
                    newSelectedRange = NSRange(location: inlineRange.location - prefix.utf16.count, length: inlineRange.length)
                }
            } else {
                // TOGGLE ON (add formatting)
                newText = fullText.replacingCharacters(in: textRange, with: "\(prefix)\(selectedText)\(suffix)")
                newSelectedRange = NSRange(location: inlineRange.location + prefix.utf16.count, length: inlineRange.length)
            }
            
        case .code:
            if isActive {
                if let stripped = getRawTextAndRangeForCode() {
                    newText = fullText.replacingCharacters(in: stripped.replaceRange, with: stripped.rawText)
                    let startLocation = NSRange(stripped.replaceRange, in: fullText).location
                    newSelectedRange = NSRange(location: startLocation, length: stripped.rawText.utf16.count)
                }
            } else if inlineLineSegments(in: range).count > 1 {
                // Code spans cannot span lines: a multi-line selection becomes a code block
                applyCodeFormat(.plainBlock)
                return
            } else {
                let inlineRange = inlineTargetRange(range)
                guard let textRange = Range(inlineRange, in: fullText) else { return }
                let selectedText = String(fullText[textRange])
                // Use a fence longer than any backtick run inside the selection
                let longestRun = selectedText.components(separatedBy: CharacterSet(charactersIn: "`").inverted).map { $0.count }.max() ?? 0
                let fence = String(repeating: "`", count: longestRun + 1)
                let padding = longestRun > 0 ? " " : ""
                newText = fullText.replacingCharacters(in: textRange, with: "\(fence)\(padding)\(selectedText)\(padding)\(fence)")
                newSelectedRange = NSRange(location: inlineRange.location + fence.utf16.count + padding.utf16.count, length: inlineRange.length)
            }
            
        case .quote, .bulletList, .numberedList:
            guard let block = extractSelectedBlockLines(from: fullText, range: range) else { return }
            let lines = block.lines
            
            var newLines: [String] = []
            var firstLineShift = 0
            
            if isActive {
                // UNTOGGLE (remove block formatting)
                for (index, line) in lines.enumerated() {
                    let info = parseLinePrefix(line)
                    newLines.append("\(info.leadingSpaces)\(info.cleanLine)")
                    if index == 0 {
                        firstLineShift = -info.rawPrefix.utf16.count
                    }
                }
            } else {
                // TOGGLE ON (apply block formatting)
                for (index, line) in lines.enumerated() {
                    let info = parseLinePrefix(line)
                    let blockPrefix: String
                    switch action {
                    case .quote: blockPrefix = "> "
                    case .bulletList: blockPrefix = "- "
                    case .numberedList: blockPrefix = "\(index + 1). "
                    default: blockPrefix = ""
                    }
                    newLines.append("\(info.leadingSpaces)\(blockPrefix)\(info.cleanLine)")
                    if index == 0 {
                        firstLineShift = blockPrefix.utf16.count - info.rawPrefix.utf16.count
                    }
                }
            }
            
            var formatted = newLines.joined(separator: "\n")
            if block.hasTrailingNewline { formatted += "\n" }
            
            newText = fullText.replacingCharacters(in: block.fullLineRange, with: formatted)
            
            let oldNSRange = NSRange(block.fullLineRange, in: fullText)
            if range.length == 0 {
                newSelectedRange = NSRange(location: max(0, range.location + firstLineShift), length: 0)
            } else {
                let newLen = (formatted as NSString).length - (block.hasTrailingNewline ? 1 : 0)
                newSelectedRange = NSRange(location: oldNSRange.location, length: max(0, newLen))
            }
        case .table:
            if cellSelectionRect != nil {
                NotificationCenter.default.post(name: .removeCurrentTable, object: nil)
                cellSelectionRect = nil
                return
            }
            guard let textRange = Range(range, in: fullText) else { return }
            let tableTemplate = convertSelectedTextToTableMarkdown(String(fullText[textRange]))
            newText = fullText.replacingCharacters(in: textRange, with: tableTemplate)
            newSelectedRange = NSRange(location: range.location, length: tableTemplate.utf16.count)
        }
        
        guard let resultText = newText else { return }
        commitEdit(resultText, selection: newSelectedRange, actionName: actionName(for: action))
    }
    
    private func actionName(for action: FormatAction) -> String {
        switch action {
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .code: return "Code"
        case .strikethrough: return "Strikethrough"
        case .heading, .h1, .h2, .h3, .h4, .h5, .h6: return "Heading"
        case .quote: return "Quote"
        case .bulletList: return "Bullet List"
        case .numberedList: return "Numbered List"
        case .table: return "Table"
        }
    }
    
    private func isSelectionInsideCodeBlock() -> (inside: Bool, language: String?) {
        guard let range = selectedRange,
              let block = MarkdownParser.fencedCodeBlock(containing: range, in: editor.codeRanges(for: document.text)) else { return (false, nil) }
        return (true, block.language)
    }
    
    private func codeFormat(forLanguage language: String?) -> CodeFormat {
        guard let lang = language?.lowercased(), !lang.isEmpty else { return .plainBlock }
        return CodeLanguage(name: lang).map { CodeFormat.language($0) } ?? .plainBlock
    }
    
    private func determineActiveCodeFormat() -> CodeFormat? {
        guard let range = selectedRange,
              let textRange = Range(range, in: document.text) else { return nil }
        
        let fullText = document.text
        let selectedText = String(fullText[textRange])
        
        // Check if selected text is wrapped in a code block
        let selectedLines = selectedText.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        if selectedLines.count >= 2,
           let fence = MarkdownParser.parseOpeningCodeFence(selectedLines[0]),
           MarkdownParser.isClosingCodeFence(selectedLines[selectedLines.count - 1], matching: fence) {
            return codeFormat(forLanguage: fence.language)
        }
        
        // Check if selection is inside a code block
        let insideCheck = isSelectionInsideCodeBlock()
        if insideCheck.inside {
            return codeFormat(forLanguage: insideCheck.language)
        }
        
        // Check if the selection is (or is inside) a code span
        let trimmedRange = trimmedInlineRange(range)
        let spans = editor.codeRanges(for: fullText).spans
        if spans.contains(where: { span in
            (trimmedRange.location >= span.content.location && trimmedRange.location + trimmedRange.length <= span.content.location + span.content.length) ||
            NSEqualRanges(span.full, trimmedRange)
        }) {
            return .inline
        }
        
        return nil
    }
    
    private func getRawTextAndRangeForCode() -> (rawText: String, replaceRange: Range<String.Index>)? {
        guard let range = selectedRange,
              let textRange = Range(range, in: document.text) else { return nil }
              
        let fullText = document.text
        let nsText = fullText as NSString
        let selectedText = String(fullText[textRange])
        
        // Case 1: Selected text itself is a fenced block
        let selectedLines = selectedText.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        if selectedLines.count >= 2,
           let fence = MarkdownParser.parseOpeningCodeFence(selectedLines[0]),
           MarkdownParser.isClosingCodeFence(selectedLines[selectedLines.count - 1], matching: fence) {
            return (selectedLines.dropFirst().dropLast().joined(separator: "\n"), textRange)
        }
        
        // Case 2: Selection is inside a fenced block (``` or ~~~)
        if let block = MarkdownParser.fencedCodeBlock(containing: range, in: editor.codeRanges(for: fullText)),
           let blockRange = Range(block.fullRange, in: fullText) {
            return (nsText.substring(with: block.contentRange), blockRange)
        }
        
        // Case 3: Selection is, or is inside, a code span
        let trimmedRange = trimmedInlineRange(range)
        for span in editor.codeRanges(for: fullText).spans {
            let insideContent = trimmedRange.location >= span.content.location &&
                trimmedRange.location + trimmedRange.length <= span.content.location + span.content.length
            if insideContent || NSEqualRanges(span.full, trimmedRange), let spanRange = Range(span.full, in: fullText) {
                return (nsText.substring(with: span.content), spanRange)
            }
        }
        
        return nil
    }
    
    private func applyCodeFormat(_ format: CodeFormat) {
        guard let range = selectedRange,
              let textRange = Range(range, in: document.text) else { return }
              
        let fullText = document.text
        let nsText = fullText as NSString
        
        let rawText: String
        let replaceRange: Range<String.Index>
        
        if let stripped = getRawTextAndRangeForCode() {
            rawText = stripped.rawText
            replaceRange = stripped.replaceRange
        } else {
            rawText = String(fullText[textRange])
            replaceRange = textRange
        }
        
        let replaceNSRange = NSRange(replaceRange, in: fullText)
        var formatted: String
        var contentOffset: Int
        switch format {
        case .inline:
            formatted = "`\(rawText)`"
            contentOffset = 1
        default:
            let openingFence = "```" + (format.languageSignifier ?? "")
            formatted = "\(openingFence)\n\(rawText)\n```"
            contentOffset = openingFence.utf16.count + 1
            // Fences must sit on their own lines
            let start = replaceNSRange.location
            let end = replaceNSRange.location + replaceNSRange.length
            if start > 0 && nsText.character(at: start - 1) != 0x0A {
                formatted = "\n" + formatted
                contentOffset += 1
            }
            if end < nsText.length && nsText.character(at: end) != 0x0A {
                formatted += "\n"
            }
        }
        
        let newText = fullText.replacingCharacters(in: replaceRange, with: formatted)
        let selection = NSRange(location: replaceNSRange.location + contentOffset, length: rawText.utf16.count)
        commitEdit(newText, selection: selection, actionName: format == .inline ? "Inline Code" : "Code Block")
    }
    
    private func applyLink(url: String, activeLink: DetectedLink?) {
        guard let range = selectedRange else { return }
        let formatting = astFormatting
        let selection = activeLink?.fullRange ?? range
        let edit = document.flavor == .slack ? formatting.setSlackLink(url, selection: selection) : formatting.setLink(url, selection: selection)
        if let edit = edit {
            commitEdit(edit.text, selection: edit.selection, actionName: activeLink == nil ? "Add Link" : "Edit Link")
        }
    }
    
    private func removeLink(activeLink: DetectedLink?) {
        guard let link = activeLink else { return }
        let formatting = astFormatting
        if let edit = formatting.removeLink(selection: link.fullRange) {
            commitEdit(edit.text, selection: edit.selection, actionName: "Remove Link")
        }
    }
    
    /// The selection as readers see it (Markdown syntax removed), for Translate.
    private var selectedPlainText: String? {
        let ns = document.text as NSString
        guard let range = selectedRange, range.length > 0, NSMaxRange(range) <= ns.length else { return nil }
        let selected = MarkdownDocument.parse(ns.substring(with: range), flavor: document.flavor)
        var paragraphs: [String] = []
        selected.root.walk { node in
            switch node.kind {
            case .paragraph, .heading, .tableCell:
                paragraphs.append(node.plainText)
            case .codeBlock:
                paragraphs.append(node.literal)
            default:
                break
            }
        }
        let text = paragraphs.joined(separator: "\n\n")
        return text.isEmpty ? nil : text
    }
    
    /// Replaces the selection with `text` (a translation), as one undoable edit.
    private func replaceSelection(with text: String) {
        let ns = document.text as NSString
        guard let range = selectedRange, NSMaxRange(range) <= ns.length else { return }
        let updated = ns.replacingCharacters(in: range, with: text)
        commitEdit(updated, selection: NSRange(location: range.location, length: (text as NSString).length), actionName: "Translate")
    }
    
    /// Statistics of the selected text, or nil without a selection.
    private var selectionStatistics: MarkdownStatistics? {
        let ns = document.text as NSString
        guard let range = selectedRange, range.length > 0, NSMaxRange(range) <= ns.length else { return nil }
        return MarkdownStatistics(text: ns.substring(with: range))
    }
    
    // MARK: - Outline & Document Commands
    
    private func refreshInsights() {
        let text = document.text
        guard text != insightsText else { return }
        insightsText = text
        let newOutline = editor.outline(for: text)
        if newOutline != outlineState.outline { outlineState.outline = newOutline }
        let newStatistics = editor.statistics(for: text)
        if newStatistics != statistics { statistics = newStatistics }
        if let caret = editor.currentRawSelection?.location { updateCurrentHeading(caret: caret) }
    }
    
    /// Tracks the heading around the caret; only real changes are published, and only the outline
    /// reads them, so caret moves stay cheap.
    private func updateCurrentHeading(caret: Int) {
        let index = outlineState.outline.headingIndex(containing: caret)
        if index != outlineState.currentIndex { outlineState.currentIndex = index }
    }
    
    /// Raw location of the caret (or selection start) in the live editor, else the end of the document.
    private var caretLocation: Int {
        editor.currentRawSelection?.location ?? selectedRange?.location ?? (document.text as NSString).length
    }
    
    private func handleDocumentCommand(_ command: DocumentCommand) {
        switch command {
        case .copyHeadingLink:
            if let link = DocumentLinkText.headingLink(in: editor.outline(for: document.text), at: caretLocation) {
                DocumentLinkText.copy(link)
            } else {
                NSSound.beep()
            }
        case .copyMarkdownLink:
            guard let url = effectiveBaseURL else { NSSound.beep(); return }
            DocumentLinkText.copy(DocumentLinkText.markdownLink(title: documentTitle, fileURL: url))
        case .copyFilePath:
            guard let url = effectiveBaseURL else { NSSound.beep(); return }
            DocumentLinkText.copy(url.path)
        case .acceptSuggestion:
            if !editor.acceptSuggestion() { NSSound.beep() }
        case .dismissSuggestion:
            if !editor.dismissSuggestion() { NSSound.beep() }
        case .togglePartnerPause:
            isPartnerPaused.toggle()
            editor.setPartnerPaused(isPartnerPaused)
        case .reviewPartnerMarks:
            if !editor.reviewPartnerMarks() { NSSound.beep() }
        case .nextPartnerMark:
            if !editor.stepPartnerMarks(by: 1) { NSSound.beep() }
        case .previousPartnerMark:
            if !editor.stepPartnerMarks(by: -1) { NSSound.beep() }
        case .showPartnerEdits:
            showPartnerEdits = true
        case .showProPaywall:
            showProPaywall = true
        case .insertImage:
            chooseImageToInsert()
        }
    }
    
    /// Inserts a linked list of the document's headings at the caret, as its own block.
    /// Inserts a three-column starter table (a header row and two rows) at the caret's line, with
    /// the caret in its first header cell.
    private func insertTable() {
        guard editor.enterWriting(.command, focus: true) else { return }
        let ns = document.text as NSString
        var location = editor.currentRawSelection?.location ?? selectedRange?.location ?? ns.length
        if location > ns.length { location = ns.length }
        let edit = MarkdownEditingCommands.insertConfiguredTable(TableConfiguration(), text: document.text, at: location)
        commitEdit(edit.text, selection: edit.selection, actionName: "Insert Table")
    }

    @State private var showsNoHeadingsAlert = false

    private func insertTableOfContents() {
        let toc = editor.outline(for: document.text).tableOfContents()
        // With no headings there's nothing to list: say so, not just beep
        guard !toc.isEmpty else { showsNoHeadingsAlert = true; return }
        let ns = document.text as NSString
        var selection = editor.currentRawSelection ?? selectedRange ?? NSRange(location: ns.length, length: 0)
        if NSMaxRange(selection) > ns.length { selection = NSRange(location: ns.length, length: 0) }
        let before = ns.substring(to: selection.location)
        let after = ns.substring(from: NSMaxRange(selection))
        let leading = before.isEmpty || before.hasSuffix("\n\n") ? "" : (before.hasSuffix("\n") ? "\n" : "\n\n")
        let trailing = after.hasPrefix("\n\n") ? "" : (after.hasPrefix("\n") || after.isEmpty ? "\n" : "\n\n")
        let inserted = leading + toc + trailing
        let newText = ns.replacingCharacters(in: selection, with: inserted)
        let caret = selection.location + (leading as NSString).length + (toc as NSString).length
        commitEdit(newText, selection: NSRange(location: caret, length: 0), actionName: "Insert Table of Contents")
    }
    
    /// Switches to Source and opens the find bar there on the same search, for what the Formatted
    /// editor's bar couldn't show (#271).
    private func showInSource(_ hint: EditorFindHint) {
        findHint = nil
        editor.presentFindInNextEditor(showingReplace: hint.skipped > 0)
        viewMode = .edit
    }

    /// The outline column is shown while `showOutline` is on, and never in distraction-free mode.
    /// Only the toolbar button and View › Show Outline turn it on. SwiftUI writes the visibility
    /// back on its own too (after a resize, a display waking, leaving full screen), and taking an
    /// `.all` from there turned the outline on with nobody asking, and `@SceneStorage` kept it; so
    /// the setter only records a collapse, such as dragging the column shut (GOTCHAS #218).
    private var outlineColumnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { showOutline && !distractionFree ? .all : .detailOnly },
            set: { visibility in
                if !distractionFree && visibility == .detailOnly && showOutline { showOutline = false }
            }
        )
    }
    
}

/// The closures the menu commands call through focused values, made once per view. Focused values
/// aren't Equatable, so SwiftUI compares them by their bits: a closure made in `body` differs every
/// time and re-runs the commands that read it, then the document's scene (GOTCHAS #116). A closure
/// published on its own also differs every time, because passing it to the generic
/// `focusedSceneValue` wraps it in a new thunk (GOTCHAS #142), so each is published inside a struct. The
/// `on…` handlers are pointed at the current view on each pass; the published closures never change.
@MainActor
private final class FocusedActions {
    enum Export { case pdf, html, print, richText, htmlText }

    var onFormatCommand: (FormatCommand) -> Void = { _ in }
    var onDocumentCommand: (DocumentCommand) -> Void = { _ in }
    var onSelectViewMode: (ViewMode) -> Void = { _ in }
    var onSelectFlavor: (MarkdownFlavor) -> Void = { _ in }
    var onToggleDistractionFree: () -> Void = {}
    var onExport: (Export) -> Void = { _ in }

    private(set) lazy var formatCommand = FormatCommandHandler { [unowned self] in onFormatCommand($0) }
    private(set) lazy var documentCommand = DocumentCommandHandler { [unowned self] in onDocumentCommand($0) }
    private(set) lazy var selectViewMode: (ViewMode) -> Void = { [unowned self] in onSelectViewMode($0) }
    private(set) lazy var selectFlavor: (MarkdownFlavor) -> Void = { [unowned self] in onSelectFlavor($0) }
    private(set) lazy var toggleDistractionFree: () -> Void = { [unowned self] in onToggleDistractionFree() }
    private(set) lazy var exportActions = DocumentExportActions(
        exportPDF: { [unowned self] in onExport(.pdf) },
        exportHTML: { [unowned self] in onExport(.html) },
        print: { [unowned self] in onExport(.print) },
        copyRichText: { [unowned self] in onExport(.richText) },
        copyHTML: { [unowned self] in onExport(.htmlText) }
    )
}

private struct ExportAndWritingCommandsModifier: ViewModifier {
    let exportActions: DocumentExportActions
    let distractionFree: DistractionFreeToggle
    let partnerPaused: Binding<Bool>
    let partnerMenuState: PartnerMenuState
    let isDocumentWriting: Bool
    let window: NSWindow?
    let onExitFullScreen: () -> Void

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.documentExportActions, exportActions)
            .focusedSceneValue(\.distractionFreeToggle, distractionFree)
            .focusedSceneValue(\.partnerPaused, partnerPaused)
            .focusedSceneValue(\.partnerMenuState, partnerMenuState)
            .focusedSceneValue(\.isDocumentWriting, isDocumentWriting)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
                guard let window, (notification.object as? NSWindow) === window else { return }
                onExitFullScreen()
            }
    }
}

/// Toolbar menu button for switching the document's writing partner mode (#269, GOTCHAS #208) and
/// pausing or reviewing edits for it.
struct WritingPartnerToolbarMenu: View {
    var proBridge: WritingPartnerProBridge = .shared
    var previewMode: WritingPartnerMode? = nil
    /// The default, for a document that hasn't chosen a mode of its own.
    @AppStorage(WritingPartnerDefaults.mode) private var defaultMode: WritingPartnerMode = .copyedit
    /// The document whose mode it shows and changes; nil in previews, where it shows the default.
    /// Passed in rather than through the environment (GOTCHAS #208).
    var document: DocumentActivityModel? = nil
    private var storedMode: WritingPartnerMode { document?.storedPartnerMode(default: defaultMode) ?? defaultMode }
    @Binding var isPaused: Bool
    var isEnabled: Bool = true
    var onPauseToggle: () -> Void
    var onShowEdits: () -> Void
    var onShowPaywall: () -> Void
    /// The tooltip: the current mode's card with its sample playing, after a moment's hover.
    @State private var showsModeCard = false
    @State private var hoverDelay: Task<Void, Never>?

    private var activeStoredMode: WritingPartnerMode { previewMode ?? storedMode }
    private var effectiveMode: WritingPartnerMode { proBridge.effectiveMode(for: activeStoredMode) }
    private var symbolName: String {
        (effectiveMode != .off && isPaused) ? WritingPartnerMode.pausedSymbolName : effectiveMode.symbolName
    }
    private var accessibilityValue: String {
        if effectiveMode == .off { return "Off" }
        return isPaused ? "\(effectiveMode.title), Paused" : effectiveMode.title
    }

    var body: some View {
        Menu {
            ForEach(WritingPartnerMode.allCases) { mode in
                Toggle(isOn: Binding(
                    get: { effectiveMode == mode },
                    set: { isOn in
                        guard isOn else { return }
                        proBridge.selectMode(mode, for: document, onPaywall: onShowPaywall)
                    }
                )) {
                    WritingPartnerModeMenuLabel(mode: mode, needsPro: proBridge.needsPro(mode))
                }
            }
            if activeStoredMode == .ghostwrite && !proBridge.isSubscribed && proBridge.hasLoadedEntitlements {
                Text("Ghostwrite comes back with Swash Pro")
                    .foregroundStyle(.secondary)
            }
            if effectiveMode != .off {
                Divider()
                Button(isPaused ? "Resume Writing Partner" : "Pause Writing Partner", action: onPauseToggle)
            }
            Divider()
            Button("Writing Partner Edits…", action: onShowEdits)
        } label: {
            Label {
                Text("Writing Partner")
            } icon: {
                // Labelled, or VoiceOver reads the asset's name
                Image(symbolName, label: Text("Writing Partner"))
            }
        }
        .disabled(!isEnabled)
        // A tooltip with the mode's sample playing, in place of a plain one
        .onHover { inside in
            hoverDelay?.cancel()
            guard inside, isEnabled else {
                showsModeCard = false
                return
            }
            hoverDelay = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                showsModeCard = true
            }
        }
        // Opening the menu ends the tooltip, even when the pointer is still over the switch
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            hoverDelay?.cancel()
            showsModeCard = false
        }
        .popover(isPresented: $showsModeCard, arrowEdge: .bottom) {
            WritingPartnerModeCard(mode: effectiveMode, isPaused: effectiveMode != .off && isPaused,
                                   note: proBridge.canCopyedit ? nil : WritingPartnerMode.copyeditUnavailableReason)
                .padding(14)
                .frame(width: 300)
        }
        .accessibilityLabel("Writing Partner")
        .accessibilityValue(accessibilityValue)
    }
}

/// Introduces a writing partner mode the first time it's chosen, from the toolbar's switch or
/// Edit › Writing Partner (#314): a popover from the top of the document, under the toolbar, so it
/// appears whether or not the switch is in the toolbar (it isn't by default). Shown by the key
/// window, for its document's mode (GOTCHAS #208).
private struct WritingPartnerModeIntroductionModifier: ViewModifier {
    var proBridge: WritingPartnerProBridge = .shared
    let document: DocumentActivityModel
    @AppStorage(WritingPartnerDefaults.mode) private var defaultMode: WritingPartnerMode = .copyedit
    private var storedMode: WritingPartnerMode { document.storedPartnerMode(default: defaultMode) }
    @State private var introducing: WritingPartnerMode?
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                Color.clear
                    .frame(width: 1, height: 1)
                    .padding(.trailing, 72)
                    .popover(item: $introducing, arrowEdge: .top) { mode in
                        WritingPartnerModeIntroduction(mode: mode) { introducing = nil }
                    }
                    .accessibilityHidden(true)
            }
            .onChange(of: storedMode) { _, mode in
                guard controlActiveState == .key, mode.isOn,
                      proBridge.effectiveMode(for: mode) == mode,
                      !WritingPartnerDefaults.hasIntroduced(mode) else { return }
                WritingPartnerDefaults.markIntroduced(mode)
                introducing = mode
            }
    }
}

#Preview("Writing Partner Toolbar - Off") {
    @Previewable @State var isPaused = false
    WritingPartnerToolbarMenu(
        proBridge: .preview(isSubscribed: false),
        previewMode: .off,
        isPaused: $isPaused,
        onPauseToggle: {},
        onShowEdits: {},
        onShowPaywall: {}
    )
    .padding()
}

#Preview("Writing Partner Toolbar - Copyedit (Free)") {
    @Previewable @State var isPaused = false
    WritingPartnerToolbarMenu(
        proBridge: .preview(isSubscribed: false),
        previewMode: .copyedit,
        isPaused: $isPaused,
        onPauseToggle: {},
        onShowEdits: {},
        onShowPaywall: {}
    )
    .padding()
}

#Preview("Writing Partner Toolbar - Copyedit (Paused)") {
    @Previewable @State var isPaused = true
    WritingPartnerToolbarMenu(
        proBridge: .preview(isSubscribed: true),
        previewMode: .copyedit,
        isPaused: $isPaused,
        onPauseToggle: {},
        onShowEdits: {},
        onShowPaywall: {}
    )
    .padding()
}

#Preview("Writing Partner Toolbar - Ghostwrite (Pro)") {
    @Previewable @State var isPaused = false
    WritingPartnerToolbarMenu(
        proBridge: .preview(isSubscribed: true),
        previewMode: .ghostwrite,
        isPaused: $isPaused,
        onPauseToggle: {},
        onShowEdits: {},
        onShowPaywall: {}
    )
    .padding()
}

#Preview("Writing Partner Toolbar - Ghostwrite Fallback (No Pro)") {
    @Previewable @State var isPaused = false
    WritingPartnerToolbarMenu(
        proBridge: .preview(isSubscribed: false),
        previewMode: .ghostwrite,
        isPaused: $isPaused,
        onPauseToggle: {},
        onShowEdits: {},
        onShowPaywall: {}
    )
    .padding()
}

#Preview("macOS Editor - Standard") {
    @Previewable @State var document = SwashSampleDocument.standard
    ContentView(document: $document)
}

#Preview("macOS Editor - Dark Mode") {
    @Previewable @State var document = SwashSampleDocument.tablesAndMath
    ContentView(document: $document)
        .preferredColorScheme(.dark)
}

/// A new document opens for writing with the editor focused: the caret blinks, ready to type
/// (READING_AND_WRITING_PLAN.md section 1.3).
#Preview("macOS Editor - Empty Document") {
    @Previewable @State var document = SwashSampleDocument.empty
    ContentView(document: $document)
}

/// A new document seeded with text (Quick Capture, Services, `swash://new`) opens for writing with
/// the caret at the end of its text.
#Preview("macOS Editor - New Document with Seeded Text") {
    @Previewable @State var document = SwashDocument(text: "# Quick note\n\nCaptured from another app.")
    ContentView(document: $document)
}

/// A document being read: no caret or bubble menu. A click in the text, typing, pasting or a Format
/// command moves it into writing (READING_AND_WRITING_PLAN.md section 1.2).
#Preview("macOS Editor - Reading") {
    @Previewable @State var document = SwashSampleDocument.standard
    ContentView(document: $document, startingIn: .reading)
}

/// Reading shows no marks on the text: no spelling or grammar underlines and no writing partner
/// (READING_AND_WRITING_PLAN.md, PR 9). Click into the text: the system's underlines come back,
/// and the partner introduces itself at the first keystroke, not before.
#Preview("macOS Editor - Reading, Misspelt Text") {
    @Previewable @State var document = SwashSampleDocument.misspelt
    ContentView(document: $document, startingIn: .reading)
}

/// Reading with Focus and Typewriter chosen: scroll, then click. Writing starts without moving the
/// text (Typewriter's inset is made up by the scroll origin, the caret isn't centred) and the
/// dimming fades in; centring starts with the next keystroke or caret move (plan section 3).
#Preview("macOS Editor - Reading, Focus and Typewriter") {
    @Previewable @State var document = SwashSampleDocument.standard
    let defaults: UserDefaults = {
        let suite = UserDefaults(suiteName: "reading-writing-switch-preview")!
        suite.set(true, forKey: WritingDefaults.focusMode)
        suite.set(true, forKey: WritingDefaults.typewriterScrolling)
        return suite
    }()
    ContentView(document: $document, startingIn: .reading, writingDefaults: defaults)
        .defaultAppStorage(defaults)
}

/// Two documents, each with its own writing aids (plan section 4): the first started writing with
/// Focus and Typewriter, the second without. ⇧⌘D or ⌃⌘T in one leaves the other as it is.
#Preview("macOS Editor - Writing Aids per Document") {
    @Previewable @State var first = SwashSampleDocument.standard
    @Previewable @State var second = SwashSampleDocument.standard
    let withAids: UserDefaults = {
        let suite = UserDefaults(suiteName: "writing-aids-preview-on")!
        WritingDefaults.choose(WritingAids(focusMode: true, typewriter: true), in: suite)
        return suite
    }()
    let without: UserDefaults = {
        let suite = UserDefaults(suiteName: "writing-aids-preview-off")!
        WritingDefaults.choose(WritingAids(), in: suite)
        return suite
    }()
    HStack(spacing: 0) {
        ContentView(document: $first, startingIn: .writing, writingDefaults: withAids)
        Divider()
        ContentView(document: $second, startingIn: .writing, writingDefaults: without)
    }
}

/// A locked file or a version being browsed: it stays in reading (`DocumentActivityModel.canWrite`).
#Preview("macOS Editor - Read-Only") {
    @Previewable @State var document = SwashSampleDocument.standard
    ContentView(document: $document, isEditable: false)
}

#Preview("Pixie Toolbar Icon") {
    @Previewable @State var showPixie = false
    VStack(spacing: 16) {
        HStack(spacing: 12) {
            Image(systemName: "sidebar.left")
            Toggle(isOn: $showPixie) {
                Label("Pixie", image: "pixie")
            }
            .toggleStyle(.button)
            Image("SwashPartnerCopyedit")
            Image(systemName: "square.and.arrow.up")
        }
        .labelStyle(.iconOnly)
        .padding()
        .preferredColorScheme(.light)

        HStack(spacing: 12) {
            Image(systemName: "sidebar.left")
            Toggle(isOn: .init(get: { true }, set: { _ in })) {
                Label("Pixie", image: "pixie")
            }
            .toggleStyle(.button)
            Image("SwashPartnerCopyedit")
            Image(systemName: "square.and.arrow.up")
        }
        .labelStyle(.iconOnly)
        .padding()
        .background(.black.opacity(0.85))
        .preferredColorScheme(.dark)
    }
}

/// What the folder-access banner depends on.
private struct FolderBannerInputs: Equatable {
    let text: String
    let baseURL: URL?
    let access: UUID
}
#endif
