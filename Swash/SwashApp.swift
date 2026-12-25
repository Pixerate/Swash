//
//  SwashApp.swift
//  Swash
//
//  Created by Jack James on 13/07/2026.
//

#if os(macOS)
import SwashPixie
import SwiftUI
import MacAppKitExtras
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    let servicesProvider = ServicesProvider()
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        ApplicationIcon.install()
        // Before AppKit's launch Open panel, which comes after this (GOTCHAS #194)
        FolderAwareDocumentController.install()
        DocumentGroupOpenItems.install()
        WritingPartnerDefaults.migrateExistingInstall()
        NSApp.servicesProvider = servicesProvider
        // `-appearance light|dark` on the command line fixes the app's appearance for one launch
        // (the screenshot scripts; GOTCHAS #40). `-AppleInterfaceStyle Dark` stopped working in macOS 27.
        if let name = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["appearance"] as? String {
            NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
        }
        GlobalHotKey.shared.register(QuickCaptureShortcut.current)
        PixerateAccess.shared.onEntitlementsChange = { isSubscribed, hasLoadedEntitlements in
            let changed = WritingPartnerProBridge.shared.isSubscribed != isSubscribed
            WritingPartnerProBridge.shared.isSubscribed = isSubscribed
            WritingPartnerProBridge.shared.hasLoadedEntitlements = hasLoadedEntitlements
            if changed {
                NotificationCenter.default.post(name: WritingBandleaderFactory.availabilityDidChange, object: nil)
            }
        }
        WritingPartnerProBridge.shared.isSubscribed = PixerateAccess.shared.isSubscribed
        WritingPartnerProBridge.shared.hasLoadedEntitlements = PixerateAccess.shared.hasLoadedEntitlements
        WritingPartnerProBridge.shared.makePaywallSheet = { AnyView(SwashProPaywallSheet()) }
        PixerateAccess.startAtLaunch()
        PixerateAccess.shared.isFeatureEnabled = {
            // A document can have the partner on while the default is off (GOTCHAS #208)
            WritingPartnerDefaults.mode() != .off || WritingPartnerDocumentModes.anyOpenDocumentOn
                || WritingPartnerDefaults.quickNoteTidy()
        }
        WritingBandleaderFactory.installPixerateBandleader()
        WritingBandleaderFactory.installOnDeviceBandleader()
        #if DEBUG
        // App Store preview recordings: a scripted partner (scripts/app_preview/)
        WritingBandleaderFactory.installDemoScriptedBandleaderIfRequested()
        #endif
        // A mode highlighted in a menu plays its demo beside the menu
        WritingPartnerMenuPreview.install()
        WritingBandleaderFactory.presentPaywall = { onUnlocked in
            MainActor.assumeIsolated {
                SwashProPaywallPresenter.present(onUnlocked: onUnlocked)
            }
        }
        MarkdownTitleSuggestion.installMacDraftNameHook()
        DocumentSaveRecovery.installMacSaveErrorHook()
        AgentBridge.shared.startIfEnabled()
        DispatchQueue.main.async {
            DefaultAppManager.shared.checkAndPromptIfNecessary()
        }
    }
    
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme == "swash" {
                handleSwashURL(url)
            } else {
                DocumentOpener.shared.open([url])
            }
        }
    }
    
    /// File › Open… reaches the app delegate before SwiftUI's document controller in the
    /// responder chain; this panel also takes folders (GOTCHAS #175).
    @objc func openDocument(_ sender: Any?) {
        DocumentOpener.shared.runOpenPanel()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        DocumentOpener.shared.open(filenames.map { URL(fileURLWithPath: $0) })
        sender.reply(toOpenOrPrint: .success)
    }
    
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        DocumentOpener.shared.open([URL(fileURLWithPath: filename)])
        return true
    }
    
    private func handleSwashURL(_ url: URL) {
        guard url.scheme == "swash" else { return }
        
        if url.host == "new" {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let text = components?.queryItems?.first(where: { $0.name == "text" })?.value ?? ""
            // An untitled document, so Save asks where it goes and offers the title the text
            // suggests. It used to be a file in the temporary folder, which Save wrote to without
            // asking (GOTCHAS #30). A `title` with no matching heading in the text isn't kept.
            NewDocumentSeed.createDocument(with: text)
        } else if url.host == "open" {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if let path = components?.queryItems?.first(where: { $0.name == "path" })?.value {
                DocumentOpener.shared.open([URL(fileURLWithPath: path)])
            }
        }
    }
}

@main
struct SwashApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #if !APP_STORE
    @StateObject private var sparkleUpdater = SparkleUpdater.shared
    #endif
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = false

    init() {
        ApplicationIcon.install(updateDockIcon: false)
        DocumentOpener.shared.documentContentTypes = SwashDocument.readableContentTypes
        // Quick Look follows Settings › Appearance through the App Group
        SharedTypography.startMirroring()
        // Pixie's chat in document windows (View › Show Pixie), in builds that have her: the
        // open-source build's `SwashPixie` is a stub (docs/RELEASING.md).
        if SwashPixie.isAvailable {
            ContentView.pixieInspector = { session, _, close in
                SwashPixie.inspector(for: session.pixieDocument, store: PixerateAccess.shared.store, onClose: close)
            }
        }
    }
    
    var body: some Scene {
        DocumentGroup(newDocument: SwashDocument()) { file in
            // Files inside the app (the Help guide) are read-only, so nothing is saved over them
            ContentView(document: file.$document, fileURL: file.fileURL,
                        isEditable: file.isEditable && !SwashHelp.isInAppBundle(file.fileURL))
                #if DEBUG
                .modifier(DebugOpenFolderOnLaunch())
                #endif
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 800, height: 750)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            #if !APP_STORE
            AppInfoCommands(sparkleUpdater: sparkleUpdater)
            #else
            AppInfoCommands()
            #endif
            FormatMenuCommands()
            ViewModeCommands()
            DocumentMenuCommands()
            FileMenuCommands()
            ExportCommands()
            WritingModeCommands()
            TypographyCommands()
            SwashTrailingCommands()
        }
        
        WindowGroup("Folder", id: FolderWindowView.windowID, for: URL.self) { $folderURL in
            if let folderURL {
                FolderWindowView(folderURL: folderURL)
            }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1040, height: 750)
        // Folder windows open only through File › Open… with a folder, not File › New
        .commandsRemoved()
        // Nor for a link: without this SwiftUI opens an empty "Folder" window for `swash://new`
        // (the widget's New Note) beside the note the app delegate makes
        .handlesExternalEvents(matching: [])

        Settings {
            SettingsView()
        }
        
        // The Swash mark as a template image, so the menu bar tints it (#320); drawn by
        // scripts/make_menubar_icon.swift.
        MenuBarExtra(isInserted: $showMenuBarExtra) {
            SwashMenuBarMenu()
        } label: {
            Image("MenuBarIcon")
                .accessibilityLabel("Swash")
        }
    }

    fileprivate static var aboutCredits: NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        return NSAttributedString(
            string: "https://swash.pixerate.com",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .link: URL(string: "https://swash.pixerate.com")!,
                .paragraphStyle: paragraphStyle,
            ]
        )
    }
}

private struct AppInfoCommands: Commands {
    #if !APP_STORE
    @ObservedObject var sparkleUpdater: SparkleUpdater
    #endif

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Swash") {
                NSApp.orderFrontStandardAboutPanel(options: [
                    .credits: SwashApp.aboutCredits
                ])
            }
        }
        #if !APP_STORE
        CommandGroup(after: .appInfo) {
            Button("Check for Updates...") {
                sparkleUpdater.checkForUpdates()
            }
            .disabled(!sparkleUpdater.canCheckForUpdates)
        }
        #endif
    }
}

private struct SwashTrailingCommands: Commands {
    var body: some Commands {
        OpenFolderCommands()
        HelpCommands()
        CommandGroup(after: .saveItem) {
            Button("Grant Folder Access…") {
                if let keyWindow = NSApp.keyWindow {
                    let docURL = keyWindow.representedURL ?? NSDocumentController.shared.document(for: keyWindow)?.fileURL
                    if let docURL = docURL {
                        let folderURL = docURL.hasDirectoryPath ? docURL : docURL.deletingLastPathComponent()
                        FolderAccessManager.shared.promptForAccess(to: folderURL, window: keyWindow) { _ in }
                    }
                }
            }
        }
    }
}

#if DEBUG
/// Debug builds open a folder window at launch for each folder in `SWASH_OPEN_FOLDER` (paths
/// separated by `:`, opened a second apart), from the first document window, so folder windows can
/// be checked without the Open panel (#323, GOTCHAS #176). An environment variable, not an
/// argument: AppKit opens a path argument as a document.
private struct DebugOpenFolderOnLaunch: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    private static var didOpen = false

    func body(content: Content) -> some View {
        content.task {
            guard !Self.didOpen, let paths = ProcessInfo.processInfo.environment["SWASH_OPEN_FOLDER"],
                  !paths.isEmpty else { return }
            Self.didOpen = true
            for (index, path) in paths.split(separator: ":").enumerated() {
                if index > 0 { try? await Task.sleep(for: .seconds(1)) }
                openWindow(id: FolderWindowView.windowID, value: URL(fileURLWithPath: String(path), isDirectory: true).standardizedFileURL)
            }
        }
    }
}
#endif
#endif
