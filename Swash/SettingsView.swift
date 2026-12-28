//
//  SettingsView.swift
//  Swash
//

#if os(macOS)
import AppKit
import SwiftUI
import MacAppKitExtras
import PixerateCore
import PixerateCoreUI
import PixerateStore

struct SettingsView: View {
    private enum Tab: String, Hashable {
        case general, appearance, writing, agents, account
        #if !APP_STORE
        case updates
        #endif
    }

    /// The tab Settings shows, remembered so another window can open it on one (#314).
    @AppStorage(WritingPartnerDefaults.settingsTabKey) private var selection: Tab = .general

    var body: some View {
        TabView(selection: $selection) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)

            AppearanceSettingsView()
                .tabItem { Label("Appearance", systemImage: "textformat.size") }
                .tag(Tab.appearance)

            WritingPartnerSettingsView()
                .tabItem { Label("Writing", systemImage: "character.cursor.ibeam") }
                .tag(Tab.writing)

            AgentSettingsView()
                .tabItem { Label("Agents", systemImage: "sparkles") }
                .tag(Tab.agents)

            AccountSettingsView()
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
                .tag(Tab.account)

            #if !APP_STORE
            UpdatesSettingsView()
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
                .tag(Tab.updates)
            #endif
        }
        .frame(width: 500)
        .scenePadding(.minimum, edges: .vertical)
    }
}

// MARK: - General

private struct GeneralSettingsView: View {
    @ObservedObject private var defaultAppManager = DefaultAppManager.shared
    @AppStorage("markdownFlavor") private var markdownFlavor: MarkdownFlavor = .github
    @AppStorage(QuickCaptureShortcut.defaultsKey) private var quickCaptureShortcut: QuickCaptureShortcut = QuickCaptureShortcut.defaultValue
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = false
    @AppStorage(ImageInsertion.folderDefaultsKey) private var imageFolder = ImageInsertion.defaultFolderName
    @State private var opensAtLogin = LoginItem.isEnabled

    var body: some View {
        Form {
            Section {
                Picker("Markdown flavor", selection: $markdownFlavor) {
                    ForEach(MarkdownFlavor.allCases) { flavor in
                        Text(flavor.displayName).tag(flavor)
                    }
                }
            } header: {
                Text("Editor")
            } footer: {
                Text("Controls which Markdown syntax extensions are recognised when editing and previewing documents.")
                    .settingsFooterStyle()
            }

            Section {
                LabeledContent {
                    if defaultAppManager.isDefaultApp {
                        Label("Default", systemImage: "checkmark.circle.fill")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.green)
                    } else {
                        Button("Make Default") {
                            defaultAppManager.makeDefaultApp()
                        }
                    }
                } label: {
                    Text("Default Markdown editor")
                    Text(defaultAppManager.isDefaultApp
                         ? "Markdown files open in Swash."
                         : "Markdown files open in another app.")
                }

                LabeledContent {
                    Button("Extension Settings…") {
                        openExtensionSettings("com.apple.quicklook.preview")
                    }
                } label: {
                    Text("Quick Look")
                    Text("Preview Markdown files and show thumbnails in Finder.")
                }

                LabeledContent {
                    Button("Extension Settings…") {
                        openExtensionSettings("com.apple.share-services")
                    }
                } label: {
                    Text("Share menu")
                    Text("Create notes in Swash from other apps’ Share menus.")
                }
            } header: {
                Text("File Associations")
            } footer: {
                Text("macOS manages Quick Look and Share extensions in System Settings › General › Login Items & Extensions.")
                    .settingsFooterStyle()
            }

            Section {
                TextField("Images folder", text: $imageFolder, prompt: Text("Same folder as the document"))
            } header: {
                Text("Images")
            } footer: {
                Text("Images you drag or paste into a document are copied into this folder beside it and linked with a relative path. Leave it empty to put them next to the document.")
                    .settingsFooterStyle()
            }

            Section {
                Picker("Quick Note shortcut", selection: $quickCaptureShortcut) {
                    ForEach(QuickCaptureShortcut.allCases) { shortcut in
                        Text(shortcut.title).tag(shortcut)
                    }
                }
                .onChange(of: quickCaptureShortcut) { _, shortcut in
                    GlobalHotKey.shared.register(shortcut)
                }
                Toggle("Show Swash in the menu bar", isOn: $showMenuBarExtra)
                Toggle("Open Swash at login", isOn: Binding(
                    get: { opensAtLogin },
                    set: { LoginItem.setEnabled($0); opensAtLogin = LoginItem.isEnabled }
                ))
            } header: {
                Text("Quick Note")
            } footer: {
                // The shortcut is a hot key Swash registers while it runs (#319). Closing the last
                // window doesn't quit Swash, so the shortcut keeps working until you quit.
                Text(opensAtLogin
                     ? "The shortcut opens a floating note from any app while Swash is open, and Swash opens at login so it's always ready. Closing every window doesn't quit Swash. Save the note as a new document or add it to the last document you used."
                     : "The shortcut opens a floating note from any app while Swash is open. Closing every window doesn't quit Swash; turn on Open Swash at login to have it ready whenever you need it. Save the note as a new document or add it to the last document you used.")
                    .settingsFooterStyle()
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            defaultAppManager.refreshDefaultStatus()
        }
    }

    private func openExtensionSettings(_ extensionPointIdentifier: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences?\(extensionPointIdentifier)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Appearance

private struct AppearanceSettingsView: View {
    @AppStorage(EditorTypography.Keys.font) private var font: TypographyFont = .system
    @AppStorage(EditorTypography.Keys.textSize) private var textSize: Double = Double(EditorTypography.defaultTextSize)
    @AppStorage(EditorTypography.Keys.lineWidth) private var lineWidth: TypographyLineWidth = .full
    @AppStorage(EditorTypography.Keys.theme) private var theme: EditorTheme = .system

    private var typography: EditorTypography {
        EditorTypography(font: font, textSize: EditorTypography.clampedSize(textSize), lineWidth: lineWidth, theme: theme)
    }

    var body: some View {
        Form {
            Section {
                Picker("Font", selection: $font) {
                    ForEach(TypographyFont.allCases) { font in
                        Text(font.title).tag(font)
                    }
                }
                LabeledContent("Text size") {
                    HStack(spacing: 8) {
                        Slider(value: $textSize,
                               in: Double(EditorTypography.minTextSize)...Double(EditorTypography.maxTextSize),
                               step: 1)
                            .frame(width: 180)
                        Text("\(Int(textSize)) pt")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                Picker("Line width", selection: $lineWidth) {
                    ForEach(TypographyLineWidth.allCases) { width in
                        Text(width.title).tag(width)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Typography")
            } footer: {
                Text("Applies to Edit Text, Edit Markdown and the Preview. Use View › Bigger (⌘+), Smaller (⌘−) and Actual Size (⌘0) to change the text size from any document.")
                    .settingsFooterStyle()
            }

            Section {
                Picker("Theme", selection: $theme) {
                    ForEach(EditorTheme.allCases) { theme in
                        Label {
                            Text(theme.title)
                        } icon: {
                            Image(systemName: "circle.fill")
                                .foregroundStyle(theme.accent.map { Color(nsColor: $0) } ?? Color.accentColor)
                        }
                        .tag(theme)
                    }
                }
                LabeledContent("Sample") {
                    sample
                }
            } header: {
                Text("Colours")
            } footer: {
                Text("Themes colour code, links, quotes and tasks, and follow Light and Dark Mode. Quick Look previews use the standard look.")
                    .settingsFooterStyle()
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults") {
                        font = .system
                        textSize = Double(EditorTypography.defaultTextSize)
                        lineWidth = .full
                        theme = .system
                    }
                    .disabled(typography == EditorTypography())
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sample: some View {
        let accent = typography.previewAccent
        return (Text("Swash ").bold()
            + Text("writes ")
            + Text("code").monospaced().foregroundColor(accent)
            + Text(" and ")
            + Text("links").foregroundColor(accent).underline())
            .font(typography.previewFont())
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(typography.theme.background.map { Color(nsColor: $0) } ?? Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - Updates

#if !APP_STORE
private struct UpdatesSettingsView: View {
    @ObservedObject private var sparkleUpdater = SparkleUpdater.shared

    private var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(version) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                Toggle("Automatically check for updates", isOn: $sparkleUpdater.automaticallyChecksForUpdates)

                LabeledContent("Current version") {
                    Text(versionString)
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
            } footer: {
                HStack {
                    Spacer()
                    Button("Check for Updates…") {
                        sparkleUpdater.checkForUpdates()
                    }
                    .disabled(!sparkleUpdater.canCheckForUpdates)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif

// MARK: - Writing partner

/// The writing partner (#61, #105), in the five sections shared with iOS (#229): the level and
/// Suggestions, Partner style, the pause tier, Typography, and What It Has Learned. Grammar,
/// Formatting and Spelling have no switches: every rule is on and learns from ⌘Z.
private struct WritingPartnerSettingsView: View {
    @AppStorage(WritingPartnerDefaults.mode) private var mode: WritingPartnerMode = .copyedit
    @AppStorage(WritingPartnerDefaults.ghostwriteStyle) private var ghostwriteStyle: JazzGhostwriteStyle = .general
    @AppStorage("markdownFlavor") private var defaultFlavor: MarkdownFlavor = .github
    private let activeVoice = WritingPartnerActiveVoice.shared
    @State private var proseStats = WritingPartnerStats.load(voice: .punctuate)
    @State private var chatStats = WritingPartnerStats.load(voice: .chat)
    var access: PixerateAccess = .shared
    var previewStoredMode: WritingPartnerMode?
    var previewAvailabilityStatus: OnDeviceBandleaderAvailability.Status? = nil
    @AppStorage(WritingPartnerDefaults.curlyQuotes) private var curlyQuotes = false
    @AppStorage(WritingPartnerDefaults.quickNoteTidy) private var quickNoteTidy = true
    @AppStorage(WritingPartnerDefaults.suggestions) private var suggestions = true
    @AppStorage(WritingPartnerDefaults.announceMarks) private var announceMarks = false
    @State private var showLearnedRules = false

    private var activeStoredMode: WritingPartnerMode {
        previewStoredMode ?? mode
    }

    private var availabilityStatus: OnDeviceBandleaderAvailability.Status {
        previewAvailabilityStatus ?? AppleIntelligenceMonitor.shared.status
    }

    private var canCopyeditHere: Bool {
        if let previewAvailabilityStatus {
            return access.isSubscribed || previewAvailabilityStatus == .available
        }
        return WritingBandleaderFactory.isCopyeditAvailable()
    }

    private var effectiveMode: WritingPartnerMode {
        activeStoredMode.effective(isSubscribed: access.isSubscribed, canCopyedit: canCopyeditHere)
    }

    /// Why the partner is off though it's chosen: neither Swash Pro nor Apple Intelligence.
    private var isUnavailable: Bool {
        activeStoredMode.isOn && !effectiveMode.isOn
    }

    private var hasLapsedGhostwrite: Bool {
        activeStoredMode.hasLapsedGhostwrite(isSubscribed: access.isSubscribed)
    }

    private var provider: WritingPartnerProvider {
        WritingPartnerDefaults.provider()
    }

    private var unsupportedLanguageReason: String? {
        activeVoice.unsupportedLanguageReason(for: provider)
    }

    private var flavor: MarkdownFlavor {
        activeVoice.currentFlavor(default: defaultFlavor)
    }

    private var voice: WritingPartnerVoice {
        WritingPartnerVoice(flavor: flavor)
    }

    private var stats: WritingPartnerStats {
        voice == .chat ? chatStats : proseStats
    }

    /// Only the rules the partner has used in this voice (#313): before that, the list would read
    /// like a second page of settings rather than something it learned.
    private var learnedRules: [PunctuationRule] {
        PunctuationRule.allCases.filter { $0 != .spelling && ($0 != .curlyQuotes || curlyQuotes) && stats.hasUsed($0) }
    }

    private var learnedSummary: String {
        if learnedRules.isEmpty { return "None yet" }
        let stopped = learnedRules.filter { voice.rules.contains($0) && !stats.isActive($0) }.count
        return stopped == 0 ? "\(learnedRules.count) learned" : "\(stopped) stopped"
    }

    private func reloadStats() {
        proseStats = WritingPartnerStats.load(voice: .punctuate)
        chatStats = WritingPartnerStats.load(voice: .chat)
    }

    var body: some View {
        Form {
            WritingAidsSettingsSection()

            Section {
                WritingPartnerDefaultModePicker(mode: $mode)
                if access.isSubscribed || effectiveMode == .ghostwrite {
                    WritingPartnerGhostwriteStylePicker(style: $ghostwriteStyle)
                        .disabled(effectiveMode == .off)
                }
                Toggle(isOn: $suggestions) {
                    Text("Suggestions")
                    Text("Underlines fixes it isn't sure of instead of making them. Review with ⌥⌘' or the count in the status bar.")
                }
                .disabled(effectiveMode == .off)
                Toggle("Announce suggestions with VoiceOver", isOn: $announceMarks)
                    .disabled(effectiveMode == .off || !suggestions)
            } header: {
                Text("Writing Partner")
            } footer: {
                if hasLapsedGhostwrite {
                    Text("Ghostwrite comes back with Swash Pro.")
                        .settingsFooterStyle()
                }
                if isUnavailable {
                    Text(WritingPartnerMode.copyeditUnavailableReason(status: availabilityStatus, device: .mac))
                        .settingsFooterStyle()
                } else {
                    Text(effectiveMode.isOn ? "\(effectiveMode.summary) Every fix is its own undo step. Edit › Writing Partner › Writing Partner Edits… shows what it changed this session, to revert one edit or a whole layer." : "New documents start with the writing partner off. Turn it on in a document from Edit › Writing Partner.")
                        .settingsFooterStyle()
                }
                if let voiceNote = WritingPartnerVoice.settingsNote(for: flavor) {
                    Text(voiceNote)
                        .settingsFooterStyle()
                }
            }

            // The style alone: the same sample whatever the mode, so it plays with the partner Off (#314)
            WritingPartnerStyleSection()

            Section {
                if availabilityStatus != .available {
                    LabeledContent {
                        switch availabilityStatus {
                        case .appleIntelligenceNotEnabled:
                            Button("Open System Settings…") {
                                OnDeviceBandleaderAvailability.openAppleIntelligenceSettings()
                            }
                        case .modelNotReady:
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Getting ready")
                                    .foregroundStyle(.secondary)
                            }
                        default:
                            Text(OnDeviceBandleaderAvailability.statusMessage(for: availabilityStatus, device: .mac))
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        Text("Apple Intelligence")
                        Text(OnDeviceBandleaderAvailability.statusDetail(
                            for: availabilityStatus,
                            isSubscribed: access.isSubscribed,
                            device: .mac
                        ))
                    }
                }
                if let languageReason = unsupportedLanguageReason {
                    LabeledContent("Language") {
                        Text(languageReason)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Tidy Quick Notes on pause or save", isOn: $quickNoteTidy)
                    .disabled(!access.isSubscribed && WritingPartnerDefaults.provider() != .pixerate)
                if !access.isSubscribed {
                    // The plans and prices are in the Swash Pro sheet, as in the Account tab
                    LabeledContent {
                        Button("See Plans…") { SwashProPaywallPresenter.present(access: access) }
                        .buttonStyle(.borderedProminent)
                    } label: {
                        Text("Swash Pro")
                        Text(PixerateAccountSections.proSummary)
                    }
                }
            } footer: {
                if !access.isSubscribed {
                    Text(WritingPartnerPrivacy.footer(
                        OnDeviceBandleaderAvailability.settingsFooter(
                            status: availabilityStatus,
                            isSubscribed: false,
                            device: .mac
                        ),
                        link: "What the writing partner sends"
                    ))
                    .settingsFooterStyle()
                } else {
                    Text(WritingPartnerPrivacy.footer(
                        OnDeviceBandleaderAvailability.settingsFooter(
                            status: availabilityStatus,
                            isSubscribed: true,
                            device: .mac
                        )
                    ))
                    .settingsFooterStyle()
                }
            }

            Section {
                Toggle("Curly quotes", isOn: $curlyQuotes)
            } header: {
                Text("Typography")
            } footer: {
                Text("Converts straight quotes, dashes (--, ---), and ellipses (...) in prose only. Undo with ⌘Z to teach the partner to do it less.")
                    .settingsFooterStyle()
            }
            .disabled(effectiveMode == .off)

            Section {
                DisclosureGroup(isExpanded: $showLearnedRules) {
                    if learnedRules.isEmpty {
                        Text("Nothing yet. Rules appear here once the partner has used them.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(learnedRules, id: \.self) { rule in
                        LabeledContent {
                            if !voice.rules.contains(rule) {
                                Text("Off in Chat")
                                    .foregroundStyle(.tertiary)
                            } else if !WritingPartnerDefaults.isRuleEnabled(rule) {
                                Text("Off")
                                    .foregroundStyle(.tertiary)
                            } else if rule.isPauseTierGrammar, let languageReason = unsupportedLanguageReason {
                                Text(languageReason)
                                    .foregroundStyle(.tertiary)
                            } else if stats.isActive(rule) {
                                Text("On")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Stopped after you undid it")
                                    .foregroundStyle(.orange)
                            }
                        } label: {
                            Text(rule.title)
                            if let example = rule.example {
                                Text(example)
                            }
                        }
                    }
                } label: {
                    LabeledContent("Learned rules") {
                        Text(learnedSummary)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("What It Has Learned")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text("Spelling, grammar, and formatting (in both views, never in code, math, HTML or front matter) are all on. Undoing or reverting a fix makes it less likely in this voice; two in a row stop it.")
                        .settingsFooterStyle()
                    Button("Reset") {
                        UserDefaults.standard.removeObject(forKey: WritingPartnerDefaults.statsKey(for: voice))
                        reloadStats()
                    }
                    .disabled(stats.rules.isEmpty)
                }
            }
            .disabled(effectiveMode == .off)
        }
        .formStyle(.grouped)
        .frame(height: 520)
        .task {
            guard !access.isPreview else { return }
            await access.start()
        }
        .onAppear {
            reloadStats()
            if previewAvailabilityStatus == nil && !access.isPreview {
                AppleIntelligenceMonitor.shared.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if previewAvailabilityStatus == nil && !access.isPreview {
                AppleIntelligenceMonitor.shared.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            reloadStats()
        }
    }
}

// MARK: - Agents

/// Hosts a local Streamable HTTP MCP server so AI agents can read and edit open documents.
private struct AgentSettingsView: View {
    var body: some View {
        Form {
            MCPAgentServerSettingsSections(
                bridge: AgentBridge.shared.mcp,
                serverFooter: "Swash runs a local Streamable HTTP MCP server on this Mac. Agents such as Antigravity, Claude Code, and Cursor connect directly to read and edit open documents. Every change can be undone."
            )
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Account

/// The Swash Pro and optional Pixerate account settings (#60, #149).
private struct AccountSettingsView: View {
    var access: PixerateAccess = .shared

    var body: some View {
        Form {
            PixerateAccountSections(access: access)
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            guard !access.isPreview else { return }
            await access.start()
        }
        .onAppear {
            access.clearLastError()
        }
    }
}

private extension View {
    func settingsFooterStyle() -> some View {
        font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Settings Window") {
    SettingsView()
}

#Preview("Settings Window - Dark") {
    SettingsView()
        .preferredColorScheme(.dark)
}

#Preview("General Settings", traits: .sectionContainer) {
    GeneralSettingsView()
}

#Preview("Appearance Settings", traits: .sectionContainer) {
    AppearanceSettingsView()
}

#if !APP_STORE
#Preview("Updates Settings", traits: .sectionContainer) {
    UpdatesSettingsView()
}
#endif

#Preview("Writing Partner Settings (Free)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(distribution: .appStore),
        previewAvailabilityStatus: .available
    )
}

#Preview("Writing Partner Settings (Apple Intelligence Off)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(distribution: .appStore),
        previewAvailabilityStatus: .appleIntelligenceNotEnabled
    )
}

#Preview("Writing Partner Settings (Apple Intelligence Preparing)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(distribution: .appStore),
        previewAvailabilityStatus: .modelNotReady
    )
}

#Preview("Writing Partner Settings (Apple Intelligence Not Supported)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(distribution: .appStore),
        previewAvailabilityStatus: .deviceNotEligible
    )
}

#Preview("Writing Partner Settings (macOS 15)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(distribution: .appStore),
        previewAvailabilityStatus: .unsupportedOS
    )
}

#Preview("Writing Partner Settings (Lapsed Ghostwrite)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(distribution: .appStore),
        previewStoredMode: .ghostwrite,
        previewAvailabilityStatus: .available
    )
}

#Preview("Writing Partner Settings (Swash Pro, Apple Intelligence Ready)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(
            distribution: .appStore,
            entitlements: PixerateEntitlements(
                entitlements: [PixerateEntitlement.swashPro],
                grants: [
                    PixerateEntitlementGrant(
                        entitlement: PixerateEntitlement.swashPro,
                        source: "app_store",
                        via: "customer",
                        productId: "com.pixerate.swash.pro.monthly",
                        ownership: "PURCHASED"
                    )
                ],
                supportId: "SWSH-4X9Q"
            )
        ),
        previewAvailabilityStatus: .available
    )
}

#Preview("Writing Partner Settings (Swash Pro, No Apple Intelligence)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(
            distribution: .appStore,
            entitlements: PixerateEntitlements(
                entitlements: [PixerateEntitlement.swashPro],
                grants: [
                    PixerateEntitlementGrant(
                        entitlement: PixerateEntitlement.swashPro,
                        source: "app_store",
                        via: "customer",
                        productId: "com.pixerate.swash.pro.monthly",
                        ownership: "PURCHASED"
                    )
                ],
                supportId: "SWSH-4X9Q"
            )
        ),
        previewAvailabilityStatus: .deviceNotEligible
    )
}

#Preview("Writing Partner Settings (Direct Download)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(
            distribution: .direct,
            entitlements: PixerateEntitlements()
        )
    )
}

#Preview("Agent Settings", traits: .sectionContainer) {
    AgentSettingsView()
}

#Preview("Account Settings", traits: .sectionContainer) {
    AccountSettingsView(access: .preview(distribution: .appStore))
}

private struct PartnerIntroductionPreview: NSViewRepresentable {
    var access: PixerateAccess

    func makeNSView(context: Context) -> PartnerIntroductionView {
        let view = PartnerIntroductionView(frame: NSRect(origin: .zero, size: PartnerIntroductionView.preferredSize))
        view.isPresentedAsSheet = true
        view.configure(
            onChooseMode: { _ in },
            onRequirePro: {},
            isSubscribed: access.isSubscribed,
            onDismiss: {}
        )
        return view
    }

    func updateNSView(_ nsView: PartnerIntroductionView, context: Context) {}
}

#Preview("Partner Introduction (Free)") {
    PartnerIntroductionPreview(access: .preview(distribution: .appStore))
        .frame(width: PartnerIntroductionView.preferredSize.width, height: PartnerIntroductionView.preferredSize.height)
}

#Preview("Partner Introduction (Swash Pro)") {
    PartnerIntroductionPreview(
        access: .preview(
            distribution: .appStore,
            entitlements: PixerateEntitlements(
                entitlements: [PixerateEntitlement.swashPro],
                grants: [
                    PixerateEntitlementGrant(
                        entitlement: PixerateEntitlement.swashPro,
                        source: "app_store",
                        via: "customer",
                        productId: "com.pixerate.swash.pro.monthly",
                        ownership: "PURCHASED"
                    )
                ],
                supportId: "SWSH-4X9Q"
            )
        )
    )
    .frame(width: PartnerIntroductionView.preferredSize.width, height: PartnerIntroductionView.preferredSize.height)
}

// MARK: - Writing aids

/// Settings › Writing: what a document starts writing with (READING_AND_WRITING_PLAN.md, section 4).
/// Each document has its own aids once it's being written; View › Focus Mode (⇧⌘D) and Typewriter
/// Scrolling (⌃⌘T) change that document's and update these.
struct WritingAidsSettingsSection: View {
    @AppStorage(WritingDefaults.focusMode) private var focusMode = false
    @AppStorage(WritingDefaults.focusUnit) private var focusUnit: FocusUnit = .paragraph
    @AppStorage(WritingDefaults.typewriterScrolling) private var typewriterScrolling = false

    var body: some View {
        Section {
            Toggle("Start with Focus Mode", isOn: $focusMode.animation())
            // Only a choice while Focus Mode is on (#381)
            if focusMode {
                Picker("Focus On", selection: $focusUnit) {
                    ForEach(FocusUnit.allCases) { unit in
                        Text(unit.title).tag(unit)
                    }
                }
            }
            Toggle("Start with Typewriter Scrolling", isOn: $typewriterScrolling)
        } header: {
            Text("Writing Aids")
        } footer: {
            Text("What a document starts writing with. Focus Mode dims everything outside the current paragraph or sentence, and Typewriter Scrolling keeps the line you’re typing centred. Turning either on or off in View changes that document, and the next one starts the same way.")
                .settingsFooterStyle()
        }
    }
}

#Preview("Settings - Writing Aids", traits: .sizeThatFitsLayout) {
    Form {
        WritingAidsSettingsSection()
    }
    .formStyle(.grouped)
    .frame(width: 520)
}
#endif
