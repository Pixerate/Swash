//
//  SettingsView.swift
//  Swash
//

#if os(macOS)
import SwiftUI
import MacAppKitExtras
import PixerateCore
import PixerateStore

struct SettingsView: View {
    private enum Tab: Hashable {
        case general, appearance, writing, agents, account
        #if !APP_STORE
        case updates
        #endif
    }

    @State private var selection: Tab = .general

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
            } header: {
                Text("File Associations")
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
                Text("The shortcut opens a floating note from any app. Save it as a new document or add it to the last document you used.")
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
    @AppStorage("markdownFlavor") private var defaultFlavor: MarkdownFlavor = .github
    private let activeVoice = WritingPartnerActiveVoice.shared
    @State private var proseStats = WritingPartnerStats.load(voice: .punctuate)
    @State private var chatStats = WritingPartnerStats.load(voice: .chat)
    var access: PixerateAccess = .shared
    var previewStoredMode: WritingPartnerMode?
    @AppStorage(WritingPartnerDefaults.curlyQuotes) private var curlyQuotes = false
    @AppStorage(WritingPartnerDefaults.quickNoteTidy) private var quickNoteTidy = true
    @AppStorage(WritingPartnerDefaults.suggestions) private var suggestions = true
    @AppStorage(WritingPartnerDefaults.announceMarks) private var announceMarks = false
    @State private var showLearnedRules = false
    @State private var showProPaywall = false

    private var activeStoredMode: WritingPartnerMode {
        previewStoredMode ?? mode
    }

    private var effectiveMode: WritingPartnerMode {
        activeStoredMode.effective(isSubscribed: access.isSubscribed)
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

    private var learnedRules: [PunctuationRule] {
        PunctuationRule.allCases.filter { $0 != .spelling && ($0 != .curlyQuotes || curlyQuotes) }
    }

    private var learnedSummary: String {
        let stopped = learnedRules.filter { voice.rules.contains($0) && !stats.isActive($0) }.count
        return stopped == 0 ? "All on" : "\(stopped) stopped"
    }

    private func reloadStats() {
        proseStats = WritingPartnerStats.load(voice: .punctuate)
        chatStats = WritingPartnerStats.load(voice: .chat)
    }

    var body: some View {
        Form {
            Section {
                if access.isSubscribed {
                    Picker("Writing partner", selection: $mode) {
                        ForEach(WritingPartnerMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } else {
                    WritingPartnerModePicker(
                        selection: Binding(
                            get: { effectiveMode },
                            set: { mode = $0 }
                        ),
                        onRequirePro: { showProPaywall = true }
                    )
                }
                Toggle(isOn: $suggestions) {
                    Text("Suggestions")
                    Text("Underlines fixes it isn't sure of instead of making them. Review with ⌥⌘' or the count in the status bar.")
                }
                .disabled(effectiveMode == .off)
                Toggle("Announce suggestions with VoiceOver", isOn: $announceMarks)
                    .disabled(effectiveMode == .off || !suggestions)
                LabeledContent("Voice") {
                    Text(WritingPartnerVoice.summary(for: flavor))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Writing Partner")
            } footer: {
                if hasLapsedGhostwrite {
                    Text("Ghostwrite comes back with Swash Pro.")
                        .settingsFooterStyle()
                }
                Text(effectiveMode.isOn ? "\(effectiveMode.summary) Every fix is its own undo step. Edit › Writing Partner Edits shows what it changed this session, to revert one edit or a whole layer." : effectiveMode.summary)
                    .settingsFooterStyle()
                Link("What the writing partner sends", destination: URL(string: "https://github.com/Pixerate/Swash/blob/main/docs/writing-partner-privacy.md")!)
                    .font(.footnote)
            }

            WritingPartnerStyleSection(level: effectiveMode)

            Section {
                LabeledContent("When you pause") {
                    if access.isSubscribed {
                        if let until = access.pausedUntil, until > .now {
                            Text("Paused until \(until, style: .time)").foregroundStyle(.secondary)
                        } else {
                            Text("Pixerate")
                        }
                    } else if WritingPartnerDefaults.provider() == .onDevice {
                        Text("On this Mac (Apple Intelligence)").foregroundStyle(.secondary)
                    } else {
                        Text("Basic fixes only").foregroundStyle(.secondary)
                    }
                }
                .disabled(effectiveMode == .off)
                if let languageReason = unsupportedLanguageReason {
                    LabeledContent("Language") {
                        Text(languageReason)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Tidy Quick Notes on pause or save", isOn: $quickNoteTidy)
                    .disabled(!access.isSubscribed && WritingPartnerDefaults.provider() != .pixerate)
                if !access.isSubscribed {
                    PixerateProPaywall(
                        store: access.store,
                        title: "Swash Pro",
                        features: PixerateAccountSections.proFeatures(),
                        termsURL: PixerateAccess.termsURL,
                        privacyURL: PixerateAccess.privacyURL,
                        directMessage: "Sign in to use Pixerate Pro or a complimentary subscription."
                    )
                }
            } footer: {
                if !access.isSubscribed {
                    Text("Copyedit works on this Mac without Swash Pro. Ghostwrite and Quick Note tidy-up require Swash Pro.")
                        .settingsFooterStyle()
                } else {
                    Text("Sends the paragraph you just wrote to Pixerate on pause: for corrections in Copyedit, and to rewrite it in Ghostwrite. Code, math, and tables are never sent. Offline, the partner carries on on this Mac.")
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
        .sheet(isPresented: $showProPaywall) {
            SwashProPaywallSheet(access: access, onUnlocked: {
                mode = .ghostwrite
            })
        }
        .onAppear { reloadStats() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            reloadStats()
        }
    }
}

/// Segmented mode picker used when Swash Pro is not active (#268): `Off` and `Copyedit` switch
/// normally, while `Ghostwrite` shows a lock and opens Swash Pro instead of selecting.
private struct WritingPartnerModePicker: View {
    @Binding var selection: WritingPartnerMode
    var onRequirePro: () -> Void

    var body: some View {
        LabeledContent("Writing partner") {
            HStack(spacing: 2) {
                segmentButton(title: WritingPartnerMode.off.title, isSelected: selection == .off) {
                    selection = .off
                }
                segmentButton(title: WritingPartnerMode.copyedit.title, isSelected: selection == .copyedit) {
                    selection = .copyedit
                }
                Button(action: onRequirePro) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                        Text(WritingPartnerMode.ghostwrite.title)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ghostwrite, Swash Pro")
                .accessibilityHint("Opens Swash Pro")
            }
            .padding(2)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    @ViewBuilder
    private func segmentButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .fontWeight(isSelected ? .medium : .regular)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isSelected ? AnyShapeStyle(.background) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 5))
                .shadow(color: isSelected ? .black.opacity(0.1) : .clear, radius: 1, y: 0.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Agents

/// Hosts a local Streamable HTTP MCP server so AI agents can read and edit open documents.
private struct AgentSettingsView: View {
    @AppStorage(AgentBridgeDefaults.enabled) private var enabled = false
    @AppStorage(AgentBridgeDefaults.port) private var port = Int(AgentBridgeDefaults.defaultPort)
    @AppStorage(AgentBridgeDefaults.token) private var token = ""
    @State private var copiedConfig = false
    private let bridge = AgentBridge.shared

    private var statusText: String {
        guard enabled else { return "Off" }
        switch bridge.status {
        case .stopped:
            return "Stopped"
        case .starting:
            return "Starting…"
        case .listening(let port):
            let docs = bridge.documentCount
            if docs == 0 {
                return "Listening on \(MCPHTTP.endpointURL(port: port))"
            }
            return "Listening on \(MCPHTTP.endpointURL(port: port)) (\(docs) \(docs == 1 ? "document" : "documents"))"
        case .failed(let message):
            return "Failed: \(message)"
        }
    }

    private var statusColor: Color {
        guard enabled else { return .secondary }
        switch bridge.status {
        case .listening: return .green
        case .starting: return .orange
        case .failed: return .red
        case .stopped: return .secondary
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Let agents connect to Swash", isOn: $enabled)
                    .onChange(of: enabled) { bridge.settingsChanged() }
                LabeledContent("Status") {
                    Label(statusText, systemImage: "circle.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(statusColor)
                        .textSelection(.enabled)
                }
            } header: {
                Text("MCP Server")
            } footer: {
                Text("Swash runs a local Streamable HTTP MCP server on this Mac. Agents such as Antigravity, Claude Code, and Cursor connect directly to read and edit open documents. Every change can be undone.")
                    .settingsFooterStyle()
            }

            Section {
                TextField("Port", value: $port, format: .number.grouping(.never))
                    .onSubmit { bridge.settingsChanged() }
                if !MCPHTTP.validPorts.contains(port) {
                    // String(…) so the numbers aren't localised with grouping separators ("4,477").
                    Text("Use a port from \(String(MCPHTTP.validPorts.lowerBound)) to \(String(MCPHTTP.validPorts.upperBound)). Swash listens on \(String(bridge.port)) until then.")
                        .foregroundStyle(.red)
                        .settingsFooterStyle()
                }
                SecureField("Token (optional)", text: $token)
                    .onSubmit { bridge.settingsChanged() }
                LabeledContent("Client Setup") {
                    HStack {
                        Button(copiedConfig ? "Copied" : "Copy MCP Config") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(bridge.mcpConfigSnippet(), forType: .string)
                            copiedConfig = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                copiedConfig = false
                            }
                        }
                        if enabled {
                            Button("Restart") { bridge.restartServer() }
                        }
                    }
                }
            } footer: {
                Text("Add the copied mcpServers entry to your MCP client's configuration. Leave Token blank for local-only access without a bearer token.")
                    .settingsFooterStyle()
            }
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
    WritingPartnerSettingsView(access: .preview(distribution: .appStore))
}

#Preview("Writing Partner Settings (Lapsed Ghostwrite)", traits: .sectionContainer) {
    WritingPartnerSettingsView(
        access: .preview(distribution: .appStore),
        previewStoredMode: .ghostwrite
    )
}

#Preview("Writing Partner Settings (Swash Pro)", traits: .sectionContainer) {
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
        )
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
#endif
